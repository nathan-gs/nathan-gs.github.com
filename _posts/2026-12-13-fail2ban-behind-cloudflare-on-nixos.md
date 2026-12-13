---
layout: post
title: "Fail2ban behind Cloudflare on NixOS: real-IP banning without Cloudflare API keys"
categories: 
tags:
 - NixOS
 - Linux
 - Architecture
excerpt: |
  Putting Cloudflare in front of nginx breaks a naive fail2ban setup in two different ways: your logs only see Cloudflare's edge IPs, and even once you restore the real client IP, host firewall rules never see it. Here is how I solved both on NixOS using nginx real_ip, origin-bypass protection, and a custom nginx-deny fail2ban action—without handing Cloudflare API tokens to fail2ban.
---

In an [earlier post](/2024/06/22/fail2ban-to-secure-ha-on-nixos/), I showed how to wire up Fail2ban on NixOS to protect Home Assistant via `journald`. That setup works great when clients connect directly to your server—and breaks completely the moment you put Cloudflare in front of nginx.

Not just "stops working," either. A naive fail2ban setup behind Cloudflare is **actively harmful**:

1. **Wrong IP in logs:** Every proxied request arrives from a Cloudflare edge address. Without `real_ip`, nginx logs the edge IP, and fail2ban happily bans Cloudflare's own edges—locking out your own legitimate traffic while leaving the actual scanner untouched.
2. **Firewall bans don't match proxied traffic:** Even after you teach nginx to restore the real client IP from `CF-Connecting-IP`, the TCP connection to your server still comes from Cloudflare. An `iptables`/`nftables` drop rule for the scanner's IP will never match a single packet.

The usual advice is to give fail2ban a Cloudflare API token and push bans to the Cloudflare WAF. That works, but it puts a live Cloudflare API key into your ban path, introduces API rate limits and external dependencies, and still leaves direct-to-WAN-IP scanners unaddressed.

Instead, I enforce bans **directly in nginx** on the restored client IP—paired with the standard host firewall action for direct WAN traffic. Zero Cloudflare API tokens in fail2ban, instant enforcement, and fully declarative in NixOS.

#### Contents

- [Architecture overview](#architecture-overview)
- [1. Restoring the real client IP and blocking origin bypass](#1-restoring-the-real-client-ip-and-blocking-origin-bypass)
- [2. Real-IP banning via a custom nginx-deny action](#2-real-ip-banning-via-a-custom-nginx-deny-action)
- [3. The jails (and NixOS fail2ban gotchas)](#3-the-jails-and-nixos-fail2ban-gotchas)
- [Verifying the setup](#verifying-the-setup)
- [Conclusion](#conclusion)

## Architecture overview

Every incoming HTTP(S) request goes through three gates in nginx before reaching an upstream service:

1. **`set_real_ip_from` + `CF-Connecting-IP`** rewrites `$remote_addr` to the real client IP—*only* when the TCP peer is a known Cloudflare edge.
2. **`geo $realip_remote_addr $cf_or_trusted`** checks the *pre-rewrite* TCP peer so public vhosts drop direct-to-WAN origin bypass attempts (`444`).
3. **`include /var/lib/nginx-fail2ban/*.conf`** rejects banned client IPs (`403`) before the request hits any backend.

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

When a scanner trips a jail, fail2ban runs both its normal firewall action (blocking direct WAN hits) and our custom `nginx-deny` action (writing `deny <ip>;` and reloading nginx so subsequent requests through Cloudflare are blocked immediately):

```mermaid
sequenceDiagram
    participant S as Scanner (1.2.3.4)
    participant CF as Cloudflare Edge
    participant N as nginx
    participant F as fail2ban
    participant D as /var/lib/nginx-fail2ban/

    S->>CF: Repeated 404 / forbidden / auth probes
    CF->>N: Forwarded with CF-Connecting-IP: 1.2.3.4
    N->>N: real_ip rewrites $remote_addr -> 1.2.3.4
    N-->>F: Logs error / 404 with client 1.2.3.4
    F->>D: nginx-deny writes "deny 1.2.3.4;" (under flock)
    F->>N: systemctl reload nginx.service
    S->>CF: Next request
    CF->>N: Forwarded with CF-Connecting-IP: 1.2.3.4
    N-->>CF: 403 Forbidden (matched deny 1.2.3.4;)
    CF-->>S: 403 Forbidden
```

## 1. Restoring the real client IP and blocking origin bypass

First, keep Cloudflare's published edge ranges in a generated Nix list (`data/cloudflare-ips.nix`), refreshed nightly by an automated upgrade job from `https://www.cloudflare.com/ips-v4` and `https://www.cloudflare.com/ips-v6`:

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

> ##### TIP
>
> A stale Cloudflare list fails safe: an added edge range just falls back to logging the edge address (and failing the origin check) rather than trusting an untrusted source, while a retired range simply stops matching. Still, refreshing it nightly means it never quietly rots.

In `services.nginx.commonHttpConfig`, we use that list twice:

1. With `set_real_ip_from` + `real_ip_header CF-Connecting-IP` to rewrite `$remote_addr` in the post-read phase—before logging, `geo`/`map`, and `deny` rules run.
2. With `geo $realip_remote_addr $cf_or_trusted` to inspect the **original TCP peer** (`$realip_remote_addr`, untouched by `real_ip`) so public vhosts can reject direct-to-WAN-IP bypasses with `return 444;`.

```nix
let
  cloudflareRanges = import ../data/cloudflare-ips.nix;
  banDir = "/var/lib/nginx-fail2ban";
in
{
  services.nginx = {
    enable = true;

    commonHttpConfig = ''
      # Restore real client IP behind Cloudflare.
      # Untrusted peers hitting the WAN IP directly cannot forge CF-Connecting-IP.
      ${lib.concatMapStringsSep "\n      " (r: "set_real_ip_from ${r};") cloudflareRanges}
      real_ip_header CF-Connecting-IP;

      # Block direct-to-WAN origin bypass on Cloudflare-proxied vhosts.
      # Uses $realip_remote_addr (the TCP peer BEFORE CF-Connecting-IP rewriting).
      geo $realip_remote_addr $cf_or_trusted {
        default 0;
        ::1 1;
        ${lib.concatMapStringsSep "\n        " (r: "${r} 1;") (cloudflareRanges ++ trustedSources)}
      }

      # Real-IP bans maintained by fail2ban's nginx-deny action.
      include ${banDir}/*.conf;
    '';

    # Catch-all default server so bare-IP / unknown-Host probes never fall into
    # the first vhost alphabetically.
    virtualHosts."_" = {
      default = true;
      rejectSSL = true;      # drops unknown/missing SNI on 443 with no cert
      extraConfig = "deny all;"; # 403 on port 80 -> feeds nginx-forbidden-custom
    };
  };
}
```

Each Cloudflare-proxied public vhost then opts into the origin check with a single line:

```nix
extraConfig = ''
  if ($cf_or_trusted = 0) { return 444; }
'';
```

Because `real_ip` only trusts `cloudflareRanges`, an attacker hitting your WAN IP directly cannot spoof `CF-Connecting-IP`—nginx ignores the header completely and `$cf_or_trusted` evaluates to `0`.

## 2. Real-IP banning via a custom `nginx-deny` action

To let fail2ban write per-jail `deny <ip>;` files cleanly without race conditions, we wrap the file updates in a small Nix-built script using `flock` and atomic `mktemp` + `mv`:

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

  # NixOS's fail2ban.service runs with ProtectSystem=strict, so grant write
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

Two details here are easy to miss on NixOS:

- **`ProtectSystem=strict`**: Upstream NixOS hardens `fail2ban.service`, so without `ReadWritePaths = [ banDir ]`, `nginx-deny` fails silently with `Read-only file system`.
- **Empty glob safety**: `include /var/lib/nginx-fail2ban/*.conf;` succeeds cleanly even when no bans exist—including during build-time `nginx -t`—as long as the directory itself is created via `systemd.tmpfiles.rules`.

## 3. The jails (and NixOS fail2ban gotchas)

Global fail2ban settings share the exact same trusted LAN/WireGuard ranges as nginx, enable escalating ban durations, and restrict fail2ban to the local journal (important if you also run `systemd-journal-remote` to collect logs from other hosts):

```nix
{
  services.fail2ban = {
    enable = true;
    bantime-increment.enable = true;
    ignoreIP = trustedSources; # LAN, WireGuard subnet, localhost
  };

  # SD_JOURNAL_LOCAL_ONLY = 1 so forwarded remote journals don't feed local jails
  systemd.services.fail2ban.serviceConfig.Environment = [
    "F2B_SYSTEMD_DEFAULT_FLAGS=1"
  ];
}
```

On top of that, I run three nginx jails, all using the dual action `%(action_)s` + `nginx-deny`:

### 1. `nginx-forbidden-custom` (access-rule denials)

Matches nginx's `access forbidden by rule` errors (emitted by `deny all;` on the catch-all `_` vhost and on LAN-only vhosts), while explicitly ignoring internal `*.l.example.com` / `*.wg.example.com` hostnames so a roaming phone off VPN never gets its mobile carrier banned:

```ini
# /etc/fail2ban/filter.d/nginx-forbidden-custom.conf
[Definition]
failregex = ^.*\[error\] \d+#\d+: \*\d+ access forbidden by rule, client: <HOST>, server:
ignoreregex = host: "[^"]+\.(l|wg)\.example\.com"
datepattern = {^LN-BEG}
journalmatch = _SYSTEMD_UNIT=nginx.service + _COMM=nginx
```

> ##### TIP
>
> Always suffix custom filters with `-custom` on NixOS. `environment.etc` cannot shadow a filter name that ships inside the `fail2ban` package—collisions silently resolve to the upstream copy instead of yours.

### 2. `nginx-404-custom` (repeat 404 wordlist scanners)

Matches repeated HTTP `404`s (5 within 3 minutes) in `/var/log/nginx/access.log` while ignoring routine browser auto-requests (`favicon.ico`, `robots.txt`, `apple-touch-icon*`, manifests, `.well-known/*`):

```ini
# /etc/fail2ban/filter.d/nginx-404-custom.conf
[Definition]
failregex = ^<HOST> - \S+ \[[^\]]*\] "(?:GET|POST|HEAD|PUT|DELETE|OPTIONS|PATCH) [^"]*" 404 \d+
ignoreregex = "(?:GET|HEAD) /(?:favicon\.ico|robots\.txt|apple-touch-icon[^" ]*|browserconfig\.xml|site\.webmanifest|manifest\.json|sitemap\.xml|\.well-known/[^" ]*)(?:\?[^" ]*)? HTTP/
```

Two subtle gotchas here:

- **Timestamp stripping:** Fail2ban strips the matched date string out of the line *before* evaluating `failregex`, turning `[13/Dec/2026:20:00:01 +0100]` into `[]`. Using `\[[^\]]+\]` will match zero lines; `\[[^\]]*\]` works. Always verify with `fail2ban-regex`.
- **File backend override:** NixOS sets `backend = systemd` globally for fail2ban. Because nginx writes `access.log` to disk rather than journald, the jail must explicitly set `backend = "auto"` and `logpath = "/var/log/nginx/access.log"`.

### 3. `nginx-http-auth-custom` (Basic Auth brute force)

Catches failed HTTP Basic Auth attempts on public vhosts that sit behind Basic Auth + Cloudflare.

Wiring all three jails in NixOS:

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

Test your filters before switching with `fail2ban-regex`:

```sh
fail2ban-regex \
  $'1.2.3.4 - - [13/Dec/2026:20:00:01 +0100] "GET /wp-login.php HTTP/2.0" 404 146 "-" "curl"\n1.2.3.4 - - [13/Dec/2026:20:00:02 +0100] "GET /favicon.ico HTTP/2.0" 404 146 "-" "Mozilla"' \
  /etc/fail2ban/filter.d/nginx-404-custom.conf
```

After `nixos-rebuild switch`, confirm the jails are active and check generated ban files:

```sh
sudo fail2ban-client status nginx-forbidden-custom
sudo fail2ban-client status nginx-404-custom
ls -la /var/lib/nginx-fail2ban/
```

## Conclusion

Running fail2ban behind Cloudflare doesn't require handing Cloudflare API keys to your fail2ban daemon—and it definitely shouldn't result in banning Cloudflare's own edges. By restoring the real client IP in nginx from a nightly-refreshed Cloudflare CIDR list, blocking direct-to-WAN origin bypass via `$realip_remote_addr`, and enforcing bans with a small `flock`-protected `nginx-deny` action, you get fast, reliable, real-IP banning for both proxied and direct traffic—entirely declarative in NixOS.
