local asm = require("uops.asm")
local cpu = require("uops.cpu")
local data = require("uops.data")
local forms = require("uops.forms")

local M = {}

local config = { keymap = "K", filetypes = { "asm", "nasm" } }
local host

function M.host()
	if not host then
		local uarch = config.uarch
		host = uarch and { archs = type(uarch) == "table" and uarch or { uarch } } or cpu.detect() or {}
	end
	return host
end

local function sources(cb)
	local archs = M.host().archs
	local left, tables, index, failure = #archs + 1, {}, nil, nil
	local function collect(store)
		return function(value, err)
			store(value)
			failure = failure or (not value and err)
			left = left - 1
			if left == 0 then
				cb(index, tables, failure)
			end
		end
	end
	data.get(
		"instructions.csv",
		forms.index,
		collect(function(value)
			index = value
		end)
	)
	for i, arch in ipairs(archs) do
		data.get(
			arch .. "-Measurements.csv",
			data.lines,
			collect(function(value)
				tables[i] = value
			end)
		)
	end
end

local function render(insn, hit, tables)
	local rows = { { "uarch", "latency", "throughput", "uops", "ports" } }
	for i, arch in ipairs(host.archs) do
		local c = vim.split(((tables[i][hit.row] or "|||||"):gsub("&le;", "≤")), "|", { plain = true })
		local uops = c[4] ~= "" and c[4] .. "/" .. c[5] or c[5]
		rows[#rows + 1] = { arch, c[1], c[3] ~= "" and c[3] or c[2], uops, c[6] }
	end
	local width = {}
	for _, row in ipairs(rows) do
		for j, cell in ipairs(row) do
			row[j] = cell ~= "" and cell or "-"
			width[j] = math.max(width[j] or 0, vim.api.nvim_strwidth(row[j]))
		end
	end
	local lines = { ("`%s` → `%s` %s"):format(insn.mnemonic, hit.form, hit.ext), "```" }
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

local function measurements(line, cb)
	local insn = asm.parse(line)
	if not insn then
		return cb({})
	end
	if not M.host().archs then
		return cb({ ("uops: unsupported CPU (%s), set `uarch` in setup()"):format(host.id or "not x86 Linux") })
	end
	sources(function(index, tables, failure)
		if failure then
			return cb({ "uops.info unavailable: " .. vim.trim(failure) })
		end
		local hit = forms.match(index, insn, function(row)
			return tables[1][row] ~= "|||||"
		end)
		cb(hit and render(insn, hit, tables) or { ("uops.info: no form matches `%s`"):format(vim.trim(line)) })
	end)
end

local function definition(buf, win, cb)
	if #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/hover" }) == 0 then
		return cb({})
	end
	vim.lsp.buf_request_all(buf, "textDocument/hover", function(client)
		return vim.lsp.util.make_position_params(win, client.offset_encoding)
	end, function(results)
		local lines = {}
		for _, response in pairs(results) do
			local contents = response.result and response.result.contents
			if contents then
				vim.list_extend(lines, vim.lsp.util.convert_input_to_markdown_lines(contents))
			end
		end
		cb(lines)
	end)
end

function M.hover()
	local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
	local left, parts = 2, {}
	local function collect(i)
		return function(lines)
			parts[i] = lines
			left = left - 1
			if left > 0 or vim.api.nvim_get_current_buf() ~= buf then
				return
			end
			local out = vim.list_extend({}, parts[1])
			if #out > 0 and #parts[2] > 0 then
				out[#out + 1] = "---"
			end
			vim.list_extend(out, parts[2])
			if #out == 0 then
				return vim.notify("No information available")
			end
			vim.lsp.util.open_floating_preview(out, "markdown", { focus_id = "uops", max_width = 100 })
		end
	end
	measurements(vim.api.nvim_get_current_line(), collect(1))
	definition(buf, win, collect(2))
end

function M.refresh()
	data.clear()
	host = nil
end

local function attach(buf)
	if not vim.api.nvim_buf_is_valid(buf) or not vim.tbl_contains(config.filetypes, vim.bo[buf].filetype) then
		return
	end
	if config.keymap then
		vim.keymap.set("n", config.keymap, M.hover, { buffer = buf, desc = "Instruction info (uops.info)" })
	end
	if M.host().archs then
		sources(function() end)
	end
end

function M.setup(opts)
	config = vim.tbl_extend("force", config, opts or {})
	host = nil
	local group = vim.api.nvim_create_augroup("uops", {})
	vim.api.nvim_create_autocmd({ "FileType", "LspAttach" }, {
		group = group,
		callback = function(ev)
			vim.schedule(function()
				attach(ev.buf)
			end)
		end,
	})
	vim.api.nvim_create_user_command("Uops", function(cmd)
		if cmd.args == "refresh" then
			M.refresh()
		else
			M.hover()
		end
	end, {
		nargs = "?",
		complete = function()
			return { "refresh" }
		end,
	})
	vim.iter(vim.api.nvim_list_bufs()):each(attach)
end

return M
