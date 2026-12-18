import QtQuick
import Quickshell.Io
import qs.Commons as Commons
import qs.Commons
import qs.Ui

// Omarchy-native status indicator for wireguard-status.
BarWidget {
  id: root
  moduleName: "dataforxyz.wireguard-reconnect"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string control: decodeURIComponent(String(Qt.resolvedUrl("../bin/plugin-control")).replace(/^file:\/\//, ""))
  property string label: "󰖂"
  property string connectionClass: "unknown"
  property string statusTooltip: strings.t("status.unknown")
  readonly property string escapedTooltip: statusTooltip.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  property bool popupOpen: false
  property bool needsSetup: false
  property bool countersAvailable: false
  onPopupOpenChanged: {
    previousStatsAt = 0
    rxBytes = txBytes = 0
  }
  property string interfaceName: ""
  property bool guardArmed: false
  property double rxBytes: 0
  property double txBytes: 0
  property double sessionRxBytes: 0
  property double sessionTxBytes: 0
  property int uptimeSeconds: -1
  property double previousStatsAt: 0

  function close() { popupOpen = false }

  function formatBytes(value) {
    var size = Math.max(0, Number(value) || 0)
    var units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var unit = 0
    while (size >= 1024 && unit < units.length - 1) { size /= 1024; unit++ }
    return Commons.I18n.formatNumber(size, unit === 0 ? 0 : 1) + " " + units[unit]
  }

  function formatUptime(value) {
    var seconds = Math.max(0, Number(value) || 0)
    var hours = Math.floor(seconds / 3600)
    var minutes = Math.floor((seconds % 3600) / 60)
    return hours > 0 ? strings.t("popup.uptimeHours").replace("%1", hours).replace("%2", minutes)
      : strings.t("popup.uptimeMinutes").replace("%1", minutes)
  }
  readonly property color statusColor: connectionClass === "connected" ? "#7ee787"
    : connectionClass === "stale" ? Commons.Color.warning
    : connectionClass === "portal" ? Commons.Color.accent
    : connectionClass === "disconnected" ? Commons.Color.muted : (root.bar ? root.bar.barForeground : "white")

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  function refreshStatus() {
    if (!statusProc.running)
      statusProc.running = true
  }

  function acceptStatus(output) {
    try {
      const status = JSON.parse(output)
      needsSetup = false
      const nextClass = String(status.class || "unknown")
      connectionClass = ["connected", "stale", "disconnected", "portal"].includes(nextClass) ? nextClass : "unknown"
      label = typeof status.text === "string" && status.text.length <= 128 ? status.text : "󰖂"
      const detail = typeof status.tooltip === "string" && status.tooltip.length <= 4096
        ? status.tooltip.replace(/[\u0000-\u0009\u000b-\u001f\u007f]/g, "") : strings.t("status." + connectionClass)
      statusTooltip = detail
      if (!popupOpen || !interfaceName) updateStats(status)
    } catch (error) {
      connectionClass = "unknown"
      label = "󰖂"
      statusTooltip = strings.t("status.unknown")
    }
  }

  function updateStats(stats) {
    const next = typeof stats.interface === "string" ? stats.interface.slice(0, 32) : ""
    const now = Date.now()
    const elapsed = (now - previousStatsAt) / 1000
    const canCompare = next === interfaceName && previousStatsAt > 0 && elapsed > 0 && elapsed < 6
    interfaceName = next
    guardArmed = stats.guard === true
    countersAvailable = Number.isFinite(stats.rxBytes) && Number.isFinite(stats.txBytes)
    uptimeSeconds = Number.isFinite(stats.uptimeSeconds) ? stats.uptimeSeconds : -1
    rxBytes = canCompare && countersAvailable ? Math.max(0, stats.rxBytes - sessionRxBytes) / elapsed : 0
    txBytes = canCompare && countersAvailable ? Math.max(0, stats.txBytes - sessionTxBytes) / elapsed : 0
    sessionRxBytes = countersAvailable ? stats.rxBytes : 0
    sessionTxBytes = countersAvailable ? stats.txBytes : 0
    previousStatsAt = countersAvailable ? now : 0
  }

  Process {
    id: statusProc
    command: ["env", "WIREGUARD_AUTORECONNECT=0", "WIREGUARD_CLICK_MENU=1", root.control]
    stdout: StdioCollector { id: statusOutput; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0)
        root.acceptStatus(statusOutput.text.trim())
      else {
        root.connectionClass = "unknown"
        root.label = "󰖂"
        root.needsSetup = exitCode === 127
        root.statusTooltip = strings.t(root.needsSetup ? "status.unavailable" : "status.unknown")
        root.updateStats({})
      }
    }
  }

  Process {
    id: statsProc
    command: [root.control, "stats"]
    stdout: StdioCollector { id: statsOutput; waitForEnd: true }
    onExited: function(exitCode) {
      try {
        root.updateStats(exitCode === 0 ? JSON.parse(statsOutput.text) : {})
      } catch (error) {
        root.updateStats({})
      }
    }
  }

  Process {
    id: menuProc
    command: [root.control, "menu"]
    onExited: { root.refreshStatus(); if (root.popupOpen && !statsProc.running) statsProc.running = true }
  }

  Timer {
    interval: 10000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshStatus()
  }

  Timer {
    interval: 2000
    running: root.popupOpen && !root.needsSetup
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!statsProc.running) statsProc.running = true
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.label
    foreground: root.statusColor
    tooltipText: root.escapedTooltip
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton && !menuProc.running && root.connectionClass !== "portal")
        menuProc.running = true
      else if (mouseButton === Qt.LeftButton)
        root.popupOpen = !root.popupOpen
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(320))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(10)

      Text {
        textFormat: Text.PlainText
        width: parent.width
        elide: Text.ElideRight
        text: root.interfaceName ? strings.t("popup.interface").arg(root.interfaceName) : strings.t("popup.title")
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }
      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.needsSetup ? strings.t("popup.install") : root.statusTooltip.replace(/\nMiddle-click[^\n]*$/, "")
        color: Commons.Color.popups.text
        wrapMode: Text.Wrap
        maximumLineCount: 6
        elide: Text.ElideRight
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Rectangle { width: parent.width; height: 1; color: Commons.Color.popups.border }

      Row {
        visible: root.countersAvailable
        width: parent.width
        spacing: Style.space(12)
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)
          Text { textFormat: Text.PlainText; text: strings.t("popup.download"); color: Commons.Color.popups.text; opacity: 0.76; font.family: Style.font.family; font.pixelSize: Style.font.caption }
          Text { textFormat: Text.PlainText; text: root.formatBytes(root.rxBytes) + "/s"; color: Commons.Color.popups.text; font.family: Style.font.family; font.pixelSize: Style.font.body; font.bold: true }
          Text { textFormat: Text.PlainText; text: root.formatBytes(root.sessionRxBytes) + " " + strings.t("popup.total"); color: Commons.Color.popups.text; opacity: 0.76; font.family: Style.font.family; font.pixelSize: Style.font.caption }
        }
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)
          Text { textFormat: Text.PlainText; text: strings.t("popup.upload"); color: Commons.Color.popups.text; opacity: 0.76; font.family: Style.font.family; font.pixelSize: Style.font.caption }
          Text { textFormat: Text.PlainText; text: root.formatBytes(root.txBytes) + "/s"; color: Commons.Color.popups.text; font.family: Style.font.family; font.pixelSize: Style.font.body; font.bold: true }
          Text { textFormat: Text.PlainText; text: root.formatBytes(root.sessionTxBytes) + " " + strings.t("popup.total"); color: Commons.Color.popups.text; opacity: 0.76; font.family: Style.font.family; font.pixelSize: Style.font.caption }
        }
      }

      Row {
        visible: root.interfaceName !== ""
        width: parent.width
        spacing: Style.space(12)
        Text {
          width: (parent.width - parent.spacing) / 2
          textFormat: Text.PlainText
          text: strings.t("popup.killSwitch") + " " + (root.guardArmed ? strings.t("popup.armed") : strings.t("popup.off"))
          color: root.guardArmed ? Commons.Color.warning : Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
        Text {
          width: (parent.width - parent.spacing) / 2
          textFormat: Text.PlainText
          text: root.interfaceName && root.uptimeSeconds >= 0 ? root.formatUptime(root.uptimeSeconds) : strings.t("popup.uptimeUnknown")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Button {
        width: parent.width
        bordered: true
        visible: root.connectionClass !== "portal"
        enabled: !menuProc.running
        text: strings.t(root.needsSetup ? "popup.setup" : "popup.controls")
        foreground: Commons.Color.popups.text
        onClicked: {
          root.popupOpen = false
          if (!menuProc.running && root.connectionClass !== "portal") menuProc.running = true
        }
      }
    }
  }

}
