---
layout: post
title: "Fail2ban behind Cloudflare on NixOS: real-IP banning without Cloudflare API keys"
categories: 
tags:
 - NixOS
 - Linux
 - Architecture
 - Security
excerpt: |
  Putting Cloudflare in front of nginx breaks a standard fail2ban setup: nginx logs Cloudflare edge IPs instead of the client, and host firewall rules never see the client IP on proxied traffic. Here is how I fixed both on NixOS by restoring CF-Connecting-IP and enforcing bans directly in nginx.
---

In an [earlier post](/2024/06/22/fail2ban-to-secure-ha-on-nixos/), I wrote about using Fail2ban with `journald` on NixOS to protect Home Assistant. That works fine when clients connect directly, but once you put Cloudflare in front of nginx, two things break:

1. Every proxied request comes from a Cloudflare edge IP. Without `real_ip`, nginx logs the edge address, and fail2ban ends up banning Cloudflare's own edges. I actually hit this with Home Assistant: fail2ban banned a Cloudflare edge IP that was carrying Android companion app webhooks, blocking my own traffic while the scanner kept going.
2. Even after restoring the real client IP via `CF-Connecting-IP`, the TCP connection still arrives from Cloudflare. A host firewall ban (`iptables`/`nftables`) on the client IP will never match proxied packets.

The common workaround is to give fail2ban a Cloudflare API token and push bans to Cloudflare's WAF. I wanted to avoid putting a Cloudflare API key on the fail2ban path and dealing with API calls on every ban, while still blocking both proxied and direct-to-WAN scanners.

My setup enforces bans directly in nginx using a small `nginx-deny` action that writes `deny <ip>;` files and reloads nginx, alongside the regular host firewall action for direct traffic.

#### Contents

- [Architecture overview](#architecture-overview)
- [1. Restoring the real client IP and blocking origin bypass](#1-restoring-the-real-client-ip-and-blocking-origin-bypass)
- [2. Real-IP banning with a custom nginx-deny action](#2-real-ip-banning-with-a-custom-nginx-deny-action)
- [3. Jails and NixOS gotchas](#3-jails-and-nixos-gotchas)
- [Verifying the setup](#verifying-the-setup)
- [Trade-offs](#trade-offs)
- [Conclusion](#conclusion)

## Architecture overview

Incoming requests pass through three checks in nginx before hitting an upstream:

1. `set_real_ip_from` + `CF-Connecting-IP` rewrites `$remote_addr` to the real client IP, but only when the TCP peer is a known Cloudflare edge.
2. `geo $realip_remote_addr $cf_or_trusted` checks the original TCP peer so public vhosts drop direct-to-WAN requests (`444`).
3. `include /var/lib/nginx-fail2ban/*.conf` blocks banned client IPs (`403`) before they reach any backend.

```mermaid
graph LR
    Client["Client / Scanner"] -->|"Proxied HTTPS"| CF["Cloudflare Edge"]
    Client -.->|"Direct WAN probe"| Nginx

    subgraph Host["NixOS Host"]
        subgraph Nginx["nginx"]
            RealIP["real_ip module<br/>(CF-Connecting-IP)"]
            Geo["geo $realip_remote_addr<br/>(origin bypass check)"]
            Deny["include<br/>/var/lib/nginx-fail2ban/*.conf"]
            VHost["Public vhosts &<br/>catch-all '_'"]
            RealIP --> Geo --> Deny --> VHost
        end

        Logs["journald (error_log) &<br/>/var/log/nginx/access.log"]
        F2B["fail2ban<br/>(auth / forbidden / 404 jails)"]
        FW["Host Firewall<br/>(direct WAN bans)"]
        Action["nginx-deny script<br/>(flock + reload)"]

        VHost --> Logs
        Logs --> F2B
        F2B --> FW
        F2B --> Action
        Action -->|"writes deny &lt;ip&gt;;<br/>reloads nginx"| Deny
    end

    CF --> RealIP
```

When a client trips a jail, fail2ban runs both its default firewall action and `nginx-deny`. Once nginx reloads, the next request from that client through Cloudflare gets a `403`:

```mermaid
sequenceDiagram
    participant S as Scanner
    participant CF as Cloudflare Edge
    participant N as nginx
    participant F as fail2ban
    participant D as nginx-fail2ban dir

    S->>CF: Repeated 404 / forbidden / auth probes
    CF->>N: Forwarded with CF-Connecting-IP 1.2.3.4
    N->>N: real_ip sets remote_addr to 1.2.3.4
    N-->>F: Logs error or 404 with client 1.2.3.4
    F->>D: nginx-deny adds deny rule for 1.2.3.4
    F->>N: systemctl reload nginx.service
    S->>CF: Next request
    CF->>N: Forwarded with CF-Connecting-IP 1.2.3.4
    N-->>CF: 403 Forbidden (blocked by deny rule)
    CF-->>S: 403 Forbidden
```

## 1. Restoring the real client IP and blocking origin bypass

Cloudflare publishes its edge IP ranges at `https://www.cloudflare.com/ips-v4` and `https://www.cloudflare.com/ips-v6`. I keep them in a generated `data/cloudflare-ips.nix` file that my nightly auto-upgrade script refreshes and commits alongside `flake.lock`:

```nix
# data/cloudflare-ips.nix (generated)
[
  "173.245.48.0/20"
  "103.21.244.0/22"
  # ...
  "2400:cb00::/32"
  "2606:4700::/32"
  # ...
]
```

Even if the list goes stale for a bit, it fails safe: a new Cloudflare range just falls back to showing the edge IP instead of trusting an unknown source, and a retired range stops matching.

In `services.nginx.commonHttpConfig`, that list is used in two places:

- `set_real_ip_from` + `real_ip_header CF-Connecting-IP` rewrites `$remote_addr` in the post-read phase, before logging, `geo`, and `deny` run.
- `geo $realip_remote_addr $cf_or_trusted` checks the pre-rewrite TCP peer (`$realip_remote_addr`) against Cloudflare ranges plus LAN/WireGuard.

```nix
let
  cloudflareRanges = import ../data/cloudflare-ips.nix;
  trustedSources = [ "127.0.0.1" "192.168.1.0/24" "10.100.0.0/24" ]; # localhost, LAN, WireGuard
  banDir = "/var/lib/nginx-fail2ban";
in
{
  services.nginx = {
    enable = true;

    commonHttpConfig = ''
      # Restore real client IP behind Cloudflare.
      # Direct WAN hits are not in this list, so CF-Connecting-IP is ignored.
      ${lib.concatMapStringsSep "\n      " (r: "set_real_ip_from ${r};") cloudflareRanges}
      real_ip_header CF-Connecting-IP;

      # Block direct-to-WAN origin bypass on Cloudflare-proxied vhosts.
      # Checks $realip_remote_addr (TCP peer BEFORE CF-Connecting-IP rewriting).
      geo $realip_remote_addr $cf_or_trusted {
        default 0;
        ::1 1;
        ${lib.concatMapStringsSep "\n        " (r: "${r} 1;") (cloudflareRanges ++ trustedSources)}
      }

      # Real-IP bans maintained by fail2ban's nginx-deny action.
      include ${banDir}/*.conf;
    '';

    # Catch-all default server so bare-IP / unknown-Host requests don't fall
    # into whichever real vhost sorts first alphabetically.
    virtualHosts."_" = {
      default = true;
      rejectSSL = true;          # drops unknown/missing SNI on 443 with no cert
      extraConfig = "deny all;"; # 403 on port 80 -> feeds nginx-forbidden-custom
    };
  };
}
```

Public vhosts opt into the origin check with:

```nix
extraConfig = ''
  if ($cf_or_trusted = 0) { return 444; }
'';
```

Because `set_real_ip_from` only trusts `cloudflareRanges`, a scanner hitting the WAN IP directly can't forge `CF-Connecting-IP`. Nginx ignores the header, `$cf_or_trusted` stays `0`, and `return 444` closes the TCP connection without sending any HTTP response or server headers.

One nginx detail to keep in mind: `deny` directives included at the `http` level are inherited by every `server` and `location` block *unless* that block defines its own `allow`/`deny` rules (which replace the inherited list). For internal-only vhosts that already end with `deny all;`, that's fine; if a public vhost has custom `allow`/`deny` rules, re-include `${banDir}/*.conf` inside it as well.

## 2. Real-IP banning with a custom `nginx-deny` action

For the fail2ban action, I wrote a small shell script that maintains one `<jail>.conf` file per jail under `/var/lib/nginx-fail2ban/`, guarded by `flock`, with atomic `mktemp` + `mv` on unban, followed by `systemctl reload nginx.service`:

```nix
let
  banDir = "/var/lib/nginx-fail2ban";

  fail2banNginxDeny = pkgs.writeShellScript "fail2ban-nginx-deny" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.systemd pkgs.util-linux ]}"

    op="$1"
    jail="$2"
    ip="''${3:-}"

    [[ "$jail" =~ ^[a-zA-Z0-9_-]+$ ]] || exit 1

    mkdir -p "${banDir}"
    file="${banDir}/''${jail}.conf"

    reload_nginx() {
      if systemctl is-active --quiet nginx.service; then
        systemctl reload nginx.service
      fi
    }

    (
      flock -x 9
      case "$op" in
        start|stop)
          if [[ -e "$file" ]]; then
            rm -f "$file"
            reload_nginx
          fi
          ;;
        ban)
          [[ "$ip" =~ ^[0-9a-fA-F:.]+$ ]] || exit 1
          line="deny ''${ip};"
          touch "$file"
          chmod 0644 "$file"
          if ! grep -qxF "$line" "$file"; then
            printf '%s\n' "$line" >> "$file"
            reload_nginx
          fi
          ;;
        unban)
          [[ "$ip" =~ ^[0-9a-fA-F:.]+$ ]] || exit 1
          if [[ -f "$file" ]]; then
            tmp="$(mktemp "${banDir}/.''${jail}.XXXXXX")"
            grep -vxF "deny ''${ip};" "$file" > "$tmp" || true
            chmod 0644 "$tmp"
            mv "$tmp" "$file"
            reload_nginx
          fi
          ;;
        *)
          exit 1
          ;;
      esac
    ) 9>"${banDir}/.lock"
  '';
in
{
  systemd.tmpfiles.rules = [
    "d ${banDir} 0755 root root -"
  ];

  # Upstream fail2ban.service runs with ProtectSystem=strict, so grant write
  # access to the ban directory and restart fail2ban when the script changes.
  systemd.services.fail2ban = {
    restartTriggers = [ fail2banNginxDeny ];
    serviceConfig.ReadWritePaths = [ banDir ];
  };

  environment.etc."fail2ban/action.d/nginx-deny.conf".text = ''
    [Definition]
    actionstart = ${fail2banNginxDeny} start <name>
    actionstop = ${fail2banNginxDeny} stop <name>
    actioncheck =
    actionban = ${fail2banNginxDeny} ban <name> <ip>
    actionunban = ${fail2banNginxDeny} unban <name> <ip>
  '';
}
```

Watch out for `ProtectSystem=strict` on NixOS's `fail2ban.service`: without `ReadWritePaths = [ banDir ]`, the script can't write to `/var/lib/nginx-fail2ban`. Creating the directory via `systemd.tmpfiles.rules` ensures `include /var/lib/nginx-fail2ban/*.conf;` passes `nginx -t` even when no ban files exist yet. Clearing the jail's `.conf` file on `start` is intentional too: fail2ban immediately replays still-active bans from its persistent SQLite database after `actionstart`, so starting from a clean file prevents stale entries from drifting across restarts.

## 3. Jails and NixOS gotchas

In `services.fail2ban`, I share the same trusted LAN/WireGuard IP list as nginx and turn on `bantime-increment` so repeat offenders get progressively longer bans. If you forward logs from other hosts via `systemd-journal-remote`, setting `F2B_SYSTEMD_DEFAULT_FLAGS=1` (`SD_JOURNAL_LOCAL_ONLY`) stops fail2ban from reading remote journals into local jails:

```nix
{
  services.fail2ban = {
    enable = true;
    bantime-increment.enable = true;
    ignoreIP = trustedSources; # LAN, WireGuard subnet, localhost
  };

  systemd.services.fail2ban.serviceConfig.Environment = [
    "F2B_SYSTEMD_DEFAULT_FLAGS=1"
  ];
}
```

On NixOS, custom filters in `/etc/fail2ban/filter.d` shouldn't reuse a name that already ships with the `fail2ban` package, because `environment.etc` won't shadow the package copy. That's why all three filters below have a `-custom` suffix.

### `nginx-forbidden-custom`

Matches nginx's `access forbidden by rule` errors (emitted by `deny all;` on the catch-all `_` vhost and on internal-only vhosts):

```ini
# /etc/fail2ban/filter.d/nginx-forbidden-custom.conf
[Definition]
failregex = ^.*\[error\] \d+#\d+: \*\d+ access forbidden by rule, client: <HOST>, server:
ignoreregex =
datepattern = {^LN-BEG}
journalmatch = _SYSTEMD_UNIT=nginx.service + _COMM=nginx
```

### `nginx-404-custom`

Catches wordlist scanners producing repeated `404`s (5 within 3 minutes) in `/var/log/nginx/access.log`, while ignoring routine browser requests like `favicon.ico`, `robots.txt`, and `apple-touch-icon*`:

```ini
# /etc/fail2ban/filter.d/nginx-404-custom.conf
[Definition]
failregex = ^<HOST> - \S+ \[[^\]]*\] "(?:GET|POST|HEAD|PUT|DELETE|OPTIONS|PATCH) [^"]*" 404 \d+
ignoreregex = "(?:GET|HEAD) /(?:favicon\.ico|robots\.txt|apple-touch-icon[^" ]*|browserconfig\.xml|site\.webmanifest|manifest\.json|sitemap\.xml|\.well-known/[^" ]*)(?:\?[^" ]*)? HTTP/
```

Two things tripped me up when writing this one:

- Fail2ban strips the matched timestamp out of the line before running `failregex`, so `[13/Dec/2026:20:00:01 +0100]` becomes `[]`. Using `\[[^\]]+\]` matched nothing; `\[[^\]]*\]` works.
- NixOS defaults fail2ban to `backend = systemd`. On NixOS, nginx sends `error_log` to `journald` (which is why `nginx-forbidden-custom` and `nginx-http-auth-custom` use `journalmatch`), while `access_log` still goes to `/var/log/nginx/access.log` — so `nginx-404-custom` needs `backend = "auto"` and `logpath` set explicitly.

### `nginx-http-auth-custom`

Catches HTTP Basic Auth brute-force attempts on public vhosts behind Basic Auth via nginx's error log in `journald`:

```ini
# /etc/fail2ban/filter.d/nginx-http-auth-custom.conf
[Definition]
failregex = ^.*\[error\] \d+#\d+: \*\d+ user "(?:[^"]+|.*?)":? (?:password mismatch|was not found in "[^"]*"), client: <HOST>, server:
            ^.*\[error\] \d+#\d+: \*\d+ no user/password was provided for basic authentication, client: <HOST>, server:
ignoreregex =
datepattern = {^LN-BEG}
journalmatch = _SYSTEMD_UNIT=nginx.service + _COMM=nginx
```

Wiring the three jails in NixOS — note how each jail's `action` combines `%(action_)s` (fail2ban's default host firewall ban for direct WAN traffic) with `nginx-deny` (for Cloudflare-proxied traffic):

```nix
{
  environment.etc."fail2ban/filter.d/nginx-http-auth-custom.conf".source = ./fail2ban/nginx-http-auth-custom.conf;
  environment.etc."fail2ban/filter.d/nginx-forbidden-custom.conf".source = ./fail2ban/nginx-forbidden-custom.conf;
  environment.etc."fail2ban/filter.d/nginx-404-custom.conf".source = ./fail2ban/nginx-404-custom.conf;

  services.fail2ban.jails = {
    nginx-http-auth-custom.settings = {
      enabled = true;
      filter = "nginx-http-auth-custom";
      action = "%(action_)s\n         nginx-deny[name=%(__name__)s]";
    };

    nginx-forbidden-custom.settings = {
      enabled = true;
      filter = "nginx-forbidden-custom";
      maxretry = 3;
      findtime = 3600;
      bantime = 3600;
      action = "%(action_)s\n         nginx-deny[name=%(__name__)s]";
    };

    nginx-404-custom.settings = {
      enabled = true;
      filter = "nginx-404-custom";
      backend = "auto";
      logpath = "/var/log/nginx/access.log";
      maxretry = 5;
      findtime = 180;
      bantime = 3600;
      action = "%(action_)s\n         nginx-deny[name=%(__name__)s]";
    };
  };
}
```

## Verifying the setup

Before switching, test filters with `fail2ban-regex`:

```sh
fail2ban-regex \
  $'1.2.3.4 - - [13/Dec/2026:20:00:01 +0100] "GET /wp-login.php HTTP/2.0" 404 146 "-" "curl"\n1.2.3.4 - - [13/Dec/2026:20:00:02 +0100] "GET /favicon.ico HTTP/2.0" 404 146 "-" "Mozilla"' \
  /etc/fail2ban/filter.d/nginx-404-custom.conf
```

After `nixos-rebuild switch`, check the active jails, confirm `/var/log/nginx/access.log` records real client IPs instead of Cloudflare edges, and exercise a manual ban/unban cycle:

```sh
sudo fail2ban-client status nginx-forbidden-custom
sudo fail2ban-client status nginx-404-custom
ls -la /var/lib/nginx-fail2ban/

# Test nginx-deny end-to-end with a documentation IP (TEST-NET-3)
sudo fail2ban-client set nginx-forbidden-custom banip 203.0.113.10
cat /var/lib/nginx-fail2ban/nginx-forbidden-custom.conf
sudo fail2ban-client set nginx-forbidden-custom unbanip 203.0.113.10

# Confirm direct-to-WAN requests bypass nothing and are dropped (444)
curl -sS --resolve example.com:443:<your-wan-ip> https://example.com/
```

## Trade-offs

Enforcing bans in nginx keeps the architecture local and credential-free, with two clear trade-offs:

- **Origin `403` vs. edge drop:** Banned clients still traverse Cloudflare and reach nginx, where they immediately receive a cheap `403` before touching any upstream. That is plenty for credential-stuffing and wordlist scanners, though volumetric L7 DDoS still belongs at Cloudflare's edge.
- **Nginx reloads per ban/unban:** Reloading nginx is graceful and fast at homelab or small-server ban rates, and `flock` serializes concurrent updates. Under a heavy distributed botnet scan, pairing this with nginx `limit_req` (or Cloudflare's built-in rate limiting) avoids reload churn.

## Conclusion

With `real_ip` restoring `CF-Connecting-IP`, `$realip_remote_addr` dropping direct origin bypasses, and a small `nginx-deny` action maintaining per-jail deny lists, fail2ban works behind Cloudflare without storing Cloudflare API credentials on your server and without accidentally banning Cloudflare's own edges.
