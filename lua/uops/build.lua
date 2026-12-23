local compiler = require("uops.compiler")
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

local function read(path)
	local file, err = io.open(path, "rb")
	if not file then
		return nil, err
	end
	local text = file:read("*a")
	file:close()
	return text
end

-- The words before a `--`, those after it, and the `+toolchain`, which rustup takes only as the first word.
local function split(args)
	local before, toolchain = {}, nil
	for i, word in ipairs(args) do
		if word == "--" then
			return before, vim.list_slice(args, i + 1), toolchain
		elseif vim.startswith(word, "+") then
			toolchain = word
		else
			before[#before + 1] = word
		end
	end
	return before, {}, toolchain
end

-- The first of the words that is one of the options, and its value.
local function option(words, options)
	for i, word in ipairs(words) do
		local name = word:match("^%-%-[%a-]+") or word:match("^%-%a")
		if name and vim.list_contains(options, name) then
			local value = word:sub(#name + 1):gsub("^=", "")
			return name, value ~= "" and value or words[i + 1]
		end
	end
end

-- What a file without a crate leaves open: plain rustc takes it for a program in the edition of 2015.
local function guess(path, words)
	local text, name, flags = "\n" .. (read(path) or ""), vim.fn.fnamemodify(path, ":t:r"), {}
	if not option(words, { "--edition" }) then
		flags[1] = "--edition=2021"
	end
	local typed = option(words, { "--crate-type", "--test" }) or text:find("\n#![crate_type", 1, true)
	if not typed and not text:find("fn main(", 1, true) then
		flags[#flags + 1] = "--crate-type=lib"
	end
	-- Rustc takes the file's name, but only with letters, digits, `_` and `-` in it.
	typed = option(words, { "--crate-name" }) or text:find("\n#![crate_name", 1, true)
	if not typed and name:find("[^%w_\128-\255-]") then
		flags[#flags + 1] = "--crate-name=" .. name:gsub("[^%w_\128-\255]", "_")
	end
	return flags
end

--- The compiler writes to `out`, and without cargo the files it read to `out .. ".d"`. A crate can be built without
--- `out`; the assembly is then next to cargo's own output. `alone`: leave a crate above the file out of it. `ft`: the
--- buffer's filetype, because the name `a.h` does not say whether it is C or C++. Returns the command, the crate, the
--- directory to build C and C++ in, and what `compiler.find` has to tell. Without a command the second value may say why.
function M.command(path, args, out, alone, ft)
	local lang = path ~= "" and vim.filetype.match({ filename = path })
	if (lang == "c" or lang == "cpp") and (ft == "c" or ft == "cpp") then
		lang = ft
	end
	local root = lang == "rust" and not alone and vim.fs.root(path, "Cargo.toml") or nil
	local before, after, toolchain = split(args)
	local cmd, dir, about
	if root then
		local profile = option(before, { "--release", "-r", "--profile" })
		cmd = {
			{ "cargo", toolchain or {}, "rustc", profile and {} or "--release", "--message-format=json" },
			before,
			{ "--", "--emit", out and "asm=" .. out or "asm" },
			{ "-C", "debuginfo=line-tables-only", "-C", "codegen-units=1" },
			after,
		}
	elseif lang == "rust" then
		local emit = { "--emit", "asm", "--emit", "dep-info=" .. out .. ".d", "-o", out }
		local words = vim.list_extend(before, after)
		cmd = {
			"rustc",
			toolchain or {},
			"-O",
			"-C",
			"debuginfo=line-tables-only",
			emit,
			guess(path, words),
			words,
			path,
		}
	elseif lang == "c" or lang == "cpp" then
		local words, file
		words, file, dir, about = compiler.find(path, lang)
		if not words then
			return nil, file
		end
		-- zig 0.18-dev writes no assembly when it is asked for a dependency file.
		-- shortcut: zig compiles an unchanged file every time, add the file when it writes both.
		local zig = vim.iter(words):any(function(word)
			return vim.fs.basename(word) == "zig"
		end)
		-- DWARF 5 names the directory that relative paths start from. With -gsplit-dwarf clang would replace the project's
		-- .dwo file. gcc warns that a precompiled header was made without debug info, which -Werror makes an error.
		local ours = { "-S", "-o", out, "-gdwarf-5", "-g1", "-gno-split-dwarf", "-Wno-invalid-pch" }
		-- With LTO `-S` writes bytecode or LLVM IR.
		cmd = { words, ours, zig and {} or { "-MD", "-MF", out .. ".d" }, args, "-fno-lto", file }
	end
	return cmd and vim.iter(cmd):flatten(math.huge):totable(), root, dir, about
end

function M.strip(text)
	text = "\n" .. text
	local kept, from, at, debug = {}, 1, 1, false
	while at do
		local directive, name = text:match('^\n[ \t]*(%.%l+)[ \t]*"?([^%s",]*)', at)
		local was = debug
		if directive == ".section" then
			debug = vim.startswith(name, ".debug_")
		elseif directive == ".text" or directive == ".data" or directive == ".bss" then
			debug = false
		end
		if debug and not was then
			kept[#kept + 1] = text:sub(from, at)
		elseif was and not debug then
			from = at + 1
		end
		-- Only lines that can start with one of these directives: looking at each line takes three times as long.
		at = text:find("\n[ \t]*%.[stdb][eas][cxts]", at + 1)
	end
	kept[#kept + 1] = not debug and text:sub(from) or nil
	return table.concat(kept):sub(2)
end

local function shorten(text, room)
	local count = vim.fn.strcharlen(text)
	local short, keep = text, count - 1
	while keep > 0 and vim.fn.strdisplaywidth(short) > room do
		local tail = math.floor(keep / 2)
		short = vim.fn.strcharpart(text, 0, keep - tail) .. "…" .. vim.fn.strcharpart(text, count - tail)
		keep = keep - 1
	end
	return short
end

-- A message that does not fit the command line makes Neovim wait for ENTER, and the build waits with it. The `paths` in
-- the text give way first, down to 10 cells each, then its end: without its middle it can say something else. A command
-- to type is never cut, so tell it after the result is open.
local function fit(text, paths)
	local command = text:find(":Uops asm", 1, true) or text:find("cargo install", 1, true)
	for _, path in ipairs(paths or {}) do
		local first, last = text:find(path, 1, true)
		local over = vim.fn.strdisplaywidth(text) - vim.v.echospace
		if first and over > 0 and first < (command or math.huge) then
			local short = shorten(path, math.max(vim.fn.strdisplaywidth(path) - over, 10))
			text = text:sub(1, first - 1) .. short .. text:sub(last + 1)
		end
	end
	local fits = command or vim.fn.strdisplaywidth(text) <= vim.v.echospace
	return fits and text or vim.fn.printf("%." .. vim.v.echospace - 1 .. "S…", text)
end

-- One message when all of it fits, otherwise one each, which leaves the last one on the screen. The redraw makes each
-- replace the one before it, because two messages of one command make Neovim wait for ENTER as well.
local function tell(notes, paths, level)
	local all = "uops: " .. table.concat(notes, "; ")
	local fits = vim.fn.strdisplaywidth(all) <= vim.v.echospace
	for _, note in ipairs(fits and { all } or notes) do
		vim.cmd.redraw()
		vim.notify(fits and note or fit("uops: " .. note, paths), level)
	end
end

local function ignored(about)
	return about.ignored and ("ignored %s: it belongs to another user"):format(about.ignored)
end

local function attempt(action)
	local ok, err = pcall(action)
	if not ok then
		running = false
		err = vim.split(tostring(err), "\n")[1]
		err = err:match("E%d+: .*") or err:gsub("^.-:%d+: ", "")
		vim.notify(fit("uops: " .. err), vim.log.levels.ERROR)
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

local function package_name(artifact)
	return artifact.package_id:match("#([^@]+)@") or artifact.package_id:match("([^/]+)#") or ""
end

-- The directory and name cargo built an artifact under. Cargo reports only `release/demo`, a hard link to that file.
local function unit(artifact, layout)
	local package = package_name(artifact)
	for _, file in ipairs(artifact.filenames) do
		local dir, name = vim.fs.dirname(file), stem(vim.fs.basename(file))
		if hashed(dir, name) then
			return dir, name
		end
		local top, inner = layout.target_directory, layout.build_directory
		local final = dir
		if top and inner and vim.startswith(dir, top .. "/") then
			dir = inner .. dir:sub(#top + 1)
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
				-- Without a hash, as for a cdylib before 1.100, cargo builds again when another configuration wrote the file.
				if vim.startswith(twin, prefix) and (place ~= final or hashed(place, twin)) then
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
local function locate(stdout, root, args, layout)
	local before = split(args)
	local _, typed = option(before, { "--manifest-path" })
	local _, package = option(before, { "-p", "--package" })
	typed = typed or "Cargo.toml"
	local manifest = vim.uv.fs_realpath(vim.startswith(typed, "/") and typed or vim.fs.joinpath(root, typed))
	local built, top = nil, -1
	for artifact in messages(stdout, "compiler-artifact") do
		local ours = package and package_name(artifact) == package:match("^[^@]+")
		if ours or not package and vim.uv.fs_realpath(artifact.manifest_path) == manifest then
			local at = rank[artifact.target.kind[1]] or 1
			if at >= top then
				-- Two of the same rank leave the target unknown.
				built, top = at > top and artifact or nil, at
			end
		end
	end
	local dir, name
	if built then
		dir, name = unit(built, layout)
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

-- The time of the last change is in it because a program can set the modification time, but not that one.
local function stamp(path)
	local stat = vim.uv.fs_stat(path)
	local parts = stat and { stat.mtime.sec, stat.mtime.nsec, stat.ctime.sec, stat.ctime.nsec, stat.size } or { "gone" }
	return table.concat(parts, ".") .. " " .. path
end

-- Beside `out`, the stamps of the files it was made from and its own, one line each, `out` last.
local function remember(out, stamps)
	stamps[#stamps + 1] = stamp(out)
	vim.fn.writefile(stamps, out .. ".from")
end

-- Whether one of the files changed after `time`, so that the compiler can have read an older version of it.
local function changed(paths, time)
	return vim.iter(paths):any(function(path)
		local stat = vim.uv.fs_stat(path)
		local at = stat and stat.ctime
		return not at or at.sec > time.sec or at.sec == time.sec and at.nsec > time.nsec
	end)
end

-- Whether `out` and the files it was made from are what they were then. `inputs` says which files those must be.
-- shortcut: a new version of a demangler or a C compiler is not noticed for a lone file, nor is a variable that `env!`
-- reads. Compare them too if that bites.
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

-- The files a compiler's dependency file names: `out: a.c b.h`, with `\ ` for a space and `\` before a line break. For C,
-- `cmd` ran in `dir`: a `\#` stands for `#` and `$$` for `$`, relative paths start at `dir`, and the response files,
-- `@FILE`, belong to them.
local function dependencies(file, cmd, dir)
	local rule = (read(file) or ""):gsub("\\\n", " "):match("^[^\n]-:%s([^\n]*)") or ""
	local paths = {}
	for word in rule:gsub("\\ ", "\0"):gmatch("%S+") do
		paths[#paths + 1] = word:gsub("%z", " ")
	end
	if not cmd or not paths[1] then
		return paths
	end
	for i, path in ipairs(paths) do
		paths[i] = path:gsub("\\#", "#"):gsub("%$%$", "$")
	end
	for _, word in ipairs(cmd) do
		paths[#paths + 1] = word:match("^@(.+)")
	end
	return vim.tbl_map(function(path)
		return vim.startswith(path, "/") and path or vim.fs.joinpath(dir, path)
	end, paths)
end

-- What was said about a missing demangler. Once is enough.
local told = {}

-- Calls `cb` with the text, whether another run cannot do better, and what to tell. A demangler that is not installed is
-- no reason to build again, because the name of the output changes when it is.
local function names(text, cb)
	demangle.lines(vim.split(text, "\n", { plain = true }), function(lines, err, missing)
		local why = err and not told[err] and err or nil
		if err then
			told[err] = missing
		end
		attempt(function()
			cb(table.concat(lines, "\n"), not err or missing, why)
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

-- The first line of the outermost function that line `lnum` of a Rust file is in, with the comments and attributes above
-- it, and whether it is test code.
-- shortcut: this goes by the indentation of rustfmt, use a syntax tree when other layouts matter.
local function around(lines, lnum)
	local function note(line)
		return line:find("^%s*//") or line:find("^%s*#") or not line:find("%S")
	end
	while lines[lnum] and note(lines[lnum]) do
		lnum = lnum + 1
	end
	local outer, above, first, test = math.huge, false, nil, false
	for i = math.min(lnum, #lines), 1, -1 do
		local line = lines[i]
		-- These are as far to the left as the line that they belong to.
		local indent = #line:match("^%s*") + ((line:find("^%s*[{})]") or line:find("^%s*where%f[%W]")) and 0.5 or 0)
		if not note(line) then
			above = indent < outer
			outer = math.min(indent, outer)
			first = above and line:find('^[%w%s_()"]*%f[%w]fn%s+[%w_]') and i or first
		elseif above and line:find("%S") then
			first = first == i + 1 and i or first
			test = test or line:find("^%s*#%[cfg%(test%)%]") or line:find("^%s*#%[[%w_:]*test%f[%W]")
		end
	end
	return first, test
end

-- Why line `lnum` has no instruction, as far as that is certain, and the commands that can show one.
local function reason(path, lines, lnum, root, args, words, others, files)
	local first, test = around(lines, lnum)
	local before = split(words)
	local typed, profile = option(before, { "--profile", "--release", "-r" })
	local foreign = files[1] and not vim.list_contains(files, vim.uv.fs_realpath(path))
	-- shortcut: three names, enough for a message; cargo lists the rest.
	local try = table.concat(vim.list_slice(others or {}, 1, 3), " or ")
	try = try ~= "" and ":Uops asm " .. try or nil
	-- A module of tests is in no other build, but a target that the user named can be the wrong one.
	if foreign and (not test or not others) then
		return vim.fs.basename(path) .. " is not a file of this target" .. (try and ", try " .. try or "")
	elseif test and not option(before, { "--test", "--bench" }) and profile ~= "bench" and profile ~= "test" then
		if root and typed then
			return "test code needs :Uops asm --profile bench, no other profile"
		end
		local flag = root and "--profile bench" or "--test"
		return "test code needs " .. table.concat({ ":Uops asm", flag, unpack(args) }, " ")
	elseif not first or not others and not files[1] then
		return
	end
	local generic = try and "generic, maybe " .. try or "generic code needs a caller"
	if vim.list_contains(words, "link-dead-code") then
		return generic
	end
	local command = vim.list_extend({ ":Uops asm" }, args)
	command[#command + 1] = root and not vim.list_contains(args, "--") and "--" or nil
	return "unused or inlined, try " .. table.concat(command, " ") .. " -C link-dead-code; " .. generic
end

-- Why a line has no instruction in the assembly of a C or C++ file, which is the current buffer.
local function lack(about)
	return about.source and (about.header and "built from " or "flags of ") .. about.source
		or #tree.functions(0) == 0 and "the file has no code"
		or vim.fn.search([[^\s*\.loc\s]], "nw") == 0 and "built without line tables"
end

-- `why`: gives the reason that a line of a Rust file has no instruction, from the lines of the file. `notes`: what else
-- to tell, `cached` when no "building…" said what `about` says.
local function show(win, out, path, lnum, why, notes, about)
	local missing
	enter(win, out, function()
		vim.b.uops_source = path
		local buf, rust = vim.api.nvim_get_current_buf(), vim.filetype.match({ filename = path }) == "rust"
		local row = source.find(buf, path, lnum)
		local at = row and source.locate(buf, row)
		if row and (not rust or not at or at.lnum == lnum) then
			return row
		end
		local lines = rust and vim.split(read(path) or "", "\n") or {}
		-- Often the next line that has an instruction is one of the same function.
		if not row or lnum < (around(lines, at.lnum) or at.lnum) then
			local reason = rust and why(lines) or not rust and lack(about)
			missing = ("no code for line %d"):format(lnum)
				.. (row and (", showing line %d"):format(at.lnum) or "")
				.. (reason and (" (%s)"):format(reason) or "")
		end
		return row
	end)
	local level = notes.level or (notes[1] or missing) and vim.log.levels.WARN or vim.log.levels.INFO
	if notes.cached and about.source and not missing then
		local built = about.header and "built from %s, the source file closest to this header"
			or "built with the flags of %s, it has none of its own"
		table.insert(notes, 1, built:format(about.source))
	end
	notes[#notes + 1] = missing
	if notes[1] then
		tell(notes, vim.list_extend({ vim.fs.basename(path), about.ignored }, { about.source }), level)
	end
end

-- Cargo prints paths relative to this. shortcut: without `layout` a Cargo.lock that a member still has misleads it, ask
-- cargo then.
local function workspace(root, layout)
	return layout and layout.workspace_root or vim.fs.root(root, "Cargo.lock") or root
end

local function fail(result, tool, root, layout, dir, about)
	dir = root and workspace(root, layout) or dir
	local lines = dir and { ("Entering directory '%s'"):format(dir) } or {}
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
	local notes = vim.list_extend({ ignored(about) }, { ("%s failed (%s)"):format(tool, why) })
	tell(notes, { tool, about.ignored }, vim.log.levels.ERROR)
end

local function blocked(tool)
	if vim.fn.executable(tool) == 0 then
		vim.notify(fit(("uops: %s not found"):format(tool), { tool }), vim.log.levels.ERROR)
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

-- What `cargo metadata` says about the crate in `root`, or nil when it fails.
local function ask(root, args, cb)
	local before, _, version = split(args)
	local _, manifest = option(before, { "--manifest-path" })
	local cmd = vim.list_extend({ "cargo", version }, { "metadata", "--no-deps", "--format-version", "1" })
	vim.list_extend(cmd, manifest and { "--manifest-path", manifest } or {})
	start(cmd, { cwd = root, text = true }, function(result)
		local ok, metadata = pcall(vim.json.decode, result.stdout)
		cb(ok and result.code == 0 and metadata or nil)
	end)
end

-- `layout`: what `cargo metadata` said, for the directories cargo works in. Without it cargo is asked only when they are
-- needed. `alone` and `ft` as for `M.command`.
local function build(path, args, raw, layout, alone, ft, done)
	local cmd, root, dir, about = M.command(path, args, raw, alone, ft)
	local function finish(result)
		local failed = result.code ~= 0 or result.signal ~= 0
		local file, several = raw, nil
		if not raw and not failed then
			file, several = locate(result.stdout, root, args, layout or {})
		end
		if root and not layout and (failed or not file and not several) then
			return ask(root, args, function(metadata)
				layout = metadata or {}
				finish(result)
			end)
		elseif failed then
			return when_normal(function()
				running = false
				fail(result, cmd[1], root, layout, dir, about or {})
			end)
		elseif not file and not several then
			-- A path cargo has not seen is a new build to it, so this compiles the crate again.
			return build(path, args, vim.fn.tempname(), layout, alone, ft, done)
		elseif raw and not vim.uv.fs_stat(raw) then
			file, several = nil, (result.stdout .. result.stderr):find("multiple .s files", 1, true)
		end
		if file then
			done(file, result.stderr)
			return raw and vim.uv.fs_unlink(raw)
		end
		running = false
		vim.notify(
			not several and fit(("uops: %s wrote no assembly"):format(cmd[1]), { cmd[1] })
				or root and "uops: several assembly files; try :Uops asm --config profile.release.lto=false"
				or "uops: rustc wrote several assembly files (LTO or codegen units)",
			vim.log.levels.ERROR
		)
	end
	start(cmd, { cwd = root or dir, text = true, env = { CARGO_TERM_COLOR = "never" } }, finish)
end

local flags = { bin = "--bin", example = "--example", test = "--test", bench = "--bench" }

-- Whether the root file of a target names `path`: the module it is in, or its file name in an `include!` or `#[path]`.
local function declares(src, path)
	local text, dir = read(src) or "", vim.fs.dirname(src) .. "/"
	local module = vim.startswith(path, dir) and path:sub(#dir + 1):match("^[%w_]+")
	return module and text:find("%f[%w]mod%s+" .. module .. "%s*[;{]")
		or text:find('"[^"\n]*%f[^/"]' .. vim.pesc(vim.fs.basename(path)) .. '"')
end

-- With symlinks resolved, except for the file itself: a module can be a link to a file outside the crate.
local function place(path)
	local dir = vim.fs.dirname(path)
	return vim.fs.joinpath(vim.uv.fs_realpath(dir) or dir, vim.fs.basename(path))
end

--- The cargo words that select the target `path` belongs to, from decoded `cargo metadata`, or nil when cargo cannot show
--- it: it is the build script, or the package has no targets. Then the words for each other target that can use its code.
function M.target(path, metadata, manifest)
	local own, users = {}, {}
	path = place(path)
	for _, package in ipairs(metadata.packages or {}) do
		local here = vim.uv.fs_realpath(package.manifest_path) == manifest
		local uses = vim.iter(package.dependencies or {}):any(function(dependency)
			return dependency.path and vim.uv.fs_realpath(dependency.path) == vim.fs.dirname(manifest)
		end)
		for _, target in ipairs((here or uses) and package.targets or {}) do
			local flag, src = flags[target.kind[1]], place(target.src_path)
			local words = flag and { flag, target.name } or { "--lib" }
			-- Cargo refuses the target without them.
			for _, feature in ipairs(target["required-features"] or {}) do
				vim.list_extend(words, { "--features", feature })
			end
			if target.kind[1] == "custom-build" then
				if here and src == path then
					return
				end
			elseif here then
				own[#own + 1] = { src = src, words = words }
			else
				users[#users + 1] = table.concat(vim.list_extend({ "-p", package.name }, words), " ")
			end
		end
	end
	local pick, top = nil, -1
	for _, target in ipairs(own) do
		local dir = vim.fs.dirname(target.src) .. "/"
		local score = vim.startswith(path, dir) and #dir or 0
		if target.src == path then
			score = math.huge
		elseif declares(target.src, path) then
			score = score + 2 ^ 20
		end
		-- Of several that fit equally the first, and cargo names the library before the others.
		if score > top then
			pick, top = target, score
		end
	end
	-- Only the code of a library is used by other targets.
	local library, others = pick and pick.words[1] == "--lib", {}
	for _, target in ipairs(own) do
		others[#others + 1] = library and target ~= pick and table.concat(target.words, " ") or nil
	end
	return pick and pick.words, library and vim.list_extend(others, users) or {}
end

-- The options that say what to build, so that the plugin does not have to.
local chooses = vim.split(
	"--lib --bin --bins --example --examples --test --tests --bench --benches --all-targets -p --package --manifest-path",
	" "
)

-- The file that the first word names, unless it is source code.
local function compiled(word)
	local path = word and vim.fn.fnamemodify(word, ":p")
	local stat = path and vim.uv.fs_stat(path)
	local lang = stat and vim.filetype.match({ filename = path })
	if stat and stat.type == "file" and lang ~= "rust" and lang ~= "c" and lang ~= "cpp" then
		return path, stat
	end
end

local function disassemble(win, path, stat, args, readable)
	local names, typed = vim.list_slice(args, 2), args[1]:gsub(" ", "\\ ")
	-- The key is the binary's path, size and modification time, the demangling and the functions, so a rebuilt binary
	-- is disassembled again and an unchanged one opens at once.
	local key = { stat.size, stat.mtime.sec, stat.mtime.nsec, tostring(readable), unpack(names) }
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
	local cmd = { "llvm-objdump", "-d", "--no-show-raw-insn", readable and "--demangle" or nil }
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
			err = ("over %d MB of assembly, name functions: :Uops asm %s NAME"):format(M.limit / 2 ^ 20, typed)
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
			return vim.notify(fit("uops: " .. err, { path, short }), vim.log.levels.ERROR)
		end
		assert(vim.uv.fs_utime(part, stat.mtime.sec, stat.mtime.sec))
		assert(vim.uv.fs_rename(part, out))
		open()
		if #missing > 0 then
			vim.notify(
				fit(("uops: no function named %s in %s"):format(table.concat(missing, " or "), short), { short }),
				vim.log.levels.WARN
			)
		end
	end)
	vim.notify("uops: disassembling…")
end

-- A lone file has no cargo to notice another toolchain. What rustup and the search path choose by is quick to compare.
local function toolchain()
	local home = vim.env.RUSTUP_HOME or vim.fs.joinpath(vim.uv.os_homedir(), ".rustup")
	local files = vim.fn.glob(vim.fs.joinpath(home, "update-hashes/*"), true, true)
	vim.list_extend(files, { vim.fn.exepath("rustc"), vim.fs.joinpath(home, "settings.toml") })
	files[#files + 1] = vim.fs.find({ "rust-toolchain", "rust-toolchain.toml" }, { upward = true })[1]
	return (vim.env.RUSTUP_TOOLCHAIN or "") .. "\n" .. table.concat(vim.tbl_map(stamp, files), "\n")
end

-- The same for a C file. $CC and compile_commands.json can change the command, $PATH or a link what `cc` is, also behind a
-- wrapper such as `ccache cc`, and gcc and clang take the variables below from the environment.
local variables =
	vim.split("CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH GCC_EXEC_PREFIX COMPILER_PATH SDKROOT CCC_OVERRIDE_OPTIONS", " ")
local function setup(cmd, dir, raw)
	local env = vim.inspect(vim.tbl_map(vim.fn.getenv, variables))
	local tools = {}
	for _, word in ipairs(cmd) do
		if vim.startswith(word, "-") then
			break
		end
		tools[#tools + 1] = vim.fn.resolve(vim.fn.exepath(word))
	end
	return (table.concat(vim.list_extend({ dir, env, unpack(tools) }, cmd), "\n"):gsub(vim.pesc(raw), ""))
end

--- `readable`: whether to demangle the names, in the output of a compiler and in a binary.
function M.run(args, readable)
	local win, path = vim.api.nvim_get_current_win(), vim.api.nvim_buf_get_name(0)
	local lnum, modified = vim.api.nvim_win_get_cursor(win)[1], vim.bo.modified
	local binary, stat = compiled(args[1])
	if binary then
		return attempt(function()
			vim.fn.mkdir(M.dir, "p")
			disassemble(win, binary, stat, args, readable)
		end)
	end
	local word = args[1] or ""
	if (word:find("^[/.~]") or word:find("^[^-@].*/")) and not vim.uv.fs_stat(vim.fn.fnamemodify(word, ":p")) then
		return vim.notify(fit("uops: no such file: " .. word, { word }), vim.log.levels.ERROR)
	end
	local raw = vim.fn.tempname()
	local ft = vim.bo.filetype
	local cmd, root, dir, about = M.command(path, args, raw, false, ft)
	about = about or {}
	local rust = vim.filetype.match({ filename = path }) == "rust"
	if not cmd then
		-- `root` is the path of a broken compile_commands.json and what is wrong with it.
		local text = "uops: " .. (root or "only Rust, C and C++ files can be built")
		return vim.notify(fit(text, { root and vim.fs.dirname(root) }), vim.log.levels.WARN)
	elseif not vim.uv.fs_stat(path) then
		return vim.notify("uops: save the file first, it is not on disk yet", vim.log.levels.WARN)
	elseif blocked(cmd[1]) then
		return
	end
	dir = dir or vim.uv.cwd()
	attempt(function()
		vim.fn.mkdir(M.dir, "p")
		-- Whether the output was still good and no compiler ran.
		local function go(words, others, layout, alone)
			local top = not alone and root or nil
			local key = vim.list_extend(readable and demangle.absent() or { "mangled" }, words)
			local out =
				M.output(path, top and key or vim.list_extend({ rust and toolchain() or setup(cmd, dir, raw) }, key))
			-- Without `file` nothing was built.
			local function open(file, more, level)
				running = false
				local notes = { cached = not file, level = level }
				if not file and modified then
					notes[1] = "this is the file on disk, without your unsaved changes"
				end
				notes[#notes + 1] = ignored(about)
				vim.list_extend(notes, more or {})
				show(win, out, path, lnum, function(lines)
					local files = {}
					for _, name in ipairs(top and dependencies(file:gsub("%.s$", "") .. ".d") or {}) do
						local at = vim.startswith(name, "/") and name or vim.fs.joinpath(workspace(top, layout), name)
						files[#files + 1] = vim.uv.fs_realpath(at)
					end
					return reason(path, lines, lnum, top, args, words, others, files)
				end, notes, about)
			end
			-- Cargo knows when nothing changed. A lone file has only the record of what it was built from.
			if not top and fresh(out) then
				when_normal(open)
				return true
			end
			local started = vim.uv.clock_gettime("realtime")
			local function done(file, stderr)
				local from = top and { file } or dependencies(raw .. ".d", not rust and cmd or nil, dir)
				vim.uv.fs_unlink(raw .. ".d")
				if top and fresh(out, from) then
					return when_normal(function()
						open(file)
					end)
				end
				-- gcc looks for it beside the output, which is not where the project has it. Without a record the next run
				-- builds again and says so again.
				-- shortcut: gcc -w and -Wno-missing-profile hide this, compare the flags if a project uses them.
				local unprofiled = not rust and stderr:find("missing-profile", 1, true) ~= nil
				local current = top or not unprofiled and not changed(from, started)
				local stamps, text = vim.tbl_map(stamp, from), M.strip(assert(read(file)))
				local more = { unprofiled and "gcc did not find the profile, this code is built without it" or nil }
				-- `named`: false when a demangler failed, so the next run tries again. `why`: what to tell about the names.
				local function finish(final, named, why)
					vim.list_extend(more, why and vim.split(why, "; ", { plain = true }) or {})
					when_normal(function()
						if save(final, out) and named ~= false and current then
							remember(out, stamps)
						end
						open(file, more, named == false and vim.log.levels.ERROR or nil)
					end)
				end
				-- Looking for names in each line of C, where there are none, takes 0.4 s in 500,000 lines.
				if readable and (rust or text:find("_Z", 1, true)) then
					names(text, finish)
				else
					finish(text)
				end
			end
			build(path, words, not top and raw or nil, layout, alone, ft, done)
		end
		if root and option((split(args)), chooses) then
			go(args)
		elseif root then
			-- Cargo refuses a package with a library and a binary, and builds the wrong target for an example.
			ask(root, args, function(layout)
				if not layout then
					return go(args)
				end
				local manifest = vim.uv.fs_realpath(vim.fs.joinpath(root, "Cargo.toml"))
				local pick, others = M.target(path, layout, manifest)
				if pick then
					return go(vim.list_extend(pick, args), others, layout)
				end
				tell({ "building… with rustc alone, which takes no cargo options" })
				go(args, {}, nil, true)
			end)
		elseif go(args, {}) then
			return
		end
		if about.database or not modified then
			local from = about.header and " from %s for this header, in %s"
				or about.source and " with the flags of %s in %s"
				or about.database and " with the flags from %s"
				or ""
			local text = "building…" .. from:format(about.source or about.database, about.database)
			tell({ text }, { about.database, about.source })
		end
		if modified then
			tell({ "building… the file on disk, without your unsaved changes" }, {}, vim.log.levels.WARN)
		end
	end)
end

return M
