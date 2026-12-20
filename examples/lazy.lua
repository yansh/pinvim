-- examples/lazy.lua
--
-- Copy this into lua/plugins/pi.lua.
--
-- Choose one connection mode:
--   "local" : Run Pi on this machine. No SSH or tunnel.
--   "ssh"   : Run Pi on a remote machine over SSH.
--
-- For SSH mode, tunnel.enabled determines whether a persistent
-- SSH tunnel is managed by the plugin.

return {
	{
		"YOUR_GITHUB_USERNAME/pi.nvim",
		config = function()
			local pi = require("pi")

			pi.setup({
				----------------------------------------------------------------
				-- CONNECTION MODE
				----------------------------------------------------------------

				connection = {
					-- Options: "local" or "ssh"
					mode = "ssh",
				},

				----------------------------------------------------------------
				-- PI EXECUTABLE
				----------------------------------------------------------------

				-- Local mode:
				-- pi_bin = "pi",

				-- SSH mode:
				pi_bin = "/home/your-user/.pi/agent/bin/pi",

				----------------------------------------------------------------
				-- SSH CONFIGURATION
				-- Used only when connection.mode = "ssh".
				----------------------------------------------------------------

				ssh_bin = "ssh",
				ssh_host = "your-ssh-host",

				ssh_options = {
					"BatchMode=yes",
					"ConnectTimeout=10",
					"ServerAliveInterval=5",
					"ServerAliveCountMax=2",
				},

				----------------------------------------------------------------
				-- TUNNEL CONFIGURATION
				-- Used only when connection.mode = "ssh".
				----------------------------------------------------------------

				tunnel = {
					-- true  = manage a persistent SSH tunnel
					-- false = connect directly over SSH
					enabled = true,

					auto_restart = true,
				},

				tunnel_command = {
					"ssh",
					"-N",
					"-T",
					"-o",
					"ExitOnForwardFailure=yes",
					"-o",
					"ServerAliveInterval=15",
					"-o",
					"ServerAliveCountMax=3",
					"your-tunnel-host",
				},

				----------------------------------------------------------------
				-- TIMEOUTS AND RETRIES
				----------------------------------------------------------------

				connection_timeout = 10,
				health_timeout = 25,
				retry_delay = 3000,
				request_timeout = 90,
				tunnel_restart_delay = 2000,

				----------------------------------------------------------------
				-- EDITING BEHAVIOR
				----------------------------------------------------------------

				change_application = "confirm",
			})

			------------------------------------------------------------------
			-- KEYMAPS
			------------------------------------------------------------------

			vim.keymap.set("v", "<leader>pe", function()
				pi.edit_selection()
			end, { desc = "Pi: edit selection" })

			vim.keymap.set("n", "<leader>pa", function()
				pi.ask()
			end, { desc = "Pi: ask with file context" })

			vim.keymap.set("n", "<leader>pg", function()
				pi.generate()
			end, { desc = "Pi: generate at cursor" })
		end,
	},
}
