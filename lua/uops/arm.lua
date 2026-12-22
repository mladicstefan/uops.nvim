local asm = require("uops.asm")

local M = {}

local cache = {}

local arm = { xzr = true, wzr = true }
for i = 0, 30 do
	arm["x" .. i], arm["w" .. i] = true, true
end
-- A bare name such as `dx` can be a symbol in AArch64 code, `%rax` cannot.
local x86 = {}
for name in pairs(asm.registers) do
	x86[name], x86["%" .. name] = 1, 2
end
-- `sp` is a register on both, and `bl` is the AArch64 call.
x86.sp, x86.bl = nil, nil
local data = {}
for name in ("db dw dd dq dt do dy dz extern global"):gmatch("%S+") do
	data[name] = true
end

-- Above zero for AArch64 code, below zero for x86, zero for a line that shows neither or both.
local function evidence(line)
	line = line:gsub("//.*$", ""):gsub(";.*$", ""):gsub("^%s*[%w_.$@?]+:", "")
	local first = (line:match("^%s*(%a+)") or ""):lower()
	if
		first:find("^j%l+$")
		or first:find("^call[ql]?$")
		or first:find("^push[ql]?$")
		or first:find("^pop[ql]?$")
		or first:find("^lea[ql]?$")
	then
		return -2
	elseif first:find("^f%l+$") and line:find("%s[ds]%d+,") then
		return 1
	end
	local isarm, isx86 = 0, 0
	for word in line:gmatch("[%w_.$@:%%]+") do
		if data[word] then
			return 0
		end
		-- Upper-case `X0` is an SSE register in Go's x86 assembly.
		isarm = arm[word] and 1 or isarm
		isx86 = math.max(isx86, x86[word:lower()] or 0)
	end
	return isarm - isx86
end

-- Whether the code is AArch64, and the format of a disassembly when it names a CPU that is not x86.
local function scan(buf)
	local score = 0
	for top = 0, math.min(2000, vim.api.nvim_buf_line_count(buf)) - 1, 100 do
		-- This runs after every edit, and a data table can hold many KB on each line.
		if vim.api.nvim_buf_get_offset(buf, top) > 2 ^ 18 then
			break
		end
		for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, top, top + 100, false)) do
			-- At the end of the line, after a path of any length.
			local format = line:find("^%S") and line:sub(-80):match(":%s+file format (.*)$")
			line = line:sub(1, 200)
			if format then
				local cpu = format:lower()
				-- GNU objdump calls a file without a header `binary`, which says nothing about the CPU.
				local x86 = cpu:find("x86%-64") or cpu:find("i%d86") or cpu:find("iamcu") or cpu:find("^binary")
				return (cpu:find("aarch64") or cpu:find("arm64")) ~= nil, not x86 and format or nil
			elseif data[line:match("^%s*(%l+)%s")] then
				-- No evidence. Tested first because data tables are the long case.
			elseif line:find("^%s*%.arch%s+armv[89]") or line:find("^// %%bb%.") then
				return true
			elseif not line:find("^%s+%.") then
				score = score + (line:find("^%s*[%w_]") and evidence(line) or 0)
				if math.abs(score) >= 20 then
					return score > 0
				end
			end
		end
	end
	return score > 0
end

local function detect(buf)
	buf = buf ~= 0 and buf or vim.api.nvim_get_current_buf()
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick }
		entry.arm, entry.format = scan(buf)
		cache[buf] = entry
	end
	return entry
end

--- Whether the buffer holds AArch64 assembly; 0 is the current buffer.
function M.detect(buf)
	return detect(buf).arm
end

--- Why the buffer gets no timings, or nil for x86; 0 is the current buffer.
function M.untimed(buf)
	local entry = detect(buf)
	return entry.arm and "uops.info has no ARM measurements"
		or entry.format and "uops.info has no measurements for " .. entry.format
		or nil
end

return M
