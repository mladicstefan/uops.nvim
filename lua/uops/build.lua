local source = require("uops.source")

local M = {}

-- Outside the timing cache: `:Uops refresh` deletes that, and cargo does not write the output again for a fresh crate.
M.dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "uops-asm")

local running = false

function M.output(path, args)
	local hash = vim.fn.sha256(table.concat({ path, unpack(args) }, "\n")):sub(1, 16)
	local existing = vim.fn.glob(vim.fs.joinpath(M.dir, "*-" .. hash .. "*.s"), true, true)[1]
	return existing or vim.fs.joinpath(M.dir, ("%s-%s.s"):format(vim.fn.fnamemodify(path, ":t:r"), hash))
end

function M.command(path, args, out)
	local lang = path ~= "" and vim.filetype.match({ filename = path })
	local root = lang == "rust" and vim.fs.root(path, "Cargo.toml") or nil
	local cmd
	if root then
		local cut = vim.fn.index(args, "--")
		cmd = {
			{ "cargo", "rustc", "--release" },
			vim.list_slice(args, 1, cut < 0 and #args or cut),
			{ "--", "--emit", "asm=" .. out, "-C", "debuginfo=line-tables-only", "-C", "codegen-units=1" },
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

local function clean(out)
	local file = assert(io.open(out, "rb"))
	local text = file:read("*a")
	file:close()
	local stripped = M.strip(text)
	if stripped ~= text then
		-- Renamed into place: cargo would keep a half-written file, because it does not check the output.
		file = assert(io.open(out .. ".part", "wb"))
		assert(file:write(stripped))
		assert(file:close())
		assert(vim.uv.fs_rename(out .. ".part", out))
	end
end

local function show(win, out, path, lnum)
	win = vim.api.nvim_win_is_valid(win) and win or vim.api.nvim_get_current_win()
	vim.api.nvim_win_call(win, function()
		vim.cmd("normal! m'")
		vim.cmd("hide edit " .. vim.fn.fnameescape(out))
		vim.cmd.checktime(vim.api.nvim_get_current_buf())
		local row = source.find(vim.api.nvim_get_current_buf(), path, lnum)
		vim.api.nvim_win_set_cursor(0, { row or 1, 0 })
		if not row then
			vim.notify(("uops: no instruction maps to line %d"):format(lnum), vim.log.levels.WARN)
		end
	end)
end

local function fail(result, tool, cwd)
	-- Cargo prints paths relative to the workspace root, which is where Cargo.lock is.
	local dir = cwd and { ("Entering directory '%s'"):format(vim.fs.root(cwd, "Cargo.lock") or cwd) } or {}
	vim.fn.setqflist({}, " ", {
		title = "uops: " .. tool,
		lines = vim.list_extend(dir, vim.split(result.stderr, "\n", { trimempty = true })),
		efm = "%DEntering directory '%f',%*[ ]--> %f:%l:%c,%f:%l:%c: %m",
	})
	vim.cmd.copen()
	vim.notify(("uops: %s failed (exit code %d)"):format(tool, result.code), vim.log.levels.ERROR)
end

local function build(path, args, out, retried, done)
	local cmd, cwd = M.command(path, args, out)
	vim.system(
		cmd,
		{ cwd = cwd, text = true },
		vim.schedule_wrap(function(result)
			local missing = result.code == 0 and not vim.uv.fs_stat(out)
			if missing and not retried then
				-- Cargo calls the crate fresh although its output was deleted; a new path is a new build to it.
				return build(path, args, (out:gsub("%.s$", "-" .. os.time() .. ".s")), true, done)
			end
			running = false
			if result.code ~= 0 then
				return fail(result, cmd[1], cwd)
			elseif missing then
				return vim.notify(("uops: %s wrote no assembly"):format(cmd[1]), vim.log.levels.ERROR)
			end
			clean(out)
			done(out)
		end)
	)
end

function M.run(args)
	local win, path = vim.api.nvim_get_current_win(), vim.api.nvim_buf_get_name(0)
	local lnum = vim.api.nvim_win_get_cursor(win)[1]
	local out = M.output(path, args)
	local cmd = M.command(path, args, out)
	if not cmd then
		return vim.notify("uops: only Rust and C files can be built", vim.log.levels.WARN)
	elseif vim.fn.executable(cmd[1]) == 0 then
		return vim.notify(("uops: %s not found"):format(cmd[1]), vim.log.levels.ERROR)
	elseif running then
		return vim.notify("uops: a build is already running", vim.log.levels.WARN)
	end
	if vim.bo.modified then
		vim.notify("uops: building… the file on disk, without your unsaved changes", vim.log.levels.WARN)
	else
		vim.notify("uops: building…")
	end
	vim.fn.mkdir(M.dir, "p")
	running = true
	build(path, args, out, false, function(file)
		show(win, file, path, lnum)
	end)
end

return M
