# Docker Status

Shows the running/total container count for a remote Docker host in the
Omarchy bar, checked over SSH. Click it for a dropdown listing every
container by name and status, worst-first.

## Setup

This widget runs `ssh` non-interactively and can never answer a password
prompt, so passwordless key-based auth to the Docker host has to exist
*before* the plugin is configured. Six steps, all done once:

1. **Generate a dedicated key** (no passphrase — a locked key is no more
   usable non-interactively than a password is):
   ```
   ssh-keygen -t ed25519 -N "" -f ~/.ssh/omarchy-docker-status -C "omarchy-docker-status widget"
   ```
   Dedicated rather than reused: it's scoped to exactly this purpose and easy
   to revoke later without touching any other access.

2. **Install the public key on the Docker host:**
   ```
   ssh-copy-id -i ~/.ssh/omarchy-docker-status.pub <user>@<host>
   ```
   If SSH still refuses the key afterwards, check *on the host*:
   - `cat ~/.ssh/authorized_keys` actually contains the new line —
     `ssh-copy-id` can report success without it landing, depending on the
     shell it runs through.
   - `~/.ssh` is `700` and `authorized_keys` is `600` (`chmod` them if not) —
     sshd silently refuses keys when either is group/world-writable.
   - `sudo journalctl -u ssh -f` (or `-u sshd`) while retrying the
     connection names the exact rejection reason if it's still failing.

3. **Add a host alias**, on your Omarchy machine, in `~/.ssh/config` — this
   is what the plugin's `sshTarget` setting will point at, and it's purely a
   local shorthand: the server has no knowledge of it, so it only has to
   mean something to *that* machine.
   ```
   Host mydockerhost
       HostName <host-or-ip>
       User <user>
       IdentityFile ~/.ssh/omarchy-docker-status
       IdentitiesOnly yes
       BatchMode yes
       ConnectTimeout 5
   ```
   `BatchMode`/`ConnectTimeout` make a manual `ssh mydockerhost` test behave
   the same way the plugin's own calls do — it already passes both per
   invocation, so this is belt-and-braces rather than load-bearing.

4. **Verify it end to end** before touching the plugin at all:
   ```
   ssh -o BatchMode=yes mydockerhost docker ps
   ```
   This must succeed with no prompt and print your containers. If it
   doesn't, fix SSH here first — the widget has no better diagnostics than
   this same command gives you, just a "disconnected" state in the bar.

5. **Confirm the SSH user needs no `sudo` for docker** — `groups <user>` on
   the host should list `docker`. If it doesn't, either add the user to that
   group there, or point the plugin's `dockerPath` setting at a wrapper that
   handles elevation itself.

6. **Enable the plugin and point it at the host:**
   ```
   omarchy plugin enable io.github.dgbooth.docker-status --section right
   omarchy bar set io.github.dgbooth.docker-status sshTarget mydockerhost
   ```
   (Or enable it first, then set `sshTarget` from the widget's own gear-icon
   settings panel — see below.)

## Settings

| Key | Default | Description |
|---|---|---|
| `sshTarget` | *(empty)* | SSH host or `~/.ssh/config` alias, e.g. `mydockerhost` or `user@host`. See Setup above. |
| `dockerPath` | `docker` | Command run on the remote host. |
| `refreshIntervalSec` | `30` | Each refresh is a fresh SSH connection, so this is coarser than a local sensor poll. |
| `connectTimeoutSec` | `5` | How long to wait for the SSH handshake before treating the host as unreachable. |
| `showStopped` | `true` | Include exited containers in the dropdown. The bar's count always reflects every container regardless. |
| `icon` | `󰡨` | Bar glyph. Empty draws just the count. |
| `panelWidth` | `320` | Dropdown width. |

Click the widget, then the gear icon in the dropdown, to edit `sshTarget`,
`refreshIntervalSec`, and `showStopped` in place — this Omarchy version has no
generic settings form for plugin schemas, so the panel builds its own using
`bar.shell.updateEntryInline()`, the same primitive `omarchy bar set` uses.

`dockerPath`, `connectTimeoutSec`, `icon`, and `panelWidth` aren't in that
form (deliberately — the panel would get crowded); set those via the CLI, or
by hand-editing `~/.config/omarchy/shell.json` (it hot-reloads on save):

```
omarchy plugin enable io.github.dgbooth.docker-status --section right
omarchy bar set io.github.dgbooth.docker-status dockerPath /usr/bin/docker
omarchy bar set io.github.dgbooth.docker-status icon 🐳
```

Boolean/integer values are fine as plain strings on the command line — the
plugin coerces them itself (`omarchy bar set` writes everything as a JSON
string unless you pass `--json`), same convention the first-party widgets use.

## Removal

```
omarchy plugin remove io.github.dgbooth.docker-status
```

This disables the widget, drops it from the bar, and deletes the plugin
folder — no backup copy is kept for a git-managed install like this one (the
code still lives in its git history/remote if you ever want it back).

That command only touches the plugin's own folder, so it leaves everything
from Setup in place. To undo those parts too:

- **The dedicated key** — `rm ~/.ssh/omarchy-docker-status ~/.ssh/omarchy-docker-status.pub`
- **The alias** — delete its `Host` block from `~/.ssh/config`
- **Access on the Docker host** — remove the matching line from
  `~/.ssh/authorized_keys` there, if you don't want that key trusted anymore

None of that is required to remove the plugin — only to fully undo Setup.

## Notes on the remote command

`docker ps -a --format '{{.Names}}@{{.State}}@{{.Status}}'` runs over SSH.
The `@` separator (not the more obvious tab) is deliberate: SSH reconstructs
the remote command by joining every argument after the host with a plain
space and handing the result to the login shell to re-parse, so a
whitespace-containing `--format` value gets re-split into stray positional
arguments on the other end — `@` needs no quoting to survive that trip and
isn't a legal character in a container name.
