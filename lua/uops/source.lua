local asm = require("uops.asm")

local M = {}

-- Bytes of one source file read for the prompt.
-- shortcut: lines beyond this are named without their text; raise it for larger sources.
M.limit = 2 ^ 24

local cache = {}

-- Compilers write `é` as `\303\251` and `"` as `\"`; the latter becomes a NUL until the quoted strings are split.
local function unescape(text)
	return (
		text:gsub("\\(.)([0-7]?[0-7]?)", function(char, digits)
			if char:find("[0-7]") then
				return string.char(tonumber(char .. digits, 8) % 256)
			end
			return (char == '"' and "\0" or char) .. digits
		end)
	)
end

local function normalize(path)
	return vim.fs.normalize(path, { expand_env = false })
end

local function files(buf)
	-- Buffer 0 is whichever buffer is current, so it cannot be the key.
	buf = buf ~= 0 and buf or vim.api.nvim_get_current_buf()
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick, paths = {} }
		for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			local id, rest = line:match("^%s*%.file%s+(%d+)%s+(.*)$")
			if id then
				rest = unescape(rest)
				local dir, name = rest:match('^"([^"]*)"%s+"([^"]*)"')
				name = name or rest:match('^"([^"]*)"')
				name = (dir and name:sub(1, 1) ~= "/") and vim.fs.joinpath(dir, name) or name
				entry.paths[tonumber(id)] = name and normalize((name:gsub("%z", '"')))
				-- In DWARF 5, file 0 comes with the directory that the compiler ran in.
				entry.dir = entry.dir or id == "0" and dir and normalize((dir:gsub("%z", '"'))) or nil
			end
		end
		cache[buf] = entry
	end
	return entry.paths, entry.dir
end

-- A relative path means the directory that the compiler ran in, if the assembly names it and the file is there, otherwise
-- the directory of the assembly file. It stays relative when nothing is there, which leaves it to the current directory.
local function absolute(buf, path, dir)
	if not path or path:sub(1, 1) == "/" then
		return path
	end
	local anchor = vim.b[buf].uops_source or vim.api.nvim_buf_get_name(buf)
	for _, base in ipairs({ dir or "", anchor ~= "" and vim.fs.dirname(anchor) or "" }) do
		local full = normalize(vim.fs.joinpath(base, path))
		-- With `-ffile-prefix-map` the directory can be relative itself.
		if base:sub(1, 1) == "/" and vim.uv.fs_stat(full) then
			return full
		end
	end
	return path
end

function M.locate(buf, row)
	local paths, dir = files(buf)
	if not next(paths) then
		return
	end
	for at = row, 1, -1 do
		local line = vim.api.nvim_buf_get_lines(buf, at - 1, at, false)[1]
		local id, lnum, col = line:match("^%s*%.loc%s+(%d+)%s+(%d+)%s*(%d*)")
		if id then
			local path = absolute(buf, paths[tonumber(id)], dir)
			return path and lnum ~= "0" and { path = path, lnum = tonumber(lnum), col = tonumber(col) or 0 } or nil
		elseif line:find("^%s*%.cfi_endproc") then
			return
		end
	end
end

function M.find(buf, path, lnum)
	path = normalize(path)
	local ids, real, paths, dir = {}, vim.uv.fs_realpath(path), files(buf)
	for id, name in pairs(paths) do
		-- A build system can know the file by another path than the one it was opened with.
		ids[id] = name == path
			or (name:sub(1, 1) ~= "/" and vim.endswith(path, "/" .. name))
			or (real and vim.uv.fs_realpath(absolute(buf, name, dir)) == real)
	end
	local nearest, found, pending
	for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
		local id, at = line:match("^%s*%.loc%s+(%d+)%s+(%d+)")
		if id then
			at = ids[tonumber(id)] and tonumber(at)
			pending = at and at >= lnum and (not nearest or at < nearest) and at
		elseif pending and asm.parse(line) then
			nearest, found, pending = pending, row, nil
		end
	end
	return found
end

function M.describe(buf, row)
	local at = M.locate(buf, row)
	if not at then
		return {}
	end
	local lines = { ("`%s:%d`"):format(vim.fn.fnamemodify(at.path, ":~:."), at.lnum) }
	local file = io.open(at.path)
	if file then
		local text
		for _ = 1, at.lnum do
			text = file:read("*l")
		end
		file:close()
		if text then
			vim.list_extend(
				lines,
				{ "```" .. (vim.filetype.match({ filename = at.path }) or ""), vim.trim(text), "```" }
			)
		end
	end
	return lines
end

--- The rows from `first` to `last` where the source line changes: `[row] = { place, text }`, no `place` where there is
--- none. The assembly can name any file, so text is read only inside the project that `anchor` belongs to, and there not
--- from hidden files or directories such as `.env` and `.git`.
function M.origins(buf, first, last, anchor)
	local root = anchor ~= "" and vim.fs.root(anchor, { { "Cargo.toml", ".git" } })
	root = root and vim.uv.fs_realpath(root)
	-- A home directory under version control is not a project: its private keys would be inside.
	local home = vim.uv.os_homedir()
	if root and vim.fs.relpath(root, vim.uv.fs_realpath(home) or home) then
		root = nil
	end
	local texts = {}
	local function read(path)
		local real = root and path:sub(1, 1) == "/" and vim.uv.fs_realpath(path)
		local inside = real and vim.fs.relpath(root, real)
		if inside and not ("/" .. inside):find("/.", 1, true) and vim.uv.fs_stat(real).type == "file" then
			local file = io.open(real)
			local body = file and file:read(M.limit) or ""
			if file then
				file:close()
			end
			return #body < M.limit and body .. "\n" or body
		end
		return ""
	end
	local function text(at)
		local entry = texts[at.path] or { body = read(at.path), next = 1 }
		texts[at.path] = entry
		while #entry < at.lnum do
			local stop = entry.body:find("\n", entry.next, true)
			if not stop then
				break
			end
			entry[#entry + 1], entry.next = entry.body:sub(entry.next, stop - 1), stop + 1
		end
		local line = entry[at.lnum]
		return line and vim.trim((line:gsub("%c", " ")))
	end
	local origins, at, shown = {}, M.locate(buf, first), nil
	for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, first - 1, last, false)) do
		local row = first + i - 1
		if line:find("^%s*%.loc%s") or line:find("^%s*%.cfi_endproc") then
			at = M.locate(buf, row)
		else
			local place = at and ("%s:%d"):format(vim.fn.fnamemodify(at.path, ":~:."):gsub("%c", " "), at.lnum) or nil
			if place ~= shown and asm.parse(line) then
				origins[row], shown = { place = place, text = at and text(at) }, place
			end
		end
	end
	return origins
end

function M.jump(buf, row)
	local at = M.locate(buf, row)
	if not at then
		return vim.notify("uops: no source line for this instruction (needs debug info, -g)", vim.log.levels.WARN)
	end
	vim.cmd("normal! m'")
	vim.cmd.edit(vim.fn.fnameescape(at.path))
	local last = vim.api.nvim_buf_line_count(0)
	vim.api.nvim_win_set_cursor(0, { math.min(at.lnum, last), math.max(at.col - 1, 0) })
end

return M
