local M = {}

local cc = {
	e = "z",
	ne = "nz",
	a = "nbe",
	ae = "nb",
	c = "b",
	nc = "nb",
	na = "be",
	nae = "b",
	g = "nle",
	ge = "nl",
	ng = "le",
	nge = "l",
	pe = "p",
	po = "np",
}
local alias = {
	cltq = "cdqe",
	cqto = "cqo",
	cltd = "cdq",
	cwtl = "cwde",
	cwtd = "cwd",
	cbtw = "cbw",
	movabs = "mov",
	sal = "shl",
}
local strings = { movs = true, stos = true, lods = true, scas = true, cmps = true }
local shifts = { shl = true, shr = true, sar = true, rol = true, ror = true, rcl = true, rcr = true }
local bits = { b = 8, w = 16, l = 32, q = 64, x = 128, y = 256, z = 512 }
local flags = { LOCK = true, REPE = true, REPNE = true, Z = true }

local function canon(mnemonic)
	mnemonic = alias[mnemonic] or mnemonic
	for _, stem in ipairs({ "cmov", "set", "j" }) do
		local code = mnemonic:match("^" .. stem .. "(%a+)$")
		if code and cc[code] then
			return stem .. cc[code]
		end
	end
	return mnemonic
end

local function renamed(mnemonic)
	local name = canon(mnemonic)
	return name, name ~= mnemonic and ("`%s` is another name for `%s`."):format(mnemonic, name) or nil
end

local function variants(insn)
	local mnemonic, ops = insn.mnemonic, insn.ops
	local name, note = renamed(mnemonic)
	local list = { { key = name, ops = ops, note = note } }
	local sign, from, to = mnemonic:match("^mov([sz])([bwl])([wlq])$")
	if sign then
		name = sign == "z" and "movzx" or from == "l" and "movsxd" or "movsx"
		note = ("`%s` is `%s` from %d-bit to %d-bit in AT&T spelling."):format(mnemonic, name, bits[from], bits[to])
		list[#list + 1] = { key = name, ops = ops, width = bits[from], note = note }
	end
	local stem, suffix = mnemonic:match("^(%a%w-)([bwlq])$")
	if not stem then
		-- `vcvttpd2dqy`: the suffix gives the size of a vector in memory.
		stem, suffix = mnemonic:match("^(v%w-)([xyz])$")
	end
	if stem then
		name, note = renamed(stem)
		list[#list + 1] = {
			key = name,
			ops = ops,
			-- In `cvttsd2sil` the suffix is the size of the register, never of the memory.
			width = not stem:find("2u?si$") and bits[suffix] or nil,
			note = ("`%s` is `%s` with the AT&T size suffix `%s`: %d-bit operands.%s"):format(
				mnemonic,
				stem,
				suffix,
				bits[suffix],
				note and " " .. note or ""
			),
		}
		if strings[stem] then
			name = stem .. (suffix == "l" and "d" or suffix)
			note = name ~= mnemonic and ("`%s` is the AT&T spelling of `%s`."):format(mnemonic, name) or nil
			list[#list + 1] = { key = name, ops = {}, note = note }
		end
	end
	local head, tail = mnemonic:match("^(v?cmp)[%a_]+([ps][sd])$")
	if head then
		list[#list + 1] = {
			key = head .. tail,
			ops = vim.list_extend(vim.list_extend({}, ops), { { kind = "imm" } }),
			note = ("`%s` is `%s` with the comparison predicate as an immediate."):format(mnemonic, head .. tail),
		}
	end
	if name == "xchg" and #ops == 2 and ops[2].kind == "mem" then
		-- Both orders mean the same, and uops.info lists only the one with the memory operand first.
		for _, v in ipairs(list) do
			v.ops = { ops[2], ops[1] }
		end
	end
	for _, v in ipairs(list) do
		local mem = v.ops[2]
		if shifts[v.key] and #v.ops == 1 then
			v.ops = { v.ops[1], { kind = "imm", value = 1 } }
		elseif v.key == "lea" and #v.ops == 2 and mem.kind == "mem" then
			local size = (mem.rip or not mem.base) and 32 or mem.disp
			v.exact = "LEA"
				.. (mem.rip and "_R" or mem.base and "_B" or "")
				.. (mem.index and (mem.scale > 1 and "_IS" or "_I") or "")
				.. (size and "_D" .. size or "")
			v.ops = { v.ops[1] }
		end
		v.key = v.key:upper()
	end
	return list
end

local function fits(op, token, width, hint)
	if op.kind == "reg" then
		return (token == op.name:upper() and 3) or (token == op.class and 2) or nil
	elseif op.kind == "mem" then
		local size = tonumber(token:match("^M(%d+)$") or token:match("^M(%d+)_1to"))
		if not size or (token:find("_1to", 1, true) ~= nil) ~= op.bcast then
			return
		end
		local want = op.width or width
		if want then
			return want == size and 3 or nil
		end
		return size == hint and 2 or 1
	elseif op.kind == "imm" then
		local value = op.value
		if token == "1" then
			return value == 1 and 5 or nil
		elseif token == "I8" then
			return (not value and 1)
				or (value >= -128 and value <= 127 and 4)
				or (value >= 0 and value <= 255 and 1)
				or nil
		elseif token == "I16" or token == "I32" then
			return (not value or (value >= -2 ^ 31 and value < 2 ^ 32)) and 2 or nil
		elseif token == "I64" then
			return 1
		end
	elseif token == "Rel32" then
		return 2
	elseif token == "Rel8" then
		return 1
	end
end

local function score(variant, entry, insn)
	if not entry.name then
		entry.name, entry.ops = entry.form:match("^%S+"), {}
		for token in (entry.form:match("%((.*)%)") or ""):gmatch("[^, ]+") do
			entry.ops[#entry.ops + 1] = token
		end
	end
	if #entry.ops ~= #variant.ops or (variant.exact and entry.name ~= variant.exact) then
		return
	end
	local total, need = 0, (insn.prefix and 1 or 0) + (insn.zero and 1 or 0)
	for token in entry.name:sub(#variant.key + 2):gmatch("[^_]+") do
		if flags[token] then
			if token ~= insn.prefix and not (token == "Z" and insn.zero) then
				return
			end
			need = need - 1
		elseif not variant.exact and token ~= "NEAR" and not token:match("^%x%x+$") then
			total = total - 1
		end
	end
	if need ~= 0 then
		return
	end
	local hint
	for _, op in ipairs(variant.ops) do
		hint = hint or op.bits
	end
	for i, op in ipairs(variant.ops) do
		local points = fits(op, entry.ops[i], variant.width, hint)
		if not points then
			return
		end
		total = total + points
	end
	return total
end

function M.index(body)
	local index, row = {}, 0
	for form, ext in body:gmatch("([^|\n]+)|([^\n]*)") do
		row = row + 1
		local key = form:match("^[^_ ]+")
		local list = index[key]
		if not list then
			list = {}
			index[key] = list
		end
		list[#list + 1] = { row = row, form = form, ext = ext }
	end
	return index
end

function M.match(index, insn, measured)
	local best, top, known, note
	for _, variant in ipairs(variants(insn)) do
		for _, entry in ipairs(index[variant.key] or {}) do
			local points = score(variant, entry, insn)
			if points then
				local has = measured(entry.row)
				if not best or points > top or (points == top and has and not known) then
					best, top, known, note = entry, points, has, variant.note
				end
			end
		end
	end
	return best, note
end

return M
