---
layout: post
title: "Security is a speed game now: AI, zero-days, and why patching and detection win"
categories:
tags:
 - Security
 - AI
 - Agentic AI
 - Architecture
 - NixOS
excerpt: |
  The old security model assumed you had weeks to patch after a bug went public. Between AI-accelerated vulnerability discovery, faster n-day weaponisation, and supply-chain worms, that window has mostly collapsed. Practical defence now comes down to three unglamorous loops: shrinking what is exposed, detecting and blocking fast, and patching automatically with a safe rollback.
---

*This is part 1 of a 3-part series on practical security for self-hosted infrastructure and small teams. Next up: shrinking the attack surface with WireGuard, DNS-01 TLS, and real-IP Fail2ban — followed by automated, health-checked NixOS upgrades.*

For a long time, sensible patching advice sounded roughly the same everywhere: wait a week so the early adopters catch regressions, test the upgrade in staging, and roll it out in next month's maintenance window.

That playbook is breaking down fast. Not because people got careless, and not because firewalls stopped working, but because the clock speed of the whole ecosystem changed.

## What changed in 2025 and 2026

Look at the last two years of incident data and a clear pattern jumps out — vulnerability discovery is surging, exploitation is faster, and attackers are hammering boring infrastructure instead of writing exotic malware:

- **Disclosures doubled.** In its September 2026 report *Vulnerability Discovery and Exploitation Trends in the AI Era*, the Google Threat Intelligence Group (GTIG) tracked monthly disclosed vulnerabilities climbing from **5,045** in January 2026 to **10,740** in August. Part of that spike comes from noisier CNA assignment policies (GTIG specifically notes roughly 5,000 Linux kernel CVEs in those eight months with zero observed zero-day exploitation), so raw CVE counts alone exaggerate the crisis — yet **active exploitation nearly doubled too**, rising from an average of 10.5 exploited flaws per month in 2025 to 18 per month in early-to-mid 2026.
- **Exploitation starts before the patch exists.** Mandiant's *M-Trends 2026* put the mean time to exploit newly disclosed flaws at **−7 days** — down from −1 day in 2024 and 63 days back in 2018. For the subset of vulnerabilities that get weaponised quickly, attackers are no longer waiting for Patch Tuesday.
- **Patching is getting slower as volume rises.** In Verizon's [2026 Data Breach Investigations Report](https://www.verizon.com/business/resources/reports/dbir/), vulnerability exploitation overtook stolen credentials for the first time as the #1 initial access vector (**31%** of breaches, up from 20%). At the same time, organisations only fully remediated **26%** of Known Exploited Vulnerabilities (down from 38%), and the median time to resolve them slipped from **32 days to 43 days**.
- **Foundational runtimes and supply chains took repeated hits.** Across 2025 and 2026, it wasn't just obscure enterprise VPNs getting popped: we saw **React2Shell** and follow-on framework RCEs, the autumn 2026 runtime wave hitting **PHP**, **Brotli/Node.js**, **OpenSSH** on musl systems, and **nginx**, self-propagating npm worms (**Shai-Hulud**), poisoned PyPI/npm/Docker packages (**TeamPCP**, **Axios**), and OAuth token theft cascading from SaaS integrations like Salesloft Drift into hundreds of customer tenants.
- **Exposure beats sophistication.** Late in 2026, attackers hit internet-exposed refrigeration controllers across hundreds of European supermarkets — including in Belgium — disrupting physical operations without needing a Hollywood zero-day.

And to keep ourselves honest: the largest heist of 2026 (Binance) started with a fake job interview, not an autonomous exploit agent. Patching and firewalls do not replace basic human hygiene and identity controls. They do, however, decide whether an automated scanner ruins your Tuesday night.

## The role of AI — on both sides

AI didn't invent vulnerabilities or supply-chain attacks, and we should avoid the hype. What it genuinely changed is **unit economics and speed**.

### On offense: cheaper discovery and faster weaponisation

Finding deep logic bugs or memory corruption used to require rare specialists spending weeks staring at disassembly or writing custom fuzzers. Now, running automated analysis across a mature open-source codebase costs compute, not a senior researcher's quarter.

GTIG's 2026 analysis found that AI-assisted vulnerability discovery is skewed toward **moderate-to-high-impact flaws and remote code execution** compared with traditional pipelines — citing real-world cases like `CVE-2026-1731` in BeyondTrust, which was autonomously discovered by an AI system and later weaponised for initial access. Frontier labs also documented models uncovering hundreds of flaws across widely deployed open-source projects, including decades-old bugs in hardened codebases like OpenBSD, and in May 2026 GTIG confirmed an AI-generated zero-day exploit bypassing 2FA in the wild.

Even where human operators still steer campaigns, AI compresses the boring middle: triage, exploit adaptation, target recon, and polymorphic script generation. Meanwhile, AI-assisted coding is increasing the volume of code shipped — and adding more bugs to remediation backlogs at the exact moment defenders have less slack.

### On defense: the same leverage, if you build the loop

The encouraging half of the story is that defenders get the same tool — *when it is wired into automated workflows*.

In July 2025, Google reported that its **Big Sleep** agent (built by DeepMind and Project Zero), paired with threat intelligence, discovered and helped patch a critical SQLite flaw ([`CVE-2025-6965`](https://www.cve.org/CVERecord?id=CVE-2025-6965)) that threat actors were preparing to exploit — [stopping an exploit before it went live](https://blog.google/innovation-and-ai/technology/safety-security/cybersecurity-updates-summer-2025/). At DARPA's AI Cyber Challenge (AIxCC) finals, autonomous cyber reasoning systems found and patched flaws across millions of lines of code in roughly 45 minutes on average — succeeding on 11 of 12 real-world Java zero-days, even if 0 of 6 C zero-days proved how hard low-level memory safety still is.

That gap — Java versus C, automated scanning versus slow manual triage — points to a broader rule I have argued before when writing about [governance in an AI OS](/2026/07/17/the-five-elements-of-an-ai-os/) and [sovereignty at home](/2026/08/23/solar-home-automation-sovereignty-and-foreign-dependence/): **you cannot prompt or policy your way to safety. You need structural boundaries and fast feedback loops.**

## What actually matters now

Here is the useful nuance buried inside GTIG's numbers: out of all those tens of thousands of 2026 CVEs, active in-the-wild exploitation accounted for roughly **0.23%** (about 1 in 431).

You cannot manually audit every advisory that drops. Trying to treat every CVE as an emergency just breeds alert fatigue — which is partly why enterprise patch times got *worse*, not better.

For a homelab, a self-hosted server, or a lean engineering team, security today is mostly a function of three properties:

```mermaid
flowchart LR
    T["Faster Threats<br/>(AI discovery, -7d M-Trends,<br/>automated scanning)"] --> S1
    subgraph Loop["Three-layer defence loop"]
        S1["1. Shrink surface<br/>(WireGuard, loopback-only,<br/>wildcard DNS-01 TLS)"] --> S2["2. Detect & block fast<br/>(Fail2ban, real-IP deny,<br/>origin-bypass drop)"]
        S2 --> S3["3. Patch fast & safely<br/>(Automated updates,<br/>health checks, rollback)"]
        S3 --> S1
    end
```

1. **Shrink what can be hit.** If a service doesn't need to be on the public internet, don't put it there. A zero-day in an admin UI that only answers over WireGuard is a weekend upgrade, not a 03:00 incident.
2. **Detect and cut off noise fast.** Anything that *is* reachable from the internet will be scanned continuously. Automated banning at the right layer (not blindly banning your own CDN edges) turns a 3,000-request burst into three failed probes and a drop.
3. **Patch fast, automatically, and reversibly.** The only way to beat single-digit-day exploit windows without losing your mind is to stop treating upgrades as a rare, scary manual ceremony. Build before switching, check that the real services came back healthy, and roll back automatically when they didn't.

## Next in this series

Over the next two posts, I will walk through how I implement this in my public NixOS configuration ([`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf)):

- **Part 2 — Reducing the attack surface:** Moving almost everything behind WireGuard, keeping internal service names out of Certificate Transparency logs with a DNS-01 wildcard Let's Encrypt certificate, and tying it together with the Fail2ban patterns from my earlier posts.
- **Part 3 — Patching fast without waking up broken:** A nightly leader/follower NixOS flake auto-upgrade pipeline that refreshes trust lists safely, gates commits on building every host, runs real runtime health checks, and rolls back automatically on failure.
