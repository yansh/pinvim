<img src="pinvim-logo.jpeg" alt="Profile"
     width="200"
     style="border-radius: 15px;">

A Neovim plugin for working with the Pi Coding Agent from Neovim.

Features include:

- Local Pi execution.
- Remote Pi execution over SSH.
- Optional persistent SSH tunnel.
- Passive detection of externally started tunnels.
- Explicit confirmation before starting a missing tunnel.
- Selection editing with word-level diff preview.
- Apply/discard approval before changing a buffer.
- Ask questions about the current buffer.
- Generate text at the cursor.
- Statusline helpers and tunnel management commands.

## Requirements

- Neovim 0.10 or newer.
- Pi installed locally or on the configured SSH host.
- SSH only when using an SSH connection.
- `ps` for passive detection of an externally managed tunnel.

## Installation

With lazy.nvim:

```lua
{
  "yansh/pi.nvim",
  config = function()
    require("pi").setup({
      connection = {
        mode = "local",
      },
    })
  end,
}
```

## Connection modes

### 1. Local (PI) Agent

Runs the `pi` executable on the same machine as Neovim. No SSH connection or tunnel is used.

```lua
require("pi").setup({
  connection = {
    mode = "local",
  },
  pi_bin = "pi",
  request_timeout = 90,
  health_timeout = 25,
})
```

If Pi is not on your PATH, provide its full path:

```lua
pi_bin = "/path/to/pi"
```

### 2. Remote (PI) with persistent SSH tunnel

This is the default mode. The plugin connects to the SSH host and uses the configured tunnel command.

```lua
require("pi").setup({
  connection = {
    mode = "ssh",
  },
  ssh_host = "lima-default",
  pi_bin = "/home/your-user/.pi/agent/bin/pi",

  tunnel = {
    enabled = true,
  },

  tunnel_command = {
    "ssh",
    "-N",
    "-T",
    "-o", "ExitOnForwardFailure=yes",
    "-o", "ServerAliveInterval=15",
    "-o", "ServerAliveCountMax=3",
    "tunnel-llamacpp",
  },
})
```

The plugin checks whether a tunnel is already running before asking to start one. It does not start a second tunnel when it detects an existing one.

If no tunnel is running, the plugin asks for confirmation before starting it.

A tunnel started by the plugin remains active for the Neovim session and is stopped when Neovim exits. An externally started tunnel is detected but is not stopped or restarted by the plugin.

### 3. Remote (PI) Agent  without a tunnel

Use SSH to execute Pi directly, without starting or managing a persistent tunnel:

```lua
require("pi").setup({
  connection = {
    mode = "ssh",
  },
  ssh_host = "my-server",
  pi_bin = "/home/your-user/.pi/agent/bin/pi",

  tunnel = {
    enabled = false,
  },
})
```

## Configuration

All options are optional. The defaults below preserve the original SSH setup.

| Option | Default | Description |
|---|---|---|
| `connection.mode` | `"ssh"` | `"local"` or `"ssh"` |
| `tunnel.enabled` | `true` | Enable tunnel management for SSH mode |
| `ssh_bin` | `"ssh"` | SSH executable |
| `ssh_host` | `"lima-default"` | SSH host alias |
| `pi_bin` | Remote Pi path | Pi executable path; local mode defaults to `"pi"` |
| `ssh_options` | See below | SSH connection options |
| `connection_timeout` | `10` | SSH connection timeout |
| `health_timeout` | `25` | Pi health-check timeout |
| `retry_delay` | `3000` | Tunnel startup wait in milliseconds |
| `request_timeout` | `90` | Pi request timeout in seconds |
| `tunnel_command` | Existing SSH tunnel command | Command used to start the persistent tunnel |
| `tunnel_restart_delay` | `2000` | Delay before automatic tunnel restart |
| `change_application` | `"confirm"` | Change-application preference |

Default SSH options:

```lua
ssh_options = {
  "BatchMode=yes",
  "ConnectTimeout=10",
  "ServerAliveInterval=5",
  "ServerAliveCountMax=2",
}
```

Example complete local configuration:

```lua
require("pi").setup({
  connection = {
    mode = "local",
  },
  pi_bin = "pi",
  request_timeout = 120,
  health_timeout = 30,
})
```

## Commands

| Command | Description |
|---|---|
| `:PiTunnelStart` | Start the persistent SSH tunnel |
| `:PiTunnelStop` | Stop the Neovim-managed tunnel |
| `:PiTunnelRestart` | Restart the Neovim-managed tunnel |
| `:PiTunnelStatus` | Display tunnel status |

Tunnel commands are not applicable in local mode or when tunnel management is disabled.

## Lua API

```lua
local pi = require("pi")

pi.setup({ ... })

-- Edit the current visual selection.
pi.edit_selection()

-- Edit the current selection with a supplied instruction.
pi.edit_selection("Improve clarity and grammar.")

-- Ask a question about the current buffer.
pi.ask("Explain this code.")

-- Generate text at the cursor.
pi.generate("Write a short Lua helper function.")

-- Tunnel controls.
pi.tunnel_start()
pi.tunnel_stop()
pi.tunnel_restart()

-- Statusline helpers.
pi.statusline()
pi.tunnel_statusline()
pi.tunnel_state()
```


## Notes

- Local mode never invokes SSH or tunnel management.
- SSH direct mode verifies SSH and Pi without starting a tunnel.
- SSH tunnel mode reuses an existing tunnel when possible.
- Starting a missing tunnel requires explicit user confirmation.
- Externally managed tunnels are not stopped by the plugin.
- Proposed buffer edits require user approval.
