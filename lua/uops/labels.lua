local M = {}

local cache = {}

--- The label a line defines, and its address when the line starts a function in a disassembly.
function M.name(line)
	local first = line:byte(1)
	-- A label starts in column one; skipping indented lines keeps the scan fast on very large files.
	-- Comments are skipped too: Clang writes block names such as `# %bb.0:` and `// %bb.0:` in column one.
	if first and first ~= 9 and first ~= 32 and first ~= 35 and first ~= 59 then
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
			or not line:find(":%s+file format ") and line:match("^([%w_.$@]+):")
			or nil
	end
end

local function labels(buf)
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick, rows = {}, repeated = {} }
		for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			local name = M.name(line)
			if name and not entry.rows[name] then
				entry.rows[name] = row
			elseif name then
				entry.repeated[name] = entry.repeated[name] or { entry.rows[name] }
				table.insert(entry.repeated[name], row)
			end
		end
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

-- Whether `from` is inside the type arguments or the `{closure#0}` of a demangled name, which only mention other names.
local function nested(line, from)
	local before = line:sub(1, from - 1):gsub("%->", ""):gsub("'[<>{}]'", "")
	return select(2, before:gsub("[<{]", "")) > select(2, before:gsub("[>}]", ""))
end

function M.target(buf, row, col)
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
	-- Only a line that starts with a number is worth finding out whether this is a disassembly.
	local functions = (line:find("^%s*%x+:") or line:find("^%x+ <")) and require("uops.tree").functions(buf) or {}
	if functions[1] and functions[1].address then
		return address(buf, functions, row, line)
	end
	local best, span, under = nil, 0, false
	for name, at in pairs(labels(buf)) do
		local from, to = line:find(name, 1, true)
		while from and at ~= row do
			-- An AArch64 relocation such as `:lo12:` is not part of the name, unlike the `main::` of a path.
			local before = line:sub(1, from - 1):gsub("([^%w_.$:]):[%w_]+:$", "%1")
			local bounded = not (before:sub(-1) .. line:sub(to + 1, to + 1)):find("[%w_.$:]")
				-- `f{{closure}}`, `f<T>` and `core[ca6b92032f8209e6]::ptr` are other names than `f` and `core`.
				and not line:find("^[<{]", to + 1)
				and not line:find("^%[%x+%]::", to + 1)
			local hit = col >= from and col <= to
			if bounded and ((hit and not under) or (hit == under and to - from >= span)) and not nested(line, from) then
				best, span, under = at, to - from + 1, hit
			end
			from, to = line:find(name, to + 1, true)
		end
	end
	return best
end

--- The rows that define `name`, or nil. Demangled names can be the same for several functions.
function M.rows(buf, name)
	local rows, repeated = labels(buf)
	return repeated[name] or rows[name] and { rows[name] }
end

--- The longest label named in the operands `text`. A name inside `<…>`, `{…}` or `(…)` is part of a longer one.
function M.named(buf, text)
	local rows = labels(buf)
	-- An AArch64 relocation such as `:lo12:` is not part of the name.
	text = (" " .. text):gsub("([^%w_.$:]):[%w_]+:", "%1")
	local starts, ends, depth = {}, { #text }, 0
	for at, char, to in text:gmatch("()([%w_.$:<>{}()])[%w_.$:]*()") do
		local open, close = char:find("[<{(]"), char:find("[>})]")
		-- shortcut: 64 places a name can start or end; a line with more of them is data.
		if #starts + #ends > 64 then
			break
		elseif depth == 0 and not text:find("^[%w_.$:>})]", at - 1) then
			starts[#starts + 1] = at
		end
		depth = math.max(depth + (open and 1 or 0) - (close and 1 or 0), 0)
		if depth == 0 and not text:find("^[<{]", to) then
			ends[#ends + 1] = to - 1
		end
	end
	local best
	for _, from in ipairs(starts) do
		for _, to in ipairs(ends) do
			if to - from + 1 > #(best or "") and rows[text:sub(from, to)] then
				best = text:sub(from, to)
			end
		end
	end
	return best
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
