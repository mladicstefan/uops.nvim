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
	local text, flags = read(path) or "", {}
	if not option(words, { "--edition" }) then
		-- 2024 refuses a plain `#[no_mangle]`, which files made for reading assembly are full of, but let chains need it.
		local chains = text:find("&&%s*let%s") or text:find("[fe]%s+let%s[^;{]-&&")
		flags[1] = "--edition=" .. (chains and "2024" or "2021")
	end
	if not text:find("%f[%w]fn%s+main%s*%(") and not option(words, { "--crate-type", "--test" }) then
		-- rustc leaves small and unused functions to a caller, and this file has none.
		vim.list_extend(flags, { "--crate-type=lib", "-C", "link-dead-code" })
	end
	local name = vim.fn.fnamemodify(path, ":t:r")
	if name:find("[^%w_-]") and not option(words, { "--crate-name" }) then
		flags[#flags + 1] = "--crate-name=" .. name:gsub("[^%w_]", "_")
	end
	return flags
end

--- The compiler writes to `out`, and without cargo the files it read to `out .. ".d"`. A crate can be built without
--- `out`; the assembly is then next to cargo's own output. `alone`: leave a crate above the file out of it.
function M.command(path, args, out, alone)
	local lang = path ~= "" and vim.filetype.match({ filename = path })
	local root = lang == "rust" and not alone and vim.fs.root(path, "Cargo.toml") or nil
	local before, after, toolchain = split(args)
	local cmd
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
	elseif lang == "c" then
		cmd = { { "cc", "-O2", "-g1", "-S", "-o", out, "-MMD", "-MF", out .. ".d" }, args, path }
	end
	return cmd and vim.iter(cmd):flatten(math.huge):totable(), root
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

local function recorded(out)
	return vim.fn.filereadable(out .. ".from") == 1 and vim.fn.readfile(out .. ".from") or {}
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
-- shortcut: a new rustfilt or C compiler is not noticed for a lone file, nor is a variable that `env!` reads. Compare
-- them too if that bites.
local function fresh(out, inputs)
	local lines = recorded(out)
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

-- Whether the function or item at line `lnum` of a Rust file ends before line `at`, and whether it is test code.
-- shortcut: this goes by the indentation of rustfmt, use a syntax tree when other layouts matter.
local function around(path, lnum, at)
	local item, test
	for i, line in ipairs(vim.split(read(path) or "", "\n")) do
		local indent, closes = #line:match("^%s*"), line:find("^%s*}")
		if i == at then
			break
		elseif i <= lnum then
			local marked = line:find("^%s*#%[cfg%(test%)%]") or line:find("^%s*#%[[%w_:]*test%f[%W]")
			test = test or marked and indent
			item = line:find("%f[%w]fn%s") and indent or item
		end
		if i >= lnum then
			item = item or line:find("%S") and indent
			if item and closes and indent <= item or i == lnum and line:find("%f[%w]fn%s.*}%s*$") then
				return true, test ~= nil
			end
		else
			item = not (closes and item and indent <= item) and item or nil
			test = not (test and indent <= test and (closes or line:find(";%s*$"))) and test or nil
		end
	end
	return false, test ~= nil
end

-- Why line `lnum` has no instruction, and the words that show one where there are such words.
local function reason(path, test, root, words, others)
	local before = split(words)
	if test and not option(before, { "--test", "--bench", "--profile" }) then
		return "it is test code; try :Uops asm "
			.. (root and "--profile bench " or "--test ")
			.. table.concat(words, " ")
	elseif others and others[1] then
		-- shortcut: three names, enough for a message; cargo lists the rest.
		local try = table.concat(vim.list_slice(others, 1, 3), ", :Uops asm ")
		return "generic and inlined code is in the target that uses it; try :Uops asm " .. try
	elseif root and not others then
		return "code of another target needs --bin, --example or --test NAME, unused code needs -- -C link-dead-code"
	elseif vim.list_contains((M.command(path, words, "", not root)), "link-dead-code") then
		return "generic code is only where something uses it"
	end
	local all = (root and "-- " or "") .. "-C link-dead-code"
	return "rustc leaves out code that nothing uses; :Uops asm " .. all .. " keeps it, unless it is generic"
end

-- `words`: what the compiler was given besides the plugin's own flags. `others`: the words for the targets that were not
-- built, when the target was chosen for the user.
local function show(win, out, path, lnum, root, words, others)
	enter(win, out, function()
		vim.b.uops_source = path
		local buf, rust = vim.api.nvim_get_current_buf(), vim.filetype.match({ filename = path }) == "rust"
		local row = source.find(buf, path, lnum)
		local at = row and source.locate(buf, row)
		if row and (not rust or not at or at.lnum == lnum) then
			return row
		end
		local ended, test
		if rust then
			ended, test = around(path, lnum, at and at.lnum)
		end
		if not row or ended then
			local instead = row and (", showing line %d"):format(at.lnum) or ""
			local why = rust and (" (%s)"):format(vim.trim(reason(path, test, root, words, others))) or ""
			local text = ("uops: no instruction maps to line %d%s%s"):format(lnum, instead, why)
			vim.notify(text, vim.log.levels.WARN)
		end
		return row
	end)
end

local function fail(result, tool, root, layout)
	-- Cargo prints paths relative to the workspace root.
	local lines = root and { ("Entering directory '%s'"):format(layout.workspace_root) } or {}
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

-- What `cargo metadata` said about a source file, and the stamps of what that depends on.
local answers = {}

-- `layout`: the directories cargo works in, as its metadata names them. `alone` as for `M.command`.
local function build(path, args, raw, layout, alone, done)
	local cmd, root = M.command(path, args, raw, alone)
	local function finish(result)
		if result.code ~= 0 or result.signal ~= 0 then
			answers = {}
			return when_normal(function()
				running = false
				fail(result, cmd[1], root, layout)
			end)
		end
		local file, several = raw, nil
		if not raw then
			file, several = locate(result.stdout, root, args, layout)
			if not file and not several then
				-- A path cargo has not seen is a new build to it, so this compiles the crate again.
				return build(path, args, vim.fn.tempname(), layout, alone, done)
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

--- The cargo words that select the target `path` belongs to, from decoded `cargo metadata`, or nil when it is in none.
--- Then the words for each other target that can use its code, and the root files of the package's targets.
function M.target(path, metadata, manifest)
	local own, users = {}, {}
	for _, package in ipairs(metadata.packages or {}) do
		local here = vim.uv.fs_realpath(package.manifest_path) == manifest
		local uses = vim.iter(package.dependencies or {}):any(function(dependency)
			return dependency.path and vim.uv.fs_realpath(dependency.path) == vim.fs.dirname(manifest)
		end)
		for _, target in ipairs((here or uses) and package.targets or {}) do
			local flag = flags[target.kind[1]]
			local words = flag and { flag, target.name } or { "--lib" }
			-- Cargo refuses the target without them.
			for _, feature in ipairs(target["required-features"] or {}) do
				vim.list_extend(words, { "--features", feature })
			end
			if target.kind[1] == "custom-build" then
				words = nil
			elseif here then
				own[#own + 1] = { src = place(target.src_path), words = words }
			else
				users[#users + 1] = table.concat(vim.list_extend({ "-p", package.name }, words), " ")
			end
		end
	end
	path = place(path)
	local pick, top = nil, 0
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
	local library, others, roots = pick and pick.words[1] == "--lib", {}, {}
	for _, target in ipairs(own) do
		others[#others + 1] = library and target ~= pick and table.concat(target.words, " ") or nil
		roots[#roots + 1] = target.src
	end
	return pick and pick.words, library and vim.list_extend(others, users) or {}, roots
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

-- A lone file has no cargo to notice another toolchain. What rustup and the search path choose by is quick to compare.
local function toolchain()
	local home = vim.env.RUSTUP_HOME or vim.fs.joinpath(vim.uv.os_homedir(), ".rustup")
	local files = vim.fn.glob(vim.fs.joinpath(home, "update-hashes/*"), true, true)
	vim.list_extend(files, { vim.fn.exepath("rustc"), vim.fs.joinpath(home, "settings.toml") })
	files[#files + 1] = vim.fs.find({ "rust-toolchain", "rust-toolchain.toml" }, { upward = true })[1]
	return (vim.env.RUSTUP_TOOLCHAIN or "") .. "\n" .. table.concat(vim.tbl_map(stamp, files), "\n")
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
	local rust = vim.filetype.match({ filename = path }) == "rust"
	if not cmd then
		return vim.notify("uops: only Rust and C files can be built", vim.log.levels.WARN)
	elseif not vim.uv.fs_stat(path) then
		return vim.notify("uops: save the file first, it is not on disk yet", vim.log.levels.WARN)
	elseif blocked(cmd[1]) then
		return
	end
	attempt(function()
		vim.fn.mkdir(M.dir, "p")
		-- Whether the output was still good and no compiler ran.
		local function go(words, others, layout, alone)
			local top = not alone and root or nil
			local key = rustnames and words or vim.list_extend({ "mangled" }, words)
			local out = M.output(path, rust and not top and vim.list_extend({ toolchain() }, key) or key)
			local function open()
				when_normal(function()
					running = false
					show(win, out, path, lnum, top, words, others)
				end)
			end
			-- Cargo knows when nothing changed. A lone file has only the record of what it was built from.
			if not top and fresh(out) then
				open()
				return true
			end
			local started = vim.uv.clock_gettime("realtime")
			local function done(file)
				local sources = dependencies(top and file:gsub("%.s$", "") .. ".d" or raw .. ".d")
				vim.uv.fs_unlink(raw .. ".d")
				if top then
					sources = vim.tbl_map(function(name)
						return vim.startswith(name, "/") and name or vim.fs.joinpath(layout.workspace_root, name)
					end, sources)
				end
				local from = vim.list_extend(top and { file } or {}, sources)
				if top and fresh(out, from) then
					return open()
				end
				local stamps, before = vim.tbl_map(stamp, from), recorded(out)
				if
					top
					and before[1] == stamps[1]
					and not vim.deep_equal(vim.list_slice(before, 1, #before - 1), stamps)
				then
					-- Cargo compares modification times only, so it does not see a file put back with an older one.
					return build(path, words, vim.fn.tempname(), layout, alone, function(new)
						assert(vim.uv.fs_copyfile(new, file))
						done(file)
					end)
				end
				local current = top or not changed(sources, started)
				local text = M.strip(assert(read(file)))
				-- `named`: false when the names were to be demangled and could not be, so the next run tries again.
				local function finish(final, named)
					when_normal(function()
						running = false
						if save(final, out) and named ~= false and current then
							remember(out, stamps)
						end
						show(win, out, path, lnum, top, words, others)
					end)
				end
				if rustnames and rust then
					names(text, finish)
				else
					finish(text)
				end
			end
			build(path, words, not top and raw or nil, layout, alone, done)
		end
		local layout = { workspace_root = root and (vim.fs.root(root, "Cargo.lock") or root) }
		-- Builds the target that `cargo metadata` named.
		local function answered(answer)
			if answer.pick then
				return go(vim.list_extend(vim.list_slice(answer.pick), args), answer.others, answer.layout)
			end
			local hit = go(args, {}, {}, true)
			if not hit then
				vim.notify(("uops: %s is in no target of its crate, building it alone"):format(vim.fs.basename(path)))
			end
			return hit
		end
		local before, _, version = split(args)
		local key = (root or "") .. "\n" .. path
		local answer, hit = answers[key], nil
		if not root or option(before, chooses) then
			hit = go(args, nil, layout)
		elseif answer and vim.deep_equal(vim.tbl_map(stamp, answer.from), answer.stamps) then
			hit = answered(answer)
		else
			-- Cargo refuses a package with a library and a binary, and builds the wrong target for an example.
			local ask = vim.list_extend({ "cargo", version }, { "metadata", "--no-deps", "--format-version", "1" })
			start(ask, { cwd = root, text = true }, function(result)
				local ok, metadata = pcall(vim.json.decode, result.stdout)
				if not ok or result.code ~= 0 then
					return go(args, nil, layout)
				end
				local manifest = vim.fs.joinpath(root, "Cargo.toml")
				local pick, others, from = M.target(path, metadata, vim.uv.fs_realpath(manifest))
				-- The nearest manifest, the places where cargo looks for targets, and the files that say which modules those have.
				for _, name in ipairs({ "Cargo.toml", "src", "src/bin", "examples", "tests", "benches" }) do
					from[#from + 1] = vim.fs.joinpath(root, name)
				end
				layout = {
					workspace_root = metadata.workspace_root,
					target_directory = metadata.target_directory,
					build_directory = metadata.build_directory,
				}
				answer =
					{ pick = pick, others = others, layout = layout, from = from, stamps = vim.tbl_map(stamp, from) }
				answers[key] = answer
				answered(answer)
			end)
		end
		if hit then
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
