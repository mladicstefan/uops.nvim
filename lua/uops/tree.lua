local labels = require("uops.labels")

local M = {}

local cache = {}

local function scan(buf)
	buf = buf == 0 and vim.api.nvim_get_current_buf() or buf
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if entry and entry.tick == tick then
		return entry
	end
	entry = { tick = tick, folds = {}, functions = {} }
	-- `label` waits for an instruction to prove it a function; `gap` is where non-code content began.
	local fold, label, at, gap
	local function close(last)
		if fold then
			fold.last = gap and gap - 1 or last
			entry.folds[#entry.folds + 1] = gap and { first = gap, last = last } or nil
		end
	end
	local nasm = vim.bo[buf].filetype == "nasm"
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	for row, line in ipairs(lines) do
		local first, second = line:byte(1, 2)
		if first == 9 or first == 32 then
			if second == 9 or second == 32 then
				second = line:byte(line:find("%S") or 1)
			end
			-- An instruction is an indented line that starts with a letter; `main:\tnop` on one line is missed.
			if second and second ~= 46 and string.char(second):find("%a") then
				if label then
					close(at - 1)
					fold = { name = label, first = at, count = 0 }
					entry.folds[#entry.folds + 1] = fold
					entry.functions[#entry.functions + 1] = fold
					label = nil
				end
				-- GCC puts a switch's jump table in the middle of its function, so code after it is still the function.
				gap = nil
				if fold then
					fold.count = fold.count + 1
				end
			end
		elseif first ~= 46 or (second ~= 76 and not nasm) then
			-- Every name starting with `.L` is local; in NASM every name starting with a dot is, and in inline asm `1:`.
			local name = labels.name(line)
			if name and not name:find("^%d+$") then
				gap = gap or (label and at)
				label, at = name, row
			end
		end
		if not gap and not label and line:find("^%s*%.section%s") and not line:find('^%s*%.section%s+"?%.text') then
			gap = row
		end
	end
	gap = gap or (label and at)
	close(#lines)
	cache[buf] = entry
	return entry
end

local function find(folds, row)
	for _, fold in ipairs(folds) do
		if row >= fold.first and row <= fold.last then
			return fold
		end
	end
end

-- In buffer order, each `{ name, first, last, count }`: 1-based rows, both ends included, and the instruction count.
function M.functions(buf)
	return scan(buf).functions
end

function M.at(buf, row)
	return find(scan(buf).functions, row)
end

local function commas(n)
	return (tostring(n):reverse():gsub("%d%d%d", "%0,"):reverse():gsub("^,", ""))
end

function M.text()
	local first, last = vim.v.foldstart, vim.v.foldend
	-- Not `scan`: while text is being inserted this runs on every redraw, and the folds follow only on InsertLeave.
	local entry = cache[vim.api.nvim_get_current_buf()]
	local fold = entry and find(entry.folds, first)
	if not fold or fold.first ~= first then
		return vim.fn.foldtext()
	elseif fold.name then
		return ("%s  %s insns"):format(fold.name, commas(fold.count))
	end
	return ("data and debug  %s lines"):format(commas(last - first + 1))
end

function M.apply(win)
	local buf = vim.api.nvim_win_get_buf(win)
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local wo = vim.wo[win][0]
	-- 'foldtext' carries the tick the folds were built from: Neovim saves, restores and copies it together with the
	-- folds, so it tells a window that needs them from one that has them, whatever the user opened there.
	local built = wo.foldtext:match("^v:lua%.require'uops%.tree'%.text%((%d+)%)$")
	if tonumber(built) == tick or wo.diff or (built and wo.foldmethod ~= "manual") then
		return
	end
	if not built then
		wo.foldmethod, wo.foldlevel, wo.foldenable = "manual", 0, true
	end
	wo.foldtext = ("v:lua.require'uops.tree'.text(%d)"):format(tick)
	vim.api.nvim_win_call(win, function()
		-- With 'foldenable' off every fold reads as open.
		local enabled = wo.foldenable
		wo.foldenable = true
		local function open(row)
			return vim.fn.foldlevel(row) > 0 and vim.fn.foldclosed(row) == -1
		end
		local folds, opened = scan(buf).folds, {}
		for i, fold in ipairs(folds) do
			opened[i] = built and (open(fold.first) or open(fold.last))
		end
		local visible = built and vim.fn.foldclosed(".") == -1
		vim.cmd("normal! zE")
		for i, fold in ipairs(folds) do
			vim.cmd(("%d,%dfold"):format(fold.first, fold.last))
			if opened[i] then
				vim.cmd(fold.first .. "foldopen")
			end
		end
		if visible then
			vim.cmd("normal! zv")
		end
		wo.foldenable = enabled
	end)
end

return M
