import QtQuick
import Quickshell.Io
import "Model.js" as Model

// LXD / Incus engine. One `query /1.0/instances?recursion=2` call carries the
// full list AND per-instance state, so lists and CPU/RAM deltas come from the
// same JSON; there is no separate stats call. Runs as the user via the lxd
// group's socket — no privileges involved.
QtObject {
  id: engine

  property string engineId: "lxd"
  property string title: "LXD"
  property string glyph: "󰆦"

  // Set by BarWidget from the startup tool scan.
  property bool available: false
  property string cliBin: "lxc"
  property bool wanted: true
  property int cores: 1
  property bool readOnly: false

  // absent | ok | denied | error
  property string status: "absent"
  property string statusText: ""
  property var instances: []
  property var stats: ({})

  signal updated()
  signal actionFailed(string message)

  // name -> {t: cumulative cpu ns, at: wall clock ms}
  property var prevCpu: ({})
  property bool refreshPending: false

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
        var records = Model.parseLxdQuery(listOut.text)
        var now = Date.now()
        var nextStats = {}
        var nextPrev = {}
        for (var i = 0; i < records.length; i++) {
          var record = records[i]
          if (record.state === "running") {
            var prev = engine.prevCpu[record.name]
            var cpuPct = prev
              ? Model.cpuPercentFromDelta(prev.t, record.cpuTimeNs, now - prev.at, engine.cores)
              : 0
            nextStats[record.name] = { cpuPct: cpuPct, memUsed: record.memUsed, memLimit: record.memLimit }
            nextPrev[record.name] = { t: record.cpuTimeNs, at: now }
          }
        }
        engine.prevCpu = nextPrev
        engine.stats = nextStats
        engine.status = "ok"
        engine.statusText = ""
        engine.instances = records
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

  // Actions run one at a time; clicks that arrive while one is in flight are
  // queued and played in order, then a single refresh catches them all up.
  property var pendingActions: []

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

  function actionArgs(action) {
    var table = { "start": ["start"], "stop": ["stop"], "restart": ["restart"], "delete": ["delete"] }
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
    actionProc.command = [cliBin].concat(args, [name])
    actionProc.running = true
  }

  function runNextAction() {
    while (pendingActions.length > 0 && !actionProc.running) {
      var next = pendingActions.shift()
      startAction(next[0], next[1])
    }
    if (!actionProc.running) refresh()
  }

  function refresh() {
    if (!available || !wanted) return
    if (listProc.running) {
      refreshPending = true
      return
    }
    listProc.command = [cliBin, "query", "/1.0/instances?recursion=2"]
    listProc.running = true
  }

  function refreshStats() {
    // The query already carries usage counters; a re-query re-samples them.
    refresh()
  }

  // Commands the panel launches through omarchy-launch-terminal.
  function consoleCommand(name) {
    if (!Model.validName(name)) return null
    return [cliBin, "console", name]
  }

  function shellCommand(name) {
    if (!Model.validName(name)) return null
    return [cliBin, "exec", name, "--", "/bin/sh", "-c", "exec bash 2>/dev/null || exec sh"]
  }

  function logsCommand(name) {
    return null
  }

  function displayCommand(name) {
    return null
  }
}
