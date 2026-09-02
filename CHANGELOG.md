# Changelog

## 1.0.4

Second security review round — the output bounds in 1.0.2/1.0.3 were
consumer-side and did not actually bound the producer.

- SSH now runs inside a fixed bounded wrapper rather than being invoked
  directly. `StdioCollector` buffers everything it is handed until the
  process exits, so truncating in QML happened only *after* a hostile or
  misconfigured host had already streamed for the whole poll window. The
  wrapper pipes through `head -c` (256 KiB cap) and `timeout`, so hitting
  the cap closes the pipe and `ssh` takes `SIGPIPE` immediately. Every
  value is passed as a positional parameter, leaving the script text a
  constant with no quoting boundary.
- Overflow is now a failure with fail-closed semantics. Previously a
  truncated payload was parsed anyway, which made the "counts cover every
  row" guarantee false exactly when it mattered. On overflow the widget
  retains the last good snapshot and reports the error; counts are complete
  whenever they are shown.
- The wrapper emits a sentinel carrying ssh's real exit status (a pipeline
  reports `head`'s otherwise); its absence is what detects truncation,
  which is byte-exact where comparing JS string length to a byte cap is not.
- Remote diagnostics are sanitized — control characters and angle brackets
  stripped, whitespace collapsed, length bounded — before reaching the bar
  tooltip. That renderer does pin `Text.PlainText` today
  (`plugins/bar/Bar.qml`), but it is shell-owned and not this plugin's to
  guarantee.

## 1.0.3

Follow-up review of the 1.0.2 hardening, which turned up two bugs in it:

- Fixed the kill-escalation timer never being disarmed on a normal exit. If
  the polite stop worked, the timer stayed armed, and a poll starting inside
  its 3-second window would be SIGKILLed despite being perfectly healthy —
  one timeout cascading into a second, spurious failure.
- Fixed `onExited` ignoring `exitStatus`. A process killed by a signal
  reports `CrashExit` with an exit code that carries no meaning and is not
  guaranteed non-zero, so a killed poll could be read as a clean one and
  have its partial stdout parsed as a real result — showing a bogus
  container count as "connected" right after a timeout. A watchdog kill is
  now reported as a timeout rather than as a signal code.
- `StrictHostKeyChecking` is now `yes` rather than `accept-new`, which
  silently trusted an unknown host key on first contact. Setup step 4 (the
  manual verification connection) is what pins the key, and the README now
  says so; skipping it fails closed with "Host key verification failed"
  instead of trusting whatever answers.
- stderr is now truncated before being trimmed and split, matching what
  stdout already got — `StdioCollector` has no size limit of its own.
- Running/total counts are now taken across every container the host
  reported rather than the display-capped list, so the bar stays accurate
  above 500 containers; the dropdown says how many of the total it's
  showing when the cap applies.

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
