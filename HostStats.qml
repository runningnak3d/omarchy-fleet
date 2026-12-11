import QtQuick
import Quickshell.Io

// Host CPU and RAM, read from /proc through one short-lived `cat`. Sampled
// only while the panel is open (plus once at startup), so the closed widget
// costs nothing. CPU% is the delta between samples of /proc/stat's aggregate
// line; core count comes from counting per-cpu lines.
QtObject {
  id: host

  property int cores: 1
  property real cpuPct: 0
  property real memTotalB: 0
  property real memUsedB: 0

  signal ready()

  // {total: ticks, idle: ticks, at: ms}
  property var prevSample: null
  property bool samplePending: false

  readonly property Process proc: Process {
    command: ["cat", "/proc/stat", "/proc/meminfo"]
    stdout: StdioCollector {
      id: procOut
      waitForEnd: true
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) host.parse(procOut.text)
      if (host.samplePending) {
        host.samplePending = false
        proc.running = true
      }
    }
  }

  function sample() {
    if (proc.running) {
      samplePending = true
      return
    }
    proc.running = true
  }

  function parse(text) {
    var raw = String(text || "")
    if (raw.length === 0) return
    var lines = raw.split("\n")
    var cpuFields = null
    var coreCount = 0
    var memTotalKb = 0
    var memAvailableKb = 0
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      if (line.indexOf("cpu ") === 0) {
        cpuFields = line.split(/\s+/).slice(1).map(Number)
      } else if (/^cpu\d+/.test(line)) {
        coreCount++
      } else {
        // /proc/meminfo rows read "MemTotal:       16308684 kB".
        var totalMatch = /^MemTotal:\s+(\d+)/.exec(line)
        if (totalMatch) memTotalKb = Number(totalMatch[1])
        var availableMatch = /^MemAvailable:\s+(\d+)/.exec(line)
        if (availableMatch) memAvailableKb = Number(availableMatch[1])
      }
    }
    if (coreCount > 0) cores = coreCount
    if (memTotalKb > 0) {
      memTotalB = memTotalKb * 1024
      memUsedB = Math.max(0, (memTotalKb - memAvailableKb) * 1024)
    }
    if (cpuFields && cpuFields.length >= 5) {
      // user nice system idle iowait irq softirq steal
      var total = 0
      for (var j = 0; j < Math.min(8, cpuFields.length); j++) total += cpuFields[j] || 0
      var idle = (cpuFields[3] || 0) + (cpuFields[4] || 0)
      var now = Date.now()
      if (prevSample && total > prevSample.total) {
        var totalDelta = total - prevSample.total
        var idleDelta = idle - prevSample.idle
        if (totalDelta > 0) {
          var pct = (1 - idleDelta / totalDelta) * 100
          cpuPct = Math.max(0, Math.min(100, pct))
        }
      }
      prevSample = { total: total, idle: idle, at: now }
    }
    ready()
  }
}
