local ai = require("uops.ai")
local arm = require("uops.arm")
local asm = require("uops.asm")
local build = require("uops.build")
local cpu = require("uops.cpu")
local data = require("uops.data")
local demangle = require("uops.demangle")
local forms = require("uops.forms")
local labels = require("uops.labels")
local source = require("uops.source")
local tree = require("uops.tree")

local M = {}

local ns = vim.api.nvim_create_namespace("uops")
local config = {
	keymap = "K",
	source_keymap = false,
	definition_keymap = false,
	inline = false,
	inline_column = 48,
	filetypes = { "asm", "nasm" },
	tree = true,
	demangle = true,
	ai_prompt = "Explain the following assembly snippet to the user.",
	-- Text only: the snippet can hold instructions from a stranger, and so can the settings of a cloned project.
	ai_command = {
		"claude",
		"-p",
		"--safe-mode",
		"--setting-sources",
		"user",
		"--strict-mcp-config",
		"--no-session-persistence",
		"--tools",
		"",
	},
	ai_keymap = false,
}
local host, ready
local brief = {}

function M.host()
	if not host then
		local uarch = config.uarch
		host = uarch and { archs = type(uarch) == "table" and uarch or { uarch } } or cpu.detect() or {}
	end
	return host
end

local function sources(cb)
	if ready then
		return cb(ready)
	end
	local archs = M.host().archs
	local left, loaded, failure = #archs + 1, { tables = {} }, nil
	local function collect(store)
		return function(value, err)
			store(value)
			failure = failure or (not value and err)
			left = left - 1
			if left == 0 then
				ready = not failure and loaded or nil
				cb(ready, failure)
			end
		end
	end
	data.get(
		"instructions.csv",
		forms.index,
		collect(function(value)
			loaded.index = value
		end)
	)
	for i, arch in ipairs(archs) do
		data.get(
			arch .. "-Measurements.csv",
			data.lines,
			collect(function(value)
				loaded.tables[i] = value
			end)
		)
	end
end

local function match(insn)
	return forms.match(ready.index, insn, function(row)
		return ready.tables[1][row] ~= "|||||"
	end)
end

local function cells(i, hit)
	local c = vim.split(((ready.tables[i][hit.row] or "|||||"):gsub("&le;", "≤")), "|", { plain = true })
	return c[1], c[3] ~= "" and c[3] or c[2], c[4] ~= "" and c[4] .. "/" .. c[5] or c[5], c[6]
end

local function render(insn, hit, note)
	local rows = { { "uarch", "latency", "throughput", "uops", "ports" } }
	for i, arch in ipairs(host.archs) do
		rows[#rows + 1] = { arch, cells(i, hit) }
	end
	local width = {}
	for _, row in ipairs(rows) do
		for j, cell in ipairs(row) do
			row[j] = cell ~= "" and cell or "-"
			width[j] = math.max(width[j] or 0, vim.api.nvim_strwidth(row[j]))
		end
	end
	local lines = { ("`%s` → `%s` %s"):format(insn.mnemonic, hit.form, hit.ext) }
	lines[#lines + 1] = note
	lines[#lines + 1] = "```"
	for _, row in ipairs(rows) do
		for j, cell in ipairs(row) do
			row[j] = cell .. (" "):rep(width[j] - vim.api.nvim_strwidth(cell))
		end
		lines[#lines + 1] = (table.concat(row, "  "):gsub("%s+$", ""))
	end
	lines[#lines + 1] = "```"
	if host.name then
		lines[#lines + 1] = host.name
		if vim.env.SSH_CONNECTION then
			lines[#lines + 1] = "SSH session: this is the remote host's CPU, not your local machine's."
		end
	end
	lines[#lines + 1] = "https://uops.info/html-instr/" .. hit.form:gsub("[(){}, ]+", "_"):gsub("_$", "") .. ".html"
	return lines
end

local function summary(line)
	local text = brief[line]
	if text == nil then
		local insn = asm.parse(line)
		local hit = insn and match(insn)
		local parts = {}
		for i, arch in ipairs(hit and host.archs or {}) do
			local latency, throughput = cells(i, hit)
			if latency ~= "" or throughput ~= "" then
				local core = #host.archs > 1 and arch:match("%-(%a)$")
				parts[#parts + 1] = (core and core .. " " or "")
					.. (latency ~= "" and latency or "-")
					.. "/"
					.. (throughput ~= "" and throughput or "-")
			end
		end
		local pad = (" "):rep(math.max(2, config.inline_column - vim.fn.strdisplaywidth(line)))
		text = #parts > 0 and pad .. table.concat(parts, "  ") or false
		brief[line] = text
	end
	return text
end

local function measurements(buf, insn, line, cb)
	if not insn then
		return cb({})
	end
	local untimed = arm.untimed(buf)
	if untimed then
		return cb({ untimed })
	end
	if not M.host().archs then
		return cb({ ("uops: unsupported CPU (%s), set `uarch` in setup()"):format(host.id or "not x86 Linux") })
	end
	sources(function(_, failure)
		if failure then
			return cb({ "uops.info unavailable: " .. vim.trim(failure) })
		end
		local hit, note = match(insn)
		cb(hit and render(insn, hit, note) or { ("uops.info: no form matches `%s`"):format(vim.trim(line)) })
	end)
end

-- The column of the mnemonic, counted from 1.
local function column_of(line, mnemonic)
	return (line:lower() .. " "):find("%f[%w_.$@]" .. vim.pesc(mnemonic) .. "%s")
end

local function hover_texts(results)
	local texts = {}
	for _, response in pairs(results) do
		local contents = response.result and response.result.contents
		local text = contents and table.concat(vim.lsp.util.convert_input_to_markdown_lines(contents), "\n")
		if text and text:find("%S") then
			texts[#texts + 1] = text
		end
	end
	return texts
end

local function definition(buf, win, insn, cb)
	if #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/hover" }) == 0 then
		return cb({})
	end
	local at = vim.api.nvim_win_get_cursor(win)
	local line = vim.api.nvim_buf_get_lines(buf, at[1] - 1, at[1], false)[1]
	local column = insn and column_of(line, insn.mnemonic)
	local places = {
		function(client)
			return vim.lsp.util.make_position_params(win, client.offset_encoding)
		end,
		column and {
			textDocument = vim.lsp.util.make_text_document_params(buf),
			position = { line = at[1] - 1, character = column },
		} or nil,
	}
	local left, blocks = #places, {}
	for i, params in ipairs(places) do
		vim.lsp.buf_request_all(buf, "textDocument/hover", params, function(results)
			blocks[i] = hover_texts(results)
			left = left - 1
			if left == 0 then
				local lines, seen = {}, {}
				for _, text in ipairs(vim.iter(blocks):flatten():totable()) do
					if not seen[text] then
						seen[text] = true
						vim.list_extend(lines, #lines > 0 and { "---" } or {})
						vim.list_extend(lines, vim.split(text, "\n"))
					end
				end
				cb(lines)
			end
		end)
	end
end

local function warm()
	if M.host().archs then
		sources(function()
			vim.cmd.redraw({ bang = true })
		end)
	end
end

function M.hover()
	local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
	local at = vim.api.nvim_win_get_cursor(win)
	local line = vim.api.nvim_get_current_line()
	local insn = asm.parse(line)
	local parts, left, first = { insn and source.describe(buf, at[1]) or {} }, 2, true
	local function collect(i)
		return function(lines)
			parts[i], left = lines, left - 1
			if vim.api.nvim_get_current_buf() ~= buf or not vim.deep_equal(vim.api.nvim_win_get_cursor(win), at) then
				return
			end
			local out = {}
			for j = 1, 3 do
				if parts[j] and #parts[j] > 0 then
					out[#out + 1] = #out > 0 and "---" or nil
					vim.list_extend(out, parts[j])
				end
			end
			if #out == 0 then
				return left == 0 and vim.notify("No information available")
			end
			-- The timings show at once; a slower language server answer replaces the float when it arrives.
			vim.lsp.util.open_floating_preview(out, "markdown", { focus_id = "uops", focus = first, max_width = 100 })
			first = false
		end
	end
	measurements(buf, insn, line, collect(2))
	definition(buf, win, insn, collect(3))
end

function M.source()
	source.jump(vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1])
end

function M.definition()
	local buf, at = vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)
	local found, unlinked = labels.jump(buf, at[1], at[2] + 1)
	if found then
		return
	elseif unlinked then
		return vim.notify(
			"uops: no jump, the address is this line or the next (object files get their targets when linked)",
			vim.log.levels.WARN
		)
	elseif #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/definition" }) > 0 then
		return vim.lsp.buf.definition()
	end
	vim.notify("uops: no label on this line is defined in this file", vim.log.levels.WARN)
end

-- Whether inline timings are drawn in the buffer once the tables are loaded.
function M.timed(buf)
	return vim.b[buf].uops_inline == true and not arm.untimed(buf)
end

function M.inline(enable)
	if enable == nil then
		enable = not vim.b.uops_inline
	end
	vim.b.uops_inline = enable
	local untimed = arm.untimed(0)
	if untimed then
		return enable and vim.notify("uops: " .. untimed, vim.log.levels.WARN)
	end
	if enable and not M.host().archs then
		return vim.notify("uops: unsupported CPU, set `uarch` in setup()", vim.log.levels.WARN)
	end
	warm()
end

function M.asm(args)
	build.run(args or {}, config.demangle)
end

function M.demangle()
	demangle.buffer()
end

-- Fills in the text of each entry, from the line it first occurs on. What has not arrived after 3 seconds stays empty.
local function define(buf, list, cb)
	local left, done, untimed = #list, false, arm.untimed(buf)
	local function finish()
		if not done then
			done = true
			cb()
		end
	end
	if left == 0 then
		return finish()
	end
	local function ask(i)
		vim.lsp.buf_request_all(buf, "textDocument/hover", {
			textDocument = vim.lsp.util.make_text_document_params(buf),
			position = { line = list[i].row - 1, character = list[i].column - 1 },
		}, function(results)
			local text = table.concat(hover_texts(results), "\n")
			-- asm-lsp describes the instruction set in its config, by default x86, whatever the file holds.
			local foreign = untimed and text:find("[x86", 1, true)
			if text ~= "" and not foreign then
				list[i].text = text
			end
			left = left - 1
			if left == 0 or foreign then
				finish()
			elseif untimed and not done then
				ask(i + 1)
			end
		end)
	end
	-- asm-lsp takes a tenth of a second for each mnemonic it does not know, one after the other, also when cancelled.
	-- Outside x86 that can be most of them, so ask one at a time and stop at the first sign that it only knows x86.
	for i = 1, untimed and 1 or #list do
		ask(i)
	end
	vim.defer_fn(finish, 3000)
end

-- The name of the function or label an instruction refers to, when the operands show where the name starts and ends.
local function symbol(insn, text, isarm)
	local name
	if isarm then
		local branch = insn.mnemonic:find("^bl?$") or insn.mnemonic:find("^b%.")
		name = branch and text or text:match("[%s%[]:[%w_]+:(.-)%]?!?$")
	elseif (insn.mnemonic:find("^j") or insn.mnemonic:find("^call")) and (insn.ops[1] or {}).kind == "rel" then
		name = text:gsub("^short%s+", ""):gsub("^near%s+", "")
	else
		-- `x(%rip)`, `x@GOT(%ebx)` and the same in the Intel syntax of GCC, `DWORD PTR x[rip]`; Clang writes `[rip + x]`.
		local before = text:match("^%*?(.-)%(%%rip%)")
			or text:match("^%*?(.-)@GOT%w*[%(%[]")
			or text:match("^(.-)%[rip[%]+]")
		name = before and before:gsub("^.*[%%$]%w+,%s*", ""):gsub("^.*PTR%s+", ""):gsub("^%w+,%s*", "")
			or text:match("%[rip %+ (.*)%]")
	end
	return name and name:gsub("@%w+$", ""):gsub("[+-]%w+$", "")
end

local function instruction(line)
	-- `ffffffff81001300 <main>:` in a disassembly.
	if select(2, labels.name(line)) then
		return
	end
	-- Tested before parsing: a data line can hold thousands of operands.
	local word = line:gsub("^%s*[%w_.$@?]+:", ""):match("^%s*(%a+)")
	return not (word and asm.directives[word:lower()]) and asm.parse(line) or nil
end

local function syntax(buf, lines)
	local found, head = asm.syntax(lines), {}
	if found then
		return found
	end
	-- A few jumps and calls show nothing; the start of the file does.
	for top = 0, math.min(2000, vim.api.nvim_buf_line_count(buf)) - 1, 100 do
		if vim.api.nvim_buf_get_offset(buf, top) > 2 ^ 18 then
			break
		end
		vim.list_extend(head, vim.api.nvim_buf_get_lines(buf, top, top + 100, false))
	end
	return asm.syntax(head)
end

-- What the lines say about the syntax, the labels and the language server's part of the prompt.
local function inspect(buf, lines, first)
	local facts = { insns = {}, references = {}, arm = arm.detect(buf), untimed = arm.untimed(buf) }
	facts.disassembly = (tree.functions(buf)[1] or {}).address ~= nil
	local served = #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/hover" }) > 0
	facts.definitions = served and {} or nil
	facts.syntax = not facts.untimed and syntax(buf, lines) or nil
	local seen, named = {}, {}
	for i, line in ipairs(lines) do
		local insn = instruction(line)
		if insn then
			facts.insns[#facts.insns + 1] = insn
			local column = column_of(line, insn.mnemonic)
			-- `nopw` is padding. asm-lsp does not know it and searches the file, which takes seconds in a disassembly.
			local asked = seen[insn.mnemonic] or insn.mnemonic:find("^nop[wlq]$")
			if served and column and not asked then
				seen[insn.mnemonic] = true
				table.insert(facts.definitions, { mnemonic = insn.mnemonic, row = first + i - 1, column = column })
			end
			-- `#` starts an immediate on AArch64.
			local comment = facts.arm and "%s+;.*$" or "%s+[#;].*$"
			local text = column and line:sub(column + #insn.mnemonic):gsub(comment, ""):gsub("%s*//.*$", "") or ""
			text = vim.trim(text)
			local name, rows, unlinked = labels.reference(buf, first + i - 1, text)
			if not name and not facts.disassembly then
				name = symbol(insn, text, facts.arm)
				rows = labels.rows(buf, name)
			end
			-- `.loop`, `1f` or an address can be defined in a way the label scan does not see.
			local listed = name and name ~= "" and (rows or unlinked or not name:find("^[%d.$]"))
			-- In a disassembly several functions can have one name, and each address is certain.
			local key = listed and ("%s %s %s"):format(name, facts.disassembly and rows and rows[1], unlinked)
			if listed and not named[key] then
				named[key] = true
				table.insert(facts.references, { name = name, rows = rows, unlinked = unlinked })
			end
		end
	end
	return facts
end

-- One entry for each distinct instruction form.
local function forms_of(insns)
	local list, seen = {}, {}
	for _, insn in ipairs(insns) do
		local hit, note
		if host.archs then
			hit, note = match(insn)
		end
		local key = insn.mnemonic .. " " .. (hit and hit.form or "")
		if not seen[key] then
			seen[key] = true
			local rows = {}
			for i, arch in ipairs(hit and host.archs or {}) do
				rows[i] = { arch, cells(i, hit) }
			end
			list[#list + 1] =
				{ mnemonic = insn.mnemonic, form = hit and hit.form, ext = hit and hit.ext, note = note, rows = rows }
		end
	end
	return list
end

--- Sends lines of the current buffer to `ai_command`: those of the range in `cmd`, which holds `range`, `line1` and
--- `line2` as a user command gets them, or without one the function under the cursor. `words` replace `ai_prompt`.
function M.ai(words, cmd)
	local buf = vim.api.nvim_get_current_buf()
	if not vim.tbl_contains(config.filetypes, vim.bo.filetype) then
		return vim.notify("uops: this is not an assembly buffer", vim.log.levels.WARN)
	end
	local first, last
	if cmd and cmd.range > 0 then
		first, last = cmd.line1, cmd.line2
	else
		local fold = tree.at(buf, vim.api.nvim_win_get_cursor(0)[1])
		if not fold then
			return vim.notify("uops: the cursor is not in a function, select the lines to send", vim.log.levels.WARN)
		end
		first, last = fold.first, fold.last
	end
	-- Debug directives do not count, but they are never nine tenths of the text; this keeps a whole large file cheap.
	local bytes = vim.api.nvim_buf_get_offset(buf, last) - vim.api.nvim_buf_get_offset(buf, first - 1)
	local lines = bytes <= 10 * ai.limit and vim.api.nvim_buf_get_lines(buf, first - 1, last, false) or {}
	bytes = lines[1] and #ai.snippet(lines, first, {}) or bytes
	if bytes > ai.limit then
		local text = "uops: the selection is %d bytes, the limit is %d: select fewer lines"
		return vim.notify(text:format(bytes, ai.limit), vim.log.levels.WARN)
	end

	local command, problem = M.ai_command()
	local typed = words and #words > 0 and table.concat(words, " ")
	if not typed and type(config.ai_prompt) ~= "string" then
		problem = "`ai_prompt` must be a string"
	elseif not vim.iter(lines):any(instruction) then
		problem = "there is no instruction in these lines"
	end
	if problem then
		return vim.notify("uops: nothing sent, " .. problem, vim.log.levels.WARN)
	end
	local reply = command and ai.open() or nil
	vim.cmd.redraw()
	local left, over = 2, false
	local function fail(why)
		if not over then
			over = true
			ai.tell(reply, "uops: nothing sent, " .. vim.trim(why):gsub("%s*\n%s*", " "))
		end
	end
	-- Whatever goes wrong on the way ends as a line in the reply window.
	local function attempt(action)
		local ok, err = pcall(action)
		if not ok then
			over = false
			fail("collecting the context failed: " .. tostring(err))
		end
	end
	vim.defer_fn(function()
		fail(("the context was not complete after %g seconds"):format(ai.timeout / 1000))
	end, ai.timeout)
	local facts
	local function finish()
		left = left - 1
		if left > 0 or over then
			return
		end
		over = true
		-- A closed reply window cancels the request.
		if not reply or vim.api.nvim_buf_is_valid(reply) then
			ai.send(reply, command, lines, first, facts)
		end
	end
	attempt(function()
		facts = inspect(buf, lines, first)
		facts.instruction = typed or config.ai_prompt
		facts.origins = source.origins(buf, first, last, vim.b[buf].uops_source or vim.api.nvim_buf_get_name(buf))
		facts.archs, facts.cpu, facts.remote = M.host().archs, host.name, host.name and vim.env.SSH_CONNECTION ~= nil
		define(buf, facts.definitions or {}, function()
			attempt(finish)
		end)
		if facts.untimed or not facts.archs then
			facts.forms = not facts.untimed and forms_of(facts.insns) or nil
			return finish()
		end
		sources(function(_, failure)
			attempt(function()
				if failure then
					return fail("uops.info unavailable: " .. failure)
				end
				facts.forms = forms_of(facts.insns)
				finish()
			end)
		end)
	end)
end

--- The configured command and what is wrong with it, if anything.
function M.ai_command()
	return config.ai_command, ai.problem(config.ai_command)
end

function M.refresh()
	data.clear()
	host, ready, brief = nil, nil, {}
	warm()
end

local function map(buf, key, action, desc)
	if key then
		vim.keymap.set("n", key, action, { buffer = buf, desc = desc })
	end
end

local function fold(buf, force)
	if config.tree and vim.tbl_contains(config.filetypes, vim.bo[buf].filetype) then
		for _, win in ipairs(vim.fn.win_findbuf(buf)) do
			tree.apply(win, force)
		end
	end
end

local function attach(buf)
	if not vim.api.nvim_buf_is_valid(buf) or not vim.tbl_contains(config.filetypes, vim.bo[buf].filetype) then
		return
	end
	map(buf, config.keymap, M.hover, "Instruction info (uops.info)")
	map(buf, config.source_keymap, M.source, "Jump to source line (uops)")
	map(buf, config.definition_keymap, M.definition, "Jump to label (uops)")
	map(buf, config.ai_keymap, M.ai, "Send the function to an AI (uops)")
	if config.ai_keymap then
		-- `:` in visual mode adds the range of the selection.
		local opts = { buffer = buf, desc = "Send the selection to an AI (uops)", silent = true }
		vim.keymap.set("x", config.ai_keymap, ":Uops ai<CR>", opts)
	end
	if vim.b[buf].uops_inline == nil then
		vim.b[buf].uops_inline = config.inline
	end
	fold(buf)
	if not arm.untimed(buf) then
		warm()
	end
end

function M.setup(opts)
	config = vim.tbl_extend("force", config, opts or {})
	host, ready, brief = nil, nil, {}
	vim.api.nvim_set_hl(0, "UopsInline", { default = true, link = "Comment" })
	vim.api.nvim_set_decoration_provider(ns, {
		on_win = function(_, _, buf)
			tree.watch(buf)
			return ready ~= nil and M.timed(buf)
		end,
		on_line = function(_, _, buf, row)
			local text = summary(vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or "")
			if text then
				vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
					ephemeral = true,
					virt_text = { { text, "UopsInline" } },
					virt_text_pos = "eol",
				})
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "FileType", "LspAttach" }, {
		group = vim.api.nvim_create_augroup("uops", {}),
		callback = function(ev)
			vim.schedule(function()
				attach(ev.buf)
			end)
		end,
	})
	-- BufWinEnter folds a file before it is first drawn. A session then replaces the folds with the ones it saved.
	vim.api.nvim_create_autocmd({ "BufWinEnter", "SessionLoadPost" }, {
		group = "uops",
		callback = function(ev)
			fold(ev.buf, ev.event == "SessionLoadPost")
		end,
	})
	vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
		group = "uops",
		callback = function(ev)
			tree.forget(ev.buf)
		end,
	})
	local commands = {
		hover = M.hover,
		source = M.source,
		definition = M.definition,
		inline = M.inline,
		demangle = M.demangle,
		refresh = M.refresh,
	}
	for name, run in pairs(commands) do
		commands[name] = function(args)
			if #args > 0 then
				return vim.notify(("uops: %s takes no arguments"):format(name), vim.log.levels.ERROR)
			end
			run()
		end
	end
	commands.asm = M.asm
	commands.ai = M.ai
	vim.api.nvim_create_user_command("Uops", function(cmd)
		local name = cmd.fargs[1] or "hover"
		local run = commands[name]
		if not run then
			return vim.notify("uops: unknown subcommand " .. name, vim.log.levels.ERROR)
		end
		run(vim.list_slice(cmd.fargs, 2), cmd)
	end, {
		nargs = "*",
		range = true,
		complete = function(lead, line, pos)
			local typed = line:sub(1, pos)
			if typed:find("%f[%a]Uo?p?s?%s+asm%s") then
				return vim.tbl_map(function(file)
					return (file:gsub("[\\ ]", "\\%0"))
				end, vim.fn.getcompletion(lead, "file"))
			elseif not typed:find("%f[%a]Uo?p?s?%s+%S*$") then
				return {}
			end
			return vim.tbl_filter(function(name)
				return vim.startswith(name, lead)
			end, vim.tbl_keys(commands))
		end,
	})
	vim.iter(vim.api.nvim_list_bufs()):each(attach)
end

return M
