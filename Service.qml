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

  // True when the host reported more containers than the list will render.
  // The bar's running/total still counts every one of them; only the
  // dropdown is capped.
  property bool listTruncated: false

  // Set by the watchdog so onExited can tell "we killed this" apart from
  // "ssh failed on its own" and report a timeout rather than a signal code.
  property bool pollTimedOut: false

  readonly property string target: String(setting("sshTarget", "")).trim()
  readonly property string dockerPath: {
    var p = String(setting("dockerPath", "docker")).trim()
    return p === "" ? "docker" : p
  }
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 30, 10, 3600)
  readonly property int connectTimeoutSec: intSetting("connectTimeoutSec", 5, 1, 30)

  function setting(name, fallback) {
    return Model.settingValue(settings, name, fallback)
  }

  function intSetting(name, fallback, min, max) {
    return Model.coerceInt(setting(name, fallback), fallback, min, max)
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
    pollTimedOut = false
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
    //
    // StrictHostKeyChecking=yes, not accept-new: accept-new would silently
    // trust an unknown host key on first contact, which is TOFU with
    // nothing doing the trusting — nobody is watching a background poll.
    // Setup step 4 has the user make a real connection by hand first, which
    // is what pins the key in known_hosts, so by the time this runs there's
    // nothing left to accept. If that step was skipped this fails closed
    // with "Host key verification failed", which names the actual problem.
    //
    // Every value goes in as a positional parameter ($1..$5), never
    // interpolated into wrapperScript — that string is a constant, so there
    // is no quoting boundary here to get wrong.
    psProcess.command = [
      "sh", "-c", wrapperScript, "sh",
      target,                         // $1
      dockerPath,                     // $2
      String(maxOutputBytes),         // $3
      String(connectTimeoutSec + 5),  // $4 — ssh's own deadline
      String(connectTimeoutSec)       // $5
    ]
    psProcess.running = true
    // Reap a hung call well inside the refresh interval — a flaky link can
    // leave ssh sitting past its own ConnectTimeout once the handshake
    // starts but stalls, and a stuck process here silently stops every
    // future refresh (Process.running never goes back to false on its own).
    pollWatchdog.restart()
  }

  // The cap is enforced at the *producer*, by `head -c` inside the wrapper:
  // StdioCollector buffers whatever it is given until the process exits, so
  // truncating here in QML would come far too late — a hostile or broken
  // host could stream for the whole poll window first. Hitting the cap
  // closes the pipe, ssh takes SIGPIPE, and the poll ends immediately.
  // 256 KiB is ~5000 containers' worth; the display cap bites long before.
  readonly property int maxOutputBytes: 262144 // 256 KiB

  // Fixed wrapper. `head -c` bounds the bytes, `timeout` bounds the time
  // independently of the QML watchdog below, and the trailing sentinel
  // carries ssh's real exit status — a pipeline would otherwise report
  // head's. The sentinel's absence is how truncation is detected, which is
  // byte-exact in a way comparing string lengths against a byte cap is not.
  readonly property string wrapperScript:
    '{ timeout -k 2 "$4" ssh -o BatchMode=yes -o ConnectTimeout="$5" ' +
    '-o StrictHostKeyChecking=yes -- "$1" "$2" ps -a ' +
    '--format "{{.Names}}@{{.State}}@{{.Status}}" 2>&1; ' +
    'printf "\\n__docker_status_rc=%s__\\n" "$?"; } | head -c "$3"'

  function applyOutput(raw) {
    var parsed = Model.parseContainers(String(raw || ""))
    containers = Model.sortContainers(parsed.containers)
    // Counted across every row the host reported, not just the ones the
    // list renders, so the bar stays truthful past the display cap.
    totalCount = parsed.total
    runningCount = parsed.running
    listTruncated = parsed.truncated
    connected = true
    everConnected = true
    lastError = ""
    lastUpdatedMs = Date.now()
  }

  function applyTimeout() {
    connected = false
    lastUpdatedMs = Date.now()
    lastError = "Timed out after " + (connectTimeoutSec + 10) + "s — no response from " + target
  }

  // Overflow is a failure, not a partial success: counts taken from a
  // truncated payload would understate the host while looking authoritative.
  // Like every failure path here, this leaves containers/counts untouched,
  // so the panel keeps showing the last good snapshot alongside the error
  // rather than a fragment presented as complete.
  function applyOverflow() {
    connected = false
    lastUpdatedMs = Date.now()
    lastError = "Output exceeded " + Math.round(maxOutputBytes / 1024)
      + " KiB — refusing to parse a truncated result"
  }

  function applyFailure(exitCode, diagnosticText) {
    connected = false
    lastUpdatedMs = Date.now()
    // ssh's own diagnostics are already terse ("Connection refused",
    // "Permission denied (publickey)."); anything from docker itself on a
    // reachable host is usually one line too. sanitizeDiagnostic collapses
    // whatever came back to a single bounded line of printable text before
    // it can reach the bar tooltip.
    var text = Model.sanitizeDiagnostic(diagnosticText, 160)
    lastError = text === "" ? "ssh exited with code " + exitCode : text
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
      root.pollTimedOut = true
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
    onExited: function(exitCode, exitStatus) {
      pollWatchdog.stop()
      // Disarm the escalation too: if the polite stop worked, this timer is
      // still armed, and the next poll can easily start inside its 3s
      // window — at which point it would fire and SIGKILL a healthy call.
      killEscalation.stop()
      // The wrapper's own exit code belongs to `head`, not to ssh, so the
      // sentinel is the authority on what actually happened. A process
      // killed by a signal reports CrashExit with an exitCode that carries
      // no meaning either, and never got to print a sentinel — both cases
      // land in the branches below rather than being parsed as a result.
      if (root.pollTimedOut) { root.applyTimeout(); return }
      var result = Model.readResult(psStdout.text)
      if (result.overflowed) {
        // psStderr carries only the wrapper's own diagnostics — a missing
        // `timeout`/`head`, an sh syntax error. Remote stderr never reaches
        // it, having been merged into the bounded pipe by 2>&1, so it is
        // not a host-controlled stream. Prefer it when it has something to
        // say: "sh: timeout: not found" is the real story, and reporting
        // an overflow there would be actively misleading.
        var wrapperError = Model.sanitizeDiagnostic(psStderr.text, 160)
        if (wrapperError !== "") root.applyFailure(exitCode, wrapperError)
        else if (exitStatus !== 0) root.applyFailure(exitCode, "ssh wrapper terminated unexpectedly")
        else root.applyOverflow()
        return
      }
      if (result.exitCode !== 0) { root.applyFailure(result.exitCode, result.output); return }
      root.applyOutput(result.output)
    }
  }

  onActiveChanged: if (active) refresh()
}
