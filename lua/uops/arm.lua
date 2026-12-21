local asm = require("uops.asm")

local M = {}

local cache = {}

local arm = {}
for i = 0, 30 do
	arm["x" .. i], arm["w" .. i] = true, true
end
-- `sp` is a register on both, and `cs` and `al` are AArch64 condition codes (`cset w0, cs`).
local shared = { sp = true, cs = true, al = true }

local function scan(buf)
	local count = 0
	for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, 2000, false)) do
		line = line:lower()
		local format = line:match("^%S.*:%s+file format (.*)$") or ""
		if format:find("aarch64") or format:find("arm64") or line:find("^%s*%.arch%s+armv[89]") then
			return true
		end
		local operands =
			line:gsub("//.*$", ""):gsub(";.*$", ""):gsub("^%s*[%w_.$@?]+:", ""):match("^%s*%a[%w.]*%s+(.*)$")
		local found = false
		for word in (operands or ""):gmatch("[%w_.$@:%%]+") do
			if asm.registers[(word:gsub("^%%", ""))] and not shared[word] then
				return false
			end
			found = found or arm[word] ~= nil
		end
		count = count + (found and 1 or 0)
	end
	-- Three lines with an x0-x30 or w0-w30 operand and none with an x86 register: a lone `x0` can be a symbol.
	return count >= 3
end

--- Whether the buffer holds AArch64 assembly; 0 is the current buffer.
function M.detect(buf)
	buf = buf ~= 0 and buf or vim.api.nvim_get_current_buf()
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick, arm = scan(buf) }
		cache[buf] = entry
	end
	return entry.arm
end

return M
