# Battery remediation — pending SSH work

Everything here is **committed but not deployed**. It all needs `tailscale ssh`,
which is gated behind an interactive tailnet auth check.

Context: `zachd-ubuntu-laptop-3` died on 2026-08-13 and an audit of the fleet's
battery health found that the charge cap and the temperature watchdog were both
silently inert on most nodes. The code is fixed; the machines are not.

**Status, 2026-12-23:** laptops 3, 4 and 5 are no longer cluster nodes. Only two
nodes still have a battery: `zachd-ubuntu-laptop` (XPS) and `zachd-ubuntu-laptop-6`.
The remaining work is tracked in #1 (verify caps and watchdogs on those two) and
#2 (one source for the battery blocks).

---

## 0. Prerequisites

Tailscale SSH needs an interactive approval that a headless session can't do:

```bash
tailscale ssh root@zachd-ubuntu-laptop-2 true
# visit the printed https://login.tailscale.com/a/... URL, then re-run
```

The scripts in `~/code/selfhosted/scripts/k3s` ssh as `$SSH_USER`, and the
tailnet only permits `root`. The claude-workspace chart now sets `SSH_USER=root`
in the pod, and `debug.sh` reports an unreachable node as `reachable=no` rather
than a silent `N/A`. Outside the pod, export `SSH_USER=root` yourself.

Get the ntfy token (already minted, write-only `alerts` user):

```bash
eval "$(bash ~/code/selfhosted/scripts/op-session.sh ensure)"
export NTFY_TOKEN=$(op read "op://homelab/ntfy-battery-watchdog/credential")
```

---

## 1. Deploy the battery tooling to the two laptops that still have one

`apply-battery.sh` replays the battery blocks from `join-cluster.sh` onto an
already-joined node. Idempotent; `--check` reports without changing anything.

```bash
cd ~/code/k3s-cluster

for n in zachd-ubuntu-laptop zachd-ubuntu-laptop-6; do
  echo "=== $n"
  tailscale ssh root@$n "NTFY_TOKEN='$NTFY_TOKEN' bash -s" < apply-battery.sh
done
```

Dry run first if you'd rather look before touching anything:

```bash
tailscale ssh root@zachd-ubuntu-laptop-6 "bash -s -- --check" < apply-battery.sh
```

This installs, on each node: `/usr/local/lib/battery-notify.sh`,
`/etc/battery-notify.env` (mode 600), `battery-cap-verify` + hourly timer, and
`battery-watchdog` + 2-minute timer. It also re-applies the charge cap, taking
the Dell SMBIOS path where that's the right one.

---

## 2. The Dell whose charge cap never worked

`zachd-ubuntu-laptop` (XPS 13 9350) reports a sysfs threshold of 75-80 while
sitting at 100%. The firmware accepts the write and ignores it —
`join-cluster.sh` even documents this. Step 1 handles it via
`smbios-battery-ctl`, but verify it actually took:

```bash
tailscale ssh root@zachd-ubuntu-laptop 'smbios-battery-ctl --get-charging-cfg'
# expect: custom, 75-80
```

`zachd-ubuntu-laptop-2` (Latitude E7250) had the same fault and is no longer a
concern: its battery was physically removed on 2026-08-21, and the then-pointless
`battery-watchdog.timer` and `battery-threshold.service` were disabled on it the
same day. Leave it out of every loop in this document — a watchdog firing every
two minutes against a sensor that does not exist is the exact trap the tier
comments in `battery-watchdog` warn about.

The XPS is now the only unresolved cap in the fleet, and still the worst battery
in it at **63% of design**, pinned at 100%. It is no longer an etcd voter — it
was demoted to agent on 2026-08-21 — so the exposure is the cell itself rather
than the cluster role.

If SMBIOS still refuses, the fallback is the BIOS setup screen (Dell calls it
Primary/Custom charge mode), which needs physical access.

---

## 3. Retired: laptop-4 and laptop-3

The laptop-4 cap check and the laptop-3 post-mortem that used to be here no longer
apply: neither machine is a cluster node any more. `git log -p` on this file has
the old steps if either one comes back.

---

## 4. Verify the whole thing end to end

```bash
~/code/selfhosted/scripts/k3s/debug.sh --all
```

Per-node spot check:

```bash
for n in zachd-ubuntu-laptop zachd-ubuntu-laptop-6; do
  echo "=== $n"
  tailscale ssh root@$n 'systemctl is-enabled battery-watchdog.timer battery-cap-verify.timer; \
     journalctl -t battery-watchdog -t battery-cap-verify -n 3 --no-pager'
done
```

Force a test alert to confirm ntfy reaches your phone:

```bash
tailscale ssh root@zachd-ubuntu-laptop-6 \
  '. /usr/local/lib/battery-notify.sh; battery_notify "test" "reachability check" low'
```

---

## Fleet state as of 2026-08-21

Historical. Of the laptops below, only `zachd-ubuntu-laptop`, `-2` (no battery) and
`-6` are still nodes as of 2026-12-23.

Battery health is percent of design capacity. "Cap holding" is whether the
75-80% charge limit is actually in effect, not merely configured.

| Node | Machine | Health | Cap holding | Temp tier |
|---|---|---|---|---|
| `zachd-ubuntu-laptop` | XPS 13 9350 | **63%** | **NO** — 100%, firmware ignores sysfs | proxy (`dell_smm/Ambient`) |
| `zachd-ubuntu-laptop-2` | Latitude E7250 | n/a — **battery removed 2026-08-21** | n/a, units disabled | n/a |
| `zachd-ubuntu-laptop-3` | MacBookPro8,1 2011 | unknown — **dead** | unknown | true sensor (presumed) |
| `zachd-ubuntu-laptop-4` | Grunt Chromebook | 98% | unproven — set to 80 on 2026-08-14 | proxy (`cros_ec/Charger`) |
| `zachd-ubuntu-laptop-5` | Galtic Chromebook | 96% | yes — 76% | proxy (`cros_ec/Charger`) |
| `zachd-ubuntu-laptop-6` | Latitude 3190 | 71% | yes — 78% | proxy (`dell_smm/Ambient`) |

`zachd-ubuntu`, `zachd-ubuntu-1`, `zachd-ubuntu-2` and the two Minisforum nodes
(`zachd-ubuntu-4`, `zachd-ubuntu-5`) have no battery. `zachd-ubuntu-laptop-1`
(MacBookAir6,2) was retired from the cluster entirely on 2026-08-21 and is gone
from this table.

**No machine still in the fleet has a true battery thermistor.** laptop-1 was one
of only two that did and it is retired; the other, laptop-3, is dead. Every
remaining node is warn-only — nothing will auto-shut-down on a hot cell. Either
recover laptop-3, or treat physical battery removal as the real remediation and
this watchdog as a smoke alarm that can only shout.

---

## Known gaps

- `apply-battery.sh` duplicates the battery blocks in `join-cluster.sh`. They
  were reconciled by hand on 2026-08-14 and will drift. Tracked in #2.
- `laptop-6` runs at 76C, the hottest in the fleet, doing real work on WiFi with
  no ethernet. Worth checking its fan and vents while you're in there.
- ~~`zachd-ubuntu-laptop-1` is a 4 GB 2013 MacBook Air serving as an etcd
  voter.~~ Resolved 2026-08-21, though not as suggested: instead of promoting
  `zachd-ubuntu-2`, an HP EliteDesk 800 G4 Mini and a Minisforum MS-A2 joined as
  servers and both laptop control planes were demoted. laptop-1 was then retired
  from the cluster outright. No laptop is a control plane now.
- ~~`debug.sh` reports SSH failures as `N/A` rather than an error.~~ Fixed: it
  now reports `reachable=no`, and the workspace chart sets `SSH_USER=root`.
