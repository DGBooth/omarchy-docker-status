# Docker Status

Shows the running/total container count for a remote Docker host in the
Omarchy bar, checked over SSH. Click it for a dropdown listing every
container by name and status, worst-first.

<img width="700" height="900" alt="dropdown" src="https://github.com/user-attachments/assets/240e0d0a-d960-463d-b566-598d3d6efcf6" />

## Setup

This widget runs `ssh` non-interactively and can never answer a password
prompt, so passwordless key-based auth to the Docker host has to exist
*before* the plugin is configured. Seven steps, all done once:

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

   This step is also what pins the host's key in `~/.ssh/known_hosts`, and
   it isn't optional for that reason: the widget connects with
   `StrictHostKeyChecking=yes`, so it refuses an unknown host outright
   rather than trusting whatever answers first. Nobody is watching a
   background poll, so there's no one there to do the trusting. Skip this
   and the widget just reports "Host key verification failed".

5. **Confirm the SSH user needs no `sudo` for docker** — `groups <user>` on
   the host should list `docker`. If it doesn't, either add the user to that
   group there, or point the plugin's `dockerPath` setting at a wrapper that
   handles elevation itself.

6. **(Recommended) Restrict what the key can actually do.** `docker`-group
   membership is effectively root-equivalent on that host — anyone who can
   run `docker` can mount the host filesystem into a container and read or
   write anything as root — so a stolen passphraseless key that only ever
   *needs* to run `docker ps` is disproportionately powerful as-is. A
   hardware-backed key (FIDO/agent, touch-required) doesn't fit here: this
   widget polls unattended every `refreshIntervalSec`, and a key that needs
   a physical touch on every connection defeats that. What does fit is a
   forced command on the *host*, scoped to this one key regardless of what
   the account could otherwise do interactively — edit the key's existing
   line in `~/.ssh/authorized_keys` there to prepend:
   ```
   command="docker ps -a --format '{{.Names}}@{{.State}}@{{.Status}}'",no-pty,no-agent-forwarding,no-X11-forwarding,no-port-forwarding
   ```
   (`ssh-copy-id` won't add this for you.) With it in place, this key can run
   *only* that exact command, full stop — it stops mattering what actually
   authenticates with it. If you ever change `dockerPath`, update the forced
   command to match; it's independent of the plugin's own setting.

7. **Enable the plugin and point it at the host:**
   ```
   omarchy plugin enable io.github.dgbooth.docker-status --section right
   omarchy bar set io.github.dgbooth.docker-status sshTarget mydockerhost
   ```
   (Or enable it first, then set `sshTarget` from the widget's own gear-icon
   settings panel — see below.)

## Settings

| Key | Default | Description |
|---|---|---|
| `sshTarget` | *(empty)* | SSH host or `~/.ssh/config` alias, e.g. `mydockerhost` or `user@host`. See Setup above. Must start with a letter or digit and contain only `A-Za-z0-9._:@-`; rejected otherwise (shows "Invalid SSH target" rather than running ssh with it). |
| `dockerPath` | `docker` | Command run on the remote host. Letters, digits, `. / _ -` only; rejected otherwise (shows "Invalid docker command path"). |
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

That same flattening is why `sshTarget` and `dockerPath` are validated
against a strict allow-list rather than quoted for the trip (see the Settings
table above) — a value able to smuggle shell metacharacters through it would
let a maliciously-set `dockerPath` inject additional commands into what the
remote shell executes. `sshTarget` is further guarded against being read as
an `ssh` option rather than a destination (a value starting with `-`) both by
that same allow-list and by a literal `--` placed ahead of it in the local
`ssh` invocation. Output from the remote command is capped too: at most 500
containers are parsed per poll and any single field is truncated past 200
characters, so a hostile or just very verbose host can't turn one refresh
into unbounded memory use.

A poll that hangs past `connectTimeoutSec + 10` seconds is asked to stop
(`SIGTERM`); if it's still running 3 seconds later it's force-killed
(`SIGKILL`) rather than left to wedge every future refresh, and it's
reported as a timeout rather than as whatever exit code a killed process
happens to carry. That only governs the local `ssh` client, though — it
can't guarantee anything about cleanup on the remote host if the connection
drops mid-command, which is why the forced-command restriction in step 6
above matters independently of it.

Output is bounded at the producer, not after the fact: the SSH call runs
inside a fixed wrapper (`sh -c`, with every value passed as a positional
parameter so the script itself stays a constant) that pipes it through
`head -c` with a 256 KiB cap, and `timeout` bounds the call's duration
independently of the widget's own watchdog. Hitting the byte cap closes the
pipe, so `ssh` takes `SIGPIPE` and the poll ends there rather than being
drained — a host that floods cannot grow the shell's memory for the length
of the poll window.

The wrapper ends its output with a sentinel carrying `ssh`'s real exit
status, since a pipeline would otherwise report `head`'s. Its absence means
the cap cut the stream, which is treated as a **failure**, not a partial
result: the widget keeps showing the last good snapshot alongside the error
rather than reporting counts derived from a fragment. Counts are therefore
complete whenever they're shown at all.

At most 500 containers are *listed* in the dropdown; above that the panel
says how many of the total it's showing. That's a rendering limit only — the
bar's running/total reflects every container the host reported.

This needs `sh`, `timeout`, and `head` locally (coreutils; present on any
Omarchy install) in addition to `ssh`.
