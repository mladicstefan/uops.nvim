local M = {}

local intel = {
	["CON"] = { 15, 22 },
	["WOL"] = { 23, 29 },
	["NHM"] = { 26, 30, 31, 46 },
	["WSM"] = { 37, 44, 47 },
	["SNB"] = { 42, 45 },
	["IVB"] = { 58, 62 },
	["HSW"] = { 60, 63, 69, 70 },
	["BDW"] = { 61, 71, 79, 86 },
	["SKL"] = { 78, 94 },
	["SKX"] = { 85 },
	["KBL"] = { 142, 158 },
	["CFL"] = { 165, 166 },
	["CNL"] = { 102 },
	["ICL"] = { 106, 108, 125, 126, 157 },
	["TGL"] = { 140, 141 },
	["RKL"] = { 167 },
	["EMR"] = { 143, 207 },
	["ADL-P ADL-E"] = { 151, 154, 183, 186, 191 },
	["ADL-E"] = { 190 },
	["MTL-P MTL-E"] = { 170, 172, 181 },
	["MTL-E"] = { 175, 182 },
	["ARL-P ARL-E"] = { 189, 197, 198 },
	["BNL"] = { 28, 38, 39, 53, 54 },
	["AMT"] = { 76 },
	["GLM"] = { 92, 95 },
	["GLP"] = { 122 },
	["TRM"] = { 134, 138, 150, 156 },
}

local zen4 = { [1] = true, [6] = true, [7] = true, [10] = true }

local models = {}
for archs, list in pairs(intel) do
	for _, model in ipairs(list) do
		models[model] = vim.split(archs, " ")
	end
end

function M.resolve(vendor, family, model, stepping)
	if vendor == "GenuineIntel" and family == 6 then
		if model == 85 and stepping >= 5 then
			return { "CLX" }
		elseif (model == 142 or model == 158) and stepping >= 10 then
			return { "CFL" }
		end
		return models[model]
	elseif vendor == "AuthenticAMD" then
		if family == 23 then
			return { model < 48 and "ZEN+" or "ZEN2" }
		elseif family == 25 then
			return { zen4[math.floor(model / 16)] and "ZEN4" or "ZEN3" }
		elseif family == 26 then
			return { "ZEN5" }
		end
	end
end

function M.detect()
	local file = io.open("/proc/cpuinfo")
	if not file then
		return
	end
	local text = "\n" .. file:read("*a")
	file:close()
	local function field(key)
		return text:match("\n" .. key .. "%s*:%s*([^\n]*)")
	end
	local family, model, stepping = tonumber(field("cpu family")), tonumber(field("model")), tonumber(field("stepping"))
	return {
		name = field("model name"),
		-- ARM kernels print no vendor_id; a nil id makes callers say "not x86 Linux".
		id = field("vendor_id") and ("%s family %s model %s"):format(field("vendor_id"), family, model),
		archs = family and model and M.resolve(field("vendor_id"), family, model, stepping or 0),
	}
end

return M
