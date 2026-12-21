local asm = require("uops.asm")

local M = {}

local cache = {}

local function files(buf)
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick, paths = {} }
		for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			local id, rest = line:match("^%s*%.file%s+(%d+)%s+(.*)$")
			if id then
				local dir, name = rest:match('^"([^"]*)"%s+"([^"]*)"')
				name = name or rest:match('^"([^"]*)"')
				entry.paths[tonumber(id)] = (dir and name:sub(1, 1) ~= "/") and vim.fs.joinpath(dir, name) or name
			end
		end
		cache[buf] = entry
	end
	return entry.paths
end

function M.locate(buf, row)
	for at = row, 1, -1 do
		local line = vim.api.nvim_buf_get_lines(buf, at - 1, at, false)[1]
		local id, lnum, col = line:match("^%s*%.loc%s+(%d+)%s+(%d+)%s*(%d*)")
		if id then
			local path = files(buf)[tonumber(id)]
			return path and lnum ~= "0" and { path = path, lnum = tonumber(lnum), col = tonumber(col) or 0 } or nil
		elseif line:find("^%s*%.cfi_endproc") then
			return
		end
	end
end

function M.find(buf, path, lnum)
	local ids = {}
	for id, name in pairs(files(buf)) do
		ids[id] = name == path or (name:sub(1, 1) ~= "/" and vim.endswith(path, "/" .. name))
	end
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local nearest, from
	for row, line in ipairs(lines) do
		local id, at = line:match("^%s*%.loc%s+(%d+)%s+(%d+)")
		at = id and ids[tonumber(id)] and tonumber(at)
		if at and at >= lnum and (not nearest or at < nearest) then
			nearest, from = at, row
		end
	end
	for row = from or #lines + 1, #lines do
		if asm.parse(lines[row]) then
			return row
		end
	end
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
