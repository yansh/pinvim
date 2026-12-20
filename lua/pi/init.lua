local M = {}

local config = {
	-- "local": run Pi on this machine.
	-- "ssh": run Pi on the configured SSH host.
	connection = {
		mode = "ssh",
	},

	-- Used only when connection.mode == "ssh".
	tunnel = {
		enabled = true,
	},
	ssh_bin = "ssh",
	ssh_host = "YOUR_SSH_HOST",
	pi_bin = "pi",
	ssh_options = {
		"BatchMode=yes",
		"ConnectTimeout=10",
		"ServerAliveInterval=5",
		"ServerAliveCountMax=2",
	},
	connection_timeout = 10,
	health_timeout = 25,
	retry_delay = 3000,
	request_timeout = 90,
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
		"tunnel-llamacpp",
	},
	-- "confirm": open word-diff preview window before applying edits/insertions.
	-- "direct": apply edits/insertions immediately without confirmation prompt.
	change_application = "confirm",
	auto_start_tunnel = false,
	tunnel_restart_delay = 2000,
}

local busy = false
local pi_state = "idle" -- idle | connecting | working
local diff_ns = vim.api.nvim_create_namespace("pi_word_diff")
local start_tunnel

local spinner_frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local spinner_idx = 1
local spinner_timer = nil
local request_started_at = nil
local indicator_buf = nil
local indicator_win = nil

local tunnel = {
	job = nil,
	state = "stopped",
	error = nil,
	external_alive = false,
	last_probe = 0,
	auto_restart = true,
	session_exiting = false,
}

local function notify(msg, level)
	vim.notify(msg, level or vim.log.levels.INFO, { title = "Pi" })
end

local function valid_buf(buf)
	return buf and vim.api.nvim_buf_is_valid(buf)
end

local function valid_win(win)
	return win and vim.api.nvim_win_is_valid(win)
end

local function trim(s)
	return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function close_timer(timer)
	if timer and not timer:is_closing() then
		timer:stop()
		timer:close()
	end
end

local function local_mode()
	return config.connection and config.connection.mode == "local"
end

local function tunnel_enabled()
	return not local_mode()
		and config.connection
		and config.connection.mode == "ssh"
		and config.tunnel
		and config.tunnel.enabled ~= false
end

local function tunnel_match_pattern()
	if type(config.tunnel_command) == "table" and #config.tunnel_command > 0 then
		local last = tostring(config.tunnel_command[#config.tunnel_command])
		if last ~= "" and not last:match("^%-") then
			return vim.pesc(last)
		end
	elseif type(config.tunnel_command) == "string" then
		local words = {}
		for w in config.tunnel_command:gmatch("%S+") do
			words[#words + 1] = w
		end
		if #words > 0 and not words[#words]:match("^%-") then
			return vim.pesc(words[#words])
		end
	end
	return "tunnel%-llamacpp"
end

local function format_elapsed()
	if not request_started_at then
		return ""
	end
	local secs = math.floor((vim.uv.now() - request_started_at) / 1000)
	return string.format(" (%ds)", math.max(0, secs))
end

local function redraw_status()
	pcall(vim.cmd, "redrawstatus")
end

local function update_floating_indicator()
	if pi_state == "idle" then
		if valid_win(indicator_win) then
			pcall(vim.api.nvim_win_close, indicator_win, true)
		end
		indicator_win = nil
		indicator_buf = nil
		return
	end

	local frame = spinner_frames[spinner_idx]
	local label = pi_state == "connecting" and "Connecting to Pi" or "Pi is working"
	local text = string.format(" %s %s%s ", frame, label, format_elapsed())

	if not valid_buf(indicator_buf) then
		indicator_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[indicator_buf].buftype = "nofile"
		vim.bo[indicator_buf].bufhidden = "wipe"
	end

	vim.bo[indicator_buf].modifiable = true
	vim.api.nvim_buf_set_lines(indicator_buf, 0, -1, false, { text })
	vim.bo[indicator_buf].modifiable = false

	local width = math.max(18, vim.fn.strdisplaywidth(text))
	local opts = {
		relative = "editor",
		width = width,
		height = 1,
		row = 0,
		col = math.max(0, vim.o.columns - width - 1),
		focusable = false,
		style = "minimal",
		border = "rounded",
		zindex = 45,
	}

	if not valid_win(indicator_win) then
		indicator_win = vim.api.nvim_open_win(indicator_buf, false, opts)
		vim.wo[indicator_win].winblend = 15
	else
		pcall(vim.api.nvim_win_set_config, indicator_win, opts)
	end
end

local function start_wait_indicator()
	request_started_at = vim.uv.now()
	spinner_idx = 1
	close_timer(spinner_timer)
	spinner_timer = vim.uv.new_timer()
	spinner_timer:start(
		0,
		120,
		vim.schedule_wrap(function()
			if pi_state == "idle" then
				return
			end
			spinner_idx = (spinner_idx % #spinner_frames) + 1
			update_floating_indicator()
			redraw_status()
		end)
	)
end

local function stop_wait_indicator()
	close_timer(spinner_timer)
	spinner_timer = nil
	request_started_at = nil
	update_floating_indicator()
	redraw_status()
end

-- Execute a local command with a timeout. The callback receives the same
-- result shape as vim.system: { code, stdout, stderr }.
local function run_local(argv, timeout_seconds, cb)
	local finished = false
	local timer
	local process

	local function finish(result)
		if finished then
			return
		end
		finished = true
		close_timer(timer)
		cb(result)
	end

	local ok, result = pcall(vim.system, argv, { text = true }, function(res)
		finish(res)
	end)

	if not ok then
		finish({
			code = 127,
			stdout = "",
			stderr = tostring(result),
		})
		return
	end

	process = result
	timer = vim.uv.new_timer()

	timer:start(
		math.max(1, tonumber(timeout_seconds) or 90) * 1000,
		0,
		vim.schedule_wrap(function()
			if finished then
				return
			end

			if process then
				pcall(function()
					process:kill(15)
				end)
			end

			finish({
				code = 124,
				stdout = "",
				stderr = "Local Pi command timed out.",
			})
		end)
	)
end

local function setup_highlights()
	vim.api.nvim_set_hl(0, "PiWordDel", {
		default = true,
		fg = "#ff7b72",
		bg = "#4c1d24",
		strikethrough = true,
		bold = true,
	})
	vim.api.nvim_set_hl(0, "PiWordAdd", {
		default = true,
		fg = "#7ee787",
		bg = "#1b3b24",
		underline = true,
		bold = true,
	})
	vim.api.nvim_set_hl(0, "PiLegendBar", {
		default = true,
		fg = "#c9d1d9",
		bg = "#1f242c",
	})
	vim.api.nvim_set_hl(0, "PiContextLine", {
		default = true,
		fg = "#8b949e",
	})
end

function M.setup(opts)
	opts = opts or {}
	config = vim.tbl_deep_extend("force", config, opts)

	if config.connection.mode == "local" and opts.pi_bin == nil then
		config.pi_bin = "pi"
	end

	tunnel.auto_restart = config.connection.mode == "ssh" and config.tunnel.enabled ~= false

	setup_highlights()
	return M
end

local function ssh_cmd(remote_command)
	local cmd = { config.ssh_bin, "-n", "-T", "-o", "ConnectTimeout=" .. tostring(config.connection_timeout) }
	for _, opt in ipairs(config.ssh_options or {}) do
		if not tostring(opt):match("^ConnectTimeout=") then
			vim.list_extend(cmd, { "-o", tostring(opt) })
		end
	end
	vim.list_extend(cmd, { config.ssh_host, remote_command })
	return cmd
end

local function verify_ssh(cb)
	vim.system(ssh_cmd("true"), { text = true }, function(res)
		vim.schedule(function()
			local ok = res.code == 0
			tunnel.last_probe = vim.uv.now()
			redraw_status()
			if cb then
				cb(
					ok,
					ok and nil or (trim(res.stderr) ~= "" and trim(res.stderr) or ("SSH exit " .. tostring(res.code)))
				)
			end
		end)
	end)
end

local function tunnel_alive()
	if tunnel.job == nil then
		return false
	end
	local ok, res = pcall(vim.fn.jobwait, { tunnel.job }, 0)
	return ok and res ~= nil and res[1] == -1
end

-- Detect a tunnel started outside this Neovim instance. This is deliberately
-- passive: it inspects the local process table and never starts/stops SSH.
local function probe_external_tunnel(cb)
	if tunnel_alive() then
		tunnel.external_alive = false
		tunnel.state = "running"
		redraw_status()
		cb(true, "managed")
		return
	end

	local pat = tunnel_match_pattern()
	vim.system({ "ps", "-axo", "pid=,command=" }, { text = true }, function(res)
		vim.schedule(function()
			local found = false
			if res.code == 0 then
				for line in (res.stdout or ""):gmatch("[^\r\n]+") do
					local pid, command = line:match("^%s*(%d+)%s+(.+)$")
					if
						pid
						and command
						and (command:match("^ssh[%s]") or command:match("/ssh[%s]"))
						and command:find(pat)
					then
						found = true
						break
					end
				end
			end

			tunnel.external_alive = found
			if found then
				tunnel.state = "running"
				tunnel.error = nil
			elseif not tunnel_alive() and tunnel.state ~= "starting" and tunnel.state ~= "failed" then
				tunnel.state = "stopped"
			end
			tunnel.last_probe = vim.uv.now()
			redraw_status()
			cb(found, found and "external" or nil)
		end)
	end)
end

local function tunnel_argv()
	if type(config.tunnel_command) == "table" then
		return vim.deepcopy(config.tunnel_command)
	end
	return { "sh", "-lc", tostring(config.tunnel_command or "") }
end

local function stop_tunnel(silent)
	local job = tunnel.job
	tunnel.job = nil
	tunnel.state = tunnel.external_alive and "running" or "stopped"
	redraw_status()
	if job then
		pcall(vim.fn.jobstop, job)
	end
	if not silent then
		notify("Tunnel stopped.")
	end
end

start_tunnel = function(cb, force)
	if not tunnel_enabled() then
		local err = "SSH tunnel is disabled for the selected connection mode."
		if cb then
			cb(false, err)
		end
		return
	end

	-- Idempotent: reuse the existing session-owned SSH process. In particular,
	-- Pi requests must never spawn a second tunnel when this one is alive.
	if tunnel_alive() and not force then
		if tunnel.state ~= "starting" then
			tunnel.state = "running"
		end
		redraw_status()
		if cb then
			cb(true)
		end
		return
	end

	if tunnel.job then
		stop_tunnel(true)
	end

	local argv = tunnel_argv()
	if #argv == 0 or (type(config.tunnel_command) == "string" and trim(config.tunnel_command) == "") then
		tunnel.state = "failed"
		tunnel.error = "No tunnel_command configured."
		redraw_status()
		if cb then
			cb(false, tunnel.error)
		end
		return
	end

	tunnel.state = "starting"
	tunnel.error = nil
	redraw_status()

	local stderr = {}
	local job = vim.fn.jobstart(argv, {
		stderr_buffered = true,
		on_stderr = function(_, data)
			for _, line in ipairs(data or {}) do
				if line ~= "" then
					stderr[#stderr + 1] = line
				end
			end
		end,
		on_exit = function(id, code)
			vim.schedule(function()
				if tunnel.job == id then
					tunnel.job = nil
					tunnel.external_alive = false
					tunnel.state = code == 0 and "stopped" or "failed"
					if code ~= 0 then
						tunnel.error = table.concat(stderr, "\n")
						if tunnel.error == "" then
							tunnel.error = "Tunnel exited with code " .. tostring(code)
						end
						notify(
							"Tunnel exited: " .. tunnel.error .. ". Restarting automatically...",
							vim.log.levels.WARN
						)
					end
					redraw_status()
					if tunnel.auto_restart and tunnel_enabled() and not tunnel.session_exiting then
						vim.defer_fn(function()
							if tunnel.auto_restart and not tunnel.session_exiting and tunnel.job == nil then
								start_tunnel(function(ok, err)
									if not ok and not tunnel.session_exiting then
										notify("Tunnel restart failed: " .. tostring(err), vim.log.levels.ERROR)
									end
								end, true)
							end
						end, math.max(500, tonumber(config.tunnel_restart_delay) or 2000))
					end
				end
			end)
		end,
	})

	if type(job) ~= "number" or job <= 0 then
		tunnel.state = "failed"
		tunnel.error = "jobstart failed: " .. tostring(job)
		redraw_status()
		if cb then
			cb(false, tunnel.error)
		end
		return
	end

	tunnel.job = job
	local timer = vim.uv.new_timer()
	timer:start(
		math.max(200, tonumber(config.retry_delay) or 3000),
		0,
		vim.schedule_wrap(function()
			close_timer(timer)
			if tunnel.job ~= job or not tunnel_alive() then
				if cb then
					cb(false, tunnel.error or "Tunnel exited during startup.")
				end
				return
			end
			if tunnel_alive() then
				tunnel.state = "running"
				tunnel.error = nil
				redraw_status()
				if cb then
					cb(true)
				end
			else
				tunnel.state = "failed"
				tunnel.error = tunnel.error or "SSH tunnel process exited during startup."
				redraw_status()
				if cb then
					cb(false, tunnel.error)
				end
			end
		end)
	)
end

function M.tunnel_start()
	if not tunnel_enabled() then
		return notify("Tunnel management is unavailable in the selected mode.", vim.log.levels.WARN)
	end
	tunnel.auto_restart = true
	probe_external_tunnel(function(found)
		if found then
			notify("Pi SSH tunnel is already running; reusing it.")
			return
		end
		start_tunnel(function(ok, err)
			notify(
				ok and "Tunnel running." or ("Tunnel start failed: " .. tostring(err)),
				ok and vim.log.levels.INFO or vim.log.levels.ERROR
			)
		end)
	end)
end

function M.tunnel_stop()
	if not tunnel_enabled() then
		return notify("No managed tunnel is enabled in the selected mode.", vim.log.levels.WARN)
	end
	tunnel.auto_restart = false
	if tunnel.job == nil and tunnel.external_alive then
		notify("The detected tunnel is externally managed; Neovim will not stop it.", vim.log.levels.WARN)
		return
	end
	stop_tunnel(false)
end

function M.tunnel_restart()
	if not tunnel_enabled() then
		return notify("Tunnel management is unavailable in the selected mode.", vim.log.levels.WARN)
	end
	probe_external_tunnel(function(found)
		if found and tunnel.job == nil then
			notify(
				"The detected tunnel is externally managed; restart it from the terminal that started it.",
				vim.log.levels.WARN
			)
			return
		end

		tunnel.auto_restart = true
		stop_tunnel(true)
		start_tunnel(function(ok, err)
			notify(
				ok and "Tunnel restarted." or ("Tunnel restart failed: " .. tostring(err)),
				ok and vim.log.levels.INFO or vim.log.levels.ERROR
			)
		end, true)
	end)
end

function M.statusline()
	if pi_state == "connecting" or pi_state == "working" then
		local frame = spinner_frames[spinner_idx]
		local verb = pi_state == "working" and "WORKING" or "CONNECTING"
		return string.format("Pi: %s %s%s | %s", frame, verb, format_elapsed(), M.tunnel_statusline())
	end
	return "Pi: IDLE | " .. M.tunnel_statusline()
end

function M.tunnel_state()
	if local_mode() then
		return "disabled"
	end
	if not tunnel_enabled() then
		return "disabled"
	end
	if tunnel.state == "starting" then
		return "starting"
	end
	if tunnel.state == "failed" then
		return "error"
	end
	if tunnel_alive() or tunnel.external_alive then
		return "running"
	end
	return "stopped"
end

function M.tunnel_statusline()
	if local_mode() then
		return "LOCAL"
	end
	if not tunnel_enabled() then
		return "SSH DIRECT"
	end

	local state = M.tunnel_state()
	if state == "running" then
		return "󰣀 SSH ON"
	elseif state == "starting" then
		return "󰣀 SSH …"
	elseif state == "error" then
		return "󰣀 SSH ERR"
	end
	return "󰣀 SSH OFF"
end

local function pi_health_check(cb)
	local secs = math.max(5, tonumber(config.health_timeout) or 25)

	local function check_result(res)
		vim.schedule(function()
			local ok = res.code == 0 and trim(res.stdout) == "PI_OK"
			local err = trim(res.stderr)
			if not ok and err == "" then
				err = trim(res.stdout)
			end
			if not ok and err == "" then
				err = "Pi health check failed (exit " .. tostring(res.code) .. ")"
			end
			cb(ok, err)
		end)
	end

	if local_mode() then
		run_local({
			config.pi_bin,
			"--print",
			"--no-session",
			"Reply exactly PI_OK",
		}, secs, check_result)
		return
	end

	local pi_q = vim.fn.shellescape(config.pi_bin)
	local health_cmd = string.format(
		"test -x %s && timeout %ds %s --print --no-session %s </dev/null",
		pi_q,
		secs,
		pi_q,
		vim.fn.shellescape("Reply exactly PI_OK")
	)

	vim.system(ssh_cmd(health_cmd), { text = true }, check_result)
end

local function ensure_ready(cb)
	-- Local execution does not require SSH or a tunnel.
	if local_mode() then
		pi_health_check(function(ok, err)
			cb(ok, ok and nil or ("Local Pi health check failed: " .. tostring(err)))
		end)
		return
	end

	-- SSH without a tunnel: verify SSH and Pi directly.
	if not tunnel_enabled() then
		verify_ssh(function(ssh_ok, ssh_err)
			if not ssh_ok then
				cb(false, "SSH host unavailable: " .. tostring(ssh_err))
				return
			end
			pi_health_check(function(ok, err)
				cb(ok, ok and nil or ("Pi health check failed: " .. tostring(err)))
			end)
		end)
		return
	end

	local function check_ssh_and_health()
		verify_ssh(function(ssh_ok, ssh_err)
			if not ssh_ok then
				cb(false, "SSH host unavailable: " .. tostring(ssh_err) .. " (the existing tunnel was left untouched)")
				return
			end

			pi_health_check(function(ok, err)
				if ok then
					cb(true)
				else
					cb(false, "Pi health check failed (persistent tunnel left running): " .. tostring(err))
				end
			end)
		end)
	end

	-- First reuse a session-owned tunnel; otherwise passively inspect the
	-- process table for a tunnel started outside Neovim. Prompt only if neither
	-- exists. The external process is never managed, killed, or auto-restarted.
	if tunnel_alive() then
		tunnel.state = "running"
		tunnel.external_alive = false
		redraw_status()
		check_ssh_and_health()
		return
	end

	if tunnel.state == "starting" then
		cb(false, "The Pi SSH tunnel is already starting. Please try again when the statusline shows SSH ON.")
		return
	end

	probe_external_tunnel(function(found)
		if found then
			check_ssh_and_health()
			return
		end

		-- Connecting is an explicit user decision. A declined prompt leaves the
		-- tunnel stopped and does not change the user's session preferences.
		vim.ui.select({ "Connect to the Pi SSH tunnel", "Cancel" }, {
			prompt = "Pi SSH tunnel is not connected. Connect now?",
			format_item = function(item)
				return item
			end,
		}, function(choice)
			if choice ~= "Connect to the Pi SSH tunnel" then
				cb(false, "Tunnel connection cancelled; no SSH tunnel was started.")
				return
			end

			tunnel.auto_restart = true
			start_tunnel(function(started, start_err)
				if not started then
					cb(false, "SSH tunnel connection failed: " .. tostring(start_err))
					return
				end
				check_ssh_and_health()
			end)
		end)
	end)
end

local function run_pi_command(prompt, timeout_seconds, cb)
	if local_mode() then
		run_local({
			config.pi_bin,
			"--print",
			"--no-session",
			prompt,
		}, timeout_seconds, cb)
		return
	end

	local remote_cmd = string.format(
		"timeout %ds %s --print --no-session %s </dev/null",
		timeout_seconds,
		vim.fn.shellescape(config.pi_bin),
		vim.fn.shellescape(prompt)
	)

	vim.system(ssh_cmd(remote_cmd), { text = true }, cb)
end

local function run_pi(prompt, buf, cb)
	if busy then
		return notify("Pi is already working" .. format_elapsed() .. " — please wait.", vim.log.levels.WARN)
	end
	if not valid_buf(buf) then
		return
	end

	busy = true
	pi_state = "connecting"
	local was_mod = vim.bo[buf].modifiable
	vim.bo[buf].modifiable = false
	start_wait_indicator()

	local finished = false
	local function finish()
		if finished then
			return
		end
		finished = true
		busy = false
		pi_state = "idle"
		if valid_buf(buf) then
			vim.bo[buf].modifiable = was_mod
		end
		stop_wait_indicator()
	end

	ensure_ready(function(ready, err)
		if not ready then
			finish()
			return notify(tostring(err), vim.log.levels.ERROR)
		end
		if not valid_buf(buf) then
			finish()
			return
		end

		pi_state = "working"
		update_floating_indicator()
		redraw_status()
		local secs = tonumber(config.request_timeout) or 90
		run_pi_command(prompt, secs, function(res)
			vim.schedule(function()
				finish()
				if res.code ~= 0 then
					local msg = res.code == 124 and ("Pi timed out after " .. tostring(secs) .. "s.")
						or trim(res.stderr)
					return notify(msg ~= "" and msg or ("Pi exit " .. tostring(res.code)), vim.log.levels.ERROR)
				end
				local out = trim(res.stdout)
				if out == "" then
					return notify("Pi returned empty output.", vim.log.levels.ERROR)
				end
				if valid_buf(buf) then
					cb(out)
				end
			end)
		end)
	end)
end

-- Tokenize a line into alternating whitespace and non-whitespace runs.
-- Keeping whitespace as its own token preserves the exact spacing in the preview.
local function tokenize_words(line)
	local tokens = {}
	local pos = 1
	while pos <= #line do
		local rest = line:sub(pos)
		local token = rest:match("^%s+") or rest:match("^%S+%s*")
		if not token or token == "" then
			break
		end
		tokens[#tokens + 1] = token
		pos = pos + #token
	end
	return tokens
end

local function word_diff_line(old_line, new_line)
	local old_tokens = tokenize_words(old_line)
	local new_tokens = tokenize_words(new_line)
	local n, m = #old_tokens, #new_tokens
	local operations = {}
	local function token_key(token)
		if token:match("^%s+$") then
			return "\0WHITESPACE"
		end
		return (token:gsub("%s+$", ""))
	end

	if n * m <= 200000 then
		local dp = {}
		for i = n + 1, 1, -1 do
			dp[i] = {}
			for j = m + 1, 1, -1 do
				if i == n + 1 or j == m + 1 then
					dp[i][j] = 0
				elseif token_key(old_tokens[i]) == token_key(new_tokens[j]) then
					dp[i][j] = 1 + dp[i + 1][j + 1]
				else
					dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1])
				end
			end
		end

		local i, j = 1, 1
		while i <= n or j <= m do
			if i <= n and j <= m and token_key(old_tokens[i]) == token_key(new_tokens[j]) then
				operations[#operations + 1] = { token = new_tokens[j], kind = "context" }
				i, j = i + 1, j + 1
			elseif i <= n and (j > m or dp[i + 1][j] >= dp[i][j + 1]) then
				operations[#operations + 1] = { token = old_tokens[i], kind = "delete" }
				i = i + 1
			else
				operations[#operations + 1] = { token = new_tokens[j], kind = "add" }
				j = j + 1
			end
		end
	else
		local prefix = 0
		while prefix < n and prefix < m and token_key(old_tokens[prefix + 1]) == token_key(new_tokens[prefix + 1]) do
			prefix = prefix + 1
		end
		local suffix = 0
		while
			suffix < n - prefix
			and suffix < m - prefix
			and token_key(old_tokens[n - suffix]) == token_key(new_tokens[m - suffix])
		do
			suffix = suffix + 1
		end
		for i = 1, prefix do
			operations[#operations + 1] = { token = new_tokens[i], kind = "context" }
		end
		for i = prefix + 1, n - suffix do
			operations[#operations + 1] = { token = old_tokens[i], kind = "delete" }
		end
		for j = prefix + 1, m - suffix do
			operations[#operations + 1] = { token = new_tokens[j], kind = "add" }
		end
		for i = m - suffix + 1, m do
			operations[#operations + 1] = { token = new_tokens[i], kind = "context" }
		end
	end

	local out, marks, col = {}, {}, 0
	local pending_deleted_space = ""

	local function append(text, hl)
		if text == "" then
			return
		end
		local start_col = col
		out[#out + 1] = text
		col = col + #text
		local previous = marks[#marks]
		if previous and previous.hl == hl and previous.col_e == start_col then
			previous.col_e = col
		else
			marks[#marks + 1] = {
				col_s = start_col,
				col_e = col,
				hl = hl,
			}
		end
	end

	local function flush_deleted_space()
		if pending_deleted_space ~= "" then
			append(pending_deleted_space, "PiContextLine")
			pending_deleted_space = ""
		end
	end

	for _, operation in ipairs(operations) do
		local token = operation.token
		if operation.kind == "delete" or operation.kind == "add" then
			local word = token:gsub("%s+$", "")
			local trailing_space = token:sub(#word + 1)
			if word == "" then
				flush_deleted_space()
				append(token, "PiContextLine")
			elseif operation.kind == "delete" then
				flush_deleted_space()
				append(word, "PiWordDel")
				pending_deleted_space = trailing_space
			else
				flush_deleted_space()
				append(word, "PiWordAdd")
				append(trailing_space, "PiContextLine")
			end
		else
			flush_deleted_space()
			append(token, "PiContextLine")
		end
	end
	flush_deleted_space()

	return table.concat(out), marks
end

local function compute_word_diff(old_text, new_text, cb)
	local old_lines = vim.split(old_text, "\n", { plain = true })
	local new_lines = vim.split(new_text, "\n", { plain = true })
	local lines, marks = {}, {}
	local count = math.max(#old_lines, #new_lines)

	for row = 1, count do
		local old_line, new_line = old_lines[row], new_lines[row]
		local rendered, row_marks

		if old_line ~= nil and new_line ~= nil then
			rendered, row_marks = word_diff_line(old_line, new_line)
		elseif old_line ~= nil then
			rendered, row_marks = word_diff_line(old_line, "")
		else
			rendered, row_marks = word_diff_line("", new_line)
		end

		lines[#lines + 1] = rendered
		for _, mark in ipairs(row_marks) do
			marks[#marks + 1] = {
				row = row - 1,
				col_s = mark.col_s,
				col_e = mark.col_e,
				hl = mark.hl,
			}
		end
	end

	if #lines == 0 then
		lines = { "" }
	end
	cb(lines, nil, marks)
end

local function open_confirm_diff(buf, apply_fn, old_text, new_text)
	setup_highlights()
	compute_word_diff(old_text, new_text, function(diff_lines, err, diff_marks)
		if err then
			return notify("Diff error: " .. err, vim.log.levels.ERROR)
		end

		local legend_lines = {
			" LEGEND:  [Red strikethrough = Removed]   [Green underline = Added]   [Grey = Unchanged] ",
			" KEYS:    <Enter> / y = Apply edit      |      <Esc> / q / n = Discard                ",
			string.rep("─", 78),
		}

		local all_lines = {}
		vim.list_extend(all_lines, legend_lines)
		vim.list_extend(all_lines, diff_lines)

		local pbuf = vim.api.nvim_create_buf(false, true)
		vim.bo[pbuf].buftype = "nofile"
		vim.bo[pbuf].bufhidden = "wipe"
		vim.api.nvim_buf_set_lines(pbuf, 0, -1, false, all_lines)
		vim.api.nvim_buf_clear_namespace(pbuf, diff_ns, 0, -1)

		vim.api.nvim_buf_set_extmark(pbuf, diff_ns, 0, 0, { line_hl_group = "PiLegendBar" })
		vim.api.nvim_buf_set_extmark(pbuf, diff_ns, 1, 0, { line_hl_group = "PiLegendBar" })

		local offset = #legend_lines
		for _, m in ipairs(diff_marks or {}) do
			pcall(vim.api.nvim_buf_set_extmark, pbuf, diff_ns, offset + m.row, m.col_s, {
				end_col = m.col_e,
				hl_group = m.hl,
			})
		end
		vim.bo[pbuf].modifiable = false

		local w = math.min(104, math.max(54, vim.o.columns - 8))
		local h = math.min(math.max(12, math.floor(vim.o.lines * 0.75)), math.max(8, vim.o.lines - 4))
		local win = vim.api.nvim_open_win(pbuf, true, {
			relative = "editor",
			width = w,
			height = h,
			row = math.max(0, math.floor((vim.o.lines - h) / 2)),
			col = math.max(0, math.floor((vim.o.columns - w) / 2)),
			style = "minimal",
			border = "rounded",
			title = " Pi Proposed Edit (Word Diff) ",
			title_pos = "center",
			footer = " y/<CR>: Apply  •  q/<Esc>/n: Discard ",
			footer_pos = "right",
		})
		vim.wo[win].wrap = true
		vim.wo[win].linebreak = true

		local done = false
		local function close()
			if done then
				return
			end
			done = true
			if valid_win(win) then
				pcall(vim.api.nvim_win_close, win, true)
			end
		end

		local kopts = { buffer = pbuf, silent = true, nowait = true }
		for _, key in ipairs({ "<CR>", "y" }) do
			vim.keymap.set("n", key, function()
				close()
				if valid_buf(buf) then
					apply_fn(new_text)
				end
			end, kopts)
		end
		for _, key in ipairs({ "<Esc>", "q", "n" }) do
			vim.keymap.set("n", key, function()
				close()
				notify("Edit discarded.")
			end, kopts)
		end
	end)
end

local function apply_change(buf, apply_fn, old_text, new_text, done_msg)
	if config.change_application == "direct" then
		if valid_buf(buf) then
			apply_fn(new_text)
			notify(done_msg)
		end
		return
	end

	open_confirm_diff(buf, function(final_text)
		if valid_buf(buf) then
			apply_fn(final_text)
			notify(done_msg)
		end
	end, old_text, new_text)
end

local function extract_code_or_text(raw)
	local fenced = raw:match("^```[%w_-]*%s*\n(.-)\n```%s*$")
	return fenced or raw
end

local function get_visual_range(buf)
	local mode = vim.fn.mode()
	local start_line, end_line

	if mode == "v" or mode == "V" or mode == "\22" then
		local v_line = vim.fn.line("v")
		local cur_line = vim.fn.line(".")
		start_line = math.min(v_line, cur_line)
		end_line = math.max(v_line, cur_line)
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
	else
		local s_pos = vim.api.nvim_buf_get_mark(buf, "<")
		local e_pos = vim.api.nvim_buf_get_mark(buf, ">")
		start_line = math.max(1, s_pos[1])
		end_line = math.min(vim.api.nvim_buf_line_count(buf), e_pos[1])
		if end_line < start_line then
			start_line, end_line = end_line, start_line
		end
	end

	if start_line < 1 or end_line < 1 then
		return 0, 0, ""
	end

	local orig_lines = vim.api.nvim_buf_get_lines(buf, start_line - 1, end_line, false)
	return start_line - 1, end_line, table.concat(orig_lines, "\n")
end

function M.edit_selection(instruction, buf)
	buf = buf or vim.api.nvim_get_current_buf()
	if not valid_buf(buf) then
		return
	end

	local s_row, e_row, orig_text = get_visual_range(buf)
	if trim(orig_text) == "" then
		return notify("Selection is empty.", vim.log.levels.WARN)
	end

	local function send(prompt_text)
		local full_prompt = table.concat({
			prompt_text,
			"",
			"Return ONLY the updated replacement text. Do not include markdown fences or commentary.",
			"",
			"Original text:",
			orig_text,
		}, "\n")

		run_pi(full_prompt, buf, function(raw)
			local updated = extract_code_or_text(raw)
			local current_slice = table.concat(vim.api.nvim_buf_get_lines(buf, s_row, e_row, false), "\n")
			if current_slice ~= orig_text then
				return notify("Buffer changed during request; edit aborted.", vim.log.levels.WARN)
			end
			apply_change(buf, function(final_text)
				vim.api.nvim_buf_set_lines(buf, s_row, e_row, false, vim.split(final_text, "\n", { plain = true }))
			end, orig_text, updated, "Edit applied.")
		end)
	end

	if instruction and trim(instruction) ~= "" then
		send(instruction)
	else
		vim.ui.input({ prompt = "Pi edit instruction: " }, function(input)
			if input and trim(input) ~= "" then
				send(input)
			end
		end)
	end
end

function M.ask(question, buf)
	buf = buf or vim.api.nvim_get_current_buf()
	if not valid_buf(buf) then
		return
	end

	local function send(q)
		local content = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
		local fname = vim.api.nvim_buf_get_name(buf)
		local prompt = table.concat({
			q,
			fname ~= "" and ("File: " .. fname) or "",
			"",
			content,
		}, "\n")

		run_pi(prompt, buf, function(answer)
			local abuf = vim.api.nvim_create_buf(false, true)
			vim.bo[abuf].buftype = "nofile"
			vim.bo[abuf].bufhidden = "wipe"
			vim.bo[abuf].filetype = "markdown"
			vim.api.nvim_buf_set_lines(abuf, 0, -1, false, vim.split(answer, "\n", { plain = true }))
			vim.bo[abuf].modifiable = false
			local win = vim.api.nvim_open_win(abuf, true, {
				split = "below",
				height = math.max(8, math.floor(vim.o.lines * 0.35)),
			})
			vim.wo[win].wrap = true
			vim.wo[win].linebreak = true
			vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = abuf, silent = true })
		end)
	end

	if question and trim(question) ~= "" then
		send(question)
	else
		vim.ui.input({ prompt = "Pi ask: " }, function(input)
			if input and trim(input) ~= "" then
				send(input)
			end
		end)
	end
end

function M.generate(instruction, buf)
	buf = buf or vim.api.nvim_get_current_buf()
	if not valid_buf(buf) then
		return
	end

	local row = vim.api.nvim_win_get_cursor(0)[1]
	local function send(instr)
		local prompt = table.concat({
			instr,
			"",
			"Return ONLY the text to insert at the cursor. Do not include markdown fences or commentary.",
		}, "\n")

		run_pi(prompt, buf, function(generated)
			local clean = extract_code_or_text(generated)
			apply_change(buf, function(final_text)
				vim.api.nvim_buf_set_lines(buf, row, row, false, vim.split(final_text, "\n", { plain = true }))
			end, "", clean, "Generated text inserted.")
		end)
	end

	if instruction and trim(instruction) ~= "" then
		send(instruction)
	else
		vim.ui.input({ prompt = "Pi generate at cursor: " }, function(input)
			if input and trim(input) ~= "" then
				send(input)
			end
		end)
	end
end

-- Session-scoped tunnel lifecycle. The tunnel is started only after explicit
-- user confirmation and then remains alive until stopped or Neovim exits.
if not vim.g.loaded_pi_tunnel_lifecycle then
	vim.g.loaded_pi_tunnel_lifecycle = true

	pcall(vim.api.nvim_create_user_command, "PiTunnelStart", function()
		M.tunnel_start()
	end, { desc = "Start the persistent Pi SSH tunnel" })

	pcall(vim.api.nvim_create_user_command, "PiTunnelStop", function()
		M.tunnel_stop()
	end, { desc = "Stop the Pi SSH tunnel" })

	pcall(vim.api.nvim_create_user_command, "PiTunnelRestart", function()
		M.tunnel_restart()
	end, { desc = "Restart the persistent Pi SSH tunnel" })

	pcall(vim.api.nvim_create_user_command, "PiTunnelStatus", function()
		local state = M.tunnel_state()
		local detail = tunnel.error and (" — " .. tunnel.error) or ""
		notify(
			"SSH tunnel: " .. state:upper() .. detail,
			state == "error" and vim.log.levels.ERROR or vim.log.levels.INFO
		)
	end, { desc = "Show Pi SSH tunnel status" })

	pcall(vim.api.nvim_create_user_command, "PiStatus", function()
		local mode = local_mode() and "local" or (tunnel_enabled() and "ssh+tunnel" or "ssh-direct")
		local msg = string.format(
			"Mode: %s | Pi: %s | Tunnel: %s%s",
			mode,
			pi_state:upper(),
			M.tunnel_state():upper(),
			tunnel.error and (" (" .. tunnel.error .. ")") or ""
		)
		notify(msg, M.tunnel_state() == "error" and vim.log.levels.WARN or vim.log.levels.INFO)
	end, { desc = "Show overall Pi connection and tunnel status" })

	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("PiTunnelLifecycle", { clear = true }),
		once = true,
		callback = function()
			tunnel.session_exiting = true
			tunnel.auto_restart = false
			stop_tunnel(true)
			stop_wait_indicator()
		end,
	})
end

-- No automatic connection on module load. The first Pi request asks
-- for confirmation if the persistent tunnel is not connected.
return M
