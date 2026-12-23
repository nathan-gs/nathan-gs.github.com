---
layout: post
title: "Shrinking the attack surface on NixOS: WireGuard, DNS-01 TLS, and real-IP Fail2ban"
categories:
tags:
 - Security
 - NixOS
 - Linux
 - Architecture
 - Home Assistant
excerpt: |
  The cheapest vulnerability to handle is one nobody on the internet can reach. Here is how I moved almost every self-hosted service behind WireGuard on NixOS, stopped leaking internal hostnames into Certificate Transparency logs with a DNS-01 Let's Encrypt wildcard certificate, and glued it together with Fail2ban for the few endpoints that stay public.
---

*This is part 2 of a 3-part series on practical security. In [part 1](/2026/12/24/security-is-a-speed-game/), I looked at why AI-assisted discovery and faster exploitation turned defence into a speed game. Here we cut down what can be hit in the first place, and block what still gets scanned. Next up: automated, health-checked NixOS upgrades.*

If you only have to remember one statistic from the 2026 vulnerability reports, remember the ratio: active in-the-wild exploitation still hits a tiny fraction of disclosed CVEs, and automated mass-exploitation overwhelmingly scans **whatever answers on the public internet**.

Every admin UI you move off the public internet stops being a 03:00 emergency when the next runtime or framework RCE drops.

That is the goal of the networking layer in [`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf): expose as little as possible, encrypt everything internally without leaking topology, and enforce fast, automatic bans on the narrow sliver that still faces the internet.

#### Contents

- [Architecture overview](#architecture-overview)
- [1. One source of truth for network trust](#1-one-source-of-truth-for-network-trust)
- [2. Moving services behind WireGuard (and isolating peers and IoT)](#2-moving-services-behind-wireguard-and-isolating-peers-and-iot)
- [3. Wildcard HTTPS with DNS-01 Let's Encrypt](#3-wildcard-https-with-dns-01-lets-encrypt)
- [4. Fast detection and banning with Fail2ban](#4-fast-detection-and-banning-with-fail2ban)
- [5. The boring basics: SSH and what stays public](#5-the-boring-basics-ssh-and-what-stays-public)
- [Conclusion](#conclusion)

## Architecture overview

The setup splits traffic cleanly into two paths: public endpoints that genuinely need internet reachability sit behind Cloudflare, origin-checked, and guarded by Fail2ban; everything else only answers to LAN and WireGuard clients using a single wildcard TLS certificate.

```mermaid
flowchart LR
    Scanner["Internet / Scanners"] -->|"Public HTTPS"| CF["Cloudflare Edge"]
    Scanner -.->|"Direct WAN probe"| Catch["Catch-all '_' (443 reject / 80 403)"]
    Peer["Phones / Laptops / Offsite NAS"] -->|"WireGuard (UDP 51820, 443, 53)"| WG["wg0 Hub"]

    subgraph Host["NixOS Home Server"]
        CF --> Pub["Public vhosts<br/>(cf_or_trusted + nginx-deny)"]
        Catch --> F2B["Fail2ban<br/>(firewall + nginx-deny)"]
        Pub --> F2B
        WG --> Int["Internal vhosts<br/>(*.l.example.com / *.wg.example.com)<br/>DNS-01 Wildcard Cert"]
        Int --> Loop["Loopback-only backends<br/>(HA, Zigbee2MQTT, Jellyfin, Komga)"]
    end
```

## 1. One source of truth for network trust

Drift between firewall rules, reverse proxy ACLs, and Fail2ban allowlists is how you accidentally lock yourself out — or leave a subnet trusted in one place and forgotten in another.

I keep network definitions in a single NixOS module (`modules/home-network.nix`) that feeds DHCP, DNS, WireGuard, nginx, and Fail2ban:

```nix
# modules/home-network.nix (simplified)
{ config, lib, ... }:
{
  options.homeNetwork = {
    lanSubnet = lib.mkOption { default = "192.168.1.0/24"; };
    wgSubnet = lib.mkOption { default = "10.100.0.0/24"; };
    wgHub = lib.mkOption { default = { name = "hub"; ip = "10.100.0.1"; }; };
    wgPeers = lib.mkOption {
      default = [
        { name = "nas"; ip = "10.100.0.2"; }
        { name = "phone"; ip = "10.100.0.10"; }
        { name = "laptop"; ip = "10.100.0.11"; }
      ];
    };
  };

  config = {
    homeNetwork.trustedSources = lib.mkDefault [
      config.homeNetwork.lanSubnet
      config.homeNetwork.wgSubnet
      "127.0.0.1"
    ];

    homeNetwork.nginxLanOnly =
      lib.concatMapStringsSep "\n" (r: "allow ${r};") config.homeNetwork.trustedSources
      + "\ndeny all;";
  };
}
```

Change a subnet once, and nginx ACLs, Fail2ban's `ignoreIP`, WireGuard peer generation, `/etc/hosts`, and internal DNS zones all move together.

## 2. Moving services behind WireGuard (and isolating peers and IoT)

Most home services have zero business facing the public internet. Home Assistant, Jellyfin, Komga, and especially Zigbee2MQTT (whose frontend has **no built-in authentication**) stay bound to `127.0.0.1` with `openFirewall = false`.

To reach them remotely, the server acts as a WireGuard hub (`wg0`):

```nix
# services/network/wireguard.nix (simplified)
{ config, ... }:
{
  networking.firewall.allowedUDPPorts = [ 51820 ];

  networking.nat = {
    enable = true;
    externalInterface = "eno1";
    internalInterfaces = [ "wg0" ];

    # Alternate WAN ports for restrictive Wi-Fi networks that block UDP 51820.
    # The router forwards WAN UDP 443 -> 51821 and UDP 53 -> 51822; DNAT sends
    # both to wg0 without colliding with local DNS on UDP 53.
    forwardPorts = [
      { sourcePort = 51821; proto = "udp"; destination = "192.168.1.2:51820"; }
      { sourcePort = 51822; proto = "udp"; destination = "192.168.1.2:51820"; }
    ];

    # Isolate the offsite backup peer (only talks to the hub itself) and stop
    # ip_forward from accidentally routing LAN hosts out through eno1.
    extraCommands = ''
      iptables -w -t filter -I nixos-filter-forward 1 -i wg0 -s ${config.homeNetwork.wgHosts.nas} -j DROP
      iptables -w -t filter -A nixos-filter-forward -i eno1 -j DROP
    '';
  };

  networking.wireguard.interfaces.wg0 = {
    ips = [ "${config.homeNetwork.wgHub.ip}/24" ];
    listenPort = 51820;
    privateKey = config.secrets.wireguard.hub.private;
    peers = map (p: {
      inherit (p) name;
      publicKey = config.secrets.wireguard.${p.name}.public;
      presharedKey = config.secrets.wireguard.${p.name}.preshared;
      allowedIPs = [ "${p.ip}/32" ];
    }) config.homeNetwork.wgPeers;
  };
}
```

Three details here paid off immediately:

- **Alternate UDP ports (`443` and `53`):** Restrictive guest and hotel Wi-Fi networks routinely block UDP `51820`. Redirecting WAN `443` and `53` via intermediate ports keeps WireGuard working almost everywhere without touching the local DNS resolver.
- **Explicit forwarding drops:** Turning on `ip_forward` for WireGuard creates a subtle trap: the forward chain lets traffic from `eno1` fall through unless you block it. Dropping forwarded traffic from `eno1` closes that, and placing a `DROP` at position 1 for the offsite NAS peer ensures it can only talk to the hub itself (SSH backups, MQTT health, journal upload) — never pivot into the home LAN or other peers.
- **Cutting off local-only IoT devices:** In the same `home-network.nix` inventory, devices that should work strictly locally (smart meter gateways, car charger, eBUS bridge, Bluetooth proxies) are marked `internet = false`. DHCP hands them the hub as their gateway (where forwarded LAN traffic is dropped) and `blocky` applies a catch-all DNS denylist. It isn't a separate L2 VLAN — a determined device that hardcodes the ISP router IP could bypass it — but for stock smart-home hardware it shuts down outbound phone-home traffic declaratively.

On the reverse proxy side, a small `services.nginx.internalProxies` option makes putting a service behind LAN/WireGuard a four-line declaration:

```nix
# services/smarthome/zigbee2mqtt.nix
services.nginx.internalProxies.z2m = {
  port = 45338;
  websockets = true;
};
```

That generates the vhost for both `z2m.l.example.com` and `z2m.wg.example.com`, enforces `homeNetwork.nginxLanOnly`, and attaches the shared wildcard TLS certificate. Jellyfin (`m`), Komga (`read`), and Home Assistant (`ha`) all follow the exact same pattern — no port forwarding, no public DNS records, and no public login pages waiting to be brute-forced.

## 3. Wildcard HTTPS with DNS-01 Let's Encrypt

Moving services behind WireGuard leaves one awkward question: how do you get valid, browser-trusted TLS certificates for internal-only names?

Standard **HTTP-01** validation fails on two counts:

1. Let's Encrypt needs inbound access to port 80 for every hostname it validates — forcing you to poke holes for services that shouldn't be public.
2. Every individual certificate lands in public **Certificate Transparency (CT) logs**. Issue certs for `ha.example.com`, `z2m.example.com`, and `dns.example.com`, and you have effectively handed every scanner on the internet a tidy inventory of your network.

With **DNS-01** validation via Cloudflare, NixOS's `security.acme` module proves domain ownership using a temporary TXT record and fetches **one wildcard certificate** covering both internal zones:

```nix
# services/network/nginx.nix (simplified)
let
  cloudflareAcmeEnvFile = pkgs.writeText "acme-cloudflare-env" ''
    CLOUDFLARE_EMAIL=${config.secrets.cloudflare.authEmail}
    CLOUDFLARE_API_KEY=${config.secrets.cloudflare.authKey}
  '';
in
{
  security.acme = {
    acceptTerms = true;
    defaults.email = config.secrets.email;

    certs =
      {
        "internal-wildcard" = {
          domain = "*.l.example.com";
          extraDomainNames = [ "*.wg.example.com" ];
          group = "nginx";
          dnsProvider = "cloudflare";
          environmentFile = cloudflareAcmeEnvFile;
        };
      }
      // lib.listToAttrs (map (domain: lib.nameValuePair domain {
        group = "nginx";
        dnsProvider = "cloudflare";
        environmentFile = cloudflareAcmeEnvFile;
      }) config.services.nginx.cloudflareAcmeDomains);
  };
}
```

*(Practical note: if you are setting this up from scratch today, prefer a scoped Cloudflare API token with `Zone:DNS:Edit` permission for the target zone rather than a global account key.)*

Now every internal vhost gets automatic, renewing HTTPS — zero browser warnings, zero HTTP-01 exposure, and zero internal service names leaked into CT logs. Public services opt in explicitly by adding their hostname to `services.nginx.cloudflareAcmeDomains`.

## 4. Fast detection and banning with Fail2ban

For the handful of endpoints that remain public, I rely on Fail2ban. I have already written the step-by-step guides in two earlier posts:

- [Using Fail2ban to secure Home Assistant on NixOS](/2024/06/22/fail2ban-to-secure-ha-on-nixos/) — monitoring `journald` logs with custom filters.
- [Fail2ban behind Cloudflare on NixOS: real-IP banning without Cloudflare API keys](/2026/12/13/fail2ban-behind-cloudflare-on-nixos/) — restoring `CF-Connecting-IP`, dropping direct-to-WAN origin bypasses (`444`), and enforcing bans inside nginx via a custom `nginx-deny` action instead of banning Cloudflare's edge IPs or handing Fail2ban a Cloudflare API key.

At the system level, three small details in `services/network/fail2ban.nix` and `services/network/nginx.nix` make the whole setup hold up day to day:

```nix
# services/network/fail2ban.nix
{ config, ... }:
{
  services.fail2ban = {
    enable = true;
    bantime-increment.enable = true;
    ignoreIP = config.homeNetwork.trustedSources;
  };

  # SD_JOURNAL_LOCAL_ONLY = 1: stop forwarded remote journals from the offsite
  # NAS from being fed into this host's local jails.
  systemd.services.fail2ban.serviceConfig.Environment = [
    "F2B_SYSTEMD_DEFAULT_FLAGS=1"
  ];
}
```

1. **Shared `ignoreIP`:** Pulling `ignoreIP` from `homeNetwork.trustedSources` fixed a real bug where only the LAN subnet was ignored, leaving WireGuard clients bannable even though nginx already trusted them.
2. **Catch-all `_` server feeding the jail:** An explicit default server rejects unknown SNI handshakes on 443 (`rejectSSL = true`) and returns `403` (`deny all;`) on port 80. That `access forbidden by rule` log line feeds `nginx-forbidden-custom`. In practice, a small number of hosts generate the overwhelming majority of probe noise — one scanner managed **2,999 requests in 60 seconds** — so cutting a burst off after three hits (with `bantime-increment` escalating repeat offenders) kills almost all of it in the first second.
3. **Local-only journal reads:** When you centralise logs with `systemd-journal-remote`, setting `F2B_SYSTEMD_DEFAULT_FLAGS=1` stops Fail2ban from applying local firewall bans based on events forwarded from another machine.

## 5. The boring basics: SSH and what stays public

Rounding out the perimeter:

- **SSH** (`services/ops/ssh.nix`) runs key-only (`PasswordAuthentication = false`, `KbdInteractiveAuthentication = false`), `PermitRootLogin = "no"`, `X11Forwarding = false`, explicit `AllowUsers`, a chrooted `internal-sftp` match block for restricted media access, and Fail2ban's `sshd[mode=aggressive]` jail.
- **Public web vhosts** are the strict exception — for example, a tracker endpoint or a photo app behind HTTP Basic Auth for a corporate-VPN laptop that cannot run WireGuard alongside its work tunnel. Each one requires `if ($cf_or_trusted = 0) { return 444; }` so scanners hitting the raw WAN IP cannot bypass Cloudflare.

## Conclusion

None of these pieces are exotic: WireGuard, wildcard DNS-01 TLS, loopback bindings, and Fail2ban have all existed for years. Combined declaratively in NixOS from one shared `home-network.nix` definition, they take almost everything worth attacking off the public internet and quickly cut off the automated noise aimed at what remains.

That handles *exposure* and *detection*. In **part 3**, I will cover the third loop from part 1: patching automatically every night with a leader/follower NixOS flake upgrade pipeline, real runtime health checks, and automatic rollbacks.
