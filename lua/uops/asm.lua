local M = {}

local bits = { R64 = 64, R32 = 32, R16 = 16, R8l = 8, R8h = 8 }
local ptr = {
	byte = 8,
	word = 16,
	dword = 32,
	qword = 64,
	tbyte = 80,
	xword = 80,
	oword = 128,
	xmmword = 128,
	ymmword = 256,
	zmmword = 512,
}
-- shortcut: a prefix alone on a line, as in inline assembly, is not carried to the next line, until timings of such
-- pairs matter
local prefixes = {
	lock = "LOCK",
	rep = "REPE",
	repe = "REPE",
	repz = "REPE",
	repne = "REPNE",
	repnz = "REPNE",
	xacquire = false,
	xrelease = false,
	notrack = false,
	bnd = false,
	data16 = false,
	addr32 = false,
	cs = false,
	ds = false,
	es = false,
	fs = false,
	gs = false,
	ss = false,
}

--- Whether a word in lower case is a prefix, also one such as `rex.w` or `{evex}`.
function M.prefixed(word)
	return prefixes[word] ~= nil or word:find("^rex[%w.]*$") or word:find("^{%w+}$")
end

local opening = { ["("] = true, ["["] = true, ["<"] = true, ["{"] = true }

local reg = {}
for i, n in ipairs({ "ax", "cx", "dx", "bx", "sp", "bp", "si", "di" }) do
	local low = i <= 4 and n:sub(1, 1) .. "l" or n .. "l"
	reg["r" .. n], reg["e" .. n], reg[n], reg[low] = "R64", "R32", "R16", "R8l"
	if i <= 4 then
		reg[n:sub(1, 1) .. "h"] = "R8h"
	end
end
for i = 8, 31 do
	local r = "r" .. i
	reg[r], reg[r .. "d"], reg[r .. "w"], reg[r .. "b"] = "R64", "R32", "R16", "R8l"
end
for i = 0, 31 do
	reg["xmm" .. i], reg["ymm" .. i], reg["zmm" .. i] = "XMM", "YMM", "ZMM"
end
for i = 0, 7 do
	reg["k" .. i], reg["mm" .. i] = "K", "MM"
end
for _, s in ipairs({ "es", "cs", "ss", "ds", "fs", "gs" }) do
	reg[s] = "SEG"
end
M.registers = reg

-- What NASM and MASM write where an instruction could be. GNU directives start with a dot.
M.directives = {}
local words = [[db dw dd dq dt do dy dz resb resw resd resq rest reso resy resz equ times incbin section segment
	global extern extrn public common static default bits org align alignb struc endstruc istruc iend absolute proc endp]]
for name in words:gmatch("%S+") do
	M.directives[name] = true
end

local function register(name)
	local class = reg[name]
	return class and { kind = "reg", name = name, class = class, bits = bits[class] }
end

local function disp(text)
	local n = tonumber(text)
	if text == "" or n == 0 then
		return
	end
	return n and n >= -128 and n <= 127 and 8 or 32
end

local function att(s, branch)
	if branch and s:sub(1, 1) ~= "*" then
		return { kind = "rel" }
	end
	s = s:gsub("^%*", "")
	if s:sub(1, 1) == "$" then
		return { kind = "imm", value = tonumber(s:sub(2)) }
	end
	local name = s:match("^%%(%w+)$")
	if name then
		return register(name) or { kind = "reg", name = name }
	end
	local offset, inner = s:match("^(.*)%(([^()]*)%)$")
	local base, index, scale = (inner or ""):match("^%s*([^,]*),?%s*([^,]*),?%s*(%d*)")
	return {
		kind = "mem",
		rip = base == "%rip",
		base = base ~= "",
		index = index ~= "",
		scale = tonumber(scale) or 1,
		disp = disp(((offset or s):gsub("^%%%a%a:", ""))),
	}
end

local function intel(s, branch)
	local value = not branch and tonumber(s)
	local op = register(s) or (value and { kind = "imm", value = value })
	if op or s:find("^offset ") then
		return op or { kind = "imm" }
	elseif branch and not s:find("^[%a ]*%[") then
		return { kind = "rel" }
	end
	local mem = { kind = "mem", width = ptr[s:match("^%a+")], scale = 1 }
	-- GCC writes `8[rax]` and `x[rip+16]`.
	local before, inside = s:match("^(.-)%[(.*)%]")
	local terms = before and inside .. "+" .. before:gsub("^.*ptr%s+", "") or s
	for sign, term in terms:gmatch("([+-]?)%s*([^+-]+)") do
		term = vim.trim(term)
		local a, b = term:match("^(%w+)%s*%*%s*(%w+)$")
		if a then
			mem.index, mem.scale = true, tonumber(a) or tonumber(b) or 1
		elseif term == "rip" then
			mem.rip = true
		elseif reg[term] then
			mem[mem.base and "index" or "base"] = true
		else
			local size = disp(sign .. term)
			if size and size > (mem.disp or 0) then
				mem.disp = size
			end
		end
	end
	return mem
end

local function split(rest)
	local parts, depth, start = {}, 0, 1
	for at, char in rest:gmatch("()([%(%)%[%]<>{},])") do
		if char == "," then
			if depth == 0 then
				parts[#parts + 1] = rest:sub(start, at - 1)
				start = at + 1
			end
		elseif opening[char] then
			depth = depth + 1
		else
			depth = math.max(depth - 1, 0)
		end
	end
	parts[#parts + 1] = rest:sub(start)
	return parts
end

function M.blank(text)
	return ("_"):rep(#text)
end

local blank = M.blank

local operators = {}
words = [[+ - * / % ^ & | ~ ! = < > , += -= *= /= %= ^= &= |= << >> <<= >>= == != <= >= <=> && || ++ -- ->* -> () [] ]]
for name in words:gmatch("%S+") do
	operators[name] = true
end

--- An operand as long as the given one, with `_` for the parts of a name that look like the syntax around it: quotes,
--- operators, parameter lists, and the words behind them that tell `f() const` from `f()`. `<...>` and `{...}` stay.
function M.plain(text)
	return (
		text
			:gsub("'\\?%p'", blank)
			:gsub("'lambda%d*'", blank)
			:gsub('"[^"]*"', blank)
			:gsub("%(anonymous namespace%)", blank)
			-- The longest operator that a name can go on after: `operator<<char>` is `<` with `<char>`.
			:gsub(
				"%f[%w_]operator(%p+)()",
				function(run, at)
					for size = 3, 1, -1 do
						local left = run:sub(size + 1)
						local ends = left == "" and not text:find("^%w", at) or left:find("^[(<%[@]")
						if operators[run:sub(1, size)] and ends then
							return blank("operator" .. run:sub(1, size)) .. left
						end
					end
				end
			)
			:gsub("%f[%w_]operator [%a ]*%[%]", blank)
			-- Conversions such as `operator int&()`.
			:gsub("%f[%w_]operator [^()]-[&*]%(%)", blank)
			:gsub("%->", blank)
			-- The crate hash in `core[ca6b92032f8209e6]::ptr`, and the ABI tag in `name[abi:cxx11]()`.
			:gsub(
				"%[%x+%]::",
				blank
			)
			:gsub("%[abi:[%w_]+%]", blank)
			:gsub("[%w_>%])}<]%b()", function(list)
				-- `x(%rip)`, `x(,%rax,4)` and `%st(1)` are operands.
				return not list:find("^.%(%s*[%%,%d]") and list:sub(1, 1) .. blank(list:sub(2)) or nil
			end)
			:gsub("_ const%f[%W]", blank)
			:gsub("_ volatile%f[%W]", blank)
			:gsub("_ &&?", blank)
			:gsub("_ requires ", blank)
			-- GNU and LLVM demanglers write `f.cold` as `f() [clone .cold]` and `f() (.cold)`.
			:gsub(
				" %[clone [%w_.]+%]",
				blank
			)
			:gsub(" %(%.[%w_.]+%)", blank)
			:gsub("%l for ", blank)
			:gsub("thunk to ", blank)
	)
end

function M.parse(line)
	-- In column one, a demangled label such as `foo(int):` and an alias such as `f = g` are no instructions. The last step
	-- drops the bytes that a disassembly can show between the address and the instruction.
	-- In lower case the class `Operator` would be the keyword.
	line = M.plain(line)
		:lower()
		:gsub("^(%s*rep%a*);", "%1 ")
		:gsub("^%s*[#;].*$", "")
		:gsub("%s+[#;].*$", "")
		:gsub("%s*//.*$", "")
		:gsub("^%S.*:%s*$", "")
		:gsub("^%S.* = .*$", "")
		:gsub("^%s*[%w_.$@?]+:", "")
		:gsub("^%s*%x%x [%x ]*\t", "")
		:gsub("^%s*{%a[%w{} ]*}%s+", "")
	local prefix
	local mnemonic, rest = line:match("^%s*([%a_][%w_.]*)%s*(.-)%s*$")
	while mnemonic and M.prefixed(mnemonic) do
		prefix = prefixes[mnemonic] or prefix
		mnemonic, rest = rest:match("^([%a_][%w_.]*)%s*(.*)$")
	end
	-- The two headings of a disassembly: `Disassembly of section .text:` and `t.o: file format elf64-x86-64`.
	if not mnemonic or mnemonic == "disassembly" or mnemonic == "file" then
		return
	end
	if prefix == "REPE" and (mnemonic:find("^bsf") or mnemonic:find("^ret")) then
		mnemonic, prefix = mnemonic:gsub("^bsf", "tzcnt"), nil
	end
	local branch = mnemonic:find("^j") or mnemonic:find("^call") or mnemonic:find("^loop")
	local syntax = (rest:find("%", 1, true) or rest:sub(1, 1) == "$") and att or intel
	local ops, zero = {}, false
	for _, raw in ipairs(branch and { rest } or split(rest)) do
		local text = vim.trim((raw:gsub("%b{}", "")))
		if text ~= "" then
			local op = syntax(text, branch)
			op.mask = raw:find("{%%?k%d}") ~= nil
			op.bcast = raw:find("{1to", 1, true) ~= nil
			zero = zero or raw:find("{z}", 1, true) ~= nil
			ops[#ops + 1] = op
		end
	end
	if syntax == att then
		for i = 1, math.floor(#ops / 2) do
			ops[i], ops[#ops - i + 1] = ops[#ops - i + 1], ops[i]
		end
	end
	if ops[1] and ops[1].mask then
		table.insert(ops, 2, { kind = "reg", name = "k", class = "K" })
	end
	return { mnemonic = mnemonic, ops = ops, prefix = prefix, zero = zero }
end

--- "att" or "intel", whichever more of the lines show; nil when neither does. Only registers count: `$` and `%` also
--- occur in NASM's addresses and strings.
function M.syntax(lines)
	local att_lines, intel_lines = 0, 0
	for _, line in ipairs(lines) do
		-- A data table can hold many KB on each line.
		line = line:sub(1, 200):lower():gsub("%s*//.*$", ""):gsub("%s+[#;].*$", ""):gsub("^%s*[%w_.$@?]+:", "")
		line = line:gsub("^%s*%x%x [%x ]*\t", "")
		local mnemonic, rest = line:match("^%s*(%a%w*)%s+(.*)$")
		if mnemonic and not M.directives[mnemonic] then
			local att_line, intel_line = false, false
			for name in rest:gmatch("%%(%w+)") do
				att_line = att_line or name == "rip" or reg[name] ~= nil
			end
			for operand in rest:gmatch("[^,]+") do
				intel_line = intel_line or reg[vim.trim(operand)] ~= nil
			end
			att_lines = att_lines + (att_line and 1 or 0)
			intel_lines = intel_lines + (intel_line and 1 or 0)
		end
	end
	return att_lines > intel_lines and "att" or intel_lines > att_lines and "intel" or nil
end

return M
