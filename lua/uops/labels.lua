local asm = require("uops.asm")

local M = {}

local cache = {}

--- The label a line defines, and its address when the line starts a function in a disassembly.
function M.name(line)
	local first = line:byte(1)
	-- A label starts in column one; skipping indented lines keeps the scan fast on very large files.
	-- Comments are skipped too: Clang writes block names such as `# %bb.0:` and `// %bb.0:` in column one.
	if first and first ~= 9 and first ~= 32 and first ~= 35 and first ~= 59 then
		-- What nearly every label of compiler output looks like, tested first because it is quick.
		local plain = line:match("^([%w_.$]+):$")
		if plain then
			return plain
		end
		if line:find("^%x%x%x%x%x%x%x%x") then
			local address, header = line:match("^0*(%x+) <(.*)>:%s*$")
			-- An address this long leaves no indentation. Padding with a tab after it, or bytes, tell the row from a function
			-- called `deadbeef`. GNU objdump without bytes writes neither, so a scan also goes by the header it has passed.
			if header or line:find("^%x+:  +\t%a") or line:find("^%x+:%s%x%x [%x ]*\t%a") then
				return header, address
			end
		elseif first == 68 and line:find("^Disassembly of section ") then
			return
		end
		local text = line:find("//", 1, true) and line:gsub("%s*//.*$", "") or line
		return text:gsub("%s+[#;].*$", ""):match("^(%S.-):%s*$")
			or not line:find(":%s+file format ") and line:match("^([%w_.$@]+):%f[^:]")
			or nil
	end
end

--- The first row that defines each name, and all rows of the names that several rows define.
function M.scan(lines)
	local rows, repeated, aliases = {}, {}, {}
	for row, line in ipairs(lines) do
		local first = line:byte(1)
		if first == 9 then
			-- One byte tells most lines apart, which keeps the scan fast on very large files.
			local third = line:byte(3)
			if third == 115 and line:find("^\t%.set%s") then
				aliases[#aliases + 1] = line:match("^\t%.set%s+(.*)$")
			elseif third == 99 and line:find("^\t%.comm%s") then
				-- Zeroed static data has no label, only `.comm counter,4,4`.
				local name = line:match("^\t%.comm%s+(.-),%s*%d+,%s*%d+%s*$")
				if name then
					rows[name] = rows[name] or row
				end
			end
		else
			local name = M.name(line)
			if not name then
				-- Clang writes `_ZN3FooC1Ev = _ZN3FooC2Ev`.
				aliases[#aliases + 1] = line:find("^[^%s#;].* = ") and line:gsub(" = ", ",", 1) or nil
			elseif first < 58 and name:find("^%d+$") then
				-- `1:` in inline assembly can occur any number of times, and `1` is also just a number.
			elseif not rows[name] then
				rows[name] = row
			else
				repeated[name] = repeated[name] or { rows[name] }
				table.insert(repeated[name], row)
			end
		end
	end
	-- `.set _ZN3FooC1Ev,_ZN3FooC2Ev`: a second name for one address, which can itself have another.
	local more = #aliases > 0
	while more do
		more = false
		for _, text in ipairs(aliases) do
			-- A demangled name can hold commas; only the right one has a label after it.
			for comma in text:gmatch("(),") do
				local name, row = text:sub(1, comma - 1), rows[vim.trim(text:sub(comma + 1))]
				if row and not rows[name] then
					rows[name], more = row, true
				end
			end
		end
	end
	return rows, repeated
end

local function labels(buf)
	-- Buffer 0 is whichever buffer is current, so it cannot be the key.
	buf = buf ~= 0 and buf or vim.api.nvim_get_current_buf()
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick }
		entry.rows, entry.repeated = M.scan(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		cache[buf] = entry
	end
	return entry.rows, entry.repeated
end

-- Whether one address, in hexadecimal without leading zeros, is lower than another. A number cannot hold 64 bits.
local function lower(a, b)
	return #a < #b or #a == #b and a < b
end

-- The row of an address in a function of a disassembly. The addresses ascend, so this reads some twenty lines.
local function locate(buf, fn, target)
	if fn.address == target then
		return fn.first
	end
	local top, bottom = fn.first + 1, fn.last
	while top <= bottom do
		local middle = math.floor((top + bottom) / 2)
		local row, found = middle, nil
		while row <= bottom and not found do
			found = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]:match("^%s*0*(%x+):%s")
			row = row + 1
		end
		if found == target then
			return row - 1
		elseif found and lower(found, target) then
			top = row
		else
			bottom = middle - 1
		end
	end
end

-- In a disassembly the operand is an address and a name such as `<main+0x4f>`, and demangled names repeat.
-- The second result is true when the address stands for one that only the linker knows.
local function address(buf, functions, row, line)
	local here, before, target, name = line:match("^%s*0*(%x+):(%s.-)%f[%w]0?x?0*(%x+) <(.+)>%s*$")
	-- `adrp` names a page of memory, which is no place in the code.
	if not target or before:find("\tadrp%s") then
		return
	end
	-- Before linking, x86 code points at the next instruction and AArch64 code at itself.
	local following
	for _, text in ipairs(vim.api.nvim_buf_get_lines(buf, row, row + 8, false)) do
		following = text:match("^%s*0*(%x+):[%x%s]*\t%a")
		if following or text:find("^Disassembly of section ") then
			break
		end
	end
	if target == here or target == following then
		return nil, true
	end
	-- Every section of an object file starts at zero, so the section of the line comes first.
	local own, holders = nil, {}
	for _, fn in ipairs(functions) do
		own = fn.first <= row and fn.section or own
		if not lower(target, fn.address) then
			holders[fn.section] = fn
		end
	end
	-- The address in a comment, `leaq 0x2e4c(%rip), %rdi  # 0x17178 <f>`, can be data.
	local comment = before:find("# $")
	local at = holders[own] and not comment and locate(buf, holders[own], target)
	if at then
		return at
	end
	-- The next instruction can be missing: past the end of the section, or in a function that was not asked for.
	local distance = tonumber(target:sub(-8), 16) - tonumber(here:sub(-8), 16)
	if distance > 0 and distance <= 15 and not comment then
		return nil, true
	end
	local others = {}
	for _, fn in pairs(holders) do
		at = locate(buf, fn, target)
		if at and (at == fn.first and fn.name == name or not comment and fn.name == name:gsub("%+0x%x+$", "")) then
			return at
		elseif at and not comment and (at ~= fn.first or name:find("%+0x%x+$")) then
			-- GNU objdump can count from another symbol: `call 401028 <_init+0x28>` for a row of `.plt`.
			others[#others + 1] = at
		end
	end
	return #others == 1 and others[1] or nil
end

-- The functions of a disassembly, nil in other assembly.
local function disassembly(buf, line)
	-- Only a line that starts with a number is worth finding out.
	local functions = (line:find("^%s*%x+:") or line:find("^%x+ <")) and require("uops.tree").functions(buf) or {}
	return functions[1] and functions[1].address and functions or nil
end

local depths = { ["<"] = 1, ["{"] = 1, [">"] = -1, ["}"] = -1 }

-- The labels that `text` names, each `{ name, row, from, to }`. One that starts inside the type arguments or the
-- `{closure#0}` of a longer name is only mentioned there.
local function mentions(buf, text)
	local rows, found, starts, ends, depth = labels(buf), {}, {}, {}, 0
	local plain = asm.plain(text)
	local function finish(at)
		-- `f{{closure}}` and `f<T>` are other names than `f`.
		if depth == 0 and not plain:find("^[%w_.$:<{]", at + 1) then
			ends[#ends + 1] = at
		end
	end
	for at, word, to, char in plain:gmatch("()([%w_.$:]*)()([^%s,]?)[%s,]*") do
		if depth == 0 and (word ~= "" or char ~= "") then
			-- Not part of the name, unlike the `main::` of a path: an AArch64 relocation such as `:lo12:`, a segment as in
			-- `fs:x@tpoff` and the start of `OFFSET FLAT:x`.
			local before = word:match("^:[%w_]+:") or word:match("^[c-g]s:%f[^:]") or word:match("^FLAT:") or ""
			starts[#starts + 1] = { at + #before, #ends + 1 }
			-- `$x` is the address of `x` in AT&T syntax, and `$_0` a lambda of Clang.
			if word:find("^%$") then
				starts[#starts + 1] = { at + 1, #ends + 1 }
			end
		end
		if word ~= "" then
			finish(to - 1)
		end
		if char ~= "" then
			depth = math.max(depth + (depths[char] or 0), 0)
			finish(to)
		end
	end
	for _, start in ipairs(starts) do
		-- shortcut: 32 places where a name could end; raise it for a C++ function with more arguments than that.
		for i = start[2], math.min(start[2] + 31, #ends) do
			local name = text:sub(start[1], ends[i])
			if rows[name] then
				found[#found + 1] = { name = name, row = rows[name], from = start[1], to = ends[i] }
			end
		end
	end
	return found
end

-- The row of a numeric label of inline assembly: `1b` is the last `1:` before the line and `1f` the next one after it.
local function numeric(buf, row, line)
	local number, way = line:match("^%s*%a+%s+(%d+)([bf])%s*$")
	local step = way == "b" and -1 or 1
	local stop = way == "b" and 1 or vim.api.nvim_buf_line_count(buf)
	for at = row + step, number and stop or row, step do
		if vim.startswith(vim.api.nvim_buf_get_lines(buf, at - 1, at, false)[1], number .. ":") then
			return at
		end
	end
end

function M.target(buf, row, col)
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
	local functions = disassembly(buf, line)
	if functions then
		return address(buf, functions, row, line)
	end
	-- The label under the cursor, otherwise the first one. Names that start there and are longer come later.
	local best, under = nil, false
	for _, label in ipairs(mentions(buf, line)) do
		local hit = col >= label.from and col <= label.to
		if label.row ~= row and (not best or (hit and not under) or (hit == under and label.from == best.from)) then
			best, under = label, hit
		end
	end
	return best and best.row or numeric(buf, row, line)
end

--- The rows that define `name`, or nil. Demangled names can be the same for several functions.
function M.rows(buf, name)
	local rows, repeated = labels(buf)
	return name and (repeated[name] or rows[name] and { rows[name] })
end

--- What the operands `text` of a row refer to: the name, the rows that define it, if any, and whether it is an address
--- that only the linker knows.
function M.reference(buf, row, text)
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
	local functions = disassembly(buf, line)
	if functions then
		local target, unlinked = address(buf, functions, row, line)
		local name = line:match("%f[%w]0?x?%x+ <(.+)>%s*$")
		-- Data has the name of the nearest symbol, `writev+0x58f28`, and `adrp` the one of a page. Neither is that function.
		if name and not target and not unlinked and (name:find("%+0x%x+$") or line:find("\tadrp%s")) then
			name = nil
		end
		return name, target and { target }, unlinked
	end
	-- The same one that `target` takes without a cursor on it.
	local best
	for _, label in ipairs(mentions(buf, text)) do
		best = (not best or label.from == best.from) and label or best
	end
	local name = best and best.name
	return name, M.rows(buf, name)
end

function M.jump(buf, row, col)
	local target, unlinked = M.target(buf, row, col)
	if target then
		vim.cmd("normal! m'")
		vim.api.nvim_win_set_cursor(0, { target, 0 })
		vim.cmd("normal! zv")
	end
	return target ~= nil, unlinked
end

return M
