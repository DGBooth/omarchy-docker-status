# Changelog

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
