local asm = require("uops.asm")
local labels = require("uops.labels")

local M = {}

-- In milliseconds, for each run of a demangler.
M.timeout = 10000

-- Without a `$` in front, which marks an address in AT&T syntax.
-- shortcut: names with letters outside ASCII are matched but stay mangled, until c++filt reads them from its input
local WORD = "[%w_.\128-\255][%w_.$\128-\255]*"
-- The first line for a demangler. It holds no name, so it must come back as it is.
local PROBE = "uops"
local hash = "17h" .. ("%x"):rep(16) .. "E"

-- Whether a word holds a Rust or a C++ name, and where that starts. In C++ it is the whole word: the rest of
-- `.text._Z3foov` names a section, and a section keeps its name.
local function language(word)
	local from = word:find("_ZN", 1, true)
	if from and word:find(hash, from) then
		return "rust", from
	end
	from = word:find("_R[CMXYNIB]")
	if from and word:find("C[s%d]", from + 2) then
		return "rust", from
	end
	return word:find("^_Z%w") and "cpp", 1
end

local function named(line)
	return (line:find("_Z", 1, true) or line:find("_R", 1, true)) and not labels.literal[line:match("^%s*%.(%l+)")]
end

-- The words of each language in the lines, each once, and where the name starts in each word.
local function collect(lines)
	local found, starts, seen = { rust = {}, cpp = {} }, {}, {}
	for _, line in ipairs(lines) do
		if named(line) then
			local section = line:find("^%s*%.section")
			for word in line:gmatch(WORD) do
				if not seen[word] then
					local kind, from = language(word)
					-- GCC groups the variants of a constructor under `_ZN3FooC5Ei`, which is no symbol and stays. The group of a
					-- symbol has a name that other lines hold too.
					if not (section and kind == "cpp") then
						seen[word] = true
						if kind then
							table.insert(found[kind], word)
							starts[word] = from
						end
					end
				end
			end
		end
	end
	return found, starts
end

-- The new names that would belong to two addresses, or to a label and to something defined elsewhere. `rows` holds the
-- labels of the text, `map` the new text of each word.
local function clashes(rows, map, starts)
	local owner, old, found = {}, {}, {}
	-- GCC quotes the names in Intel syntax.
	for name, row in pairs(rows) do
		local plain = name:gsub('"', "")
		local new = plain:gsub(WORD, map)
		found[new] = owner[new] and owner[new] ~= row or found[new]
		owner[new], old[plain] = owner[new] or row, true
	end
	for word, new in pairs(map) do
		new = new:sub(starts[word])
		if not old[word:sub(starts[word])] then
			-- Two instances of one Rust function elsewhere do get one name, as in rustfilt.
			found[new] = owner[new] and true or found[new]
			owner[new] = owner[new] or language(word) == "cpp" and word or nil
		end
	end
	return found
end

-- Calls `cb` with what `tool` makes of each mangled name, or with nil and a reason.
local function filter(tool, mangled, hashes, cb)
	-- rustfilt writes every line to stdout on its own, which takes three to six times as long as a file. And without pipes
	-- to read, Neovim 0.12 does not wait for what a killed wrapper script leaves running.
	local out = vim.fn.tempname()
	local cmd = tool == "rustfilt" and { tool, "-o", out, hashes and "-h" or nil }
		or { "sh", "-c", 'exec "$0" > "$1"', tool, out }
	local function finish(result)
		local ok, new = pcall(vim.fn.readfile, out)
		vim.uv.fs_unlink(out)
		if result.code == 124 then
			return cb(nil, ("%s did not finish in %g s"):format(tool, M.timeout / 1000))
		elseif result.signal ~= 0 then
			return cb(nil, ("%s failed (signal %d)"):format(tool, result.signal))
		elseif result.code ~= 0 then
			return cb(nil, ("%s failed (exit code %d)"):format(tool, result.code))
		elseif not ok or #new ~= #mangled + 1 or new[1] ~= PROBE then
			return cb(nil, tool .. " gave no usable output")
		end
		cb(vim.list_slice(new, 2))
	end
	local input = PROBE .. "\n" .. table.concat(mangled, "\n")
	local options = { stdin = input, stdout = false, stderr = false, timeout = M.timeout }
	if not pcall(vim.system, cmd, options, vim.schedule_wrap(finish)) then
		cb(nil, tool .. " cannot be started")
	end
end

-- The byte that each closing bracket belongs to: `>`, `}` and `)`.
local opening = { [62] = 60, [125] = 123, [41] = 40 }
local brackets = { [60] = true, [123] = true, [40] = true }

-- Whether every bracket has its partner and every comma is inside of a pair.
local function paired(name)
	local open, depth = {}, 0
	for i = 1, #name do
		local byte = name:byte(i)
		if brackets[byte] then
			depth = depth + 1
			open[depth] = byte
		elseif opening[byte] then
			if open[depth] ~= opening[byte] then
				return false
			end
			depth = depth - 1
		elseif byte == 44 and depth == 0 then
			return false
		end
	end
	return depth == 0
end

-- Whether a name can be found again inside an operand. One with an unpaired bracket cannot, as in
-- `decltype ({parm#1}<{parm#2}) lt<int, int>(int, int)`, and ` #` or `//` would start a comment.
local function usable(name)
	if name:find(" #", 1, true) or name:find(" ;", 1, true) or name:find("//", 1, true) then
		return false
	end
	-- `plain` drops the brackets of operators, which can pair by accident. For all names of a large file it takes seconds.
	return not name:find("operator", 1, true) and paired(name) or paired(asm.plain(name))
end

-- Adds the new text of each word to `map`. Each tool gets the names that the ones before it did not know or failed on.
local function names(map, words, starts, tools, hashes, cb)
	if #words == 0 or #tools == 0 then
		return cb()
	end
	local mangled = {}
	for i, word in ipairs(words) do
		mangled[i] = word:sub(starts[word])
	end
	filter(tools[1], mangled, hashes, function(new, err)
		if err and #tools == 1 then
			return cb(err)
		end
		local left = {}
		for i, word in ipairs(words) do
			if new and new[i] ~= mangled[i] and usable(new[i]) then
				map[word] = word:sub(1, starts[word] - 1) .. new[i]
			else
				left[#left + 1] = word
			end
		end
		names(map, left, starts, vim.list_slice(tools, 2), hashes, cb)
	end)
end

local function installed(...)
	return vim.tbl_filter(function(tool)
		return vim.fn.executable(tool) == 1
	end, { ... })
end

--- The tools that are not installed.
function M.absent()
	return vim.tbl_filter(function(tool)
		return vim.fn.executable(tool) == 0
	end, { "rustfilt", "c++filt", "llvm-cxxfilt" })
end

--- Calls `cb` with the lines with readable names, as many as were given. When some had to stay mangled because a tool
--- failed, a reason follows, and true if no tool failed and one is not installed.
function M.lines(old, cb)
	local found, starts = collect(old)
	local rust, cpp = installed("rustfilt"), installed("c++filt", "llvm-cxxfilt")
	local errors, missing, map, rows = {}, true, {}, nil
	local function report(err, absent)
		errors[#errors + 1], missing = err, missing and (absent or not err)
	end
	if #found.rust > 0 and #rust == 0 then
		report("no rustfilt, Rust names stay mangled (cargo install rustfilt)", true)
	end
	if #found.cpp > 0 and #cpp == 0 then
		report("no c++filt, C++ names stay mangled (install binutils or LLVM)", true)
	end
	-- Drops the new names that are not unique.
	local function finish(clash)
		for word, new in pairs(map) do
			map[word] = not clash[new] and not clash[new:sub(starts[word])] and new or nil
		end
		local lines = {}
		for i, line in ipairs(old) do
			lines[i] = named(line) and line:gsub(WORD, map) or line
		end
		cb(lines, errors[1] and table.concat(errors, "; "), missing)
	end
	names(map, found.rust, starts, rust, false, function(failure)
		report(failure)
		names(map, found.cpp, starts, cpp, false, function(err)
			report(err)
			if not next(map) then
				return cb(old, errors[1] and table.concat(errors, "; "), missing)
			end
			rows = labels.scan(old)
			local clash = clashes(rows, map, starts)
			if
				not vim.iter(found.rust):any(function(word)
					return map[word] and clash[map[word]:sub(starts[word])]
				end)
			then
				return finish(clash)
			end
			-- Two Rust functions with one name: all get their hash back, unless not even that tells them apart.
			local hashed = {}
			names(hashed, found.rust, starts, rust, true, function(reason)
				report(reason)
				if not reason and not next(clashes(rows, hashed, starts)) then
					map = vim.tbl_extend("force", map, hashed)
					clash = clashes(rows, map, starts)
				end
				finish(clash)
			end)
		end)
	end)
end

function M.buffer()
	local buf = vim.api.nvim_get_current_buf()
	if vim.bo.readonly or not vim.bo.modifiable then
		return vim.notify("uops: this buffer is read-only", vim.log.levels.WARN)
	end
	local tick, old = vim.api.nvim_buf_get_changedtick(buf), vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	M.lines(old, function(new, err)
		local now = vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		local same = vim.deep_equal(old, new)
		if err then
			vim.notify("uops: " .. err, vim.log.levels.ERROR)
		end
		if vim.deep_equal(now, new) or err and same then
			-- Otherwise an earlier `:Uops demangle`, still running when this one started, has done it.
			return same and not err and vim.notify("uops: no mangled names to replace in this buffer")
		elseif not now or vim.api.nvim_buf_get_changedtick(buf) ~= tick then
			return vim.notify("uops: not demangled, the buffer changed in the meantime", vim.log.levels.WARN)
		end
		-- All lines in one change: one change per line takes 40 s in a file of 1.4 million lines.
		function M.replace()
			vim.api.nvim_buf_set_lines(buf, 0, -1, true, new)
		end
		vim.cmd("lockmarks lua require('uops.demangle').replace()")
		M.replace = nil
	end)
end

return M
