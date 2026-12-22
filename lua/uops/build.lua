local demangle = require("uops.demangle")
local source = require("uops.source")

local M = {}

-- Outside the timing cache, which `:Uops refresh` deletes.
M.dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "uops-asm")

-- From the start of a build until its result is open, so that an older result never replaces a newer one.
local running = false

function M.output(path, args)
	local hash = vim.fn.sha256(table.concat({ path, unpack(args) }, "\n")):sub(1, 16)
	return vim.fs.joinpath(M.dir, ("%s-%s.s"):format(vim.fn.fnamemodify(path, ":t:r"), hash))
end

--- The compiler writes to `out`. A crate can be built without it; the assembly is then next to cargo's own output.
function M.command(path, args, out)
	local lang = path ~= "" and vim.filetype.match({ filename = path })
	local root = lang == "rust" and vim.fs.root(path, "Cargo.toml") or nil
	local cmd
	if root then
		local cut = vim.fn.index(args, "--")
		local emit = out and "asm=" .. out or "asm"
		cmd = {
			{ "cargo", "rustc", "--release", "--message-format=json" },
			vim.list_slice(args, 1, cut < 0 and #args or cut),
			{ "--", "--emit", emit, "-C", "debuginfo=line-tables-only", "-C", "codegen-units=1" },
			cut < 0 and {} or vim.list_slice(args, cut + 2),
		}
	elseif lang == "rust" then
		cmd = { { "rustc", "-O", "-C", "debuginfo=line-tables-only", "--emit", "asm", "-o", out }, args, path }
	elseif lang == "c" then
		cmd = { { "cc", "-O2", "-g1", "-S", "-o", out }, args, path }
	end
	return cmd and vim.iter(cmd):flatten():totable(), root
end

function M.strip(text)
	local kept, debug = {}, false
	for line in text:gmatch("[^\n]*\n?") do
		local directive, name = line:match('^%s*(%.%l+)%s*"?([^%s",]*)')
		if directive == ".section" then
			debug = vim.startswith(name, ".debug_")
		elseif directive == ".text" or directive == ".data" or directive == ".bss" then
			debug = false
		end
		if not debug then
			kept[#kept + 1] = line
		end
	end
	return table.concat(kept)
end

local function attempt(action)
	local ok, err = pcall(action)
	if not ok then
		running = false
		err = vim.split(tostring(err), "\n")[1]
		err = err:match("E%d+: .*") or err:gsub("^.-:%d+: ", "")
		vim.notify("uops: " .. err, vim.log.levels.ERROR)
	end
end

-- Opening a window while the user types would send the rest of the text into it.
local function when_normal(action)
	if vim.api.nvim_get_mode().mode:find("^nt?$") then
		return attempt(action)
	end
	vim.api.nvim_create_autocmd("ModeChanged", {
		pattern = "*:n*",
		once = true,
		callback = vim.schedule_wrap(function()
			when_normal(action)
		end),
	})
end

local function messages(stdout, reason)
	return vim.iter(vim.split(stdout, "\n")):map(function(line)
		local ok, message = pcall(vim.json.decode, line)
		return ok and type(message) == "table" and message.reason == reason and message or nil
	end)
end

local function stem(name)
	return name:match("^lib(.-)%.%w+$") or name:match("^[^.]+") or ""
end

-- Whether a file belongs to one build configuration: cargo puts 16 hex digits in its name, or since 1.100 in its path.
local function hashed(dir, name)
	local hash = ("%x"):rep(16)
	return name:find("%-" .. hash .. "$") or dir:find("/" .. hash .. "/out$")
end

-- The hashed directory and name of an artifact. Cargo reports only `release/demo`, a hard link to the hashed file.
local function unit(artifact)
	local package = artifact.package_id:match("#([^@]+)@") or artifact.package_id:match("([^/]+)#") or ""
	for _, file in ipairs(artifact.filenames) do
		local dir, name = vim.fs.dirname(file), stem(vim.fs.basename(file))
		if hashed(dir, name) then
			return dir, name
		end
		local places = { dir, vim.fs.joinpath(dir, "deps") }
		-- An example is one directory further down.
		for _, base in ipairs({ dir, vim.fs.dirname(dir) }) do
			local units = vim.fs.joinpath(base, "build", package)
			for entry in vim.fs.dir(units) do
				places[#places + 1] = vim.fs.joinpath(units, entry, "out")
			end
		end
		local prefix, stat = name:gsub("%-", "_"), vim.uv.fs_stat(file)
		for _, place in ipairs(stat and places or {}) do
			for entry in vim.fs.dir(place) do
				local twin = stem(entry)
				if vim.startswith(twin, prefix) and hashed(place, twin) then
					local other = vim.uv.fs_stat(vim.fs.joinpath(place, entry))
					if other and other.ino == stat.ino then
						return place, twin
					end
				end
			end
		end
	end
end

-- Within one package a test needs the binaries and those need the library, never the other way round.
local rank = { test = 3, bench = 3, example = 3, bin = 2, ["custom-build"] = 0 }

-- The assembly of the target cargo just built. Nothing when it cannot be told for certain, `nil, true` for several files.
local function locate(stdout, root)
	local manifest = vim.uv.fs_realpath(vim.fs.joinpath(root, "Cargo.toml"))
	local built, top = nil, -1
	for artifact in messages(stdout, "compiler-artifact") do
		if vim.uv.fs_realpath(artifact.manifest_path) == manifest then
			local at = rank[artifact.target.kind[1]] or 1
			if at >= top then
				-- Two of the same rank leave the target unknown.
				built, top = at > top and artifact or nil, at
			end
		end
	end
	local dir, name
	if built then
		dir, name = unit(built)
	end
	if not dir then
		return
	end
	local newest, time
	for entry in vim.fs.dir(dir) do
		if vim.startswith(entry, name .. ".") and vim.endswith(entry, ".s") then
			local mtime = vim.uv.fs_stat(vim.fs.joinpath(dir, entry)).mtime
			local at = mtime.sec + mtime.nsec / 1e9
			-- An older build of the same unit can have left the other kind, one file or several.
			if not newest or at > time then
				newest, time = entry, at
			end
		end
	end
	if newest == name .. ".s" then
		return vim.fs.joinpath(dir, newest)
	end
	return nil, newest ~= nil
end

local function read(path)
	local file, err = io.open(path, "rb")
	if not file then
		return nil, err
	end
	local text = file:read("*a")
	file:close()
	return text
end

local function save(text, out)
	-- A new timestamp makes Neovim load the buffer again, or ask when it has unsaved changes. Those are kept.
	if not vim.bo[vim.fn.bufadd(out)].modified and text ~= read(out) then
		local file = assert(io.open(out, "wb"))
		assert(file:write(text))
		assert(file:close())
	end
end

local function names(text, cb)
	if vim.fn.executable("rustfilt") == 0 then
		vim.notify_once("uops: rustfilt not found, names stay mangled (cargo install rustfilt)", vim.log.levels.WARN)
		return cb(text)
	end
	demangle.lines(vim.split(text, "\n", { plain = true }), function(lines, err)
		if err then
			vim.notify("uops: " .. err, vim.log.levels.ERROR)
		end
		attempt(function()
			cb(lines and table.concat(lines, "\n") or text)
		end)
	end)
end

local function show(win, out, path, lnum, root)
	win = vim.api.nvim_win_is_valid(win) and win or vim.api.nvim_get_current_win()
	vim.api.nvim_win_call(win, function()
		vim.cmd("normal! m'")
		-- `:edit` refuses a buffer with unsaved changes that the window already shows.
		local buf = vim.fn.bufadd(out)
		vim.cmd(vim.bo[buf].modified and "hide buffer " .. buf or "hide edit " .. vim.fn.fnameescape(out))
		if vim.bo.modified then
			vim.notify("uops: not updated, this buffer has unsaved changes (:e! drops them)", vim.log.levels.WARN)
		end
		-- Neovim takes a short file with `.ident` near the top for VAX assembly.
		if vim.bo.filetype == "vmasm" then
			vim.bo.filetype = "asm"
		end
		local row = source.find(vim.api.nvim_get_current_buf(), path, lnum)
		vim.api.nvim_win_set_cursor(0, { row or 1, 0 })
		vim.cmd("normal! zv")
		if not row then
			local hint = root and " (a file of another target needs --bin, --example or --test NAME)" or ""
			vim.notify(("uops: no instruction maps to line %d%s"):format(lnum, hint), vim.log.levels.WARN)
		end
	end)
end

local function fail(result, tool, root)
	-- Cargo prints paths relative to the workspace root, which is where Cargo.lock is.
	local lines = root and { ("Entering directory '%s'"):format(vim.fs.root(root, "Cargo.lock") or root) } or {}
	for message in messages(result.stdout, "compiler-message") do
		vim.list_extend(lines, vim.split(message.message.rendered, "\n", { trimempty = true }))
	end
	vim.fn.setqflist({}, " ", {
		title = "uops: " .. tool,
		lines = vim.list_extend(lines, vim.split(result.stderr, "\n", { trimempty = true })),
		efm = "%DEntering directory '%f',%*[ ]--> %f:%l:%c,%f:%l:%c: %m",
	})
	local win = vim.api.nvim_get_current_win()
	vim.cmd.copen()
	vim.api.nvim_set_current_win(win)
	local why = result.signal ~= 0 and "signal " .. result.signal or "exit code " .. result.code
	vim.notify(("uops: %s failed (%s)"):format(tool, why), vim.log.levels.ERROR)
end

local function build(path, args, raw, done)
	local cmd, root = M.command(path, args, raw)
	local function finish(result)
		if result.code ~= 0 or result.signal ~= 0 then
			return when_normal(function()
				running = false
				fail(result, cmd[1], root)
			end)
		end
		local file, several = raw, nil
		if not raw then
			file, several = locate(result.stdout, root)
			if not file and not several then
				-- A path cargo has not seen is a new build to it, so this compiles the crate again.
				return build(path, args, vim.fn.tempname(), done)
			end
		elseif not vim.uv.fs_stat(raw) then
			file, several = nil, (result.stdout .. result.stderr):find("multiple .s files", 1, true)
		end
		if file then
			done(file)
			return raw and vim.uv.fs_unlink(raw)
		end
		running = false
		vim.notify(
			not several and ("uops: %s wrote no assembly"):format(cmd[1])
				or "uops: rustc wrote several assembly files (LTO or more than one codegen unit)"
					.. (root and "; try :Uops asm --config profile.release.lto=false" or ""),
			vim.log.levels.ERROR
		)
	end
	vim.system(
		cmd,
		{ cwd = root, text = true, env = { CARGO_TERM_COLOR = "never" } },
		vim.schedule_wrap(function(result)
			attempt(function()
				finish(result)
			end)
		end)
	)
	running = true
end

--- `rustnames`: whether to demangle the output of a Rust file.
function M.run(args, rustnames)
	local win, path = vim.api.nvim_get_current_win(), vim.api.nvim_buf_get_name(0)
	local lnum, modified = vim.api.nvim_win_get_cursor(win)[1], vim.bo.modified
	local raw = vim.fn.tempname()
	local cmd, root = M.command(path, args, raw)
	if not cmd then
		return vim.notify("uops: only Rust and C files can be built", vim.log.levels.WARN)
	elseif vim.fn.executable(cmd[1]) == 0 then
		return vim.notify(("uops: %s not found"):format(cmd[1]), vim.log.levels.ERROR)
	elseif running then
		return vim.notify("uops: a build is already running", vim.log.levels.WARN)
	end
	attempt(function()
		vim.fn.mkdir(M.dir, "p")
		build(path, args, not root and raw or nil, function(file)
			local out, text = M.output(path, args), M.strip(assert(read(file)))
			local function finish(final)
				when_normal(function()
					running = false
					save(final, out)
					show(win, out, path, lnum, root)
				end)
			end
			if rustnames and vim.filetype.match({ filename = path }) == "rust" then
				names(text, finish)
			else
				finish(text)
			end
		end)
		if modified then
			vim.notify("uops: building… the file on disk, without your unsaved changes", vim.log.levels.WARN)
		else
			vim.notify("uops: building…")
		end
	end)
end

return M
