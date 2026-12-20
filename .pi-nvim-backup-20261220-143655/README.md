# pi.nvim

A Neovim plugin for working with [Pi Agent](https://github.com/badlogic/pi-mono) over SSH. It brings AI-assisted editing, questions about the current file, text generation, word-level change previews, and persistent SSH tunnel management into Neovim.

The plugin is editor-agnostic: it works with **LazyVim** and regular Neovim configurations.

## Features

- **Pi Agent over SSH** — send prompts to a remote Pi installation without running Pi locally.
- **Connection and health checks** — verify SSH access and confirm that Pi responds with the expected health-check result before sending a request.
- **Persistent SSH tunnel** — keep a plugin-managed tunnel alive for the Neovim session instead of starting a new tunnel for every request.
- **Passive tunnel detection** — detect a tunnel started outside Neovim and reuse it without taking ownership of it.
- **Explicit connection consent** — when no tunnel is found, ask before starting one. Declining leaves the tunnel untouched.
- **Automatic restart** — a plugin-managed tunnel can be restarted if its process exits unexpectedly.
- **Word-level diff preview** — inspect proposed changes with removed words in red strikethrough and added words in green underline.
- **Review before applying** — apply or discard each proposed edit.
- **Statusline support** — show Pi activity and SSH tunnel state in LazyVim/lualine or a native Neovim statusline.
- **Commands** — start, stop, restart, and inspect the tunnel.

## Requirements

- Neovim with `vim.system()` support (Neovim 0.10 or newer recommended).
- `ssh` available on the local machine.
- A working SSH host alias or destination configured in your SSH configuration.
- Pi Agent installed on the remote machine.
- `timeout` available on the remote machine (used to bound Pi health checks and requests).

The plugin does not install Pi Agent or configure SSH credentials for you.

## Installation

### lazy.nvim / LazyVim

Add this plugin specification to your LazyVim plugin configuration, for example `lua/plugins/pi.lua`:

```lua
return {
  {
    "YOUR_GITHUB_USERNAME/pi.nvim",
    dependencies = {},
    config = function()
      require("pi").setup({
        ssh_bin = "ssh",
        ssh_host = "your-ssh-host",
        pi_bin = "pi",
      })
    end,
  },
}
```

Replace `YOUR_GITHUB_USERNAME` with the GitHub account or organization that hosts the repository. Replace `your-ssh-host` with the SSH alias you use to reach the machine running Pi.

### Manual installation

Clone the repository somewhere on your Neovim runtime path, or add it through your preferred plugin manager. Then configure it with `require("pi").setup(...)`.

## Quick start

A complete LazyVim example is available in [`examples/lazy.lua`](examples/lazy.lua).

```lua
local pi = require("pi")

pi.setup({
  ssh_bin = "ssh",
  ssh_host = "your-ssh-host",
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

  -- A string is run through `sh -lc`; a table is executed directly.
  tunnel_command = {
    "ssh",
    "-N",
    "-T",
    "-o", "ExitOnForwardFailure=yes",
    "-o", "ServerAliveInterval=15",
    "-o", "ServerAliveCountMax=3",
    "your-tunnel-host",
  },

  change_application = "confirm",
})

-- Optional mappings. Choose keys that fit your own setup.
vim.keymap.set("v", "<leader>pe", function()
  pi.edit_selection()
end, { desc = "Pi: edit selection" })

vim.keymap.set("n", "<leader>pa", function()
  pi.ask()
end, { desc = "Pi: ask with file context" })

vim.keymap.set("n", "<leader>pg", function()
  pi.generate()
end, { desc = "Pi: generate at cursor" })
```

The plugin does not impose keymaps. Add, change, or remove mappings to suit your workflow.

## Configuration

All options are optional. Values passed to `setup()` are merged with the plugin defaults. The following table describes the available settings.

| Option | Default | Description |
|---|---|---|
| `ssh_bin` | `"ssh"` | Local SSH executable. |
| `ssh_host` | `"YOUR_SSH_HOST"` | SSH host alias or destination used for Pi commands. **Set this to your own host.** |
| `pi_bin` | `"pi"` | Pi executable path on the remote machine. Use an absolute path if Pi is not on the remote `PATH`. |
| `ssh_options` | See below | SSH options passed to remote Pi commands. |
| `connection_timeout` | `10` | SSH connection timeout, in seconds. |
| `health_timeout` | `25` | Maximum duration of the remote Pi health check, in seconds. |
| `retry_delay` | `3000` | Delay in milliseconds used when checking tunnel startup. |
| `request_timeout` | `90` | Maximum duration of a Pi request, in seconds. |
| `tunnel_command` | See below | Command used to start the persistent tunnel. May be a shell command string or an argument array. |
| `change_application` | `"confirm"` | Proposed edits are shown for review before they are applied. |
| `auto_start_tunnel` | `false` | Reserved configuration option; the current connection flow still requires explicit user confirmation. |
| `tunnel_restart_delay` | `2000` | Delay in milliseconds before attempting to restart a failed plugin-managed tunnel. |

### SSH options

Default:

```lua
ssh_options = {
  "BatchMode=yes",
  "ConnectTimeout=10",
  "ServerAliveInterval=5",
  "ServerAliveCountMax=2",
}
```

These options apply to SSH commands used to contact the remote Pi host. `connection_timeout` supplies the connection timeout for those commands; a `ConnectTimeout` entry in `ssh_options` is therefore not added a second time.

You can add options such as `IdentityFile=~/.ssh/id_ed25519` or `Port=2222` if your SSH setup requires them.

### Remote Pi executable

If Pi is installed in a non-standard location, set `pi_bin` to its full remote path:

```lua
pi_bin = "/home/your-user/.pi/agent/bin/pi"
```

If the executable is on the remote machine's `PATH`, `"pi"` is sufficient.

### Tunnel command

The tunnel command is separate from the SSH connection used to run Pi. Configure it to match your own port forwarding or SSH alias.

A command can be provided as a string:

```lua
tunnel_command = "ssh tunnel-llamacpp"
```

Or as an argument array (recommended when you need precise SSH options):

```lua
tunnel_command = {
  "ssh",
  "-N",
  "-T",
  "-o", "ExitOnForwardFailure=yes",
  "-o", "ServerAliveInterval=15",
  "-o", "ServerAliveCountMax=3",
  "your-tunnel-host",
}
```

The array form avoids shell parsing. The plugin starts the tunnel as a Neovim job and keeps it running for the Neovim session.

### Timeouts

Adjust these values for your network and remote hardware:

```lua
connection_timeout = 15, -- SSH connection establishment
health_timeout = 40,     -- remote Pi health check
request_timeout = 180,   -- normal Pi request
retry_delay = 5000,      -- tunnel startup check, milliseconds
tunnel_restart_delay = 3000,
```

`retry_delay` and `tunnel_restart_delay` are in milliseconds. The other timeout values are in seconds.

## Keymaps and public Lua API

The plugin does not create default keymaps. The following methods are available:

| Function | Description |
|---|---|
| `pi.setup(opts)` | Configure the plugin. |
| `pi.edit_selection([instruction], [buf])` | Ask Pi to rewrite the current visual selection. If no instruction is supplied, prompt for one. |
| `pi.ask([question], [buf])` | Ask a question with the current buffer's filename and contents as context. |
| `pi.generate([instruction], [buf])` | Generate text to insert at the current cursor position. |
| `pi.tunnel_start()` | Detect an existing tunnel or start one. |
| `pi.tunnel_stop()` | Stop a plugin-managed tunnel. |
| `pi.tunnel_restart()` | Restart a plugin-managed tunnel. |
| `pi.tunnel_state()` | Return `starting`, `running`, `stopped`, or `error`. |
| `pi.tunnel_statusline()` | Return a compact SSH status string. |
| `pi.statusline()` | Return Pi activity and tunnel status. |

### Suggested mappings

```lua
vim.keymap.set("v", "<leader>pe", function()
  require("pi").edit_selection()
end, { desc = "Pi: edit selection" })

vim.keymap.set("n", "<leader>pa", function()
  require("pi").ask()
end, { desc = "Pi: ask about buffer" })

vim.keymap.set("n", "<leader>pg", function()
  require("pi").generate()
end, { desc = "Pi: generate at cursor" })
```

You can pass an instruction directly:

```lua
require("pi").edit_selection("Make this paragraph more concise.")
require("pi").ask("Explain the main idea and identify possible issues.")
require("pi").generate("Add a Lua helper function that validates this input.")
```

## Tunnel lifecycle

The tunnel lifecycle is intentionally conservative:

1. A Pi request first checks whether the plugin's own tunnel is alive.
2. If it is not, the plugin passively checks the local process list for a matching externally started tunnel.
3. If an external tunnel is found, it is reused. The plugin does not stop, restart, or otherwise manage that external process.
4. If no tunnel is found, the plugin asks whether you want to connect.
5. If you decline, no tunnel is started.
6. A plugin-managed tunnel remains running across requests and is stopped when Neovim exits.
7. If a plugin-managed tunnel exits unexpectedly, the plugin attempts to restart it after `tunnel_restart_delay`.

The plugin's passive detection currently looks for an SSH process whose command contains `tunnel-llamacpp`. If you use a different tunnel alias or command, adjust the matching logic in `lua/pi/init.lua` (`probe_external_tunnel`) to match your process command.

### Tunnel commands

| Command | Action |
|---|---|
| `:PiTunnelStart` | Reuse a detected tunnel or start the configured tunnel. |
| `:PiTunnelStop` | Stop the plugin-managed tunnel. An external tunnel is left alone. |
| `:PiTunnelRestart` | Restart a plugin-managed tunnel. An external tunnel is left alone. |
| `:PiTunnelStatus` | Display the current tunnel state and any recorded error. |

The statusline reports `SSH ON`, `SSH …`, `SSH ERR`, or `SSH OFF`.

## Statusline integration

### LazyVim / lualine

Add the component to the section where you want the status displayed. For example, in your lualine configuration:

```lua
local function pi_status()
  return require("pi").statusline()
end

return {
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}
      table.insert(opts.sections.lualine_x, 1, pi_status)
    end,
  },
}
```

To show only the tunnel state, use:

```lua
local function pi_tunnel_status()
  return require("pi").tunnel_statusline()
end
```

### Native Neovim statusline

Use the function in your existing statusline expression:

```lua
vim.o.statusline = vim.o.statusline .. " %{v:lua.require'pi'.statusline()}"
```

If you already have a carefully configured statusline, append the component where it makes sense rather than replacing the whole setting.

## Diff preview and applying changes

For selection edits and generated text, the plugin opens a preview window with word-level highlighting:

- **Red strikethrough** — removed words.
- **Green underline** — added words.
- **Grey** — unchanged text and context.

Preview controls:

| Key | Action |
|---|---|
| `Enter` or `y` | Apply the proposed edit. |
| `Esc`, `q`, or `n` | Discard the proposed edit. |

The original buffer is not changed until you explicitly apply the proposal. If the selected buffer text changes while Pi is working, the plugin aborts the edit rather than overwriting the newer text.

### Customizing highlight colors

The plugin defines these highlight groups using `default = true`, so an existing user definition is respected. Override them in your colorscheme or configuration:

```lua
vim.api.nvim_set_hl(0, "PiWordDel", {
  fg = "#ff7b72",
  bg = "#4c1d24",
  strikethrough = true,
  bold = true,
})

vim.api.nvim_set_hl(0, "PiWordAdd", {
  fg = "#7ee787",
  bg = "#1b3b24",
  underline = true,
  bold = true,
})

vim.api.nvim_set_hl(0, "PiLegendBar", {
  fg = "#c9d1d9",
  bg = "#1f242c",
})

vim.api.nvim_set_hl(0, "PiContextLine", {
  fg = "#8b949e",
})
```

Change the colors and attributes to match your colorscheme.

## Troubleshooting

- **SSH host unavailable:** Test the host alias directly with `ssh your-ssh-host true`. Check your SSH config, key access, and host availability.
- **Pi health check failed:** Run Pi on the remote machine and verify that `pi_bin` points to an executable. The health check expects Pi to return exactly `PI_OK`.
- **Pi executable not found:** Set `pi_bin` to the full path on the remote machine.
- **Tunnel does not start:** Run the configured `tunnel_command` in a terminal to inspect SSH errors. Check port forwarding and host aliases.
- **Tunnel is reported as off although it exists:** The external process detector currently matches the `tunnel-llamacpp` command text. Update `probe_external_tunnel` if your process uses a different identifying string.
- **Request times out:** Increase `request_timeout`; for slow remote startup, also consider increasing `health_timeout`.
- **No statusline component:** Ensure the plugin is loaded before lualine evaluates the component and that your lualine configuration returns the function, not the result of calling it once.

## Security and privacy notes

- Prompts and buffer contents are sent to the configured remote host through SSH.
- Review the data you send, especially when working with confidential or sensitive files.
- Proposed buffer edits are displayed for approval before being applied.
- The plugin does not store prompts or responses in a plugin-managed history.
- Use SSH keys and host verification according to your own security requirements. Do not disable host-key checking as a workaround for connection problems.

## Contributing

Issues and pull requests are welcome. Please include your Neovim version, relevant configuration (with secrets removed), and any error messages when reporting a problem.

## License

MIT. See [`LICENSE`](LICENSE).
