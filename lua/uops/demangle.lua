local labels = require("uops.labels")

local M = {}

-- In milliseconds, for each run of rustfilt.
M.timeout = 10000

local strings = { ascii = true, asciz = true, string = true }

-- What rustfilt takes for one symbol in a line.
local function symbol(line)
	local from = math.min(line:find("_ZN", 1, true) or #line + 1, line:find("_R", 1, true) or #line + 1)
	return from, line:match("^[%w_.$]*", from)
end

-- The mangled names that would share their new name with a label defined in the text.
local function clashes(old, new)
	local owner, found = {}, {}
	local function claim(name, mangled)
		if name and owner[name] and owner[name] ~= mangled then
			found[mangled], found[owner[name]] = true, true
		end
	end
	for row, line in ipairs(new) do
		local name = labels.name(line)
		if name then
			local mangled = labels.name(old[row])
			claim(name, mangled)
			owner[name] = owner[name] or mangled
		end
	end
	-- A call to a function in another crate must not come to name a function in this file.
	for row, line in ipairs(old) do
		if line ~= new[row] then
			local from, mangled = symbol(line)
			-- With two symbols, as in `.size f, .Lfunc_end0-f`, the end of the first new name is unknown.
			if not line:find("_[RZ]", from + #mangled) then
				claim(new[row]:sub(from, #new[row] - #line + from + #mangled - 1), mangled)
			end
		end
	end
	return found
end

local function filter(lines, flags, cb)
	-- rustfilt writes every line to stdout on its own, which takes three to six times as long as a file.
	local out = vim.fn.tempname()
	local function finish(result)
		local ok, new = pcall(vim.fn.readfile, out, "b")
		vim.uv.fs_unlink(out)
		if result.code == 124 then
			return cb(nil, ("rustfilt did not finish in %g s"):format(M.timeout / 1000))
		elseif result.signal ~= 0 then
			return cb(nil, "rustfilt failed (signal " .. result.signal .. ")")
		elseif result.code ~= 0 then
			return cb(nil, "rustfilt failed (exit code " .. result.code .. ")")
		elseif not ok or #new ~= #lines then
			return cb(nil, "rustfilt gave no usable output")
		end
		for row, line in ipairs(lines) do
			-- The bytes of a string constant are the program's own.
			if line ~= new[row] and strings[line:match("^%s*%.(%l+)")] then
				new[row] = line
			end
		end
		cb(new)
	end
	-- Without pipes to read, Neovim 0.12 does not wait for what a killed wrapper script leaves running.
	local options = { stdin = table.concat(lines, "\n"), stdout = false, stderr = false, timeout = M.timeout }
	local cmd = vim.list_extend({ "rustfilt", "-o", out }, flags)
	if not pcall(vim.system, cmd, options, vim.schedule_wrap(finish)) then
		cb(nil, "rustfilt cannot be started")
	end
end

--- Calls `cb` with the demangled lines, as many as were given, or with nil and a reason.
function M.lines(old, cb)
	filter(old, {}, function(plain, err)
		local clash = plain and clashes(old, plain)
		if not clash or not next(clash) then
			return cb(plain, err)
		end
		filter(old, { "-h" }, function(hashed, reason)
			if not hashed or not next(clashes(old, hashed)) then
				return cb(hashed, reason)
			end
			-- Hashes do not tell v0 names of functions in two blocks of one function apart. Those names stay mangled:
			-- rustfilt gets them with a mark after the `_`, which keeps it from seeing a symbol.
			local marked = vim.tbl_map(function(line)
				return (
					line:gsub("[%w_.$]+", function(word)
						local from, name = symbol(word)
						return (clash[name] or clash[word]) and word:sub(1, from) .. "\1" .. word:sub(from + 1) or nil
					end)
				)
			end, old)
			filter(marked, {}, function(new, why)
				for row, line in ipairs(new or {}) do
					new[row] = line:gsub("_\1", "_")
				end
				cb(new, why)
			end)
		end)
	end)
end

function M.buffer()
	local buf = vim.api.nvim_get_current_buf()
	if vim.bo.readonly or not vim.bo.modifiable then
		return vim.notify("uops: this buffer is read-only", vim.log.levels.WARN)
	elseif vim.fn.executable("rustfilt") == 0 then
		return vim.notify("uops: rustfilt not found (cargo install rustfilt)", vim.log.levels.ERROR)
	end
	local tick, old = vim.api.nvim_buf_get_changedtick(buf), vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	M.lines(old, function(new, err)
		local now = vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		if err then
			return vim.notify("uops: " .. err, vim.log.levels.ERROR)
		elseif vim.deep_equal(now, new) then
			-- Otherwise an earlier `:Uops demangle`, still running when this one started, has done it.
			return vim.deep_equal(old, new) and vim.notify("uops: no mangled Rust names in this buffer")
		elseif not now or vim.api.nvim_buf_get_changedtick(buf) ~= tick then
			return vim.notify("uops: not demangled, the buffer changed in the meantime", vim.log.levels.WARN)
		end
		-- All lines in one change: one change per line takes 40 s in a file of 1.4 million lines.
		function M.replace()
			vim.api.nvim_buf_set_lines(buf, 0, -1, true, new)
		end
		vim.cmd("lockmarks lua require('uops.demangle').replace()")
		M.replace = nil
	end)
end

return M
