import QtQuick
import Quickshell.Io
import "Model.js" as Model

// Docker/Podman engine. Instantiated once per CLI. Nothing here escalates
// privileges: the CLI runs as the user, and when the daemon socket refuses
// the user (Omarchy's stock stance), the engine reports "denied" and the
// panel explains the fix instead of failing silently.
QtObject {
  id: engine

  property string engineId: "docker"
  property string cliBin: "docker"
  property string title: "Docker"
  property string glyph: "󰡨"

  // Set by BarWidget from the startup tool scan.
  property bool available: false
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
  signal eventsTouched()

  property bool refreshPending: false
  property bool statsPending: false
  property var pendingActions: []

  // While true, `docker events` streams; any container event nudges a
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
        engine.instances = Model.parseDockerLines(listOut.text, engine.engineId)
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
        var parsed = Model.parseDockerStats(statsOut.text)
        var nextStats = {}
        for (var name in parsed) {
          var entry = parsed[name]
          nextStats[name] = {
            // docker's CPUPerc is per single core; make it machine-share.
            cpuPct: Model.normalizeCorePct(entry.cpuPercCore, engine.cores),
            memUsed: entry.memUsed,
            memLimit: entry.memLimit
          }
        }
        engine.stats = nextStats
      }
      if (engine.statsPending) {
        engine.statsPending = false
        statsProc.running = true
      }
    }
  }

  readonly property Process eventProc: Process {
    command: [cliBin, "events", "--filter", "type=container", "--format", "{{json .}}"]
    // Line-based streaming: consumed output is discarded as it arrives,
    // so an unbounded event stream can't grow the shell's memory while
    // the panel is open (only the "something happened" signal is used).
    stdout: SplitParser {
      onRead: function(data) {
        if (String(data).trim() !== "") engine.eventsTouched()
      }
    }
  }

  // Keeps the event stream alive while the panel is open; see LibvirtEngine.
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
    listProc.command = [cliBin, "ps", "-a", "--format", "{{json .}}"]
    listProc.running = true
  }

  function refreshStats() {
    if (!available || !wanted || status !== "ok") return
    if (statsProc.running) {
      statsPending = true
      return
    }
    statsProc.command = [cliBin, "stats", "--no-stream", "--format", "{{json .}}"]
    statsProc.running = true
  }

  function actionArgs(action) {
    var table = {
      "start": ["start"],
      "stop": ["stop"],
      "restart": ["restart"],
      "pause": ["pause"],
      "unpause": ["unpause"],
      "remove": ["rm"]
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

  // Commands the panel launches through omarchy-launch-terminal.
  function consoleCommand(name) {
    return null
  }

  function shellCommand(name) {
    if (!Model.validName(name)) return null
    return [cliBin, "exec", "-it", name, "/bin/sh", "-c", "exec bash 2>/dev/null || exec sh"]
  }

  function logsCommand(name) {
    if (!Model.validName(name)) return null
    return [cliBin, "logs", "-f", "--tail", "200", name]
  }

  // Published host ports open in the browser; the panel passes these through
  // xdg-open with a validated numeric port.
  function openPort(port) {
    if (!/^[0-9]+$/.test(String(port))) return null
    return ["xdg-open", "http://127.0.0.1:" + port]
  }

  function displayCommand(name) {
    return null
  }
}
