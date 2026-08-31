import QtQuick
import Quickshell.Io
import "Model.js" as Model

// Polls `docker ps` on a remote host over a plain, non-interactive SSH call —
// no daemon, no API port to open, no credential this plugin has to hold.
// That does mean every refresh is a fresh SSH handshake rather than a cheap
// local read, which is why the default interval is 30s rather than hw-monitor's
// 2s: this is closer in cost to a network health check than a sensor sample.
Item {
  id: root

  property var settings: ({})

  // Set false on a screen this widget isn't drawn on, same convention as the
  // hardware monitor: a hidden instance costs nothing.
  property bool active: true

  property var containers: []
  property int runningCount: 0
  property int totalCount: 0
  readonly property real severityRatio: Model.aggregateSeverityRatio(containers)

  // "connected" only ever reflects the *last completed* poll. A poll in
  // flight leaves the previous good state on screen rather than flashing to
  // a disconnected state every refreshIntervalSec.
  property bool connected: false
  property bool everConnected: false
  property string lastError: ""
  property double lastUpdatedMs: 0

  readonly property string target: String(setting("sshTarget", "")).trim()
  readonly property string dockerPath: {
    var p = String(setting("dockerPath", "docker")).trim()
    return p === "" ? "docker" : p
  }
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 30, 10, 3600)
  readonly property int connectTimeoutSec: intSetting("connectTimeoutSec", 5, 1, 30)

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(min, Math.min(max, n))
  }

  function refresh() {
    if (!active) return
    if (target === "") {
      connected = false
      lastError = "No SSH target configured"
      return
    }
    if (psProcess.running) return
    // ssh reconstructs the remote command by joining every argument after the
    // host with a single space, then hands the result to the login shell to
    // re-parse — so a tab-separated --format value arrives back-split into
    // stray positional arguments (docker then refuses with "docker ps accepts
    // no arguments" — that exact bug shipped here once already). "@" carries
    // the same three fields without needing any quoting to survive that trip:
    // it's inert to shell word-splitting/globbing, and not a legal character
    // in a container name, so it can't collide with real field content there.
    psProcess.command = [
      "ssh",
      "-o", "BatchMode=yes",
      "-o", "ConnectTimeout=" + connectTimeoutSec,
      "-o", "StrictHostKeyChecking=accept-new",
      target,
      dockerPath, "ps", "-a", "--format", "{{.Names}}@{{.State}}@{{.Status}}"
    ]
    psProcess.running = true
    // Reap a hung call well inside the refresh interval — a flaky link can
    // leave ssh sitting past its own ConnectTimeout once the handshake
    // starts but stalls, and a stuck process here silently stops every
    // future refresh (Process.running never goes back to false on its own).
    pollWatchdog.restart()
  }

  function applyOutput(raw) {
    var parsed = Model.sortContainers(Model.parseContainers(raw))
    containers = parsed
    totalCount = parsed.length
    runningCount = Model.runningCount(parsed)
    connected = true
    everConnected = true
    lastError = ""
    lastUpdatedMs = Date.now()
  }

  function applyFailure(exitCode, stderrText) {
    connected = false
    lastUpdatedMs = Date.now()
    var text = String(stderrText || "").trim()
    if (text === "") text = "ssh exited with code " + exitCode
    // ssh's own diagnostics are already terse ("Connection refused",
    // "Permission denied (publickey)."); anything from docker itself on a
    // reachable host is usually one line too. Either way, one line is what
    // the panel has room for.
    var firstLine = text.split("\n")[0]
    lastError = firstLine.length > 160 ? firstLine.substring(0, 157) + "…" : firstLine
  }

  Timer {
    id: refreshTimer
    interval: root.refreshIntervalSec * 1000
    running: root.active
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: pollWatchdog
    interval: (root.connectTimeoutSec + 10) * 1000
    repeat: false
    onTriggered: if (psProcess.running) psProcess.running = false
  }

  Process {
    id: psProcess
    running: false
    command: []
    stdout: StdioCollector { id: psStdout; waitForEnd: true }
    stderr: StdioCollector { id: psStderr; waitForEnd: true }
    onExited: function(exitCode) {
      pollWatchdog.stop()
      if (exitCode === 0) root.applyOutput(psStdout.text)
      else root.applyFailure(exitCode, psStderr.text)
    }
  }

  onActiveChanged: if (active) refresh()
}
