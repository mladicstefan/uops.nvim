local M = {}

local function read(path)
	local file = io.open(path)
	if not file then
		return ""
	end
	local text = file:read("*a")
	file:close()
	return text
end

function M.check()
	local health, host, dir = vim.health, require("uops").host(), require("uops.data").dir
	health.start("uops: timings")
	if vim.net then
		health.ok("Neovim has vim.net")
	else
		health.error("Neovim 0.12 or newer is required")
	end
	if vim.fn.executable("curl") == 1 then
		health.ok("curl found")
	else
		health.error("curl not found: uops.info data cannot be fetched")
	end
	if host.archs then
		health.ok(("%s -> %s"):format(host.name or "uarch override", table.concat(host.archs, ", ")))
	else
		health.warn(("unsupported CPU (%s)"):format(host.id or "not x86 Linux"), "Set `uarch` in setup()")
	end
	if host.name and vim.env.SSH_CONNECTION then
		health.warn("SSH session: the detected CPU is the remote host's, not your local machine's")
	end
	local cached = #vim.fn.glob(dir .. "/*.csv", false, true)
	health.info(("%d cached file(s) in %s%s"):format(cached, dir, cached == 0 and ", fetched on first use" or ""))

	health.start("uops: assembly from source")
	local default = require("uops.compiler").default
	for builds, tool in pairs({
		["Rust crates"] = "cargo",
		["Rust files outside a crate"] = "rustc",
		["C files"] = default("c")[1],
		["C++ files"] = default("cpp")[1],
	}) do
		if vim.fn.executable(tool) == 1 then
			health.ok(tool .. " found")
		else
			health.warn(("%s not found: `:Uops asm` cannot build %s"):format(tool, builds))
		end
	end
	if vim.fn.executable("rustfilt") == 1 then
		health.ok("rustfilt found")
	else
		health.warn("rustfilt not found: Rust names stay mangled", "cargo install rustfilt")
	end
	local cpp = vim.fn.executable("c++filt") == 1 and "c++filt" or "llvm-cxxfilt"
	if vim.fn.executable(cpp) == 1 then
		health.ok(cpp .. " found")
	else
		health.warn("c++filt not found: C++ names stay mangled", "Install binutils or LLVM")
	end
	if vim.fn.executable("llvm-objdump") == 1 then
		health.ok("llvm-objdump found")
	else
		health.warn("llvm-objdump not found: `:Uops asm` cannot open compiled files", "Install LLVM")
	end

	health.start("uops: send to AI")
	local command, problem = require("uops").ai_command()
	if problem then
		health.error(problem)
	elseif not command then
		health.info("`ai_command` is false: `:Uops ai` copies the prompt to the clipboard")
	elseif vim.fn.executable(command[1]) == 1 then
		health.ok(command[1] .. " found")
	else
		health.warn(command[1] .. " not found: `:Uops ai` cannot send anything", "Set `ai_command` in setup()")
	end

	health.start("uops: definitions")
	if vim.fn.executable("asm-lsp") == 0 then
		return health.warn(
			"asm-lsp not found: the hover shows timings without instruction definitions",
			"cargo install asm-lsp, then enable it with vim.lsp.enable()"
		)
	end
	health.ok("asm-lsp found")
	local path =
		vim.fs.joinpath(vim.env.XDG_CONFIG_HOME or vim.fs.joinpath(vim.env.HOME, ".config"), "asm-lsp/.asm-lsp.toml")
	if read(path):find("%f[%w_]diagnostics%s*=%s*false") then
		health.ok("asm-lsp diagnostics are off in " .. path)
	else
		health.warn("asm-lsp diagnostics are on: demangled compiler output fills with assembler errors", {
			"Add to " .. path .. ":",
			"[default_config.opts]",
			"diagnostics = false",
			"default_diagnostics = false",
		})
	end
end

return M
