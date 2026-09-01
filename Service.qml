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
    // Both settings end up as raw ssh argv, which ssh itself then flattens
    // into a single string for the remote login shell to re-parse (see the
    // comment on the command below). Reject anything outside a strict
    // allow-list up front rather than trying to quote it for that trip —
    // fail closed instead of running ssh with a value that could be
    // misread as an option locally, or reassembled into extra commands
    // remotely.
    if (!Model.isValidSshTarget(target)) {
      connected = false
      lastError = "Invalid SSH target — check the sshTarget setting"
      return
    }
    if (!Model.isValidDockerPath(dockerPath)) {
      connected = false
      lastError = "Invalid docker command path — check the dockerPath setting"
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
    //
    // The "--" ahead of target is a second line of defense (on top of
    // isValidSshTarget rejecting a leading '-') against target being parsed
    // as an ssh option rather than a destination — confirmed locally that
    // this build of ssh honors it as an explicit end-of-options marker.
    psProcess.command = [
      "ssh",
      "-o", "BatchMode=yes",
      "-o", "ConnectTimeout=" + connectTimeoutSec,
      "-o", "StrictHostKeyChecking=accept-new",
      "--",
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

  // A hostile or just very busy remote host could return far more output
  // than any real `docker ps` needs to — cap the whole payload before it
  // even gets split into lines, on top of parseContainers' own per-row and
  // per-field caps, so one poll can't hold an unbounded string in memory.
  readonly property int maxRawOutputLength: 262144 // 256 KiB

  function applyOutput(raw) {
    var text = String(raw || "")
    if (text.length > maxRawOutputLength) text = text.substring(0, maxRawOutputLength)
    var parsed = Model.sortContainers(Model.parseContainers(text))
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
    // running = false asks nicely (SIGTERM) but doesn't guarantee the
    // process actually exits — a wedged ssh (stuck in a blocking syscall
    // during e.g. a network partition) can just not respond to that, which
    // then wedges every future refresh() too, forever, via the
    // `if (psProcess.running) return` guard above. killEscalation below
    // force-kills it if the polite request didn't land.
    onTriggered: if (psProcess.running) {
      psProcess.running = false
      killEscalation.restart()
    }
  }

  Timer {
    id: killEscalation
    interval: 3000
    repeat: false
    onTriggered: if (psProcess.running) psProcess.signal(9) // SIGKILL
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
