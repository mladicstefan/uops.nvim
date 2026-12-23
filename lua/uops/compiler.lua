-- The command that compiles a C or C++ file: the project's own from compile_commands.json, or $CC and $CXX.
local M = {}

-- The last compile_commands.json read, because reading one with 10,000 entries takes 120 ms.
local last = {}

--- Splits a command as a POSIX shell does, without running or expanding anything in it.
function M.words(text)
	local words, word, quote, at = {}, nil, nil, 1
	while at <= #text do
		local char = text:sub(at, at)
		local after = text:sub(at + 1, at + 1)
		if char == "\\" and quote ~= "'" and after ~= "" and (not quote or after:find('[$`"\\\n]')) then
			-- A backslash and a line break stand for nothing at all, not for an empty word.
			word, at = after ~= "\n" and (word or "") .. after or word, at + 1
		elseif char == quote then
			quote = nil
		elseif not quote and (char == '"' or char == "'") then
			word, quote = word or "", char
		elseif not quote and char:find("%s") then
			words[#words + 1], word = word, nil
		else
			word = (word or "") .. char
		end
		at = at + 1
	end
	words[#words + 1] = word
	return words
end

--- What to run without a compile_commands.json.
function M.default(lang)
	local words = M.words(vim.env[lang == "c" and "CC" or "CXX"] or "")
	return #words > 0 and words or { lang == "c" and "cc" or "c++" }
end

local function absolute(dir, path)
	path = path:sub(1, 1) == "/" and path or dir .. "/" .. path
	return (path .. "/"):find("/%.%.?/") and vim.fs.normalize(path, { expand_env = false }) or path
end

local function real(path)
	return vim.uv.fs_realpath(path) or path
end

-- The names compilers take for source files. Everything else that Neovim calls C or C++ is a header.
local function is_source(path)
	return path:find("%.[cC][cCpPxXmM+]*$") ~= nil
end

local function is_c(path)
	return path:sub(-2) == ".c"
end

-- The compile_commands.json clangd would use, with its properties and the directory it was found for, or none. The
-- compiler it names is run, so one that another user put in a shared directory such as /tmp does not count, and the
-- fourth value names it. Root's does: Docker leaves such files, and root needs no trick to run a program.
local function locate(path)
	local ignored
	for _, start in ipairs({ path, real(path) }) do
		for dir in vim.fs.parents(start) do
			for _, name in ipairs({ "compile_commands.json", "build/compile_commands.json" }) do
				local file = vim.fs.joinpath(dir, name)
				local stat = vim.uv.fs_stat(file)
				if stat and stat.type == "file" and (stat.uid == vim.uv.getuid() or stat.uid == 0) then
					return file, stat, dir, ignored
				elseif stat and stat.type == "file" then
					ignored = ignored or file
				end
			end
		end
	end
	return nil, nil, nil, ignored
end

-- Its entries, or nil and why it cannot be read.
local function read(file, stat)
	local stamp = ("%s %d.%d %d"):format(file, stat.mtime.sec, stat.mtime.nsec, stat.size)
	if last.stamp ~= stamp then
		local handle = io.open(file, "rb")
		local ok, entries = pcall(vim.json.decode, handle and handle:read("*a") or "")
		if handle then
			handle:close()
		end
		if not ok or type(entries) ~= "table" or not vim.islist(entries) then
			-- Short, because the path has to fit beside it: "invalid token at byte 21", which `:goto 21` finds.
			local why = ok and "not a list"
				or tostring(entries):gsub("^.-:%d+: ", ""):gsub("^Expected .- but found ", "")
			return nil, vim.fn.fnamemodify(file, ":~") .. ": " .. why:gsub("at character", "at byte")
		end
		last = { stamp = stamp, entries = {} }
		local root, dirs = vim.fs.dirname(file), {}
		for _, entry in ipairs(entries) do
			local usable = type(entry) == "table" and type(entry.file) == "string" and type(entry.directory) == "string"
			local words = usable and (type(entry.arguments) == "table" and entry.arguments or entry.command)
			if usable and (type(words) == "table" or type(words) == "string") then
				local dir = dirs[entry.directory] or absolute(root, entry.directory)
				dirs[entry.directory] = dir
				local path = entry.file:sub(1, 1) == "/" and entry.file or dir .. "/" .. entry.file
				last.entries[#last.entries + 1] = { path = path, dir = dir, words = words }
			end
		end
	end
	return last.entries
end

local function split(entry)
	return type(entry.words) == "table" and vim.tbl_map(tostring, entry.words) or M.words(entry.words)
end

-- Whether the entry makes a precompiled header. CMake names the file for that `cmake_pch.hxx.cxx`.
local function precompiles(entry)
	return vim.iter(split(entry)):any(function(word)
		return word:find("^c[+]*%-header$") or word:find("^%-xc[+]*%-header$")
	end)
end

-- How well a source file in `dir` stands in for a file in `own`. A header belongs to the source file of its name, of
-- several to the one with the most directories of the same name above it. Otherwise the nearest directory wins, because
-- its files share their flags, and the name only decides between equals. After that, tests and generated files come last.
local function closeness(own, dir, named, header)
	local a, b = vim.split(own, "/"), vim.split(dir, "/")
	local above, below = 0, 0
	while a[above + 1] and a[above + 1] == b[above + 1] do
		above = above + 1
	end
	while a[#a - below] and a[#a - below] == b[#b - below] do
		below = below + 1
	end
	local aside = (dir .. "/"):find("/tests?/") or (dir .. "/"):find("/build/")
	return (header and named and 1e6 + below * 1e3 or 0)
		+ (2 * above - #b)
		+ (named and 0.5 or 0)
		+ above / 1e4
		- (aside and 1e-6 or 0)
end

-- The entry for the file itself, or the most similar one: a header takes any source file, a source file one of its own
-- language.
-- shortcut: whether that source file includes the header is not checked, read the dependency files if it often does not.
local function choose(entries, path)
	local target = real(path)
	local name, other = "/" .. vim.fs.basename(path), "/" .. vim.fs.basename(target)
	for _, entry in ipairs(entries) do
		local named = entry.path:sub(-#name) == name or entry.path:sub(-#other) == other
		if named and (entry.path == path or real(entry.path) == target) and not precompiles(entry) then
			return entry, true
		end
	end
	local own, stem, header = vim.fs.dirname(path), vim.fn.fnamemodify(path, ":t:r"), not is_source(path)
	local best, top, scores = nil, -math.huge, { [true] = {}, [false] = {} }
	for _, entry in ipairs(entries) do
		-- Only here, because it takes 70 ms for 10,000 relative paths.
		entry.path = absolute("/", entry.path)
		local dir, base = entry.path:match("^(.*)/(.*)$")
		local named = base:match("^(.*)%.") == stem
		local score = scores[named][dir] or closeness(own, dir, named, header)
		scores[named][dir] = score
		if score > top and is_source(base) and (header or is_c(path) == is_c(base)) and not precompiles(entry) then
			best, top = entry, score
		end
	end
	return best
end

-- Flags that take the next word as their value, so that both are kept or both are dropped. All that start with `-X` do
-- too. A value is never taken for a flag: `-Xclang -MP` has nothing to do with dependency files.
local kept_pairs = vim.split(
	"-A -B -D -F -G -I -J -L -T -U -arch -cxx-isystem -e -framework -idirafter -iframework -iframeworkwithsysroot "
		.. "-imacros -imultiarch -imultilib -include -include-pch -iprefix -iquote -isysroot -isystem -isystem-after "
		.. "-ivfsoverlay -iwithprefix -iwithprefixbefore -iwithsysroot -l -mllvm -mmlir -mthread-model -resource-dir "
		.. "-stdlib++-isystem -target -u -working-directory -wrapper -x -z --config --define-macro --imacros --include "
		.. "--include-directory --language --param --prefix --sysroot --undefine-macro",
	" "
)
local dropped_pairs = vim.split(
	"-o --output -MF -MJ -MQ -MT -aux-info -dependency-dot -dependency-file -dumpbase -dumpbase-ext -dumpdir "
		.. "-fdebug-compilation-dir -fdiagnostics-format -gen-cdb-fragment-path -serialize-diagnostics --dumpbase "
		.. "--dumpbase-ext --dumpdir --serialize-diagnostics",
	" "
)
local dropped = {
	-- What to produce, and where.
	"^%-[cSE]$",
	"^%-o",
	"^%-%-output=",
	"^%-%-compile$",
	"^%-%-assemble$",
	"^%-%-$",
	"^%-fsyntax%-only$",
	-- Files beside the output, which are the project's when the flag names them: dependencies, dumps, reports.
	"^%-M",
	"^%-%-.*dependencies$",
	"^%-%-?save%-temps",
	"^%-%-?save%-stats",
	"^%-fdeps%-",
	"^%-fdump%-",
	"^%-fopt%-info",
	"^%-foptimization%-record",
	"^%-fsave%-optimization%-record",
	"^%-fproc%-stat%-report",
	"^%-fprofile%-note",
	"^%-ftime%-trace",
	-- With these `-S` writes bytecode or LLVM IR. The last one is an error without the first.
	"^%-flto",
	"^%-emit%-llvm$",
	"^%-fwhole%-program%-vtables$",
	-- Colours, which Meson asks for, other formats, which the quickfix list cannot read, and copies in a file.
	"^%-fdiagnostics%-",
	"^%-fcolor%-diagnostics$",
	-- Debug info with paths that are not on this disk, so that no line would map.
	"^%-fdebug%-prefix%-map",
	"^%-f%l+%-compilation%-dir=",
}

-- The same flags as the preprocessor and clang's own compiler spell them. Those here take a value, unlike -MD elsewhere.
local forwarded_pairs =
	vim.split("-MD -MF -MMD -MQ -MT -dependency-dot -dependency-file -header-include-file -module-dependency-dir", " ")

--- The entry's words without the flags above and without the source file, and that file as the entry writes it.
function M.flags(entry)
	local words = split(entry)
	local first = words[1]
	local kept, file, at = { first and first:find("/", 1, true) and absolute(entry.dir, first) or first }, nil, 2
	-- What `-Xpreprocessor`, `-Xclang` and `-Wp,` pass on, without dependency files. The value can be in the next one.
	local skip = false
	local function forward(parts)
		return vim.tbl_filter(function(part)
			local value = skip
			skip = not value and vim.list_contains(forwarded_pairs, part)
			return not (value or skip or part:find("^%-M") or part:find("^%-.*%-deps$"))
		end, parts)
	end
	while at <= #words do
		local word = words[at]
		-- gcc reads `--lto` as `-flto`.
		local long = word:gsub("^%-%-", "-f")
		if vim.list_contains(dropped_pairs, word) then
			at = at + 1
		elseif (word == "-Xpreprocessor" or word == "-Xclang") and words[at + 1] then
			vim.list_extend(kept, forward({ words[at + 1] })[1] and { word, words[at + 1] } or {})
			at = at + 1
		elseif word:find("^%-X") or vim.list_contains(kept_pairs, word) then
			vim.list_extend(kept, { word, words[at + 1] })
			at = at + 1
		elseif vim.startswith(word, "-Wp,") then
			local parts = forward(vim.split(word:sub(5), ",", { plain = true }))
			kept[#kept + 1] = parts[1] and "-Wp," .. table.concat(parts, ",")
		elseif not vim.startswith(word, "-") and real(absolute(entry.dir, word)) == real(entry.path) then
			file = word
		elseif
			not vim.iter(dropped):any(function(pattern)
				return word:find(pattern) or long:find(pattern)
			end)
		then
			-- Like the debug info, but __FILE__ stays what the project makes it.
			kept[#kept + 1] = long:find("^%-ffile%-prefix%-map") and long:gsub("^%-ffile", "-fmacro", 1) or word
		end
		at = at + 1
	end
	return kept, file
end

--- How to compile `path`: the compiler with its flags, the file to compile, and the directory to do it in. The file is
--- nil when it is among the words in a way only the compiler sees, such as in a response file. Then a table with what to
--- tell the user, all of it paths: `database`, the directory of the compile_commands.json, `source`, the other file whose
--- flags these are, with `header` when that file is built itself, and `ignored`, a compile_commands.json not to trust.
--- `nil, reason` when compile_commands.json is broken.
function M.find(path, lang)
	local file, stat, root, ignored = locate(path)
	local about = { ignored = ignored and vim.fn.fnamemodify(ignored, ":~") }
	if file then
		local entries, err = read(file, stat)
		if not entries then
			return nil, err
		end
		local entry, exact = choose(entries, path)
		local words, name = M.flags(entry or { words = {} })
		if words[1] and (exact or name) then
			about.database = vim.fn.fnamemodify(file, ":~:h")
			about.source = not exact and (vim.fs.relpath(root, entry.path) or vim.fn.fnamemodify(entry.path, ":~"))
				or nil
			about.header = about.source and not is_source(path)
			return words, about.source and not about.header and path or name, entry.dir, about
		end
	end
	local words = vim.list_extend(M.default(lang), { "-O2" })
	return is_source(path) and words or vim.list_extend(words, { "-x", lang == "c" and "c" or "c++" }),
		path,
		vim.uv.cwd(),
		about
end

return M
