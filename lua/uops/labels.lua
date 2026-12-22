local M = {}

local cache = {}

function M.name(line)
	local first = line:byte(1)
	-- A label starts in column one; skipping indented lines keeps the scan fast on very large files.
	-- Comments are skipped too: Clang writes block names such as `# %bb.0:` and `// %bb.0:` in column one.
	if first and first ~= 9 and first ~= 32 and first ~= 35 and first ~= 59 then
		local text = line:find("//", 1, true) and line:gsub("%s*//.*$", "") or line
		return text:gsub("%s+[#;].*$", ""):match("^(%S.-):%s*$") or line:match("^([%w_.$@]+):")
	end
end

local function labels(buf)
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if not entry or entry.tick ~= tick then
		entry = { tick = tick, rows = {} }
		for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			local name = M.name(line)
			if name and not entry.rows[name] then
				entry.rows[name] = row
			end
		end
		cache[buf] = entry
	end
	return entry.rows
end

-- Whether `from` is inside the type arguments or the `{closure#0}` of a demangled name, which only mention other names.
local function nested(line, from)
	local before = line:sub(1, from - 1):gsub("%->", ""):gsub("'[<>{}]'", "")
	return select(2, before:gsub("[<{]", "")) > select(2, before:gsub("[>}]", ""))
end

function M.target(buf, row, col)
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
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

function M.jump(buf, row, col)
	local target = M.target(buf, row, col)
	if target then
		vim.cmd("normal! m'")
		vim.api.nvim_win_set_cursor(0, { target, 0 })
		vim.cmd("normal! zv")
	end
	return target ~= nil
end

return M
