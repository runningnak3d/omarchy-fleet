import QtQuick
import Quickshell.Io
import "Model.js" as Model

// systemd machined engine: nspawn containers and any VM registered with
// systemd-machined. Machines only appear in `machinectl list` while they are
// running/registered; libvirt-registered domains are deduplicated against the
// libvirt engine's list by BarWidget (externalNames). Actions may require
// polkit authorization for system machines — a refusal surfaces as an
// actionFailed message rather than a silent no-op.
QtObject {
  id: engine

  property string engineId: "machined"
  property string title: "Machines"
  property string glyph: "󰀻"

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

  // Lower-cased libvirt domain names, set by BarWidget after every libvirt
  // refresh; registered libvirt machines are hidden from this section.
  property var externalNames: []

  signal updated()
  signal actionFailed(string message)

  // `machinectl list` demands org.freedesktop.machine1.inspect-machines once
  // root-owned machines (libvirt VMs) are registered. A background poll must
  // never drive an interactive polkit prompt, so the list runs with
  // --no-ask-password (fails fast, no dialog), and once denied the engine
  // stops polling until an explicit refresh.
  property bool authBlocked: false
  property bool refreshPending: false
  property var pendingActions: []

  readonly property Process listProc: Process {
    command: ["machinectl", "list", "--no-legend", "--no-pager", "--no-ask-password"]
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
        engine.authBlocked = false
        engine.status = "ok"
        engine.statusText = ""
        var records = Model.parseMachinectl(listOut.text)
        engine.instances = Model.dedupeMachined(records, engine.externalNames)
      } else {
        var classified = Model.classifyEngineError(listErr.text)
        engine.status = classified.status
        engine.statusText = classified.statusText
        engine.instances = []
        if (classified.status === "denied") engine.authBlocked = true
      }
      engine.updated()
      if (engine.refreshPending) {
        engine.refreshPending = false
        listProc.running = true
      }
    }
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

  function refresh(force) {
    if (!available || !wanted) return
    // Timers and popup-opens pass nothing: once a poll was denied by polkit,
    // they leave the daemon alone. An explicit user refresh (right-click,
    // the panel's refresh button, the IPC refresh) retries.
    if (authBlocked && !force) return
    if (listProc.running) {
      refreshPending = true
      return
    }
    listProc.command = ["machinectl", "list", "--no-legend", "--no-pager", "--no-ask-password"]
    listProc.running = true
  }

  function refreshStats() {
    // machinectl reports no per-machine usage counters; nothing to sample.
  }

  function actionArgs(action) {
    // poweroff is a clean stop through the machine's own systemd; terminate
    // would be the forced kill and stays out of v1.
    var table = { "start": ["start"], "stop": ["poweroff"] }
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
    actionProc.command = ["machinectl"].concat(args, [name])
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
    return ["machinectl", "shell", name]
  }

  function logsCommand(name) {
    return null
  }

  function displayCommand(name) {
    return null
  }
}
