import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Bar readout is a glyph plus "running/total", colored toward the theme's
// urgent color as containers go down or unhealthy — the same warm() trick
// hw-monitor uses for load, applied here to container headcount instead of
// a percentage. Click opens a dropdown listing every container by name,
// worst-first, with its full `docker ps` status line underneath.
Panel {
  id: root
  moduleName: "io.github.dgbooth.docker-status"
  ipcTarget: "io.github.dgbooth.docker-status"
  // The base Panel registers its own open/close/show/hide/toggle handler for
  // ipcTarget by default. We define our own below (same set, plus refresh and
  // status), so let the base skip its copy rather than fight over the target.
  manageIpc: false

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color barForegroundColor: bar ? bar.barForeground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string icon: String(setting("icon", "󰡨"))
  readonly property bool showStopped: boolSetting("showStopped", true)
  readonly property int panelWidthSetting: intSetting("panelWidth", 320, 240, 600)

  property bool settingsOpen: false

  function boolSetting(name, fallback) {
    return Model.coerceBool(setting(name, fallback), fallback)
  }

  function intSetting(name, fallback, min, max) {
    return Model.coerceInt(setting(name, fallback), fallback, min, max)
  }

  // Linear blend toward the theme's urgent color — 0 stays `from`, 1 lands
  // exactly on urgent. Shared by the bar readout and each container's status
  // dot so both use the same visual language for "how worried should I be".
  function warm(from, amount) {
    if (!(amount > 0)) return from
    var t = Math.min(1, amount)
    return Qt.rgba(from.r + (urgent.r - from.r) * t,
                   from.g + (urgent.g - from.g) * t,
                   from.b + (urgent.b - from.b) * t,
                   from.a)
  }

  // The shell's updateEntryInline replaces the whole shell.json entry with
  // whatever it's handed, so a save has to start from the config as it
  // stands on disk rather than from this panel's injected `settings` copy —
  // otherwise it would silently revert anything changed since (a hand edit
  // of shell.json, or a concurrent `omarchy bar set`). Same pattern
  // hw-monitor's mode-cycling uses.
  function currentEntry() {
    var config = root.bar && root.bar.shell ? root.bar.shell.shellConfig : null
    var layout = config && config.bar ? config.bar.layout : null
    var sections = ["left", "center", "right"]
    for (var s = 0; layout && s < sections.length; s++) {
      var entries = layout[sections[s]] || []
      for (var i = 0; i < entries.length; i++) {
        if (entries[i] && String(entries[i].id) === root.moduleName) return entries[i]
      }
    }
    return root.settings || {}
  }

  function saveSetting(key, value) {
    // A no-op save still rewrites shell.json and sends the whole config
    // through a reload round trip. onEditingFinished fires on focus loss
    // whether or not anything was typed, so closing the panel after a click
    // into a field would otherwise write an identical entry every time.
    if (String(setting(key, "")) === String(value)) return
    var live = currentEntry()
    var entry = { id: root.moduleName }
    for (var k in live) if (k !== "id") entry[k] = live[k]
    // Then layer this session's own local edits back on top. currentEntry()
    // reads bar.shell.shellConfig, which only catches up with the previous
    // save's disk write after a file-watcher round trip — not instantly. Two
    // saves fired inside that window (e.g. edit sshTarget, then immediately
    // toggle showStopped) would otherwise have the second save read a stale
    // pre-write snapshot and silently revert the first change. root.settings
    // is already fully up to date locally the moment a save happens, so it
    // takes precedence over a possibly-stale disk read for anything this
    // panel has touched, while still picking up truly external changes
    // (a hand edit, a concurrent `omarchy bar set`) that live only reflects.
    var local = root.settings || {}
    for (var k2 in local) if (k2 !== "id") entry[k2] = local[k2]
    entry[key] = value
    // Applied locally first so the panel reflects the change on the click
    // itself; the shell.json write comes back through the bar as the same
    // value once it round-trips.
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function saveSshTarget() {
    var value = sshTargetField.text.trim()
    saveSetting("sshTarget", value)
    docker.refresh()
  }

  function saveRefreshInterval() {
    var n = parseInt(intervalField.text, 10)
    if (!isFinite(n)) { intervalField.text = String(docker.refreshIntervalSec); return }
    n = Math.max(10, Math.min(3600, n))
    intervalField.text = String(n)
    saveSetting("refreshIntervalSec", n)
  }

  Service {
    id: docker
    settings: root.settings
  }

  readonly property bool haveData: docker.connected || docker.everConnected
  readonly property color barColor: docker.connected
    ? warm(barForegroundColor, docker.severityRatio)
    : Qt.darker(barForegroundColor, 1.6)
  readonly property string countText: haveData ? (docker.runningCount + "/" + docker.totalCount) : "–"
  readonly property string hint: {
    if (docker.target === "") return "Docker status — no SSH target configured"
    if (!docker.connected) return "Docker status — " + (docker.lastError !== "" ? docker.lastError : "connecting…")
    return docker.runningCount + "/" + docker.totalCount + " containers running on " + docker.target
  }

  readonly property var visibleContainers: showStopped
    ? docker.containers
    : docker.containers.filter(function(c) { return String(c.state).toLowerCase() === "running" })

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Refresh the moment the dropdown opens rather than waiting out whatever's
  // left of the poll interval — the whole point of clicking it is to check
  // right now.
  onOpenedChanged: if (opened) docker.refresh()

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { docker.refresh(); return "ok" }
    function status(): string { return root.hint }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    tooltipText: root.hint
    horizontalMargin: 5
    fixedWidth: Math.ceil(row.implicitWidth + button.scaledHorizontalMargin * 2)

    onPressed: function(pressedButton) {
      if (pressedButton === Qt.MiddleButton) docker.refresh()
      else root.toggle()
    }

    Row {
      id: row
      anchors.centerIn: parent
      spacing: Style.space(4)

      Text {
        visible: root.icon !== ""
        // Pinned like every other Text here: the glyph is a config value, so
        // AutoText would parse a stray tag in it as markup instead of just
        // drawing it.
        textFormat: Text.PlainText
        text: root.icon
        color: root.barColor
        font.family: root.fontFamily
        font.pixelSize: Style.bar.iconFont
        verticalAlignment: Text.AlignVCenter
        renderType: Text.NativeRendering
        Behavior on color { ColorAnimation { duration: 240 } }
      }

      Text {
        textFormat: Text.PlainText
        text: root.countText
        color: root.barColor
        font.family: root.fontFamily
        font.pixelSize: Style.bar.iconFont
        verticalAlignment: Text.AlignVCenter
        renderType: Text.NativeRendering
        Behavior on color { ColorAnimation { duration: 240 } }
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(root.panelWidthSetting))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Otherwise every keystroke in the settings fields gets read as panel
      // navigation first (j/k, Space, Enter, Tab) and never reaches the text
      // input — see PanelKeyCatcher's own note on inline editors.
      blocked: sshTargetField.activeFocus || intervalField.activeFocus
      onCloseRequested: root.close()
      onTextKey: function(t) { if (t === "r" || t === "R") docker.refresh() }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            title: "Docker"
            meta: docker.target !== "" ? docker.target : "No SSH target configured — tap the gear"
            detail: root.haveData ? (docker.runningCount + "/" + docker.totalCount) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.icon !== "" ? root.icon : "🐳"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }

            trailingControl: Component {
              PanelActionButton {
                iconText: "󰒓"
                tooltipText: root.settingsOpen ? "Hide settings" : "Settings"
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: root.settingsOpen
                onClicked: root.settingsOpen = !root.settingsOpen
              }
            }
          }

          Column {
            id: settingsSection
            visible: root.settingsOpen
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }

            PanelSectionHeader {
              text: "SETTINGS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Column {
              width: parent.width
              spacing: Style.space(4)

              Text {
                text: "SSH target"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Row {
                width: parent.width
                spacing: Style.space(6)

                TextField {
                  id: sshTargetField
                  width: parent.width - saveTargetButton.width - Style.space(6)
                  text: docker.target
                  placeholderText: "user@host or ssh alias"
                  foreground: root.foreground
                  Keys.onEscapePressed: { text = docker.target; keyCatcher.forceActiveFocus() }
                  onAccepted: root.saveSshTarget()
                }

                PanelActionButton {
                  id: saveTargetButton
                  iconText: "󰄬"
                  tooltipText: "Save"
                  foreground: root.foreground
                  anchors.verticalCenter: parent.verticalCenter
                  onClicked: root.saveSshTarget()
                }
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(4)

              Text {
                text: "Refresh interval (seconds)"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              TextField {
                id: intervalField
                width: parent.width
                // No IntValidator: paired with this custom TextField wrapper
                // it left the field visually blank despite holding the right
                // text (confirmed via IPC — a real Qt/QQC2 rendering quirk,
                // not a data bug; no first-party panel here uses IntValidator
                // either). saveRefreshInterval() below does the same
                // parse/clamp/revert-on-bad-input a validator would have.
                text: String(docker.refreshIntervalSec)
                inputMethodHints: Qt.ImhDigitsOnly
                foreground: root.foreground
                Keys.onEscapePressed: { text = String(docker.refreshIntervalSec); keyCatcher.forceActiveFocus() }
                onAccepted: root.saveRefreshInterval()
                onEditingFinished: root.saveRefreshInterval()
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              Text {
                text: "List stopped containers"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - showStoppedToggle.width - Style.space(8)
                elide: Text.ElideRight
              }

              ToggleSwitch {
                id: showStoppedToggle
                checked: root.showStopped
                foreground: root.foreground
                anchors.verticalCenter: parent.verticalCenter
                onToggled: root.saveSetting("showStopped", !root.showStopped)
              }
            }
          }

          Text {
            visible: docker.lastError !== "" && !docker.connected
            width: parent.width
            textFormat: Text.PlainText
            text: docker.lastError
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          PanelSeparator {
            visible: docker.target !== ""
            foreground: root.foreground
          }

          Text {
            visible: docker.target !== "" && root.haveData && root.visibleContainers.length === 0
            width: parent.width
            text: docker.containers.length === 0
              ? "No containers found on this host."
              : "No running containers. Turn on “List stopped containers” to see the rest."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
          }

          Column {
            id: containerColumn
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.visibleContainers
              ContainerRow {
                required property var modelData
                width: containerColumn.width
                container: modelData
              }
            }
          }

          // The bar's count covers every container; the list is capped. Say
          // so rather than letting the two quietly disagree.
          Text {
            visible: docker.listTruncated
            width: parent.width
            textFormat: Text.PlainText
            text: "Showing the first " + docker.containers.length + " of " + docker.totalCount + " containers."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }
  }

  component ContainerRow: CursorSurface {
    id: containerRow
    property var container: null
    readonly property color dotColor: container ? root.warm(root.foreground, container.severity / 2) : root.foreground

    hasCursor: mouseArea.containsMouse
    foreground: root.foreground

    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      id: mouseArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.ArrowCursor
    }

    Row {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Rectangle {
        width: Style.space(8)
        height: Style.space(8)
        radius: width / 2
        color: containerRow.dotColor
        anchors.verticalCenter: parent.verticalCenter
      }

      Column {
        width: parent.width - Style.space(8) - Style.space(8)
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: containerRow.container ? containerRow.container.name : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: containerRow.container ? containerRow.container.status : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }
    }
  }
}
