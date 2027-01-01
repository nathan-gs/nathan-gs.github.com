---
layout: post
title: "Patching fast without waking up broken: leader/follower auto-upgrades on NixOS"
categories:
tags:
 - Security
 - NixOS
 - Linux
 - Architecture
excerpt: |
  Running nixos-rebuild switch on a cron job is easy until it kills itself mid-switch, breaks a remote host, or spams your inbox every night with the same failure. Here is the leader/follower NixOS flake auto-upgrade pipeline I run: nightly updates, validated trust-list refreshes, cross-host build gating, real runtime health checks, and automatic rollbacks.
---

*This is part 3 of a 5-part series on practical security. In [part 1](/2026/12/24/security-is-a-speed-game/), I looked at why defence has become a speed game shaped by AI and faster exploitation. In [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/), we moved services behind WireGuard, hid internal hostnames with DNS-01 TLS, and wired up Fail2ban. This post covers the third loop: patching fast without breaking your morning. Next up: adding push-approval 2FA via Home Assistant on top of HTTP Basic Auth for the one app that stays public.*

When exploit windows shrink to days — or negative days — manual monthly patching stops working. At the same time, nobody wants to run a naive `nixos-rebuild switch --upgrade` on cron and wake up to a dead home server or a silent partial failure.

NixOS gives you atomic builds and instant generation rollbacks out of the box. Turning that into a trustworthy nightly loop takes a bit more engineering. Here is how `services/ops/auto-upgrade.nix` in [`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf) does it across a home server (`hub`) and an offsite NAS (`nas`).

#### Contents

- [Why a naive auto-upgrade breaks](#why-a-naive-auto-upgrade-breaks)
- [Leader/follower architecture](#leaderfollower-architecture)
- [Pipeline walkthrough](#pipeline-walkthrough)
- [1. Safely refreshing the Cloudflare IP trust list](#1-safely-refreshing-the-cloudflare-ip-trust-list)
- [2. Build gating, fail markers, and `restartIfChanged = false`](#2-build-gating-fail-markers-and-restartifchanged--false)
- [3. Runtime health checks and automatic rollback](#3-runtime-health-checks-and-automatic-rollback)
- [4. What rollback cannot undo: state and non-restartable systems](#4-what-rollback-cannot-undo-state-and-non-restartable-systems)
- [5. Pushing to the follower](#5-pushing-to-the-follower)
- [Hard-earned NixOS gotchas](#hard-earned-nixos-gotchas)
- [Trade-offs and wrapping up](#trade-offs-and-wrapping-up)

## Why a naive auto-upgrade breaks

Five things go wrong quickly with a bare nightly upgrade script:

1. **Two hosts drift apart.** If both machines run `nix flake update` independently, they end up on different lockfiles and collide when you try to keep configs in sync.
2. **A passing build isn't a working host.** Services can start cleanly in `systemd` while being broken in practice — a missing USB Zigbee dongle, a wedged Home Assistant upgrade, or a failed HTTP endpoint.
3. **A bad lock keeps retrying.** Without recording which input hash failed, you get the same broken build and failure email every single night until upstream fixes it.
4. **The upgrade kills itself.** `nixos-rebuild switch` restarts changed units — including the auto-upgrade service itself if you forget to disable that — aborting before `flake.lock` is committed.
5. **Supporting trust lists quietly rot.** Static lists like Cloudflare's published edge IP ranges change rarely enough that nobody remembers to update them by hand.

## Leader/follower architecture

I split the two machines into one **leader** and one **follower**. Only the leader advances `flake.lock` and generated trust data; **every host switches itself** and owns its own failure mail:

| Role | Host | `updateFlake` | Timer (±10m jitter) | Behaviour |
|------|------|---------------|---------------------|-----------|
| Leader | `hub` | `true` | `04:00` / `05:00` | Refresh Cloudflare IPs → `nix flake update` → build **self and follower** → switch self → health check → commit → `git push` `nix-conf` |
| Follower | `nas` | `false` | `05:00` / `05:45` | Never updates inputs. Builds and switches itself from whatever `flake.lock` it has; mails its own failures |

Earlier, the leader ran `nixos-rebuild switch` on the follower over SSH. That turned out to be a bad coupling: `switch-to-configuration` exits non-zero if *any* unit hiccups during restart, so a transient journal-upload blip on the offsite NAS made the home server report its own already-successful upgrade as failed.

Decoupling them solved it cleanly: the leader gates the commit by **building** the follower's configuration locally (it's the faster machine anyway, so a broken lock never reaches the NAS), pushes over WireGuard, and lets the follower own its own switch.

## Pipeline walkthrough

```mermaid
flowchart TD
    T["04:00 Timer (leader)"] --> CF["Refresh Cloudflare edge IPs<br/>(strict validation, non-fatal)"]
    CF --> FU["nix flake update"]
    FU --> Diff{"trackedFiles<br/>changed?"}
    Diff -- "No" --> Exit0["Exit 0"]
    Diff -- "Yes" --> Seen{"Hash matches<br/>failed-lock.sha256?"}
    Seen -- "Yes" --> Discard0["Discard & Exit 0"]
    Seen -- "No" --> Build["Build leader + all<br/>follower flake attrs"]
    Build -- "Fail" --> Fail["Record fail marker,<br/>discard tracked files,<br/>OnFailure= email"]
    Build -- "OK" --> Switch["nixos-rebuild switch<br/>(restartIfChanged = false)"]
    Switch -- "Fail" --> Fail
    Switch -- "OK" --> HC{"Runtime health check<br/>(units + HTTP probes)"}
    HC -- "Timeout / Fail" --> RB["nixos-rebuild --rollback switch"] --> Fail
    HC -- "Healthy" --> Commit["Clear fail marker,<br/>commit trackedFiles"]
    Commit --> Push["git push nix-conf<br/>over WireGuard"]
    Push --> Follower["05:00 Follower timer:<br/>build, switch, own mail"]
```

## 1. Safely refreshing the Cloudflare IP trust list

From [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/), nginx trusts `CF-Connecting-IP` only from ranges in a generated `data/cloudflare-ips.nix` file. Because that file dictates what client IP nginx logs, what `geo` checks, and what Fail2ban bans, it is a **trust list** — a poisoned or truncated fetch could let an attacker forge any source address.

So before `nix flake update` runs, the leader refreshes that list inside a strict validator that fails safe:

- **HTTPS only** with no downgrade redirects (`--proto '=https' --proto-redir '=https' --tlsv1.2`) and short timeouts/retries.
- **Per-line CIDR and bound checks:** IPv4 prefixes must fall in `/12`–`/32` and IPv6 in `/19`–`/128` (rejecting anything near a default route).
- **No non-public ranges:** Rejects `0.`, `10.`, `127.`, `169.254.`, `192.168.`, `172.16.0.0/12`, multicast, `::*`, `fe80:*`, `fc*`, and `fd*` so a bad response can never let a LAN host forge `CF-Connecting-IP`.
- **Minimum entry counts:** At least 10 IPv4 and 5 IPv6 ranges (catching truncated responses or error pages).
- **Non-fatal fallback:** On *any* failure, it logs a warning, keeps the existing file, and lets security patching continue. Keeping a slightly stale Cloudflare list fails safe (an added edge simply stops rewriting `CF-Connecting-IP`).
- **Deterministic output:** No "last updated" timestamp header, so an unchanged fetch renders byte-identically and creates zero git diff.

Because `data/cloudflare-ips.nix` sits in the same `trackedFiles` list as `flake.lock`, any range change goes through the exact same build, switch, health check, rollback, and commit path. If *only* the Cloudflare list moved, the commit title says so explicitly instead of hiding it under a `flake.lock` bump.

## 2. Build gating, fail markers, and `restartIfChanged = false`

After refreshing inputs, the leader hashes `trackedFiles` with `sha256sum` and checks `$STATE_DIRECTORY/failed-lock.sha256`. If the exact same combination already failed, it discards the working-tree edits and exits `0` (no duplicate failure email).

When something new is available, it builds **every** host's flake configuration before touching the live system:

```nix
# services/ops/auto-upgrade.nix (excerpt)
systemd.services.nixos-auto-upgrade = {
  after = [ "network-online.target" ];
  wants = [ "network-online.target" ];
  onFailure = [ "nixos-auto-upgrade-mail.service" ];

  # Critical: this unit calls `nixos-rebuild switch` on itself.
  # Without this, switch-to-configuration SIGTERMs the running upgrade
  # mid-switch, leaving flake.lock uncommitted and skipping the push.
  restartIfChanged = false;

  serviceConfig = {
    Type = "oneshot";
    ExecStart = autoUpgradeScript;
    User = "root";
    WorkingDirectory = flakeDir;
    StateDirectory = "nixos-auto-upgrade";
    TimeoutStartSec = "2h";
  };
};
```

Using `onFailure = [ "nixos-auto-upgrade-mail.service" ]` instead of mailing only from inside the script means **timeouts, OOM kills, and unexpected crashes** send the exact journal for that `_SYSTEMD_INVOCATION_ID` too. Meanwhile, harmless skip paths (unchanged lock, already-applied hash, previously-failed hash) exit `0` and stay quiet.

## 3. Runtime health checks and automatic rollback

A common NixOS question is: *why not validate upgrades with `nixosTest` in a QEMU VM?*

Because a VM cannot prove the real host works after an upgrade. Zigbee2MQTT needs the real USB dongle, `ebusd` needs the heating bus bridge, and Home Assistant needs the live database and secrets — plus the closure size of the full stack makes a nightly VM smoke test impractical.

The right check is a **post-switch runtime probe on the machine that just switched**, polling critical units and local HTTP endpoints until healthy or timeout (10 minutes at 15-second intervals, since Home Assistant upgrades can take a few minutes to settle):

```nix
# computers/hub.nix (excerpt)
autoUpgrade = {
  updateFlake = true;
  syncRemotes = [
    { host = "nas.wg"; flakeAttr = "nas"; }
  ];
  cloudflareIpsFile = "data/cloudflare-ips.nix";
  healthCheck = {
    enable = true;
    units = [
      "home-assistant.service"
      "ebusd.service"
      "mosquitto.service"
      "zigbee2mqtt.service"
    ];
    httpProbes = [
      { url = "http://127.0.0.1:8123/"; }
      { url = "http://127.0.0.1:${toString config.services.zigbee2mqtt.settings.frontend.port}/"; }
    ];
    timeoutSec = 600;
    intervalSec = 15;
    rollback = true;
  };
};
```

If anything is still unhealthy when the deadline hits, the script dumps the last 25 lines of `systemctl status` for each unit, runs `nixos-rebuild --rollback switch`, records `failed-lock.sha256`, discards `trackedFiles` on the leader, and exits `1` so the failure mail fires with full diagnostics.

There is also a standalone `nixos-deployment-health-check.service` unit reusing the exact same script, so you can run the check ad-hoc after manual changes.

## 4. What rollback cannot undo: state and non-restartable systems

A sharp reader asked after [part 1](/2026/12/24/security-is-a-speed-game/): *teams that can push fixes fast still stall when they have no tested rollback plan — how do you handle rollback for systems that cannot be restarted safely?*

It is the right question, because NixOS's atomic rollback solves the **code and config** layer, not the whole problem:

- **Code rollback is not state rollback.** `nixos-rebuild --rollback switch` cleanly puts the previous binaries, libraries, and `/etc` files back. It does *not* undo a database schema migration that ran while the new version was up. If a Home Assistant or Matomo upgrade alters MariaDB tables, rolling back the binary alone can leave the older release staring at a schema it cannot read. For stateful systems, rollback requires an independent data path — pre-upgrade backups, filesystem snapshots (here, scheduled `btrfs` snapshots on data volumes), and for production apps, expand-then-contract schema changes so the old code stays compatible until the rollback window closes.
- **Avoid blind restarts when the restart itself is the risk.** In NixOS, `restartIfChanged = false` keeps units that must not bounce mid-flight running during a switch (the upgrade unit itself is one example), and graceful reloads (`reloadIfChanged = true`, as with nginx) avoid dropping live connections. Outside a single homelab host, the same principle applies at the fleet level: drain traffic, run blue/green or canary nodes, and switch *where new work goes* rather than restarting a box carrying active sessions.
- **Keep the rollback path alive and tested.** A rollback plan only counts if the previous target still exists and has been exercised. Garbage collection has to keep enough history to step back (on the small-flash NAS, `nix.gc.options` keeps 4 days of generations; larger hosts keep more), and the standalone `nixos-deployment-health-check.service` lets you verify the same probes manually after a switch or rollback instead of assuming recovery worked.
- **Know when *not* to auto-restart.** If a host, database, or OT/physical controller genuinely cannot be bounced unattended, don't force a nightly restart on it. That is the whole reason [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/) shrinks the attack surface first: putting non-restartable systems behind WireGuard/VPN (and off the public internet) turns an emergency patch into a scheduled maintenance window with a verified snapshot, a human watching, and a known way back.

In short: automate restarts and rollbacks aggressively on stateless and easily restartable layers, decouple data and schema changes from binary switches, and use network isolation to buy safe maintenance windows for everything that cannot bounce on its own.

## 5. Pushing to the follower

Once both the switch and health check pass on the leader, it commits `trackedFiles` (including the tail of the `switch` output in the commit message) and pushes the updated repo over WireGuard to the follower using the existing backup SSH key:

- **Push, not pull:** The only unattended machine key already points from the leader to the offsite NAS (for backups). Push reuses it cleanly with no reverse key and no `sudo` on the follower.
- **Fast-forward only:** Setting `receive.denyCurrentBranch updateInstead` on the non-bare checkout lets a plain fast-forward `git push` advance the follower's working tree without `--force`.

An assertion in the NixOS module also prevents ever setting `cloudflareIpsFile` on a follower, which would otherwise race the leader's fast-forward push.

## Hard-earned NixOS gotchas

A few bugs only show up once an automated script runs unattended under `systemd`:

1. **Missing `bash`, `gnugrep`, and `gawk` for git hooks.** My repo has a `.git/hooks/commit-msg` bash script calling `grep` and `awk`. Inside a minimal systemd `PATH`, the final `git commit` died with `env: 'bash': No such file or directory` — *after* the switch had already happened — leaving `flake.lock` staged and skipping the push. Put hook dependencies explicitly on `PATH`.
2. **Missing `cmp` silently rewrote the file every night.** `cmp` ships in `diffutils`, not `coreutils`. Calling it inside an `if` bypassed `set -e`, failed silently, evaluated false, and rewrote `data/cloudflare-ips.nix` every run. A pure bash compare needs no binary at all:
   ```bash
   if [[ -f "$target" && "$(<"$target")" == "$(<"$tmp/out.nix")" ]]; then
     echo "Cloudflare ranges unchanged ($v4_count IPv4, $v6_count IPv6)."
     exit 0
   fi
   ```
3. **Root-owned `.git` files.** Running `git` as root leaves root-owned objects and index files that block your normal user's commits the next day. A `trap restore_ownership EXIT` running `chown -R` cleans up on *both* success and failure paths, paired with `git config --global --replace-all safe.directory '*'` (using `--replace-all` so pre-existing multi-valued entries don't fail).
4. **Keep the leader's working tree clean.** Any untested local `.nix` edit sitting on the leader at `04:00` gets picked up by the same rebuild.

## Trade-offs and wrapping up

Nightly flake upgrades aren't magic:

- They track whatever has landed in `nixpkgs` (and `nixpkgs-unstable` for fast-moving packages pulled via overlay). If a zero-day hits a critical public package *before* nixpkgs catches up, you still need to backport or overlay a pin manually — which is why [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/) keeps almost everything off the internet in the first place.
- Your `git log` becomes dominated by nightly auto-commits, so you learn to skim past them when reading history.

Zooming back out across the series:

1. **[Context (Part 1)](/2026/12/24/security-is-a-speed-game/):** AI and faster weaponisation collapsed the window between disclosure and exploitation.
2. **[Attack surface & detection (Part 2)](/2026/12/26/shrinking-the-attack-surface-on-nixos/):** Move everything you can behind WireGuard with wildcard DNS-01 TLS, and cut off public scanner noise fast with real-IP Fail2ban.
3. **Fast, reversible patching (Part 3):** Automate upgrades end-to-end with cross-host build gating, real runtime health checks, and automatic rollbacks.
4. **Defense-in-depth for the exception (Part 4, next):** Layer Home Assistant push-approval 2FA on top of HTTP Basic Auth for the single app that still has to stay public.
5. **Secrets (Part 5):** Keep passwords, tokens, and keys out of the world-readable `/nix/store`, so one compromised service does not hand over the rest.

None of this makes a system invincible — and it won't stop a convincing social engineering lure — but it gets you out of the huge crowd of slow-moving, over-exposed targets that automated attacks feast on. On a small homelab or a lean team, that is most of the game.
