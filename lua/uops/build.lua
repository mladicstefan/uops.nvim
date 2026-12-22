local demangle = require("uops.demangle")
local source = require("uops.source")
local tree = require("uops.tree")

local M = {}

-- Outside the timing cache, which `:Uops refresh` deletes.
M.dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "uops-asm")

-- The most disassembly to open, in bytes. The output is measured while it is written, not the binary: debug info and data
-- make a binary large without adding a line here, and a few functions of a huge one are short.
-- shortcut: 16 MB, about 400,000 lines, for which Neovim did not respond for 0.5 to 1.0 s with a language server attached,
-- raise it when the folds are built in pieces and the server no longer gets the whole text at once.
M.limit = 16 * 2 ^ 20

-- From the start of a build until its result is open, so that an older result never replaces a newer one.
local running = false

function M.output(path, args)
	local hash = vim.fn.sha256(table.concat({ path, unpack(args) }, "\n")):sub(1, 16)
	return vim.fs.joinpath(M.dir, ("%s-%s.s"):format(vim.fn.fnamemodify(path, ":t:r"), hash))
end

--- The compiler writes to `out`, and without cargo the files it read to `out .. ".d"`. A crate can be built without
--- `out`; the assembly is then next to cargo's own output.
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
		local emit = { "--emit", "asm", "--emit", "dep-info=" .. out .. ".d", "-o", out }
		cmd = { { "rustc", "-O", "-C", "debuginfo=line-tables-only" }, emit, args, path }
	elseif lang == "c" then
		cmd = { { "cc", "-O2", "-g1", "-S", "-o", out, "-MMD", "-MF", out .. ".d" }, args, path }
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

-- Whether `out` now holds `text`.
local function save(text, out)
	-- A new timestamp makes Neovim load the buffer again, or ask when it has unsaved changes. Those are kept.
	local same = text == read(out)
	if not same and not vim.bo[vim.fn.bufadd(out)].modified then
		local file = assert(io.open(out, "wb"))
		assert(file:write(text))
		assert(file:close())
		same = true
	end
	return same
end

local function stamp(path)
	local stat = vim.uv.fs_stat(path)
	return ("%s %s"):format(stat and ("%d.%d.%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size) or "gone", path)
end

-- Beside `out`, what it and the files it was made from were at that time: one line each, `out` last.
local function remember(out, inputs)
	local lines = vim.tbl_map(stamp, inputs)
	lines[#lines + 1] = stamp(out)
	vim.fn.writefile(lines, out .. ".from")
end

-- Whether `out` and the files it was made from are what they were then. `inputs` says which files those must be.
-- shortcut: a new compiler or rustfilt is not noticed for a lone file, compare their versions if that bites.
local function fresh(out, inputs)
	local lines = vim.fn.filereadable(out .. ".from") == 1 and vim.fn.readfile(out .. ".from") or {}
	if #lines < 2 or lines[#lines] ~= stamp(out) or (inputs and #inputs ~= #lines - 1) then
		return false
	end
	for i = 1, #lines - 1 do
		local path = lines[i]:match("^%S+ (.*)$")
		if not path or lines[i] ~= stamp(path) or (inputs and inputs[i] ~= path) then
			return false
		end
	end
	return true
end

-- The files a compiler's dependency file names: `out: a.c b.h`, with `\ ` for a space and `\` before a line break.
local function dependencies(file)
	local rule = (read(file) or ""):gsub("\\\n", " "):match("^[^\n]-:%s([^\n]*)") or ""
	local paths = {}
	for word in rule:gsub("\\ ", "\0"):gmatch("%S+") do
		paths[#paths + 1] = word:gsub("%z", " ")
	end
	return paths
end

local function names(text, cb)
	if vim.fn.executable("rustfilt") == 0 then
		vim.notify_once("uops: rustfilt not found, names stay mangled (cargo install rustfilt)", vim.log.levels.WARN)
		return cb(text, false)
	end
	demangle.lines(vim.split(text, "\n", { plain = true }), function(lines, err)
		if err then
			vim.notify("uops: " .. err, vim.log.levels.ERROR)
		end
		attempt(function()
			cb(lines and table.concat(lines, "\n") or text, lines ~= nil)
		end)
	end)
end

-- `find` gives the row to land on, once the file is the current buffer.
local function enter(win, out, find)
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
		vim.api.nvim_win_set_cursor(0, { find() or 1, 0 })
		vim.cmd("normal! zv")
	end)
end

-- `others`: the words for the targets that were not built, when the target was chosen for the user.
local function show(win, out, path, lnum, root, others)
	enter(win, out, function()
		vim.b.uops_source = path
		local row = source.find(vim.api.nvim_get_current_buf(), path, lnum)
		if not row and others and others[1] then
			-- shortcut: three names, enough for a message; cargo lists the rest.
			local try = table.concat(vim.list_slice(others, 1, 3), ", :Uops asm ")
			local why = "generic and inlined code is in the target that uses it"
			vim.notify(
				("uops: no instruction maps to line %d (%s; try :Uops asm %s)"):format(lnum, why, try),
				vim.log.levels.WARN
			)
		elseif not row then
			local hint = root
					and " (code of another target, or generic code that one uses, needs --bin, --example or --test NAME)"
				or ""
			vim.notify(("uops: no instruction maps to line %d%s"):format(lnum, hint), vim.log.levels.WARN)
		end
		return row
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

local function blocked(tool)
	if vim.fn.executable(tool) == 0 then
		vim.notify(("uops: %s not found"):format(tool), vim.log.levels.ERROR)
		return true
	elseif running then
		vim.notify("uops: a build is already running", vim.log.levels.WARN)
		return true
	end
end

local function start(cmd, opts, finish)
	local process = vim.system(
		cmd,
		opts,
		vim.schedule_wrap(function(result)
			attempt(function()
				finish(result)
			end)
		end)
	)
	running = true
	return process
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
	start(cmd, { cwd = root, text = true, env = { CARGO_TERM_COLOR = "never" } }, finish)
end

local flags = { bin = "--bin", example = "--example", test = "--test", bench = "--bench" }

--- The cargo words that select the target `path` belongs to, from decoded `cargo metadata`. None when the package has
--- one target, or when several fit equally and none of them is the library. Then the words for each other target.
function M.target(path, metadata, manifest)
	local targets = {}
	for _, package in ipairs(metadata.packages or {}) do
		if vim.uv.fs_realpath(package.manifest_path) == manifest then
			targets = vim.tbl_filter(function(target)
				return target.kind[1] ~= "custom-build"
			end, package.targets)
		end
	end
	local found, top = {}, 0
	for _, target in ipairs(#targets > 1 and targets or {}) do
		local src = vim.uv.fs_realpath(target.src_path) or target.src_path
		local dir = vim.fs.dirname(src) .. "/"
		local score = src == path and math.huge or vim.startswith(path, dir) and #dir or 0
		if score > top then
			found, top = {}, score
		end
		found[#found + 1] = score == top and score > 0 and target or nil
	end
	-- A module in src/ can belong to the library or to main.rs, and it is the library's in most crates.
	local pick = #found == 1 and found[1]
		or vim.iter(found):find(function(target)
			return not flags[target.kind[1]]
		end)
	local function words(target)
		local flag = flags[target.kind[1]]
		return flag and { flag, target.name } or { "--lib" }
	end
	local others = {}
	for _, target in ipairs(pick and targets or {}) do
		others[#others + 1] = target ~= pick and table.concat(words(target), " ") or nil
	end
	return pick and words(pick) or {}, others
end

local chooses =
	vim.split("lib bin bins example examples test tests bench benches all-targets package manifest-path", " ")

-- Whether the words for cargo already say what to build.
local function chosen(args)
	for _, word in ipairs(args) do
		if word == "--" then
			return false
		elseif vim.startswith(word, "-p") or vim.list_contains(chooses, word:match("^%-%-([%a-]+)")) then
			return true
		end
	end
	return false
end

-- The file that the first word names, unless it is source code.
local function compiled(word)
	local path = word and vim.fn.fnamemodify(word, ":p")
	local stat = path and vim.uv.fs_stat(path)
	local lang = stat and vim.filetype.match({ filename = path })
	if stat and stat.type == "file" and lang ~= "rust" and lang ~= "c" then
		return path, stat
	end
end

local function disassemble(win, path, stat, args, rustnames)
	local names, typed = vim.list_slice(args, 2), args[1]:gsub(" ", "\\ ")
	-- The key is the binary's path, size and modification time, the demangling and the functions, so a rebuilt binary
	-- is disassembled again and an unchanged one opens at once.
	local key = { stat.size, stat.mtime.sec, stat.mtime.nsec, tostring(rustnames), unpack(names) }
	local out, short = M.output(path, key), vim.fs.basename(path)
	local function open()
		when_normal(function()
			enter(win, out, function()
				for _, name in ipairs(names) do
					for _, fn in ipairs(tree.functions(0)) do
						if fn.name == name then
							return fn.first
						end
					end
				end
			end)
		end)
	end
	-- The output gets the second in which the binary was made as its own time. Any later write to it gives it another.
	local made = vim.uv.fs_stat(out)
	if made and made.size > 0 and made.mtime.sec == stat.mtime.sec and made.mtime.nsec == 0 then
		return attempt(open)
	elseif blocked("llvm-objdump") then
		return
	end
	local cmd = { "llvm-objdump", "-d", "--no-show-raw-insn", rustnames and "--demangle" or nil }
	for _, name in ipairs(names) do
		-- The first option splits its value at commas, and the second is new in LLVM.
		cmd[#cmd + 1] = (name:find(",", 1, true) and "--disassemble=" or "--disassemble-symbols=") .. name
	end
	cmd[#cmd + 1] = path
	local part = ("%s.%d.part"):format(out, vim.uv.os_getpid())
	local file = assert(io.open(part, "wb"))
	local rest, size, found, broken, process = "", 0, false, nil, nil
	process = start(cmd, {
		-- With a debuginfod server set, as on Arch, a stripped binary is replaced by its debug file, which has no code.
		env = { DEBUGINFOD_URLS = "" },
		stdout = function(_, data)
			size = size + #(data or "")
			if size > M.limit then
				if process then
					process:kill("sigkill")
					process = nil
				end
				return
			end
			-- Written piece by piece, because all of it at once is a freeze. LLVM writes the `lock` prefix as an instruction
			-- of its own and the timings depend on it, so no piece ends with a line that could be one.
			local text = rest .. (data or "")
			local whole = data and (text:match("^.*[^k]\n") or "") or text
			rest = text:sub(#whole + 1)
			found = found or ("\n" .. whole):find("\n%x+ <") ~= nil
			local ok, err = file:write((whole:gsub("(\tlock)\n%s*%x+:%s+", "%1 ")))
			broken = broken or not ok and err
		end,
	}, function(result)
		running = false
		local ok, reason = file:close()
		broken = broken or not ok and reason
		local missing = {}
		for name in result.stderr:gmatch("missing symbol ([^\n]*)") do
			missing[#missing + 1] = name
		end
		local err
		if size > M.limit then
			err = ("the disassembly of %s is over %d MB, name the functions you want: :Uops asm %s NAME"):format(
				short,
				M.limit / 2 ^ 20,
				typed
			)
		elseif result.code ~= 0 or result.signal ~= 0 then
			err = result.stderr:match("error: ([^\n]*)")
				or ("llvm-objdump failed (exit code %d, signal %d)"):format(result.code, result.signal)
		elseif not found then
			err = #names == 0 and short .. " has no code to disassemble"
				or ("no function named %s in %s"):format(table.concat(names, " or "), short)
		else
			err = broken
		end
		if err then
			vim.uv.fs_unlink(part)
			return vim.notify("uops: " .. err, vim.log.levels.ERROR)
		end
		assert(vim.uv.fs_utime(part, stat.mtime.sec, stat.mtime.sec))
		assert(vim.uv.fs_rename(part, out))
		open()
		if #missing > 0 then
			vim.notify(
				("uops: no function named %s in %s"):format(table.concat(missing, " or "), short),
				vim.log.levels.WARN
			)
		end
	end)
	vim.notify("uops: disassembling…")
end

--- `rustnames`: whether to demangle the output of a Rust file, and the names in a binary.
function M.run(args, rustnames)
	local win, path = vim.api.nvim_get_current_win(), vim.api.nvim_buf_get_name(0)
	local lnum, modified = vim.api.nvim_win_get_cursor(win)[1], vim.bo.modified
	local binary, stat = compiled(args[1])
	if binary then
		return attempt(function()
			vim.fn.mkdir(M.dir, "p")
			disassemble(win, binary, stat, args, rustnames)
		end)
	end
	local word = args[1] or ""
	if (word:find("^[/.~]") or word:find("^[^-].*/")) and not vim.uv.fs_stat(vim.fn.fnamemodify(word, ":p")) then
		return vim.notify("uops: no such file: " .. word, vim.log.levels.ERROR)
	end
	local raw = vim.fn.tempname()
	local cmd, root = M.command(path, args, raw)
	if not cmd then
		return vim.notify("uops: only Rust and C files can be built", vim.log.levels.WARN)
	elseif blocked(cmd[1]) then
		return
	end
	attempt(function()
		vim.fn.mkdir(M.dir, "p")
		-- Whether the output was still good and no compiler ran.
		local function go(words, others)
			local out = M.output(path, rustnames and words or vim.list_extend({ "mangled" }, words))
			local function open()
				when_normal(function()
					running = false
					show(win, out, path, lnum, root, others)
				end)
			end
			-- Cargo knows when nothing changed. A lone file has only the record of what it was built from.
			if not root and fresh(out) then
				open()
				return true
			end
			build(path, words, not root and raw or nil, function(file)
				local from = root and { file } or dependencies(raw .. ".d")
				vim.uv.fs_unlink(raw .. ".d")
				if root and fresh(out, from) then
					return open()
				end
				local text = M.strip(assert(read(file)))
				-- `named`: false when the names were to be demangled and could not be, so the next run tries again.
				local function finish(final, named)
					when_normal(function()
						running = false
						if save(final, out) and named ~= false then
							remember(out, from)
						end
						show(win, out, path, lnum, root, others)
					end)
				end
				if rustnames and vim.filetype.match({ filename = path }) == "rust" then
					names(text, finish)
				else
					finish(text)
				end
			end)
		end
		if root and not chosen(args) then
			-- Cargo refuses a package with a library and a binary, and builds the wrong target for an example.
			local ask = { "cargo", "metadata", "--no-deps", "--format-version", "1" }
			start(ask, { cwd = root, text = true }, function(result)
				local ok, metadata = pcall(vim.json.decode, result.stdout)
				local manifest = vim.uv.fs_realpath(vim.fs.joinpath(root, "Cargo.toml"))
				local file = vim.uv.fs_realpath(path) or path
				local pick, others = {}, nil
				if ok and result.code == 0 then
					pick, others = M.target(file, metadata, manifest)
				end
				go(vim.list_extend(pick, args), others)
			end)
		elseif go(args) then
			return modified
				and vim.notify("uops: this is the file on disk, without your unsaved changes", vim.log.levels.WARN)
		end
		if modified then
			vim.notify("uops: building… the file on disk, without your unsaved changes", vim.log.levels.WARN)
		else
			vim.notify("uops: building…")
		end
	end)
end

return M
