// Parsing and formatting for `docker ps` output. Kept out of the QML files so
// the SSH/process plumbing in Service.qml and the layout in Panel.qml don't
// have to carry string-wrangling alongside them.

// --- Setting coercion. `omarchy bar set` writes every value as a JSON
// string unless --json is passed, and a hand-edited shell.json can hold
// either form, so both readers have to cope with "30" as readily as 30 and
// "true" as readily as true. Shared here rather than kept in step with each
// other in two QML files (Service.qml reads the SSH settings, Panel.qml the
// presentation ones).

// Coercion takes an already-looked-up value rather than the settings object,
// so each caller keeps its own lookup: Service.qml reads its injected
// settings copy directly, while Panel.qml goes through the base Panel's
// setting(), which may resolve manifest defaults of its own.
function settingValue(settings, name, fallback) {
  var value = settings ? settings[name] : undefined
  return value === undefined || value === null ? fallback : value
}

function coerceInt(value, fallback, min, max) {
  var n = parseInt(String(value), 10)
  if (!isFinite(n)) n = fallback
  return Math.max(min, Math.min(max, n))
}

function coerceBool(value, fallback) {
  if (typeof value === "boolean") return value
  var text = String(value).trim().toLowerCase()
  if (["true", "1", "yes", "on"].indexOf(text) !== -1) return true
  if (["false", "0", "no", "off"].indexOf(text) !== -1) return false
  return fallback
}

// --- Validation for settings that end up as raw ssh argv and are then
// flattened by ssh into a single string for the remote login shell to
// re-parse (see refresh() in Service.qml). Both are allow-listed rather than
// quoted/escaped: quoting a value that's about to be joined back into one
// string by ssh, then re-split by a shell this plugin doesn't control, is
// exactly the kind of boundary that's easy to get subtly wrong. Reject
// anything outside the safe set instead of trying to make it safe.

// Must start with an alphanumeric so a value can never be mistaken for an
// ssh option by beginning with '-' (classic argument-injection foot-gun for
// any tool that forwards user input as a bare positional arg) — refresh()
// also puts a literal "--" ahead of the target as belt-and-braces. The rest
// of the set covers plain hostnames, dotted domains, user@host, and
// ~/.ssh/config aliases.
var SSH_TARGET_RE = /^[A-Za-z0-9][A-Za-z0-9._:@-]*$/

function isValidSshTarget(target) {
  return SSH_TARGET_RE.test(String(target))
}

// dockerPath is meant to be a literal executable path or name, nothing
// else — no spaces, quotes, or shell metacharacters, since it's one of the
// arguments ssh flattens into a single string and hands to the remote login
// shell to re-parse.
var DOCKER_PATH_RE = /^[A-Za-z0-9_./-]+$/

function isValidDockerPath(path) {
  return DOCKER_PATH_RE.test(String(path))
}

// A hostile or merely very busy remote host could return an unbounded
// amount of `docker ps` output. Cap both how many containers get parsed and
// how long any single field can be, so one poll can't turn into an
// unbounded array of huge strings sitting in memory and rendered into the
// dropdown.
var MAX_CONTAINERS = 500
var MAX_FIELD_LENGTH = 200

function truncateField(value) {
  var s = String(value)
  return s.length > MAX_FIELD_LENGTH ? s.substring(0, MAX_FIELD_LENGTH - 1) + "…" : s
}

// --- Result framing for the bounded SSH wrapper (see refresh() in
// Service.qml). The wrapper ends its output with a sentinel carrying ssh's
// own exit status, because a pipeline would otherwise report `head`'s status
// instead. The sentinel doubles as an integrity marker: `head -c` cuts the
// stream the moment the byte cap is hit, so if the sentinel is missing the
// output is a fragment and must not be parsed as a result.
//
// It is a truncation marker, not an authentication one - a host that
// controls its own stdout could emit a matching line, but that gains it
// nothing it couldn't get by exiting 0 with the same content.
var RC_SENTINEL_RE = /\n?__docker_status_rc=(-?\d+)__\s*$/

function readResult(raw) {
  var text = String(raw || "")
  var m = text.match(RC_SENTINEL_RE)
  if (!m) return { overflowed: true, exitCode: null, output: "" }
  return { overflowed: false, exitCode: parseInt(m[1], 10), output: text.substring(0, m.index) }
}

// Remote diagnostics are host-influenced text that ends up in the bar's
// tooltip, rendered by a shell-owned component this plugin doesn't control.
// Collapse to a single bounded line of printable characters so what leaves
// here is inert however that component decides to render it, rather than
// relying on it choosing PlainText (it does today, but that isn't this
// plugin's to guarantee).
function sanitizeDiagnostic(text, maxLength) {
  var s = String(text || "")
  s = s.replace(/[\u0000-\u001f\u007f-\u009f]+/g, " ")
  s = s.replace(/[<>]/g, "")
  s = s.replace(/\s+/g, " ").trim()
  if (s.length > maxLength) s = s.substring(0, maxLength - 1) + "\u2026"
  return s
}

// Severity scale shared by a single container and by the aggregate bar
// readout: 0 = fine, 1 = worth a glance (starting/paused/created/restarting),
// 2 = down (exited, dead) or actively unhealthy.
function severityFor(state, status) {
  var s = String(state || "").toLowerCase()
  var st = String(status || "")
  if (s === "running") {
    if (/\(unhealthy\)/i.test(st)) return 2
    if (/\(health: starting\)/i.test(st)) return 1
    return 0
  }
  if (s === "restarting" || s === "paused" || s === "created" || s === "removing") return 1
  // exited, dead, or anything docker adds in a future release
  return 2
}

// `docker ps -a --format '{{.Names}}@{{.State}}@{{.Status}}'` — one container
// per line, "@"-separated. "@" isn't a legal character in a container name
// and needs no shell quoting to survive the ssh round trip (see Service.qml),
// which is why it was picked over a tab. A trailing blank line from the final
// newline is dropped rather than parsed into a phantom row.
// Returns a summary rather than a bare array: `containers` is capped at
// MAX_CONTAINERS for display, but `total`/`running` are counted across every
// row the host reported, so the bar's count stays truthful on a host with
// more containers than the list will render. Counting is done inline while
// scanning — past the cap no per-container object or truncated string is
// built, so the memory bound still holds.
function parseContainers(raw) {
  var lines = String(raw || "").split("\n")
  var out = []
  var total = 0
  var running = 0
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.trim() === "") continue
    var parts = line.split("@")
    if (parts.length < 3) continue
    total++
    if (String(parts[1]).toLowerCase() === "running") running++
    if (out.length >= MAX_CONTAINERS) continue
    var name = truncateField(parts[0])
    var state = truncateField(parts[1])
    // A status message could in principle contain "@"; any extra split
    // fields fold back into status rather than being silently dropped.
    var status = truncateField(parts.slice(2).join("@"))
    out.push({
      name: name,
      state: state,
      status: status,
      severity: severityFor(state, status)
    })
  }
  return { containers: out, total: total, running: running, truncated: total > out.length }
}

// Worst-first, then alphabetical, so the containers that need attention are
// the first thing the dropdown shows rather than buried in a name-sorted list.
function sortContainers(containers) {
  var copy = containers.slice()
  copy.sort(function(a, b) {
    if (a.severity !== b.severity) return b.severity - a.severity
    return String(a.name).localeCompare(String(b.name))
  })
  return copy
}

// A single number the bar widget blends its color by: 0 is all-clear, 1 is
// "treat this like the worst container in the list." Down containers count
// double a merely-worth-a-glance one, matching the per-row severity scale.
function aggregateSeverityRatio(containers) {
  if (containers.length === 0) return 0
  var weight = 0
  for (var i = 0; i < containers.length; i++) weight += containers[i].severity
  return Math.max(0, Math.min(1, weight / (containers.length * 2)))
}

// Note: running/total counts come from parseContainers' summary rather than
// from the (display-capped) container list, so they stay correct on a host
// with more containers than the dropdown renders.
