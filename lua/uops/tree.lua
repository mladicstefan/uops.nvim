local labels = require("uops.labels")

local M = {}

local cache, state = {}, {}

local MARKER = "v:lua.require'uops.tree'.text(%d,%d,%d)"
-- Tells this process apart: a restored view can bring folds and a marker that an earlier one wrote.
local process = vim.uv.hrtime()

-- What NASM indents like an instruction but is data or a directive.
local directives = {}
for word in
	([[db dw dd dq dt do dy dz resb resw resd resq rest times equ incbin
	section segment global extern align default bits]]):gmatch("%a+")
do
	directives[word] = true
end

local function scan(buf)
	buf = buf == 0 and vim.api.nvim_get_current_buf() or buf
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local entry = cache[buf]
	if entry and entry.tick == tick then
		return entry
	end
	entry = { tick = tick, folds = {}, functions = {}, starts = {}, named = {} }
	-- `label` waits for an instruction to prove it a function; `gap` is where non-code content began.
	local fold, label, at, gap
	local seen = {}
	local function add(new)
		-- Static functions may share a name, so the key adds a number to a repeated one.
		local key = new.name or "data after " .. (fold and fold.name or "")
		seen[key] = (seen[key] or 0) + 1
		new.key = seen[key] == 1 and key or key .. "#" .. seen[key]
		entry.folds[#entry.folds + 1] = new
		entry.starts[new.first] = new
	end
	local function close(last)
		if fold then
			fold.last = gap and gap - 1 or last
		end
		if gap then
			add({ first = gap, last = last })
		end
	end
	local nasm = vim.bo[buf].filetype == "nasm"
	-- In a disassembly the address of `label` and the number of the section, which is nil in ordinary assembly.
	local address, section
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	for row, line in ipairs(lines) do
		local first, second = line:byte(1, 2)
		local indented, code = first == 9 or first == 32, nil
		if section then
			-- `142d0:`, perhaps the bytes, a tab and the instruction. A relocation, `5c: R_X86_64_PLT32`, is none.
			local tab = line:find("\t", 1, true)
			local letter, _, space = line:byte((tab or #line) + 1, (tab or #line) + 3)
			-- The pattern would take most of the time on 800,000 rows, so a letter with no `c3 ` after the tab goes without.
			code = tab ~= 1 and tab and letter and letter >= 97 and letter <= 122 and space ~= 32 and indented
				or line:find("^%s*%x+:[%x%s]*\t%a")
		elseif indented then
			if second == 9 or second == 32 then
				second = line:byte(line:find("%S") or 1)
			end
			-- An instruction is an indented line that starts with a letter; `main:\tnop` on one line is missed.
			local letter = second and (second >= 97 and second <= 122 or second >= 65 and second <= 90)
			code = letter and not (nasm and directives[line:match("%a+"):lower()])
		end
		if code then
			if label then
				close(at - 1)
				fold = { name = label, first = at, count = 0, address = address, section = section }
				add(fold)
				entry.functions[#entry.functions + 1] = fold
				entry.named[label] = fold
				label = nil
			end
			-- GCC puts a switch's jump table in the middle of its function, so code after it is still the function.
			gap = nil
			if fold then
				fold.count = fold.count + 1
			end
		elseif not indented and (first ~= 46 or (second ~= 76 and not nasm)) then
			-- Every name starting with `.L` is local; in NASM every name starting with a dot is, and in inline asm `1:`.
			local name, start = labels.name(line)
			section = section or start and 1
			-- Past the first header only headers are labels.
			if name and (start or not section) and not name:find("^%d+$") then
				gap = gap or (label and at)
				label, at, address = name, row, start
			elseif section and (line:find("^Disassembly of section ") or line:find(":%s+file format ")) then
				-- Stays in view as a heading: the next section, or the next file of an archive.
				gap = gap or (label and at)
				close(row - 1)
				fold, label, gap, section = nil, nil, nil, section + 1
			end
		end
		if
			not section
			and not gap
			and not label
			and line:find("^%s*%.?section%s")
			and not line:find('^%s*%.?section%s+"?%.text')
		then
			gap = row
		end
	end
	gap = gap or (label and at)
	close(#lines)
	cache[buf] = entry
	return entry
end

-- In buffer order, each `{ name, first, last, count }`: 1-based rows, both ends included, and the instruction count. In a
-- disassembly also `address`, in hexadecimal without leading zeros, and `section`, a number.
function M.functions(buf)
	return scan(buf).functions
end

function M.at(buf, row)
	for _, fold in ipairs(M.functions(buf)) do
		if row >= fold.first and row <= fold.last then
			return fold
		end
	end
end

local function commas(n)
	return (tostring(n):reverse():gsub("%d%d%d", "%0,"):reverse():gsub("^,", ""))
end

function M.text()
	local first = vim.v.foldstart
	local buf = vim.api.nvim_get_current_buf()
	-- Not `scan`: this runs on every redraw, also between an edit and the rebuild. The name finds a fold that moved.
	local entry = cache[buf]
	local fold = entry and entry.starts[first]
	if entry and entry.tick ~= vim.api.nvim_buf_get_changedtick(buf) then
		fold = entry.named[labels.name(vim.fn.getline(first))] or {}
	end
	if not fold then
		return vim.fn.foldtext()
	elseif fold.name then
		-- GCC quotes the names in Intel syntax.
		local name, count =
			fold.name:gsub('^"(.*)"$', "%1"), ("  %s insn%s"):format(commas(fold.count), fold.count == 1 and "" or "s")
		local room = vim.api.nvim_win_get_width(0)
			- vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff
			- #count
		if vim.fn.strdisplaywidth(name) > room then
			-- shortcut: counts characters, not cells; double-width names need more once someone has them.
			local half = math.max(room - 1, 2) / 2
			local tail = vim.fn.strcharlen(name) - math.floor(half)
			name = vim.fn.strcharpart(name, 0, math.ceil(half)) .. "…" .. vim.fn.strcharpart(name, tail)
		end
		return name .. count
	end
	return ("data and debug  %s lines"):format(commas(vim.v.foldend - first + 1))
end

-- 'foldtext' carries what the folds were built from: Neovim saves, restores and copies it together with the folds,
-- so it tells a window that needs a rebuild from one that does not.
local function marker(win)
	return vim.wo[win][0].foldtext:match("^v:lua%.require'uops%.tree'%.text%(.*%)$")
end

local function track(buf)
	local own = { timer = vim.uv.new_timer(), open = {} }
	own.settle = vim.schedule_wrap(function()
		if state[buf] ~= own then
			return
		elseif not vim.api.nvim_get_mode().mode:find("^nt?$") then
			return M.watch(buf)
		end
		for _, win in ipairs(vim.fn.win_findbuf(buf)) do
			if marker(win) then
				M.apply(win)
			end
		end
	end)
	state[buf] = own
	return own
end

-- Called on every redraw of the buffer, and an edit or a fold command always redraws. `apply` then runs once, after the
-- last of them, so editing never waits for a scan.
function M.watch(buf)
	if state[buf] then
		state[buf].timer:start(200, 0, state[buf].settle)
	end
end

function M.forget(buf)
	if state[buf] then
		state[buf].timer:close()
	end
	cache[buf], state[buf] = nil, nil
	labels.forget(buf)
end

-- Folds the window, rebuilds folds that are older than the text, and otherwise notes which ones the user has open.
-- `force` rebuilds folds that only look current.
function M.apply(win, force)
	win = win == 0 and vim.api.nvim_get_current_win() or win
	local buf = vim.api.nvim_win_get_buf(win)
	local wo, built = vim.wo[win][0], marker(win)
	local open = (state[buf] or track(buf)).open
	-- Without 'foldmethod' or the marker as set here, the user has taken the window over.
	if wo.diff or (built and wo.foldmethod ~= "manual") or (open[win] and not built) then
		return
	end
	if not built then
		wo.foldmethod, wo.foldlevel, wo.foldenable = "manual", 0, true
	end
	local current = MARKER:format(process, buf, vim.api.nvim_buf_get_changedtick(buf))
	local stale = force or built ~= current
	if not (stale or wo.foldenable) then
		return
	end
	vim.api.nvim_win_call(win, function()
		-- With 'foldenable' off every fold reads as open.
		local enabled = wo.foldenable
		if not enabled then
			wo.foldenable = true
		end
		local closed = vim.fn.foldclosed
		local folds, opened, moved = scan(buf).folds, {}, false
		for _, fold in ipairs(built and folds or {}) do
			local first = closed(fold.first)
			local last = stale and closed(fold.last) or first
			opened[fold.key] = first == -1 or last == -1
			moved = moved
				or (stale and (vim.fn.foldlevel(fold.first) == 0 or vim.fn.foldlevel(fold.last) == 0))
				or (first ~= -1 and first ~= fold.first)
				or (last ~= -1 and last ~= fold.first)
		end
		if stale then
			-- Neovim moves folds along with edits. After the text was replaced they no longer fit the functions, and
			-- only the names noted before tell what was open. What was just typed at the cursor stays in view.
			local row, visible = vim.fn.line("."), built and closed(".") == -1
			local commands = {}
			for _, fold in ipairs(folds) do
				local key = fold.key
				if moved then
					opened[key] = (open[win] and open[win][key]) or (visible and row > fold.first and row <= fold.last)
				end
				commands[#commands + 1] = ("%d,%dfold"):format(fold.first, fold.last)
				commands[#commands + 1] = opened[key] and fold.first .. "foldopen" or nil
			end
			local view = vim.fn.winsaveview()
			vim.cmd("normal! zE")
			vim.api.nvim_exec2(table.concat(commands, "\n"), {})
			vim.fn.winrestview(view)
			wo.foldtext = current
		end
		open[win] = opened
		if not enabled then
			wo.foldenable = false
		end
	end)
end

return M
