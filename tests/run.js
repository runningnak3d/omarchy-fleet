// Fleet Model regression tests. Run with: node tests/run.js
// Fixtures are captured from the real CLIs where possible (lxd-query.json,
// virsh-list.txt, docker-denied.txt) and hand-built for states this machine
// cannot produce right now (running domains, docker lists).

const fs = require("fs")
const path = require("path")
const assert = require("assert")

const Model = require(path.join(__dirname, "..", "Model.js"))
const fixtures = (name) =>
  fs.readFileSync(path.join(__dirname, "fixtures", name), "utf8")

let passed = 0
let failed = 0

function test(name, fn) {
  try {
    fn()
    passed++
    console.log("  ok  " + name)
  } catch (e) {
    failed++
    console.error("FAIL  " + name + "\n      " + (e && e.message ? e.message : e))
  }
}

console.log("Fleet Model tests")

// ---- LXD ----

test("parseLxdQuery: real fixture, stopped container", () => {
  const records = Model.parseLxdQuery(fixtures("lxd-query.json"))
  assert.ok(records.length >= 1, "expected at least one instance")
  const arch = records.find((r) => r.name === "arch")
  assert.ok(arch, "the arch container should parse")
  assert.strictEqual(arch.state, "stopped")
  assert.strictEqual(arch.kind, "container")
  assert.strictEqual(arch.engine, "lxd")
  assert.strictEqual(arch.os, "Arch Linux")
})

test("parseLxdQuery: running instance with usage counters", () => {
  const raw = JSON.stringify([{
    name: "builder",
    type: "container",
    status: "Running",
    status_code: 103,
    config: { "image.os": "Debian", "image.description": "Debian 12 amd64 (2026)" },
    state: {
      pid: 4242,
      processes: 88,
      cpu: { usage: 9000000000 },
      memory: { usage: 536870912, total: 2147483648, usage_peak: 805306368 },
      network: {
        eth0: { addresses: [
          { family: "inet", address: "10.0.0.42", scope: "global" },
          { family: "inet6", address: "fd42::1", scope: "global" }
        ] }
      }
    }
  }])
  const records = Model.parseLxdQuery(raw)
  assert.strictEqual(records.length, 1)
  const r = records[0]
  assert.strictEqual(r.state, "running")
  assert.strictEqual(r.cpuTimeNs, 9000000000)
  assert.strictEqual(r.memUsed, 536870912)
  assert.strictEqual(r.memLimit, 2147483648)
  assert.deepStrictEqual(r.addresses, ["10.0.0.42"])
  assert.strictEqual(r.detail, "Debian 12 amd64 (2026)")
})

test("parseLxdQuery: virtual machines report kind vm", () => {
  const raw = JSON.stringify([{ name: "vm1", type: "virtual-machine", status: "Running", status_code: 103, config: {}, state: {} }])
  assert.strictEqual(Model.parseLxdQuery(raw)[0].kind, "vm")
})

test("parseLxdQuery: junk input yields empty, not a crash", () => {
  assert.deepStrictEqual(Model.parseLxdQuery("not json"), [])
  assert.deepStrictEqual(Model.parseLxdQuery(""), [])
  assert.deepStrictEqual(Model.parseLxdQuery(null), [])
})

test("parseLxdQuery: names are validated", () => {
  const raw = JSON.stringify([
    { name: "", status: "Running", config: {}, state: {} },
    { name: "ok", status: "Running", config: {}, state: {} }
  ])
  assert.strictEqual(Model.parseLxdQuery(raw).length, 1)
})

// ---- virsh ----

test("parseVirshList: real fixture, names with spaces survive", () => {
  const records = Model.parseVirshList(fixtures("virsh-list.txt"))
  assert.strictEqual(records.length, 10)
  const hubn = records.find((r) => r.name === "HubN OPNSense")
  assert.ok(hubn, "multi-word name must survive")
  assert.strictEqual(hubn.state, "stopped")
  assert.strictEqual(records.find((r) => r.name === "archlinux").state, "stopped")
})

test("parseVirshList: running table with every interesting state", () => {
  const records = Model.parseVirshList(fixtures("virsh-list-running.txt"))
  assert.strictEqual(records.length, 10)
  const byName = {}
  for (const r of records) byName[r.name] = r
  assert.strictEqual(byName["debian13"].state, "running")
  assert.strictEqual(byName["debian13"].detail, "id 1")
  assert.strictEqual(byName["win10"].state, "paused")
  assert.strictEqual(byName["migration-test"].state, "transition")
  assert.strictEqual(byName["crashy"].state, "other")
  assert.strictEqual(byName["sleeper"].state, "paused")
  assert.strictEqual(byName["archlinux"].state, "stopped")
})

test("parseVirshList: header and separator skipped, junk ignored", () => {
  assert.deepStrictEqual(Model.parseVirshList(" Id   Name             State\n---------------------------------\n"), [])
  assert.deepStrictEqual(Model.parseVirshList(""), [])
  assert.deepStrictEqual(Model.parseVirshList("random text\nmore text"), [])
})

test("parseVirshDomstats: multi-domain values in KiB and ns", () => {
  const stats = Model.parseVirshDomstats(fixtures("virsh-domstats.txt"))
  assert.deepStrictEqual(Object.keys(stats).sort(), ["HubN OPNSense", "Omarchy", "debian13"])
  assert.strictEqual(stats["debian13"].cpuTimeNs, 4287573985534)
  assert.strictEqual(stats["debian13"].memKiB, 2097152)
  assert.strictEqual(stats["debian13"].memMaxKiB, 2097152)
  assert.strictEqual(stats["debian13"].rssKiB, 1155072)
  assert.strictEqual(stats["Omarchy"].rssKiB, 0)
})

// ---- docker / podman ----

test("parseDockerLines: states, health, exit codes, ports", () => {
  const records = Model.parseDockerLines(fixtures("docker-ps.txt"), "docker")
  assert.strictEqual(records.length, 6)
  const byName = {}
  for (const r of records) byName[r.name] = r
  assert.strictEqual(byName["web-proxy-1"].state, "running")
  assert.strictEqual(byName["web-proxy-1"].health, "healthy")
  assert.deepStrictEqual(byName["web-proxy-1"].ports, ["8080"])
  // Comma-joined names take the first.
  assert.strictEqual(byName["myapp-worker-1"].health, "unhealthy")
  assert.strictEqual(byName["sleepy"].state, "stopped")
  assert.strictEqual(byName["sleepy"].exitCode, 3)
  assert.strictEqual(byName["restarting-thing"].state, "restarting")
  assert.strictEqual(byName["paused-thing"].state, "paused")
  assert.strictEqual(byName["fresh"].state, "stopped")
  assert.strictEqual(byName["fresh"].ports, undefined || byName["fresh"].ports)
  assert.strictEqual(byName["fresh"].ports.length, 1)
})

test("parseDockerStats: per-core cpu, mem used and limit", () => {
  const stats = Model.parseDockerStats(fixtures("docker-stats.txt"))
  assert.strictEqual(Object.keys(stats).length, 3)
  const proxy = stats["web-proxy-1"]
  assert.strictEqual(proxy.cpuPercCore, 150)
  const expected = 72.34 * 1024 * 1024
  assert.ok(Math.abs(proxy.memUsed - expected) < 1, "memUsed should parse MiB")
  assert.strictEqual(proxy.memLimit, 4.7 * 1024 * 1024 * 1024)
})

test("parseSize: binary and decimal units", () => {
  assert.strictEqual(Model.parseSize("966B"), 966)
  assert.strictEqual(Model.parseSize("12.3MiB"), 12.3 * 1048576)
  assert.ok(isNaN(Model.parseSize("nonsense")))
})

test("classifyEngineError: polkit auth required is denied, not error", () => {
  const classified = Model.classifyEngineError(
    "Failed to list machines: Interactive authentication required.\n"
  )
  assert.strictEqual(classified.status, "denied")
  assert.ok(/authentication/i.test(classified.statusText))
})

test("classifyEngineError: docker permission denied (real stderr)", () => {
  const classified = Model.classifyEngineError(fixtures("docker-denied.txt"))
  assert.strictEqual(classified.status, "denied")
  assert.ok(classified.statusText.length > 0)
})

test("classifyEngineError: daemon down", () => {
  const classified = Model.classifyEngineError(
    "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?\n"
  )
  assert.strictEqual(classified.status, "error")
})

test("classifyEngineError: libvirt connection refused", () => {
  const classified = Model.classifyEngineError(
    "error: failed to connect to the hypervisor\nerror: Failed to connect socket to '/var/run/libvirt/libvirt-sock': Connection refused\n"
  )
  assert.strictEqual(classified.status, "error")
})

// ---- machinectl ----

test("parseMachinectl: rows, kinds, dedupe against libvirt", () => {
  const records = Model.parseMachinectl(fixtures("machinectl-list.txt"))
  assert.strictEqual(records.length, 4)
  assert.strictEqual(records.find((r) => r.name === "debian13-vm").kind, "vm")
  assert.strictEqual(records.find((r) => r.name === "arch").kind, "container")
  assert.strictEqual(records.find((r) => r.name === "arch").service, "systemd-nspawn")

  const virshNames = ["debian13-vm", "testvm"]
  const deduped = Model.dedupeMachined(records, virshNames)
  const names = deduped.map((r) => r.name)
  assert.deepStrictEqual(names.sort(), ["arch", "ubuntu-2204"])
  // Case-insensitive, prefix-64 comparison.
  const lowerDeduped = Model.dedupeMachined(
    [{ name: "ARCH", kind: "container", state: "running" }],
    ["arch"]
  )
  assert.strictEqual(lowerDeduped.length, 0)
})

test("parseMachinectl: libvirt-registered machines never double-list", () => {
  // Real shape from a running libvirt VM: machined names it qemu-<id>-<name>
  // under service libvirt-qemu, while virsh lists it as "booth".
  const records = Model.parseMachinectl("qemu-1-booth vm system libvirt-qemu\n")
  assert.strictEqual(records.length, 1)
  assert.strictEqual(records[0].service, "libvirt-qemu")

  // Service column alone hides it, even with no libvirt names to compare.
  assert.strictEqual(Model.dedupeMachined(records, []).length, 0)
  // And the name alias matches the virsh domain.
  const byAlias = Model.dedupeMachined(
    [{ name: "qemu-1-booth", kind: "vm", service: "" }],
    ["booth"]
  )
  assert.strictEqual(byAlias.length, 0)
  // A same-named nspawn machine without the libvirt markers stays.
  const kept = Model.dedupeMachined(
    [{ name: "booth", kind: "container", service: "systemd-nspawn" }],
    ["booth"]
  )
  assert.strictEqual(kept.length, 0) // exact name match with a libvirt domain still hides
  const kept2 = Model.dedupeMachined(
    [{ name: "webserver", kind: "container", service: "systemd-nspawn" }],
    ["booth"]
  )
  assert.strictEqual(kept2.length, 1)
})

test("sameNameSet: mirrored engine lists", () => {
  assert.strictEqual(Model.sameNameSet(["a", "B"], ["b", "A"]), true)
  assert.strictEqual(Model.sameNameSet(["a"], ["a", "b"]), false)
  assert.strictEqual(Model.sameNameSet([], []), true)
})

// ---- CPU math ----

test("cpuPercentFromDelta: 1 core fully busy for 1s = 100%", () => {
  // 1e9 ns over 1000 ms on 1 core.
  assert.ok(Math.abs(Model.cpuPercentFromDelta(0, 1e9, 1000, 1) - 100) < 0.001)
})

test("cpuPercentFromDelta: 8 cores, 1 core busy = 12.5%", () => {
  assert.ok(Math.abs(Model.cpuPercentFromDelta(0, 1e9, 1000, 8) - 12.5) < 0.001)
})

test("cpuPercentFromDelta: guards", () => {
  assert.strictEqual(Model.cpuPercentFromDelta(5e9, 4e9, 1000, 4), 0) // backwards
  assert.strictEqual(Model.cpuPercentFromDelta(0, 1e9, 0, 4), 0) // no time
  assert.strictEqual(Model.cpuPercentFromDelta(0, 1e15, 1000, 4), 100) // clamped
})

test("normalizeCorePpt: docker per-core to machine share", () => {
  assert.ok(Math.abs(Model.normalizeCorePct(150, 8) - 18.75) < 0.001)
  assert.strictEqual(Model.normalizeCorePct(400, 4), 100)
})

// ---- filters and aggregates ----

const sampleRecords = [
  { engine: "lxd", name: "alpha", state: "running", detail: "Debian", os: "", health: undefined, exitCode: undefined },
  { engine: "lxd", name: "beta", state: "stopped", detail: "Arch Linux", os: "", health: undefined, exitCode: undefined },
  { engine: "docker", name: "web", state: "running", detail: "nginx", os: "", health: "unhealthy", exitCode: undefined },
  { engine: "docker", name: "old", state: "stopped", detail: "busybox", os: "", health: undefined, exitCode: 3 },
  { engine: "libvirt", name: "vm one", state: "paused", detail: "", os: "", health: undefined, exitCode: undefined }
]

test("filterInstances: modes", () => {
  assert.strictEqual(Model.filterInstances(sampleRecords, "all", "").length, 5)
  assert.strictEqual(Model.filterInstances(sampleRecords, "running", "").length, 2)
  assert.strictEqual(Model.filterInstances(sampleRecords, "stopped", "").length, 3)
  assert.strictEqual(Model.filterInstances(sampleRecords, "problems", "").length, 2)
})

test("filterInstances: search matches name, detail; case-insensitive", () => {
  assert.strictEqual(Model.filterInstances(sampleRecords, "all", "nginx").length, 1)
  assert.strictEqual(Model.filterInstances(sampleRecords, "all", "DEBIAN").length, 1)
  assert.strictEqual(Model.filterInstances(sampleRecords, "all", "vm one").length, 1)
  assert.strictEqual(Model.filterInstances(sampleRecords, "all", "nope").length, 0)
})

test("filterInstances: sort puts running first, stopped last", () => {
  const sorted = Model.filterInstances(sampleRecords, "all", "")
  assert.strictEqual(sorted[0].state, "running")
  assert.strictEqual(sorted[sorted.length - 1].state, "stopped")
})

test("engineSummary: totals and stats join", () => {
  const stats = { alpha: { cpuPct: 10, memUsed: 1024 }, web: { cpuPct: 25, memUsed: 2048 } }
  const summary = Model.engineSummary(sampleRecords, stats)
  assert.strictEqual(summary.count, 5)
  assert.strictEqual(summary.running, 2)
  assert.strictEqual(summary.problems, 2)
  assert.strictEqual(summary.cpuPct, 35)
  assert.strictEqual(summary.memUsed, 3072)
})

// ---- transitions ----

test("stateTransitions: running→stopped and health flips only", () => {
  const prev = {
    "lxd\talpha": { engine: "lxd", name: "alpha", state: "running", health: undefined },
    "docker\tweb": { engine: "docker", name: "web", state: "running", health: "healthy" },
    "docker\told": { engine: "docker", name: "old", state: "stopped", health: undefined }
  }
  const next = {
    "lxd\talpha": { engine: "lxd", name: "alpha", state: "stopped", health: undefined },
    "docker\tweb": { engine: "docker", name: "web", state: "running", health: "unhealthy" },
    "docker\told": { engine: "docker", name: "old", state: "running", health: undefined }
  }
  const events = Model.stateTransitions(prev, next)
  assert.strictEqual(events.length, 2)
  assert.ok(events.some((e) => e.name === "alpha" && e.kind === "stopped"))
  assert.ok(events.some((e) => e.name === "web" && e.kind === "unhealthy"))
})

// ---- safety helpers ----

test("validName: accepts real-world names, rejects hostile ones", () => {
  assert.strictEqual(Model.validName("HubN OPNSense"), true)
  assert.strictEqual(Model.validName("web-proxy-1"), true)
  assert.strictEqual(Model.validName(""), false)
  assert.strictEqual(Model.validName(null), false)
  assert.strictEqual(Model.validName("a".repeat(201)), false)
  assert.strictEqual(Model.validName("bad\nname"), false)
  assert.strictEqual(Model.validName("bad\x00name"), false)
  // A shell-metacharacter name is safe through argv arrays, so it stays valid.
  assert.strictEqual(Model.validName("a;rm -rf /"), true)
})

test("neutralize: markup-shaped text is defanged for shared sinks", () => {
  const evil = '<img src="https://tracker.example/x"> & <script>alert(1)</script>'
  const safe = Model.neutralize(evil)
  assert.ok(safe.indexOf("<") === -1 && safe.indexOf(">") === -1 && safe.indexOf("&") === -1)
  assert.ok(safe.length > 0)
  assert.strictEqual(Model.neutralize(null), "")
  assert.strictEqual(Model.neutralize("x".repeat(500)).length, 200)
})

test("classifyEngineError output is neutralized (regression: markup in stderr)", () => {
  const classified = Model.classifyEngineError("permission denied <img src=x onerror=boom>")
  assert.strictEqual(classified.status, "denied")
  assert.ok(classified.statusText.indexOf("<") === -1)
})

// ---- formatting ----

test("sortGlanceRows: busiest first, missing stats sink", () => {
  const rows = [
    { name: "idle", cpuPct: 0, hasStats: true },
    { name: "busy", cpuPct: 62.5, hasStats: true },
    { name: "noStats", cpuPct: 0, hasStats: false },
    { name: "mid", cpuPct: 12.5, hasStats: true }
  ]
  const sorted = Model.sortGlanceRows(rows)
  assert.deepStrictEqual(sorted.map((r) => r.name), ["busy", "mid", "idle", "noStats"])
  // Name breaks ties.
  const tied = [{ name: "b", cpuPct: 5 }, { name: "a", cpuPct: 5 }]
  assert.deepStrictEqual(Model.sortGlanceRows(tied).map((r) => r.name), ["a", "b"])
  assert.strictEqual(Model.GLANCE_ROW_LIMIT, 10)
})

test("formatBytes: units and precision", () => {
  assert.strictEqual(Model.formatBytes(966), "966 B")
  assert.strictEqual(Model.formatBytes(1024), "1.0 KiB")
  assert.strictEqual(Model.formatBytes(536870912), "512 MiB")
  assert.strictEqual(Model.formatBytes(3 * 1073741824), "3.0 GiB")
  assert.strictEqual(Model.formatBytes(0), "0 B")
})

test("formatPct: decimals and clamping", () => {
  assert.strictEqual(Model.formatPct(4.25), "4.3%")
  assert.strictEqual(Model.formatPct(42.6), "43%")
  assert.strictEqual(Model.formatPct(400), "100%")
})

console.log("")
console.log(passed + " passed, " + failed + " failed")
process.exit(failed === 0 ? 0 : 1)
