// Parsing and formatting for `docker ps` output. Kept out of the QML files so
// the SSH/process plumbing in Service.qml and the layout in Panel.qml don't
// have to carry string-wrangling alongside them.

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
function parseContainers(raw) {
  var lines = String(raw || "").split("\n")
  var out = []
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.trim() === "") continue
    var parts = line.split("@")
    if (parts.length < 3) continue
    var name = parts[0]
    var state = parts[1]
    // A status message could in principle contain "@"; any extra split
    // fields fold back into status rather than being silently dropped.
    var status = parts.slice(2).join("@")
    out.push({
      name: name,
      state: state,
      status: status,
      severity: severityFor(state, status)
    })
  }
  return out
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

function runningCount(containers) {
  var n = 0
  for (var i = 0; i < containers.length; i++) if (String(containers[i].state).toLowerCase() === "running") n++
  return n
}
