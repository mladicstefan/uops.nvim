local M = {}

function M.check()
	local health, host, dir = vim.health, require("uops").host(), require("uops.data").dir
	health.start("uops")
	if vim.net and vim.fn.executable("curl") == 1 then
		health.ok("vim.net and curl are available")
	else
		health.error("Neovim 0.12+ and curl are required")
	end
	if host.archs then
		health.ok(("%s -> %s"):format(host.name or "uarch override", table.concat(host.archs, ", ")))
	else
		health.warn(("unsupported CPU (%s)"):format(host.id or "not x86 Linux"), "Set `uarch` in setup()")
	end
	if host.name and vim.env.SSH_CONNECTION then
		health.warn("SSH session: the detected CPU is the remote host's, not your local machine's")
	end
	health.info(("%d cached file(s) in %s"):format(#vim.fn.glob(dir .. "/*.csv", false, true), dir))
end

return M
