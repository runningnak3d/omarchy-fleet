import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Fleet bar widget: one glyph and a running/total count for every container
// and VM on the machine, across LXD, libvirt, Docker, Podman, and systemd
// machines. Click opens the panel; right-click refreshes now. The closed
// widget costs one list poll per interval; stats and event streams run only
// while the panel is open.
BarWidget {
  id: root
  moduleName: "swango.fleet"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Settings (shell.json, via `omarchy bar set swango.fleet ...`) ----
  readonly property int intervalSec: {
    var value = Number(setting("intervalSec", 15))
    return isFinite(value) ? Math.max(5, Math.min(300, value)) : 15
  }
  readonly property int statsIntervalSec: {
    var value = Number(setting("statsIntervalSec", 3))
    return isFinite(value) ? Math.max(1, Math.min(10, value)) : 3
  }
  readonly property bool readOnlySetting: setting("readOnly", false) === true
  // The panel's lock is session-scoped; the manifest setting is the
  // persistent version. Either one silences every action.
  property bool readOnlyOverride: false
  readonly property bool readOnly: readOnlySetting || readOnlyOverride
  readonly property bool notifyEnabled: setting("notify", false) === true
  readonly property bool showWhenEmpty: setting("showWhenEmpty", false) === true
  property var engineFilter: setting("engines", null)

  function engineWanted(engineId) {
    var filter = engineFilter
    if (!filter || !Array.isArray(filter) || filter.length === 0) return true
    return filter.indexOf(engineId) !== -1
  }

  // ---- Engines ----
  LxdEngine {
    id: lxdEngine
    wanted: root.engineWanted("lxd")
    cores: hostStats.cores
    readOnly: root.readOnly
    onUpdated: root.engineUpdated(lxdEngine)
    onActionFailed: root.reportActionError(message)
  }

  LibvirtEngine {
    id: libvirtEngine
    wanted: root.engineWanted("libvirt")
    cores: hostStats.cores
    readOnly: root.readOnly
    eventStreamWanted: root.popupOpen
    onUpdated: root.engineUpdated(libvirtEngine)
    onActionFailed: root.reportActionError(message)
    onEventsTouched: root.scheduleEventRefresh(libvirtEngine)
  }

  DockerEngine {
    id: dockerEngine
    engineId: "docker"
    cliBin: "docker"
    title: "Docker"
    glyph: "󰡨"
    wanted: root.engineWanted("docker")
    cores: hostStats.cores
    readOnly: root.readOnly
    eventStreamWanted: root.popupOpen
    onUpdated: root.engineUpdated(dockerEngine)
    onActionFailed: root.reportActionError(message)
    onEventsTouched: root.scheduleEventRefresh(dockerEngine)
  }

  DockerEngine {
    id: podmanEngine
    engineId: "podman"
    cliBin: "podman"
    title: "Podman"
    glyph: "󰑺"
    wanted: root.engineWanted("podman")
    cores: hostStats.cores
    readOnly: root.readOnly
    eventStreamWanted: root.popupOpen
    onUpdated: root.engineUpdated(podmanEngine)
    onActionFailed: root.reportActionError(message)
    onEventsTouched: root.scheduleEventRefresh(podmanEngine)
  }

  MachinedEngine {
    id: machinedEngine
    wanted: root.engineWanted("machined")
    cores: hostStats.cores
    readOnly: root.readOnly
    externalNames: {
      var names = []
      var list = libvirtEngine.instances
      for (var i = 0; i < list.length; i++) names.push(list[i].name)
      return names
    }
    onUpdated: root.engineUpdated(machinedEngine)
    onActionFailed: root.reportActionError(message)
  }

  readonly property var engines: [lxdEngine, libvirtEngine, dockerEngine, podmanEngine, machinedEngine]

  HostStats {
    id: hostStats
  }

  // ---- Startup tool scan ----
  // One fixed shell string (no engine data in it) decides which CLIs exist.
  readonly property Process toolsProc: Process {
    command: ["sh", "-c", "for c in lxc incus docker podman virsh machinectl virt-viewer; do command -v $c >/dev/null 2>&1 && echo $c; done"]
    stdout: StdioCollector {
      id: toolsOut
      waitForEnd: true
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode, exitStatus) {
      root.applyTools(toolsOut.text)
    }
  }

  function applyTools(text) {
    var found = {}
    var lines = String(text || "").split(/\r?\n/)
    for (var i = 0; i < lines.length; i++) {
      var name = lines[i].trim()
      if (name) found[name] = true
    }
    lxdEngine.available = !!found["lxc"] || !!found["incus"]
    lxdEngine.cliBin = found["lxc"] ? "lxc" : "incus"
    libvirtEngine.available = !!found["virsh"]
    libvirtEngine.hasViewer = !!found["virt-viewer"]
    dockerEngine.available = !!found["docker"]
    podmanEngine.available = !!found["podman"]
    machinedEngine.available = !!found["machinectl"]
    hostStats.sample()
    refreshAll()
  }

  Component.onCompleted: toolsProc.running = true

  // ---- Aggregates ----
  function namesOf(engine) {
    var names = []
    var list = engine.instances
    for (var i = 0; i < list.length; i++) names.push(list[i].name)
    return names
  }

  // When docker is really podman (podman-docker shim or a symlinked socket),
  // both CLIs answer with the same containers — show the section once.
  readonly property bool podmanMirrorsDocker: dockerEngine.status === "ok" && podmanEngine.status === "ok"
    && Model.sameNameSet(namesOf(dockerEngine), namesOf(podmanEngine))

  function countedEngines() {
    var out = []
    for (var i = 0; i < engines.length; i++) {
      var engine = engines[i]
      if (!engine.available || !engine.wanted) continue
      if (engine.status !== "ok") continue
      if (engine.engineId === "podman" && podmanMirrorsDocker) continue
      out.push(engine)
    }
    return out
  }

  readonly property var totals: {
    var count = 0
    var running = 0
    var problems = 0
    var cpuPct = 0
    var memUsed = 0
    var list = countedEngines()
    for (var i = 0; i < list.length; i++) {
      var summary = Model.engineSummary(list[i].instances, list[i].stats)
      count += summary.count
      running += summary.running
      problems += summary.problems
      cpuPct += summary.cpuPct
      memUsed += summary.memUsed
    }
    return {
      count: count,
      running: running,
      problems: problems,
      cpuPct: Math.min(100, cpuPct),
      memUsed: memUsed
    }
  }

  readonly property int totalCount: totals.count
  readonly property int totalRunning: totals.running
  readonly property real totalCpuPct: totals.cpuPct
  readonly property real totalMemUsed: totals.memUsed
  readonly property real hostMemTotal: hostStats.memTotalB
  readonly property real hostMemUsed: hostStats.memUsedB
  readonly property real hostCpuPct: hostStats.cpuPct
  readonly property bool hostSampled: hostStats.memTotalB > 0

  readonly property bool anyEngineUsable: {
    for (var i = 0; i < engines.length; i++) {
      if (engines[i].available && engines[i].wanted) return true
    }
    return false
  }

  readonly property bool anyEngineBroken: {
    for (var i = 0; i < engines.length; i++) {
      var engine = engines[i]
      if (engine.available && engine.wanted && engine.status !== "ok" && engine.status !== "absent") return true
    }
    return false
  }

  readonly property bool urgent: totals.problems > 0

  // ---- Timers ----
  property Timer listTimer: Timer {
    // While the panel is open, lists refresh faster so actions feel live.
    interval: root.popupOpen ? Math.min(4000, root.intervalSec * 1000) : root.intervalSec * 1000
    repeat: true
    running: root.anyEngineUsable
    onTriggered: root.refreshLists()
  }

  property Timer statsTimer: Timer {
    interval: root.statsIntervalSec * 1000
    repeat: true
    running: root.popupOpen || root.glanceShown
    onTriggered: {
      hostStats.sample()
      libvirtEngine.refreshStats()
      dockerEngine.refreshStats()
      podmanEngine.refreshStats()
    }
  }

  // Event lines debounce: one refresh per burst, however many events fired.
  property Timer eventDebounce: Timer {
    interval: 400
    onTriggered: root.refreshLists()
  }

  function refreshLists() {
    lxdEngine.refresh()
    libvirtEngine.refresh()
    dockerEngine.refresh()
    podmanEngine.refresh()
    machinedEngine.refresh()
  }

  function refreshAll(force) {
    refreshLists()
    libvirtEngine.refreshStats()
    dockerEngine.refreshStats()
    podmanEngine.refreshStats()
    machinedEngine.refresh(force)
    hostStats.sample()
  }

  function scheduleEventRefresh(engine) {
    eventDebounce.restart()
  }

  // ---- Notifications ----
  // Only the first widget instance on the bar notifies, so a multi-monitor
  // bar does not stack one notification per screen.
  readonly property bool isLeader: {
    if (!bar || typeof bar.moduleWidgets !== "function") return true
    var widgets = bar.moduleWidgets(moduleName)
    return !widgets || widgets.length === 0 || widgets[0] === root
  }

  property var prevSnapshot: ({})
  property bool firstSnapshot: true

  function snapshot() {
    var snap = {}
    var list = countedEngines()
    for (var i = 0; i < list.length; i++) {
      var engine = list[i]
      for (var j = 0; j < engine.instances.length; j++) {
        var record = engine.instances[j]
        snap[engine.engineId + "\t" + record.name] = {
          engine: engine.engineId,
          name: record.name,
          state: record.state,
          health: record.health
        }
      }
    }
    return snap
  }

  function engineUpdated(engine) {
    if (!notifyEnabled || !isLeader) return
    var next = snapshot()
    if (!firstSnapshot) {
      var events = Model.stateTransitions(prevSnapshot, next)
      for (var i = 0; i < events.length; i++) {
        var event = events[i]
        var body = event.kind === "unhealthy"
          ? strings.t("notify.unhealthy").arg(event.name)
          : strings.t("notify.stopped").arg(event.name)
        notifyProc.command = ["omarchy-notification-send", "Fleet", Model.neutralize(body)]
        notifyProc.running = true
      }
    }
    firstSnapshot = false
    prevSnapshot = next
  }

  property Process notifyProc: Process {
    command: []
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
  }

  // ---- Transient action error ----
  property string actionError: ""
  property Timer errorClear: Timer {
    interval: 6000
    onTriggered: root.actionError = ""
  }

  function reportActionError(message) {
    actionError = Model.neutralize(message)
    errorClear.restart()
  }

  // ---- Launchers ----
  // Consoles, shells, and logs run in a terminal; virt-viewer opens its own
  // window. Both go through argv arrays — never a shell string.
  function launchTerminal(argv) {
    if (!argv || argv.length === 0) return
    Quickshell.execDetached(["omarchy-launch-terminal"].concat(argv))
  }

  function launchDetached(argv) {
    if (!argv || argv.length === 0) return
    Quickshell.execDetached(argv)
  }

  // ---- Popup ----
  property bool popupOpen: false

  function close() {
    popupOpen = false
  }

  onPopupOpenChanged: {
    if (popupOpen) refreshAll()
  }

  FleetPanel {
    id: panel
    fleet: root
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
  }

  // ---- Hover glance ----
  // Dwelling on the mark (~350ms) opens a passive card listing the running
  // instances with live CPU/RAM; leaving both the mark and the card closes
  // it after a short grace so the pointer can travel between them. Clicking
  // still opens the full panel, and the glance yields to it.
  property bool pointerOnGlance: false
  property bool glanceShown: false

  property Timer glanceDwell: Timer {
    interval: 350
    onTriggered: {
      if (root.pointerOnWidget && !root.popupOpen) root.glanceShown = true
    }
  }

  property Timer glanceGrace: Timer {
    interval: 300
    onTriggered: {
      if (!root.pointerOnWidget && !root.pointerOnGlance) root.glanceShown = false
    }
  }

  onGlanceShownChanged: {
    if (glanceShown) {
      // The closed bar only carries list polls; catch stats and the list up
      // the moment the glance opens so it is never reading stale numbers.
      refreshLists()
      libvirtEngine.refreshStats()
      dockerEngine.refreshStats()
      podmanEngine.refreshStats()
      hostStats.sample()
    }
  }

  // Running instances across the counted engines, busiest first, capped.
  readonly property var glanceRows: {
    var rows = []
    var list = countedEngines()
    for (var i = 0; i < list.length; i++) {
      var engine = list[i]
      for (var j = 0; j < engine.instances.length; j++) {
        var record = engine.instances[j]
        if (record.state !== "running") continue
        var stat = engine.stats ? engine.stats[record.name] : null
        rows.push({
          glyph: engine.glyph,
          name: record.name,
          cpuPct: stat ? stat.cpuPct : 0,
          memUsed: stat ? stat.memUsed : 0,
          hasStats: !!stat
        })
      }
    }
    return Model.sortGlanceRows(rows).slice(0, Model.GLANCE_ROW_LIMIT)
  }

  readonly property int glanceOverflow: Math.max(0, totalRunning - glanceRows.length)

  readonly property var glanceStatusLines: {
    var lines = []
    for (var i = 0; i < engines.length; i++) {
      var engine = engines[i]
      if (!engine.available || !engine.wanted) continue
      if (engine.status !== "denied" && engine.status !== "error") continue
      if (engine.engineId === "podman" && podmanMirrorsDocker) continue
      lines.push(engine.title + " — "
        + strings.t(engine.status === "denied" ? "engine.denied" : "engine.error"))
    }
    return lines
  }

  GlanceCard {
    id: glanceCard
    fleet: root
    anchorItem: root
    bar: root.bar
    open: root.glanceShown && !root.popupOpen
    onContainsMouseChanged: {
      if (containsMouse) root.glanceGrace.stop()
      else root.glanceGrace.restart()
    }
  }

  function toggleReadOnly() {
    readOnlyOverride = !readOnlyOverride
  }

  // ---- IPC ----
  // `omarchy-shell swango.fleet toggle` (or a Hyprland bind through it) opens
  // and closes the panel; "refresh" re-polls every engine. The type
  // annotations are what make the functions IPC-visible.
  IpcHandler {
    target: "swango.fleet"
    function toggle(): void {
      root.popupOpen = !root.popupOpen
    }
    function refresh(): void {
      root.refreshAll(true)
    }
  }

  // ---- The mark ----
  implicitWidth: markRow.implicitWidth + Style.space(12)
  implicitHeight: barSize

  readonly property color markColor: urgent
    ? (bar ? bar.urgent : Commons.Color.urgent)
    : (bar ? bar.barForeground : Commons.Color.foreground)

  Row {
    id: markRow
    anchors.centerIn: parent
    spacing: Style.space(5)

    Text {
      textFormat: Text.PlainText
      text: "󰒋"
      color: root.markColor
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      textFormat: Text.PlainText
      visible: root.totalCount > 0
      text: root.totalRunning + "/" + root.totalCount
      color: root.markColor
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
      anchors.verticalCenter: parent.verticalCenter
    }
  }

  MouseArea {
    id: markMouse
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor
    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) {
        root.refreshAll(true)
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
    onEntered: {
      root.glanceGrace.stop()
      root.glanceDwell.restart()
    }
    onExited: root.glanceGrace.restart()
  }

  // The glance state machine reads the mark's hover directly.
  property bool pointerOnWidget: markMouse.containsMouse

  visible: showWhenEmpty ? anyEngineUsable : (totalCount > 0 || anyEngineBroken)
}
