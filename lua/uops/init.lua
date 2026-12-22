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

local function definition(buf, win, insn, cb)
	if #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/hover" }) == 0 then
		return cb({})
	end
	local at = vim.api.nvim_win_get_cursor(win)
	local line = vim.api.nvim_buf_get_lines(buf, at[1] - 1, at[1], false)[1]:lower() .. " "
	local column = insn and line:find("%f[%w_.$@]" .. vim.pesc(insn.mnemonic) .. "%s")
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
			local texts = {}
			for _, response in pairs(results) do
				local contents = response.result and response.result.contents
				local text = contents and table.concat(vim.lsp.util.convert_input_to_markdown_lines(contents), "\n")
				if text and text:find("%S") then
					texts[#texts + 1] = text
				end
			end
			blocks[i] = texts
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
