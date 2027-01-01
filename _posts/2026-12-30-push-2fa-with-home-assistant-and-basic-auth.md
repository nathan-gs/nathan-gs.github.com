---
layout: post
title: "Push 2FA on top of HTTP Basic Auth using Home Assistant and NixOS"
categories:
tags:
 - Security
 - NixOS
 - Linux
 - Architecture
 - Home Assistant
 - Home Automation
excerpt: |
  Almost every self-hosted service in my homelab sits behind WireGuard. PhotoPrism has one exception: a public vhost for laptops that cannot run a second VPN. Here is how I paired HTTP Basic Auth with out-of-band push 2FA via Home Assistant actionable notifications — with number matching, per-user routing, user-bound HMAC cookies, and zero extra public portals.
---

*This is part 4 of a 5-part series on practical security. In [part 1](/2026/12/24/security-is-a-speed-game/), I looked at why AI-assisted discovery and faster exploitation turned defence into a speed game. In [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/), we moved services behind WireGuard, hid internal hostnames with DNS-01 TLS, and wired up Fail2ban. In [part 3](/2026/12/28/automated-nixos-upgrades-with-rollbacks/), we built a leader/follower auto-upgrade pipeline with health checks and rollbacks. This part tackles the awkward edge case: adding real 2FA to a single public app without exposing another login portal. Next up: keeping secrets out of `/nix/store` with sops and age.*

One of the few services in my homelab that still answers on the public internet is **PhotoPrism** — mainly so it works from laptops sitting behind a corporate VPN that cannot run WireGuard alongside it.

Until now, that public vhost relied on a reasonable stack from [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/) and my [Fail2ban behind Cloudflare post](/2026/12/13/fail2ban-behind-cloudflare-on-nixos/): HTTPS only, origin locked to Cloudflare edge IPs plus trusted LAN/WireGuard ranges, real client IP restoration, Fail2ban on `nginx-http-auth`, and HTTP Basic Auth.

That is fine for keeping out drive-by scanners. It still leaves clear gaps when Basic Auth is the *only* gate:

1. **PhotoPrism runs with `PHOTOPRISM_AUTH_MODE = "public"`**, so internal `.l`/`.wg` access and local API scripts need no login prompt — meaning getting past nginx Basic Auth gives full access.
2. **Basic Auth credentials are always replayable.** Unlike a short-lived session cookie, a leaked or logged header stays valid until rotated (and reusing one Basic Auth file across services widens the blast radius).
3. **No second factor.** If a password leaks from a laptop or browser, nothing asks your phone whether you are actually logging in right now.

I wanted real **two-factor authentication** on top of Basic Auth — without breaking internal access, without exposing Home Assistant, and without running a heavy identity stack for one single vhost.

#### Contents

- [Why not Authelia, Cloudflare Access, or PhotoPrism's built-in auth?](#why-not-authelia-cloudflare-access-or-photoprisms-built-in-auth)
- [Architecture: Home Assistant as an out-of-band push factor](#architecture-home-assistant-as-an-out-of-band-push-factor)
- [1. The loopback auth daemon (`photoprism-ha-auth`)](#1-the-loopback-auth-daemon-photoprism-ha-auth)
- [2. Wiring nginx `auth_request` without breaking Basic Auth or Fail2ban](#2-wiring-nginx-auth_request-without-breaking-basic-auth-or-fail2ban)
- [3. The Home Assistant callback loop](#3-the-home-assistant-callback-loop)
- [4. Per-user routing and cookie isolation](#4-per-user-routing-and-cookie-isolation)
- [5. Hardening, rate limiting, and testing](#5-hardening-rate-limiting-and-testing)
- [Trade-offs and when *not* to copy this](#trade-offs-and-when-not-to-copy-this)
- [Wrapping up](#wrapping-up)

## Why not Authelia, Cloudflare Access, or PhotoPrism's built-in auth?

I weighed the obvious options first:

- **PhotoPrism built-in auth:** No native 2FA, and switching off `PHOTOPRISM_AUTH_MODE = "public"` adds friction to internal WireGuard/LAN access and breaks local API automation that talks straight to `127.0.0.1:2342`.
- **Cloudflare Access (Zero Trust):** Genuinely the lowest-effort choice (free tier, edge enforcement before traffic hits your server, email OTP or external IdP). The trade-off is delegating access control to Cloudflare instead of keeping it self-contained.
- **Authelia / `oauth2-proxy`:** Clean and standard for SSO across *many* public apps, especially with offline TOTP or passkeys. For one single vhost, though, it adds another database, subdomain, or external IdP callback — and clashes with a global `proxy_cookie_path / "/; secure; HttpOnly; SameSite=strict";` rule when redirecting across domains or subdomains.

Then I noticed I already have a push channel sitting on my server: **[Home Assistant actionable notifications](/2025/03/20/interactive-ha-notifications/)**.

To be clear about what **not** to do: never expose Home Assistant publicly as a login portal. Exposing the system that controls your house just to guard photos makes your security posture worse, not better. Instead, Home Assistant stays **100% internal** (`ha.l.example.com` / `ha.wg.example.com`) and acts purely as a Duo-style **out-of-band push factor** behind HTTP Basic Auth.

## Architecture: Home Assistant as an out-of-band push factor

Keeping Basic Auth as factor 1 ("something you know") and Home Assistant push approval as factor 2 ("something you have") gives a surprisingly clean same-origin flow:

```mermaid
sequenceDiagram
    participant B as Browser (Laptop)
    participant N as nginx (photos.example.com)
    participant A as photoprism-ha-auth (127.0.0.1:2349)
    participant H as Home Assistant (127.0.0.1:8123)
    participant P as User's Phone (HA App)

    B->>N: GET / (HTTPS via Cloudflare)
    N->>N: Check cf_or_trusted + Basic Auth (factor 1)
    Note over N,B: Missing/bad Basic Auth -> 401 (Fail2ban sees it)
    N->>A: auth_request /check (X-Auth-User: $remote_user)
    A-->>N: 403 Forbidden (no valid pp_ha_auth cookie)
    N->>A: @pp_auth_login -> GET /login
    A-->>B: Approval page with 2-digit match code
    B->>A: POST /_pp_auth/start
    A->>H: POST /api/services/notify/mobile_app_<user>
    H-->>P: Push: "Approve (42) / Deny" + IP & browser/OS
    P->>H: Tap Approve (over LAN / WireGuard)
    H->>A: rest_command -> 127.0.0.1:2349/ha-callback
    B->>A: Poll /_pp_auth/status
    A-->>B: Set-Cookie: pp_ha_auth (HttpOnly, Secure, SameSite=Strict, 24h)
    B->>N: Reload /
    N->>A: auth_request /check (cookie + X-Auth-User)
    A-->>N: 200 OK
    N-->>B: Proxy to PhotoPrism (127.0.0.1:2342)
```

Notice what stays untouched:

- **Internal vhosts** (`photos.l.example.com` / `photos.wg.example.com`) and local scripts never go through the auth shim.
- **No cross-domain redirects:** everything under `/_pp_auth/*` stays on `photos.example.com`, so nginx's global `SameSite=Strict` cookie flag works out of the box with zero exceptions.
- **Single public attack surface:** Home Assistant never touches the public internet.

## 1. The loopback auth daemon (`photoprism-ha-auth`)

In [`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf), the auth service (`ext/photoprism-ha-auth.py`) is a small, zero-dependency Python stdlib HTTP daemon bound strictly to `127.0.0.1:2349`.

Its design boils down to a few small pieces:

- **`/check` (internal `auth_request`):** Validates the HMAC-SHA256-signed `pp_ha_auth` session cookie against the Basic Auth username passed in `X-Auth-User`. Returns `200` when valid, `403` otherwise.
- **`/login`, `/start`, and `/status` (publicly routed via `/_pp_auth/`):**
  - Renders a minimal light/dark approval page showing a **2-digit number match** and a countdown timer so the user cannot blindly tap "Approve" on an unexpected prompt.
  - `/start` validates `Sec-Fetch-Site` and sends a high-priority actionable notification to the user's phone with the client IP, parsed browser/OS, matching number, and single-use 128-bit action tokens (`pp_approve_<32hex>` / `pp_deny_<32hex>`).
  - `/status` polls until the challenge is approved, denied, or expired. On approval, it **consumes the challenge once** (preventing replay), validates the redirect target (open-redirect protection), and issues the `pp_ha_auth` cookie.
- **`/ha-callback`, `/health`, and `/redirect` (loopback only):** Never proxied by nginx to the outside world. Only Home Assistant on `127.0.0.1` can reach `/ha-callback`.
- **State & keys:** Auto-generates `/var/lib/photoprism-ha-auth/session.key` (`0600`) on first start, and reads the Home Assistant long-lived access token fresh from the configured `haTokenFile` on each push so rotating the token does not require restarting the daemon.

## 2. Wiring nginx `auth_request` without breaking Basic Auth or Fail2ban

One subtle trap when combining HTTP Basic Auth with nginx `auth_request`: **do not return `401` from `/check`**.

If `/check` returns `401`, nginx treats the second-factor failure as a Basic Auth failure — browsers loop endlessly on the password popup, and Fail2ban's `nginx-http-auth` jail can ban legitimate users who simply haven't tapped Approve yet.

Returning **`403`** cleanly separates the two layers:

- **Factor 1 fails:** nginx's own `auth_basic` returns `401`, prompting for credentials and feeding Fail2ban as usual.
- **Factor 1 passes, factor 2 missing:** `auth_request` returns `403`, which `error_page 403 = @pp_auth_login;` redirects to the approval page for HTML navigations — while non-HTML API requests get a clean `403` JSON response instead of HTML.

An illustrative snippet of the public vhost pattern in `services/media/photoprism.nix`:

```nginx
# Factor 1: HTTP Basic Auth (plus $cf_or_trusted origin check from part 2)
auth_basic "PhotoPrism";
# (htpasswd supplied via NixOS basicAuth or an external auth_basic_user_file)

# Factor 2: auth_request against loopback daemon
auth_request /_pp_auth/check;
error_page 403 = @pp_auth_login;

# Internal-only check endpoint
location = /_pp_auth/check {
  internal;
  proxy_pass http://127.0.0.1:2349/check;
  proxy_pass_request_body off;
  proxy_set_header Content-Length "";
  proxy_set_header X-Auth-User $remote_user;
}

# Only login, start, and status are exposed externally
location ~ ^/_pp_auth/(login|start|status)$ {
  proxy_pass http://127.0.0.1:2349/$1$is_args$args;
  proxy_set_header X-Auth-User $remote_user;
  proxy_set_header X-Real-IP $remote_addr;
  proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
}

# Use GET even if the unauthenticated request was a POST
location @pp_auth_login {
  proxy_method GET;
  proxy_pass http://127.0.0.1:2349/login;
  proxy_set_header X-Auth-User $remote_user;
  proxy_set_header X-Original-URI $request_uri;
}
```

Two small details worth noting:

- **`proxy_method GET;`** on `@pp_auth_login` avoids forwarding an unauthenticated `POST` directly onto the login page handler.
- **Explicit allowlist of `/_pp_auth/(login|start|status)`** guarantees `/ha-callback`, `/health`, `/check`, and `/redirect` remain strictly unreachable from the internet.

## 3. The Home Assistant callback loop

On the Home Assistant side (`smarthome/system/photoprism_auth.nix`), the glue is tiny — just one `rest_command` pointing at loopback and one automation forwarding matching `mobile_app_notification_action` events:

{% raw %}
```nix
{ ... }: {
  services.home-assistant.config = {
    rest_command.photoprism_ha_auth_callback = {
      url = "http://127.0.0.1:2349/ha-callback";
      method = "POST";
      content_type = "application/json";
      payload = ''{"action": "{{ action }}"}'';
    };

    automation = [
      {
        id = "system/photoprism_ha_auth_callback";
        alias = "Forward PhotoPrism 2FA notification actions";
        trigger = [
          {
            platform = "event";
            event_type = "mobile_app_notification_action";
          }
        ];
        condition = [
          {
            condition = "template";
            value_template = "{{ trigger.event.data.action is string and (trigger.event.data.action.startswith('pp_approve_') or trigger.event.data.action.startswith('pp_deny_')) }}";
          }
        ];
        action = [
          {
            service = "rest_command.photoprism_ha_auth_callback";
            data.action = "{{ trigger.event.data.action }}";
          }
        ];
      }
    ];
  };
}
```
{% endraw %}

*(Note: this is an illustrative NixOS snippet matching the module structure — the exact action payload stays on `127.0.0.1` and uses single-use `pp_approve_<32hex>` / `pp_deny_<32hex>` tokens generated per login attempt.)*

If you have seen my earlier post on [interactive Home Assistant notifications](/2025/03/20/interactive-ha-notifications/), it is the exact same event pattern — just repurposed from car charging to login approval.

## 4. Per-user routing and cookie isolation

My first prototype routed every approval notification to one phone. That falls apart the moment more than one person logs in: nobody wants to get pinged whenever someone else opens the photo library.

Passing `proxy_set_header X-Auth-User $remote_user;` from nginx makes per-user routing straightforward:

- The NixOS module (`services/media/photoprism-ha-auth.nix`) maps Basic Auth usernames to Home Assistant `mobile_app_*` notify targets via `userTargets` (for example, `alice` → `mobile_app_alice_phone`, `bob` → `mobile_app_bob_phone`).
- **Allowlist by default:** Any other Basic Auth user — even with a valid password in the htpasswd file — is not in `userTargets` and immediately receives `403`.
- **User-bound challenges and cookies (`v2`):** Pending challenges and HMAC-signed `pp_ha_auth` cookies embed the Basic Auth username. Even if someone copied Alice's session cookie, it fails `/check` when paired with Bob's Basic Auth header (and vice versa).
- **Per-user rate limiting:** Each user gets their own push limit (1 push per 10 seconds, max 5 per 5 minutes), with a global cap as a backstop against notification spam.

## 5. Hardening, rate limiting, and testing

Because the daemon only needs to talk to `127.0.0.1:8123` and maintain a single signing key, the systemd unit in `services/media/photoprism-ha-auth.nix` runs tightly sandboxed:

- Dedicated unprivileged user (`photoprism-ha-auth`).
- `StateDirectoryMode = "0700"` for `/var/lib/photoprism-ha-auth`.
- Strict systemd sandboxing flags restricting filesystem writes, capabilities, and network access.
- Configurable `sessionTtlSeconds` (default: 24 hours) and `haTokenFile` pointing at a dedicated Home Assistant long-lived access token.

On the verification side, `tests/test-photoprism-ha-auth.py` runs **12 hermetic unit and HTTP integration tests** directly inside `nix flake check` (and `./tests/run-tests.sh`), covering:

- Per-user notification target routing and unknown-user `403` rejection.
- User-bound cookie validation and pending-challenge isolation across users.
- Single-use approval/deny consumption and open-redirect rejection.
- Per-user and global rate limiting.

## Trade-offs and when *not* to copy this

This setup is genuinely fun, small, and works reliably end to end — but I should be honest about its sharp edges:

- **Your approving phone needs to reach Home Assistant.** FCM/APNs delivers the push notification anywhere on the internet, *but* tapping **Approve** sends the `mobile_app_notification_action` event back to HA's `external_url` (`https://ha.wg.example.com`). If your phone is off-LAN without WireGuard connected, the tap cannot reach Home Assistant.
- **If Home Assistant is restarting, new logins fail closed.** Existing 24-hour session cookies keep working, while new push approvals wait until HA is back up.
- **Shared htpasswd / `/nix/store` caveat:** NixOS's built-in `basicAuth` writes credentials to `/nix/store` (world-readable on the host). Fine on a single-operator box, less ideal on multi-user systems; moving the file outside the store and giving each public host its own credentials is still good hygiene.
- **If you need offline TOTP, passkeys, or multi-app SSO** — or phones that are not always on WireGuard — pick **Authelia** or **Cloudflare Access** instead of a custom push shim.

## Wrapping up

Zooming out across the series, each piece tackles a different layer of the same problem:

1. **[Context (Part 1)](/2026/12/24/security-is-a-speed-game/):** AI and faster weaponisation collapsed the window between disclosure and exploitation.
2. **[Attack surface & detection (Part 2)](/2026/12/26/shrinking-the-attack-surface-on-nixos/):** Move everything you can behind WireGuard with wildcard DNS-01 TLS, and cut off public scanner noise fast with real-IP Fail2ban.
3. **[Fast, reversible patching (Part 3)](/2026/12/28/automated-nixos-upgrades-with-rollbacks/):** Automate upgrades end-to-end with cross-host build gating, real runtime health checks, and automatic rollbacks.
4. **Defense-in-depth for the exception (Part 4):** Where a single app genuinely has to stay public behind Basic Auth, layer a minimal, self-contained second factor on top without widening the attack surface.
5. **Secrets (Part 5, next):** Keep passwords, tokens, and keys out of the world-readable `/nix/store`, so one compromised service does not hand over the rest.

None of these layers is complex on its own — and none of them requires a dedicated security team. Put together declaratively on NixOS, they turn a homelab (or a lean team's infrastructure) into a much harder target than the crowd of slow-moving, over-exposed systems that automated attacks rely on.
