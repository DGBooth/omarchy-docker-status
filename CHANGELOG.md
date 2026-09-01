# Changelog

## 1.0.2

Security hardening following a review of the SSH/process handling:

- `sshTarget` and `dockerPath` are now validated against a strict allow-list
  before ssh ever runs. Both end up as raw argv that ssh itself flattens
  into a single string for the remote login shell to re-parse, so an
  unvalidated `dockerPath` could inject additional remote commands, and an
  `sshTarget` starting with `-` could be read as an ssh option (e.g. a
  `ProxyCommand` override) instead of a destination. Invalid values now fail
  closed with a clear error rather than running ssh with them. A literal
  `--` ahead of the target in the ssh invocation adds a second line of
  defense against the option-injection case.
- `docker ps` output is now bounded: at most 500 containers parsed per poll,
  any single field truncated past 200 characters, and the whole raw payload
  capped at 256 KiB before parsing — a hostile or just very verbose remote
  host can no longer turn one refresh into unbounded memory use.
- A poll stuck past its watchdog timeout is now force-killed (`SIGKILL`) if
  it doesn't respond to the initial polite stop (`SIGTERM`) within 3
  seconds, instead of potentially wedging every future refresh forever.
- README: added a recommended hardening step — a forced command plus
  restrictive options in the host's `authorized_keys`, scoped to this one
  key — since plain `docker`-group membership makes a stolen key
  disproportionately powerful (effectively root-equivalent on that host).
  Documented why a touch-required hardware key doesn't fit this widget's
  unattended polling instead.

## 1.0.1

- Fixed a race in the settings panel's save path: saving a field rebuilt the
  new config entry from the shell's live `shellConfig`, which only catches up
  with the *previous* save's disk write after a file-watcher round trip —
  not instantly. Two saves fired close together (e.g. edit `sshTarget`, hit
  save, then immediately toggle "List stopped containers") could have the
  second save read a stale pre-write snapshot and silently revert the first
  change. `saveSetting()` now layers this session's own `root.settings` on
  top of that live read before applying the new key, so a panel's own recent
  edits always win over a lagging disk round trip, while a genuinely external
  change (a hand edit, a concurrent `omarchy bar set`) is still picked up.

## 1.0.0

- Initial release.
