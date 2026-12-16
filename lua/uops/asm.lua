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
local prefixes = {
	lock = "LOCK",
	rep = "REPE",
	repe = "REPE",
	repz = "REPE",
	repne = "REPNE",
	repnz = "REPNE",
	notrack = false,
	bnd = false,
	data16 = false,
}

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
	s = s:gsub("^%*", "")
	if s:sub(1, 1) == "$" then
		return { kind = "imm", value = tonumber(s:sub(2)) }
	end
	local name = s:match("^%%(%w+)$")
	if name then
		return register(name) or { kind = "reg", name = name }
	end
	if branch and not s:find("[(:]") then
		return { kind = "rel" }
	end
	local offset, inner = s:match("^([^(]*)%((.*)%)$")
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
	local inner = s:match("%[(.*)%]")
	if not inner then
		local value = tonumber(s)
		local op = register(s) or (value and { kind = "imm", value = value })
		if op or branch or s:find("^offset ") then
			return op or { kind = branch and "rel" or "imm" }
		end
	end
	local mem = { kind = "mem", width = ptr[s:match("^%a+")], scale = 1 }
	for sign, term in (inner or s):gmatch("([+-]?)%s*([^+-]+)") do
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

local function shield(group)
	return (group:gsub(",", "\1"))
end

function M.parse(line)
	line = line:lower()
		:gsub("^(%s*rep%a*);", "%1 ")
		:gsub("%s*[#;].*$", "")
		:gsub("%s*//.*$", "")
		:gsub("^%s*[%w_.$@?]+:", "")
	local prefix
	local mnemonic, rest = line:match("^%s*([%a_][%w_.]*)%s*(.-)%s*$")
	while mnemonic and prefixes[mnemonic] ~= nil do
		prefix = prefixes[mnemonic] or prefix
		mnemonic, rest = rest:match("^([%a_][%w_.]*)%s*(.*)$")
	end
	if not mnemonic then
		return
	end
	if prefix == "REPE" and (mnemonic:find("^bsf") or mnemonic:find("^ret")) then
		mnemonic, prefix = mnemonic:gsub("^bsf", "tzcnt"), nil
	end
	local branch = mnemonic:find("^j") or mnemonic:find("^call") or mnemonic:find("^loop")
	local syntax = (rest:find("%", 1, true) or rest:sub(1, 1) == "$") and att or intel
	local ops, zero = {}, false
	for raw in rest:gsub("%b()", shield):gsub("%b[]", shield):gmatch("[^,]+") do
		local text = vim.trim((raw:gsub("\1", ","):gsub("%b{}", "")))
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

return M
