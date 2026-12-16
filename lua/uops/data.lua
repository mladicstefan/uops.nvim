local M = {}

local url = "https://uops.info/csv/"
local loaded, waiting = {}, {}

M.dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "uops")

local function read(path)
	local file = io.open(path, "rb")
	if not file then
		return
	end
	local body = file:read("*a")
	file:close()
	return body
end

function M.lines(body)
	return vim.split(body, "\n", { plain = true })
end

function M.get(name, parse, cb)
	if loaded[name] then
		return cb(loaded[name])
	end
	local path = vim.fs.joinpath(M.dir, name)
	local body = read(path)
	if body then
		loaded[name] = parse(body)
		return cb(loaded[name])
	end
	if waiting[name] then
		table.insert(waiting[name], cb)
		return
	end
	waiting[name] = { cb }
	vim.fn.mkdir(M.dir, "p")
	vim.net.request(
		url .. name,
		{ outpath = path .. ".part" },
		vim.schedule_wrap(function(err)
			local callbacks = waiting[name]
			waiting[name] = nil
			body = not err and vim.uv.fs_rename(path .. ".part", path) and read(path)
			if body then
				loaded[name] = parse(body)
			end
			for _, callback in ipairs(callbacks) do
				callback(loaded[name], err or "empty response")
			end
		end)
	)
end

function M.clear()
	loaded = {}
	vim.fs.rm(M.dir, { recursive = true, force = true })
end

return M
