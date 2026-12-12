import QtQuick
import Quickshell.Io
import "Model.js" as Model

// libvirt engine over qemu:///system (the connection the libvirt group grants
// without privileges). The list comes from `virsh list --all`; CPU/RAM from
// `virsh domstats` deltas; live changes from `virsh event --all --loop` while
// the panel is open.
QtObject {
  id: engine

  property string engineId: "libvirt"
  property string title: "libvirt"
  property string glyph: "󰍹"
  readonly property string uri: "qemu:///system"

  // Set by BarWidget from the startup tool scan.
  property bool available: false
  property bool wanted: true
  property int cores: 1
  property bool readOnly: false
  property bool hasViewer: false

  // absent | ok | denied | error
  property string status: "absent"
  property string statusText: ""
  property var instances: []
  property var stats: ({})

  signal updated()
  signal actionFailed(string message)
  signal eventsTouched()

  // name -> {t: cumulative cpu ns, at: wall clock ms}
  property var prevCpu: ({})
  property bool refreshPending: false
  property bool statsPending: false
  property var pendingActions: []

  // While true, the event stream process runs; each event line nudges a
  // debounced refresh in BarWidget. Only the open panel wants this.
  property bool eventStreamWanted: false

  readonly property Process listProc: Process {
    command: []
    stdout: StdioCollector {
      id: listOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: listErr
      waitForEnd: true
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) {
        engine.status = "ok"
        engine.statusText = ""
        engine.instances = Model.parseVirshList(listOut.text)
      } else {
        var classified = Model.classifyEngineError(listErr.text)
        engine.status = classified.status
        engine.statusText = classified.statusText
        engine.instances = []
        engine.stats = ({})
      }
      engine.updated()
      if (engine.refreshPending) {
        engine.refreshPending = false
        listProc.running = true
      }
    }
  }

  readonly property Process statsProc: Process {
    command: []
    stdout: StdioCollector {
      id: statsOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: statsErr
      waitForEnd: true
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) {
        var parsed = Model.parseVirshDomstats(statsOut.text)
        var now = Date.now()
        var nextStats = {}
        var nextPrev = {}
        for (var name in parsed) {
          var entry = parsed[name]
          var prev = engine.prevCpu[name]
          var cpuPct = prev
            ? Model.cpuPercentFromDelta(prev.t, entry.cpuTimeNs, now - prev.at, engine.cores)
            : 0
          var memUsed = entry.rssKiB > 0 ? entry.rssKiB * 1024 : entry.memKiB * 1024
          nextStats[name] = {
            cpuPct: cpuPct,
            memUsed: memUsed,
            memLimit: entry.memMaxKiB * 1024
          }
          nextPrev[name] = { t: entry.cpuTimeNs, at: now }
        }
        engine.prevCpu = nextPrev
        engine.stats = nextStats
      }
      if (engine.statsPending) {
        engine.statsPending = false
        statsProc.running = true
      }
    }
  }

  // Streamed while the panel is open: any domain event triggers a debounced
  // list refresh, so work done in a terminal shows up without waiting.
  readonly property Process eventProc: Process {
    command: ["virsh", "-c", uri, "event", "--all", "--loop"]
    // Line-based streaming: consumed output is discarded as it arrives,
    // so an unbounded event stream can't grow the shell's memory while
    // the panel is open (only the "something happened" signal is used).
    stdout: SplitParser {
      onRead: function(data) {
        if (String(data).trim() !== "") engine.eventsTouched()
      }
    }
  }

  // Keeps the event stream alive while the panel is open: starts it once the
  // daemon answers, restarts it after a dropped connection, and stops it
  // (through the wanted change handler) the moment the panel closes.
  property Timer eventRestart: Timer {
    interval: 2000
    repeat: true
    running: engine.eventStreamWanted && engine.available && engine.wanted
    onTriggered: {
      if (engine.status === "ok" && !eventProc.running) eventProc.running = true
    }
  }

  onEventStreamWantedChanged: {
    if (!eventStreamWanted && eventProc.running) eventProc.running = false
  }

  readonly property Process actionProc: Process {
    command: []
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector {
      id: actionErr
      waitForEnd: true
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0) {
        var classified = Model.classifyEngineError(actionErr.text)
        engine.actionFailed(engine.title + ": " + (classified.statusText || "action failed"))
      }
      engine.runNextAction()
    }
  }

  function refresh() {
    if (!available || !wanted) return
    if (listProc.running) {
      refreshPending = true
      return
    }
    listProc.command = ["virsh", "-c", uri, "list", "--all"]
    listProc.running = true
  }

  function refreshStats() {
    if (!available || !wanted || status !== "ok") return
    if (statsProc.running) {
      statsPending = true
      return
    }
    statsProc.command = ["virsh", "-c", uri, "domstats", "--cpu-total", "--balloon"]
    statsProc.running = true
  }

  function actionArgs(action) {
    // shutdown is graceful; destroy is forced power-off.
    var table = {
      "start": ["start"],
      "stop": ["shutdown"],
      "forceStop": ["destroy"],
      "restart": ["reboot"],
      "resume": ["resume"]
    }
    return table[action] || null
  }

  function act(name, action) {
    if (readOnly) return
    if (!Model.validName(name)) {
      actionFailed(engine.title + ": " + "invalid instance name")
      return
    }
    if (!actionArgs(action)) return
    if (actionProc.running) {
      pendingActions.push([name, action])
      return
    }
    startAction(name, action)
  }

  function startAction(name, action) {
    var args = actionArgs(action)
    actionProc.command = ["virsh", "-c", uri].concat(args, [name])
    actionProc.running = true
  }

  function runNextAction() {
    while (pendingActions.length > 0 && !actionProc.running) {
      var next = pendingActions.shift()
      startAction(next[0], next[1])
    }
    if (!actionProc.running) refresh()
  }

  // Commands the panel launches through omarchy-launch-terminal.
  function consoleCommand(name) {
    if (!Model.validName(name)) return null
    return ["virsh", "-c", uri, "console", name]
  }

  function shellCommand(name) {
    return null
  }

  function logsCommand(name) {
    return null
  }

  // Not a terminal command: opens the domain's graphical display directly.
  function displayCommand(name) {
    if (!hasViewer || !Model.validName(name)) return null
    return ["virt-viewer", "-c", uri, name]
  }
}
