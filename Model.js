// Fleet Model — pure parsing and normalization for the unified instance list.
//
// Every function here is deterministic: bytes of engine CLI output in, plain
// records out. It is importable from QML ("Model.js" as Model) and from node
// (module.exports), so the parsers are regression-tested against fixtures
// captured from the real CLIs. No process spawning, no state.

// ---- Limits ----

var MAX_INSTANCES = 500
var MAX_TEXT = 262144 // 256 KiB of command output per parse call
var NAME_MAX = 200
var NEUTRALIZE_MAX = 200

// ---- Small shared helpers ----

function clampNumber(value, lo, hi) {
  var n = Number(value)
  if (!isFinite(n)) return lo
  return Math.max(lo, Math.min(hi, n))
}

function escapeRe(text) {
  return String(text).replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}

// Markup-shaped engine output must never reach a shared text sink (tooltips,
// notifications) whose Text format the plugin cannot set. Strips the three
// characters rich-text recognises and flattens whitespace; length-capped.
function neutralize(text) {
  return String(text === undefined || text === null ? "" : text)
    .replace(/[<>&]/g, "")
    .replace(/\s+/g, " ")
    .slice(0, NEUTRALIZE_MAX)
}

// A name is command-safe when it is a plain, bounded string: no control
// characters, no NUL, not empty, not absurdly long. Engines pass names to
// Process argv arrays (never a shell string), so spaces and punctuation are
// legal — virsh names like "HubN OPNSense" must survive.
function validName(name) {
  if (typeof name !== "string") return false
  var trimmed = name.trim()
  if (trimmed.length === 0 || name.length > NAME_MAX) return false
  for (var i = 0; i < name.length; i++) {
    var code = name.charCodeAt(i)
    if (code < 0x20 || code === 0x7f) return false
  }
  return true
}

function safeJson(text) {
  var raw = String(text === undefined || text === null ? "" : text)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  try {
    return JSON.parse(raw)
  } catch (e) {
    return null
  }
}

function safeJsonLines(text) {
  var raw = String(text === undefined || text === null ? "" : text)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  var out = []
  var lines = raw.split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line || line.length > 8192) continue
    try {
      out.push(JSON.parse(line))
    } catch (e) {
      // Not JSON — skip. The engine's error classification uses stderr.
    }
  }
  return out
}

// ---- State normalization ----
// Canonical states: running, paused, restarting, transition, stopped, other.
// Everything maps into these so the panel, filters, and sort share one idea.

var LXD_STATE_MAP = {
  "Running": "running",
  "Stopped": "stopped",
  "Frozen": "paused",
  "Restarting": "restarting",
  "Starting": "transition",
  "Stopping": "transition",
  "Aborted": "other",
  "Error": "other",
  "Failing": "other",
  "Success": "stopped"
}

// Status codes from the LXD API, used when the text is unknown.
var LXD_CODE_MAP = {
  102: "stopped",
  103: "running",
  110: "paused"
}

var VIRSH_STATE_LIST = [
  "in shutdown", "in migrate", "pmsuspended", "shut off", "running",
  "rebooting", "dying", "crashed", "paused", "blocked", "idle", "suspended"
]

var VIRSH_STATE_MAP = {
  "running": "running",
  "idle": "running",
  "blocked": "running",
  "paused": "paused",
  "pmsuspended": "paused",
  "suspended": "paused",
  "in shutdown": "transition",
  "in migrate": "transition",
  "shut off": "stopped",
  "crashed": "other",
  "dying": "other",
  "rebooting": "restarting"
}

var DOCKER_STATE_MAP = {
  "running": "running",
  "paused": "paused",
  "restarting": "restarting",
  "created": "stopped",
  "exited": "stopped",
  "dead": "other",
  "removing": "transition"
}

// ---- LXD / Incus ----
// Source: `lxc query /1.0/instances?recursion=2` — one JSON array holding the
// full list AND per-instance state (cpu/memory usage), so lists and stats come
// from a single call. `lxc list --format json` parses identically.

function lxdState(inst) {
  var status = String((inst && inst.status) || "")
  if (LXD_STATE_MAP[status]) return LXD_STATE_MAP[status]
  var code = Number(inst && inst.status_code)
  if (LXD_CODE_MAP[code]) return LXD_CODE_MAP[code]
  return status ? "other" : "stopped"
}

function lxdAddresses(inst) {
  var net = inst && inst.state && inst.state.network
  var out = []
  if (!net || typeof net !== "object") return out
  for (var iface in net) {
    var addresses = net[iface] && net[iface].addresses
    if (!Array.isArray(addresses)) continue
    for (var i = 0; i < addresses.length; i++) {
      var address = addresses[i]
      if (!address || address.family !== "inet") continue
      if (address.scope !== "global" && address.scope !== "link") continue
      var ip = String(address.address || "")
      if (ip && out.indexOf(ip) === -1) out.push(ip)
      if (out.length >= 2) return out
    }
  }
  return out
}

function parseLxdQuery(text) {
  var arr = safeJson(text)
  if (!Array.isArray(arr)) return []
  var out = []
  for (var i = 0; i < arr.length && out.length < MAX_INSTANCES; i++) {
    var inst = arr[i]
    if (!inst) continue
    var name = String(inst.name || "")
    if (!validName(name)) continue
    var state = (inst.state && typeof inst.state === "object") ? inst.state : {}
    var config = (inst.config && typeof inst.config === "object") ? inst.config : {}
    var memUsed = Number(state.memory && state.memory.usage) || 0
    var memLimit = Number(state.memory && state.memory.total) || 0
    if (memLimit <= memUsed) memLimit = 0 // stopped instances report 0/0
    var detail = String(config["image.description"] || config["image.os"] || "").trim()
    out.push({
      engine: "lxd",
      kind: inst.type === "virtual-machine" ? "vm" : "container",
      name: name,
      state: lxdState(inst),
      stateText: String(inst.status || ""),
      detail: detail.slice(0, 160),
      os: String(config["image.os"] || "").trim(),
      addresses: lxdAddresses(inst),
      pid: Number(state.pid) || 0,
      processes: Number(state.processes) || 0,
      cpuTimeNs: Number(state.cpu && state.cpu.usage) || 0,
      memUsed: memUsed,
      memLimit: memLimit,
      exitCode: undefined,
      health: undefined
    })
  }
  return out
}

// ---- libvirt ----
// Source: `virsh -c qemu:///system list --all` — a column table whose Name
// column may contain spaces ("HubN OPNSense"), so the state is matched as a
// known trailing phrase rather than a split token.

var virshStateRe = null

function virshStateRegex() {
  if (!virshStateRe) {
    var sorted = VIRSH_STATE_LIST.slice().sort(function(a, b) { return b.length - a.length })
    virshStateRe = new RegExp("^\\s*(-|\\d+)\\s+(.+?)\\s+(" + sorted.map(escapeRe).join("|") + ")\\s*$")
  }
  return virshStateRe
}

function parseVirshList(text) {
  var raw = String(text === undefined || text === null ? "" : text)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  var out = []
  var lines = raw.split(/\r?\n/)
  var re = virshStateRegex()
  for (var i = 0; i < lines.length && out.length < MAX_INSTANCES; i++) {
    var line = lines[i]
    if (!line) continue
    if (/^\s*Id\s+Name\s+State/.test(line)) continue
    if (/^[-\s]+$/.test(line)) continue
    var match = re.exec(line)
    if (!match) continue
    var name = match[2].trim()
    if (!validName(name)) continue
    var stateText = match[3]
    var mapped = VIRSH_STATE_MAP[stateText] || "other"
    out.push({
      engine: "libvirt",
      kind: "vm",
      name: name,
      state: mapped,
      stateText: stateText,
      detail: match[1] === "-" ? "" : "id " + match[1],
      os: "",
      addresses: [],
      pid: 0,
      processes: 0,
      cpuTimeNs: 0,
      memUsed: 0,
      memLimit: 0,
      exitCode: undefined,
      health: undefined
    })
  }
  return out
}

// Source: `virsh domstats --cpu-total --balloon` (all running domains).
//   Domain: 'debian13'
//     balloon.current=2097152   (KiB)
//     balloon.maximum=4194304   (KiB)
//     balloon.rss=1234567       (KiB)
//     cpu.time=1234567890       (ns, cumulative)
function parseVirshDomstats(text) {
  var raw = String(text === undefined || text === null ? "" : text)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  var out = {}
  var current = null
  var lines = raw.split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    var domainMatch = /^Domain: '(.*)'\s*$/.exec(line)
    if (domainMatch) {
      current = validName(domainMatch[1]) ? domainMatch[1] : null
      if (current) out[current] = { cpuTimeNs: 0, memKiB: 0, memMaxKiB: 0, rssKiB: 0 }
      continue
    }
    var statMatch = /^\s+([A-Za-z0-9_.]+)=(-?\d+)\s*$/.exec(line)
    if (!statMatch || !current) continue
    var key = statMatch[1]
    var value = Number(statMatch[2])
    var slot = out[current]
    if (key === "cpu.time") slot.cpuTimeNs = value
    else if (key === "balloon.current") slot.memKiB = value
    else if (key === "balloon.maximum") slot.memMaxKiB = value
    else if (key === "balloon.rss") slot.rssKiB = value
  }
  return out
}

// ---- Docker / Podman ----
// Source: `docker ps -a --format '{{json .}}'` — one JSON object per line.

function dockerHealth(statusText) {
  var match = /\((healthy|unhealthy|starting)\)/.exec(String(statusText || ""))
  return match ? match[1] : null
}

function dockerExitCode(statusText) {
  var match = /Exited \((\d+)\)/.exec(String(statusText || ""))
  if (!match) return undefined
  var code = Number(match[1])
  return isFinite(code) ? code : undefined
}

// Published host ports: "0.0.0.0:8080->80/tcp, :::8080->80/tcp" → ["8080"].
function dockerHostPorts(portsText) {
  var out = []
  var re = /:([0-9]+)->/g
  var raw = String(portsText || "")
  var match
  while ((match = re.exec(raw)) !== null && out.length < 12) {
    if (out.indexOf(match[1]) === -1) out.push(match[1])
  }
  return out
}

function parseDockerLines(text, engineId) {
  var lines = safeJsonLines(text)
  var out = []
  for (var i = 0; i < lines.length && out.length < MAX_INSTANCES; i++) {
    var item = lines[i]
    if (!item || typeof item !== "object") continue
    var names = String(item.Names || item.names || "")
    var name = names.split(",")[0].trim()
    if (!validName(name)) continue
    var dockerState = String(item.State || item.state || "").toLowerCase()
    var statusText = String(item.Status || item.status || dockerState)
    out.push({
      engine: engineId,
      kind: "container",
      name: name,
      state: DOCKER_STATE_MAP[dockerState] || "other",
      stateText: statusText,
      detail: String(item.Image || item.image || "").slice(0, 160),
      os: "",
      addresses: [],
      pid: 0,
      processes: 0,
      cpuTimeNs: 0,
      memUsed: 0,
      memLimit: 0,
      exitCode: dockerExitCode(statusText),
      health: dockerHealth(statusText),
      id: String(item.ID || item.id || "").slice(0, 64),
      ports: dockerHostPorts(item.Ports || item.ports)
    })
  }
  return out
}

// Docker size strings: "12.3MiB", "1.5GiB", "966B", older "12.3 MB".
function parseSize(text) {
  var match = /^([0-9]*\.?[0-9]+)\s*([A-Za-z]+)$/.exec(String(text || "").trim())
  if (!match) return NaN
  var value = parseFloat(match[1])
  var units = {
    "B": 1,
    "KiB": 1024, "MiB": 1048576, "GiB": 1073741824, "TiB": 1099511627776, "PiB": 1125899906842624,
    "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "PB": 1e15
  }
  var factor = units[match[2]]
  if (factor === undefined) return NaN
  return value * factor
}

// Source: `docker stats --no-stream --format '{{json .}}'`.
// CPUPerc is per single core; MemUsage is "used / limit".
function parseDockerStats(text) {
  var lines = safeJsonLines(text)
  var out = {}
  for (var i = 0; i < lines.length; i++) {
    var item = lines[i]
    if (!item || typeof item !== "object") continue
    var name = String(item.Name || item.name || "").trim()
    if (!validName(name)) continue
    var cpuPct = parseFloat(String(item.CPUPerc || item.cpu_perc || "0").replace("%", ""))
    var memParts = String(item.MemUsage || "").split(" / ")
    var memUsed = parseSize(memParts[0])
    var memLimit = memParts.length > 1 ? parseSize(memParts[1]) : NaN
    out[name] = {
      cpuPercCore: isFinite(cpuPct) ? cpuPct : 0,
      memUsed: isFinite(memUsed) ? memUsed : 0,
      memLimit: isFinite(memLimit) ? memLimit : 0
    }
  }
  return out
}

// ---- systemd machined ----
// Source: `machinectl list --no-legend` — whitespace columns:
// NAME TYPE CLASS SERVICE OS VERSION ADDRESSES. Machines only appear while
// registered (running). Names may not contain spaces (hostname rules).
function parseMachinectl(text) {
  var raw = String(text === undefined || text === null ? "" : text)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  var out = []
  var lines = raw.split(/\r?\n/)
  for (var i = 0; i < lines.length && out.length < MAX_INSTANCES; i++) {
    var line = lines[i].trim()
    if (!line) continue
    var columns = line.split(/\s+/)
    if (columns.length < 2) continue
    var name = columns[0]
    if (!validName(name)) continue
    var type = columns[1]
    var service = columns.length > 3 ? columns[3] : ""
    out.push({
      engine: "machined",
      kind: type === "vm" ? "vm" : "container",
      name: name,
      state: "running",
      stateText: "running",
      detail: service ? service : type,
      service: service,
      os: "",
      addresses: [],
      pid: 0,
      processes: 0,
      cpuTimeNs: 0,
      memUsed: 0,
      memLimit: 0,
      exitCode: undefined,
      health: undefined
    })
  }
  return out
}

// libvirt registers its domains with machined under the service "libvirt"
// (or "libvirt-qemu") with names like "qemu-<id>-<domain>" — the libvirt
// section already lists those, so they never show twice.

// systemd lowercases and truncates machine names to 64 characters, so
// comparisons use that form.
function machineNameKey(name) {
  return String(name || "").slice(0, 64).toLowerCase()
}

function libvirtOwned(record) {
  return /^libvirt/i.test(String(record.service || ""))
}

// The domain inside a machined-registered libvirt VM's machine name.
function machineDomainAlias(name) {
  var match = /^qemu-\d+-(.+)$/.exec(String(name || ""))
  return match ? machineNameKey(match[1]) : null
}

function dedupeMachined(records, virshNames) {
  var seen = {}
  var provided = Array.isArray(virshNames) && virshNames.length > 0
  if (provided) {
    for (var i = 0; i < virshNames.length; i++) seen[machineNameKey(virshNames[i])] = true
  }
  return records.filter(function(record) {
    if (libvirtOwned(record)) return false
    if (!provided) return true
    var alias = machineDomainAlias(record.name)
    if (alias && seen[alias]) return false
    return !seen[machineNameKey(record.name)]
  })
}

function sameNameSet(a, b) {
  if (!Array.isArray(a) || !Array.isArray(b)) return false
  if (a.length !== b.length) return false
  var seen = {}
  for (var i = 0; i < a.length; i++) seen[machineNameKey(a[i])] = true
  for (var j = 0; j < b.length; j++) {
    if (!seen[machineNameKey(b[j])]) return false
  }
  return true
}

// ---- Engine failure classification ----
// Engine QML reads stderr; this decides the card the panel shows.
function classifyEngineError(stderr) {
  var raw = String(stderr === undefined || stderr === null ? "" : stderr)
  if (raw.length > MAX_TEXT) raw = raw.slice(0, MAX_TEXT)
  var firstLine = ""
  var lines = raw.split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim()) { firstLine = lines[i].trim(); break }
  }
  // An engine that needs polkit authorization is "denied", distinct from a
  // daemon that is down: the panel explains the fix, and the engine backs
  // off instead of hammering an auth prompt.
  if (/interactive authentication|authentication required|polkit/i.test(raw)) {
    return { status: "denied", statusText: neutralize(firstLine) || "authentication required" }
  }
  if (/permission denied|access denied|not authorized|Access denied/i.test(raw)) {
    return { status: "denied", statusText: neutralize(firstLine) || "permission denied" }
  }
  if (/cannot connect|failed to connect|connection refused|is the docker daemon|daemon/i.test(raw)) {
    return { status: "error", statusText: neutralize(firstLine) || "daemon not reachable" }
  }
  if (/no such file|not found|not installed/i.test(raw)) {
    return { status: "error", statusText: neutralize(firstLine) || "engine not available" }
  }
  return { status: "error", statusText: neutralize(firstLine) || "engine failed" }
}

// ---- CPU math ----

// Cumulative-ns delta → percent of the whole machine. cores is the host's
// logical CPU count, so 100% means "all cores".
function cpuPercentFromDelta(prevNs, nextNs, elapsedMs, cores) {
  var delta = Number(nextNs) - Number(prevNs)
  var elapsed = Number(elapsedMs)
  var denom = Number(cores)
  if (!isFinite(delta) || delta <= 0 || !isFinite(elapsed) || elapsed <= 0) return 0
  if (!isFinite(denom) || denom < 1) denom = 1
  var pct = (delta / 1e9) / (elapsed / 1000) / denom * 100
  return clampNumber(pct, 0, 100)
}

// docker stats CPUPerc is relative to one core; make it machine-relative.
function normalizeCorePct(pct, cores) {
  var denom = Number(cores)
  if (!isFinite(denom) || denom < 1) denom = 1
  return clampNumber(Number(pct) / denom, 0, 100)
}

// ---- Filters, sort, aggregates ----

function isProblem(record) {
  if (!record) return false
  if (record.health === "unhealthy") return true
  if (typeof record.exitCode === "number" && record.exitCode > 0) return true
  return record.state === "other"
}

var STATE_RANK = { running: 0, restarting: 1, transition: 2, paused: 3, stopped: 4, other: 5 }

function sortInstances(records) {
  return records.slice().sort(function(a, b) {
    // Explicit undefined check: running's rank is 0, which `|| 6` would eat.
    var rankA = STATE_RANK[a.state] !== undefined ? STATE_RANK[a.state] : 6
    var rankB = STATE_RANK[b.state] !== undefined ? STATE_RANK[b.state] : 6
    var rank = rankA - rankB
    if (rank !== 0) return rank
    if (a.name < b.name) return -1
    if (a.name > b.name) return 1
    return 0
  })
}

function filterInstances(records, mode, query) {
  var out = []
  var needle = String(query || "").trim().toLowerCase()
  for (var i = 0; i < records.length; i++) {
    var record = records[i]
    if (mode === "running" && record.state !== "running") continue
    if (mode === "stopped" && record.state !== "stopped" && record.state !== "paused") continue
    if (mode === "problems" && !isProblem(record)) continue
    if (needle) {
      var haystack = (record.name + " " + record.detail + " " + record.stateText + " " + record.os).toLowerCase()
      if (haystack.indexOf(needle) === -1) continue
    }
    out.push(record)
  }
  return sortInstances(out)
}

// Per-engine summary for the header: running count plus summed machine-share
// CPU and memory of running instances. stats: {name: {cpuPct, memUsed}}.
function engineSummary(records, stats) {
  var result = { count: records.length, running: 0, problems: 0, cpuPct: 0, memUsed: 0 }
  for (var i = 0; i < records.length; i++) {
    var record = records[i]
    if (record.state === "running") result.running++
    if (isProblem(record)) result.problems++
    var stat = stats && stats[record.name]
    if (record.state === "running" && stat) {
      result.cpuPct += Number(stat.cpuPct) || 0
      result.memUsed += Number(stat.memUsed) || 0
    }
  }
  result.cpuPct = clampNumber(result.cpuPct, 0, 100)
  return result
}

// ---- Transitions (notifications) ----
// prev/next: map "engine\tname" → {state, health}. Interesting events only:
// running→stopped, and health flips to unhealthy.

function stateTransitions(prev, next) {
  var events = []
  for (var key in next) {
    var before = prev && prev[key]
    var after = next[key]
    if (!before) continue
    if (before.state === "running" && after.state !== "running") {
      events.push({ engine: after.engine, name: after.name, kind: "stopped", text: after.stateText })
    }
    if (before.health === "healthy" && after.health === "unhealthy") {
      events.push({ engine: after.engine, name: after.name, kind: "unhealthy", text: after.stateText })
    }
  }
  return events
}

// ---- Glance rows ----
// The hover card's list: running instances, busiest first. Rows without
// stats yet (docker/virsh before the first sample lands) sort as idle.

var GLANCE_ROW_LIMIT = 10

function sortGlanceRows(rows) {
  return rows.slice().sort(function(a, b) {
    var difference = (Number(b.cpuPct) || 0) - (Number(a.cpuPct) || 0)
    if (difference !== 0) return difference
    if (a.name < b.name) return -1
    if (a.name > b.name) return 1
    return 0
  })
}

// ---- Formatting ----
// fmt is an optional (value, decimals) → string from I18n.formatNumber;
// without it, plain digits stand.

function formatBytes(bytes, fmt, decimals) {
  var value = Number(bytes)
  if (!isFinite(value) || value < 0) value = 0
  var units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]
  var unit = 0
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024
    unit++
  }
  var places = typeof decimals === "number" ? decimals : (unit === 0 ? 0 : value >= 100 ? 0 : 1)
  var formatted = typeof fmt === "function" ? fmt(value, places) : value.toFixed(places)
  return formatted + " " + units[unit]
}

function formatPct(pct, fmt) {
  var value = clampNumber(pct, 0, 100)
  var places = value >= 10 ? 0 : 1
  return (typeof fmt === "function" ? fmt(value, places) : value.toFixed(places)) + "%"
}

if (typeof module !== "undefined") {
  module.exports = {
    neutralize: neutralize,
    validName: validName,
    parseLxdQuery: parseLxdQuery,
    parseVirshList: parseVirshList,
    parseVirshDomstats: parseVirshDomstats,
    parseDockerLines: parseDockerLines,
    parseDockerStats: parseDockerStats,
    parseMachinectl: parseMachinectl,
    dedupeMachined: dedupeMachined,
    sameNameSet: sameNameSet,
    classifyEngineError: classifyEngineError,
    dockerHealth: dockerHealth,
    dockerExitCode: dockerExitCode,
    dockerHostPorts: dockerHostPorts,
    parseSize: parseSize,
    cpuPercentFromDelta: cpuPercentFromDelta,
    normalizeCorePct: normalizeCorePct,
    isProblem: isProblem,
    filterInstances: filterInstances,
    sortInstances: sortInstances,
    engineSummary: engineSummary,
    stateTransitions: stateTransitions,
    sortGlanceRows: sortGlanceRows,
    GLANCE_ROW_LIMIT: GLANCE_ROW_LIMIT,
    formatBytes: formatBytes,
    formatPct: formatPct,
    machineNameKey: machineNameKey
  }
}
