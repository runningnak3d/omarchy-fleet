# Fleet

One bar widget for every container and VM on the machine: LXD (and Incus),
libvirt/QEMU, Docker, Podman, and systemd machines (`machinectl`) — listed
together, controlled together, watched together.

A server glyph in the bar shows `running/total` across all engines; it turns
urgent when something running is unhealthy, exited non-zero, or crashed.
Hovering the mark for a moment opens a passive glance card — every running
instance with live CPU/RAM, busiest first, engine trouble lines, and the host
totals — which follows the pointer and leaves with it. Click opens the full
panel; right-click refreshes now.

## What the panel does

- **One section per engine**, each with live running counts. Engines that
  aren't installed stay hidden; ones that answer with an error say so.
- **Per-instance rows** with state, live CPU (machine-relative, not
  per-core) and memory, expandable details (image, OS, addresses, ports,
  exit codes, PIDs).
- **Actions**: start, stop, restart — per row and in bulk through
  multi-select. Paused containers resume; libvirt VMs shut down gracefully,
  with force-off and remove behind a two-click confirm.
- **Terminals, not popups**: consoles (`lxc console`, `virsh console`),
  shells (`lxc exec`, `docker exec`, `machinectl shell`), and logs
  (`docker logs -f`) open in your terminal via `omarchy-launch-terminal`.
  `virt-viewer` opens a VM's display when it's installed.
- **Live while open**: `docker events` and `virsh event --all --loop` stream
  changes as they happen; CPU/RAM re-sample on a fast timer. The closed
  widget costs one list poll per interval (default 15 s) and nothing at all
  when no engine is installed.
- **Published Docker ports** are one click away in the details.

## Privileges

Fleet never escalates. Everything runs as your user through the engine CLIs:

- **LXD** works out of the box if you're in the `lxd` group.
- **libvirt** uses `qemu:///system`, which the `libvirt` group grants.
- **Docker** needs socket access Omarchy deliberately doesn't grant by
  default: when the daemon refuses your user, the panel says so and
  explains the fix (docker group — root-equivalent — or rootless Docker).
- **machinectl** actions on system machines may prompt through polkit.

One subtlety found the hard way: once root-owned machines are registered
(any running libvirt VM), `machinectl list` requires the polkit action
`org.freedesktop.machine1.inspect-machines`, whose default is
`auth_admin_keep` — a background poll would pop a password dialog every
cycle. Fleet therefore lists machines with `--no-ask-password` (fails fast,
never prompts) and stops polling that engine once denied; only an explicit
refresh retries. Actions you click (poweroff, shell) still authenticate
normally — one prompt per deliberate click.

If you want the Machines section to work while VMs run, allow inspection
for active local sessions:

```javascript
// /etc/polkit-1/rules.d/60-fleet-machines.rules
polkit.addRule(function(action, subject) {
  if (action.id === "org.freedesktop.machine1.inspect-machines"
      && subject.local && subject.active) {
    return polkit.Result.YES;
  }
});
```

Commands are passed to `Process` as argv arrays — engine output is parsed as
data, never interpolated into a shell string — and every displayed text is
plain text.

## Install

```
omarchy plugin add https://github.com/runningnak3d/omarchy-fleet.git --enable
```

A Hyprland bind can open the panel from the keyboard:

```lua
-- ~/.config/hypr/bindings.lua
o.bind("SUPER + F", "Fleet", "omarchy-shell swango.fleet toggle")
```

`omarchy-shell swango.fleet refresh` re-polls every engine on demand.

## Remove

```
omarchy plugin remove swango.fleet
```

Saving any file under the plugin folder hot-reloads it; `omarchy-shell shell
reloadPlugins` forces a reload if one ever fails to apply.

## Settings

Per-widget options land in `shell.json` (the manifest schema surfaces them
in the widget settings UI where available), or use the CLI:

```sh
omarchy bar set swango.fleet intervalSec 30
omarchy bar set swango.fleet statsIntervalSec 2
omarchy bar set swango.fleet notify true --json
omarchy bar set swango.fleet readOnly true --json
omarchy bar set swango.fleet showWhenEmpty true --json
omarchy bar set swango.fleet engines '["lxd","libvirt"]' --json
```

| Setting | Default | Meaning |
| --- | --- | --- |
| `intervalSec` | 15 | Closed-widget list refresh |
| `statsIntervalSec` | 3 | CPU/RAM sampling while the panel is open |
| `notify` | false | Desktop notification when a running instance stops or goes unhealthy |
| `readOnly` | false | Disable every mutating action |
| `showWhenEmpty` | false | Stay visible with nothing running |
| `engines` | all | Subset to manage, e.g. `["lxd","libvirt"]` |

The panel's lock button is a session-scoped read-only toggle; the setting is
the persistent one.

## Notes

- Docker and Podman are separate sections; when both CLIs answer with the
  same containers (podman-docker shim), the duplicate is hidden.
- `machinectl list` also shows libvirt-registered machines — those are
  deduplicated against the libvirt section.
- LXD's CPU % is computed from cumulative counters between polls, so the
  first sample after a refresh shows 0% until the second arrives.
- Tests for the parsers run with `node tests/run.js`; fixtures are captured
  from the real CLIs where this machine could produce them.
