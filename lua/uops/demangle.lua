local labels = require("uops.labels")

local M = {}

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
	vim.system(
		vim.list_extend({ "rustfilt", "-o", out }, flags),
		{ stdin = table.concat(lines, "\n") },
		vim.schedule_wrap(function(result)
			local new = result.code == 0 and vim.fn.readfile(out, "b") or {}
			vim.uv.fs_unlink(out)
			if #new ~= #lines then
				return cb(nil, "rustfilt failed: " .. vim.split(vim.trim(result.stderr), "\n")[1])
			end
			cb(new)
		end)
	)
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
			-- Hashes do not tell v0 names of functions in two blocks of one function apart. Those names stay mangled.
			for row, line in ipairs(old) do
				for name in line:gmatch("[%w_.$]+") do
					plain[row] = clash[name] and line or plain[row]
				end
			end
			cb(plain)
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
		if err then
			return vim.notify("uops: " .. err, vim.log.levels.ERROR)
		elseif not vim.api.nvim_buf_is_loaded(buf) or vim.api.nvim_buf_get_changedtick(buf) ~= tick then
			return vim.notify("uops: not demangled, the buffer changed in the meantime", vim.log.levels.WARN)
		elseif vim.deep_equal(old, new) then
			return vim.notify("uops: no mangled Rust names in this buffer")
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
