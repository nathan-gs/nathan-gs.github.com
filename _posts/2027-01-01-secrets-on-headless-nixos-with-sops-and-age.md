---
layout: post
title: "Secrets on headless NixOS: sops-nix with post-quantum age keys"
categories:
tags:
 - Security
 - NixOS
 - Linux
 - Architecture
excerpt: |
  Anything Nix sees while evaluating a configuration ends up in /nix/store, where every local user can read it. Here is how I moved the passwords, tokens and keys of two headless NixOS machines to sops-nix, why the age keys are post-quantum and no longer derived from SSH host keys, and how a VM test proves that a reboot never waits for a person.
---

*This is part 5 of a series on practical security. [Part 1](/2026/12/24/security-is-a-speed-game/) explained why defence became a speed game. [Part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/) shrank the attack surface, [part 3](/2026/12/28/automated-nixos-upgrades-with-rollbacks/) automated patching, and [part 4](/2026/12/30/push-2fa-with-home-assistant-and-basic-auth/) added push 2FA to the one public app. This part is about what an attacker finds when one of those layers fails: the secrets on the machine itself. Next up: encrypting the disks of the offsite NAS.*

Look closely at the Let's Encrypt snippet in [part 2](/2026/12/26/shrinking-the-attack-surface-on-nixos/#3-wildcard-https-with-dns-01-lets-encrypt) and you can see the problem:

```nix
cloudflareAcmeEnvFile = pkgs.writeText "acme-cloudflare-env" ''
  CLOUDFLARE_API_KEY=${config.secrets.cloudflare.authKey}
'';
```

The key came from a private repository, so it never showed up on GitHub. But `pkgs.writeText` writes to `/nix/store`, and every user on the machine can read `/nix/store`. That includes the unprivileged accounts my services run as, and systemd hardening such as `ProtectSystem=strict` does not hide it.

It was not the only one. When I searched the running system of my home server, **39 files** contained at least one secret: unit files, generated configs, and scripts with a password on the command line, where `ps` shows it too. One bug in the least important service would have been enough to read the credentials of all the others.

#### Contents

- [The requirement: nobody is there](#the-requirement-nobody-is-there)
- [1. How sops-nix works](#1-how-sops-nix-works)
- [2. Who can read what](#2-who-can-read-what)
- [3. Getting a secret into a service](#3-getting-a-secret-into-a-service)
- [4. Why the age keys are post-quantum](#4-why-the-age-keys-are-post-quantum)
- [5. Testing the unattended boot](#5-testing-the-unattended-boot)
- [What I considered instead](#what-i-considered-instead)
- [What it does not protect against](#what-it-does-not-protect-against)
- [Wrapping up](#wrapping-up)

## The requirement: nobody is there

Both machines are headless: a home server (`hub`) and an offsite NAS (`nas`). They upgrade themselves at night and come back on their own after a power cut. Whatever decrypts the secrets can therefore never ask a question. No passphrase, no YubiKey touch, no agent forwarded from my laptop, and no secrets server that has to be unsealed first.

That rules out a lot, and it forces an honest trade-off: if a machine can decrypt its secrets without me, then so can anyone who has root on it, or its disk.

## 1. How sops-nix works

[sops](https://github.com/getsops/sops) encrypts the values in a YAML file and leaves the names readable, so a diff still shows *which* secret changed. Each file has one random data key, and sops encrypts that data key separately for every recipient. The recipients here are [age](https://age-encryption.org) keys.

[sops-nix](https://github.com/Mic92/sops-nix) connects that to NixOS:

```mermaid
flowchart LR
    Repo["Secrets repo<br/>(sops files, ciphertext)"] --> Build["nixos-rebuild build"]
    Build --> Store["/nix/store<br/>(world-readable, ciphertext only)"]
    Store --> Act["Activation<br/>(boot or switch)"]
    Key["/var/lib/sops-nix/key.txt<br/>(root only, one per host)"] --> Act
    Act --> Run["/run/secrets<br/>(RAM, one owner per file)"]
    Run --> Svc["Services"]
```

A build only handles ciphertext. Decryption happens on the host during activation, before any service starts, and the result goes into `/run/secrets`, which lives in RAM. On `hub` the secrets are ready about three seconds into the boot.

This fits well with the [nightly upgrades from part 3](/2026/12/28/automated-nixos-upgrades-with-rollbacks/):

- `hub` still builds the configuration of `nas` before publishing a new `flake.lock`, without being handed any plaintext to do so.
- The encrypted files are part of the system generation, so a rollback also brings back the secrets that belonged to it.
- Changing a password is an edit and a commit. The next upgrade picks it up and restarts only the units that use it.

The shared part of the configuration is small:

```nix
# modules/secrets.nix (simplified)
sops = {
  # hub gets sops/hub.yaml, nas gets sops/nas.yaml
  defaultSopsFile = config.secrets.sopsFiles.${config.networking.hostName};

  age.keyFile = "/var/lib/sops-nix/key.txt";
  # Both default to the SSH host keys; see section 4.
  age.sshKeyPaths = [ ];
  gnupg.sshKeyPaths = [ ];
};
```

My `nix-conf` repository is public, so the encrypted files stay in a separate private one that the flake pulls in as an input. sops hides values but not names, and a list of everything that has a password is more than I want to publish. Ciphertext that was public once also stays public, which matters in section 4.

## 2. Who can read what

The file is the access boundary. `.sops.yaml` lists the recipients of each one:

```yaml
keys:
  - &hub age1pq1…
  - &nas age1pq1…
  - &admin age1pq1…    # mine, kept in a password manager

creation_rules:
  - path_regex: sops/common\.yaml$
    key_groups: [{ age: [*hub, *nas, *admin] }]
  - path_regex: sops/hub\.yaml$
    key_groups: [{ age: [*hub, *admin] }]
  - path_regex: sops/nas\.yaml$
    key_groups: [{ age: [*nas, *hub, *admin] }]
```

The NAS is in another building and needs three shared secrets plus its own WireGuard key. In the old setup it carried every secret of the home server as well. Now it cannot decrypt them.

`hub` can read the NAS file, which lets me edit it there. That gives `hub` nothing new, because it already pushes the configuration that `nas` applies. The admin key is the way back in when a disk dies. The hosts never see it.

## 3. Getting a secret into a service

Many NixOS options accept a file. That is the best case, and it takes two lines next to the service:

```nix
sops.secrets."mariadb/photoprism".restartUnits = [ "photoprism.service" ];
services.photoprism.databasePasswordFile = config.sops.secrets."mariadb/photoprism".path;
```

About half of my secrets have to sit inside a larger config file instead. For those, sops-nix has templates. Nix only sees a placeholder, and the real value is filled in during activation:

```nix
# services/smarthome/zigbee2mqtt.nix
sops.templates."zigbee2mqtt-secret.yaml" = {
  path = "${config.services.zigbee2mqtt.dataDir}/secret.yaml";
  owner = "zigbee2mqtt";
  content = ''
    network_key: ${config.sops.placeholder."zigbee2mqtt/networkKey"}
    password: "${config.sops.placeholder."mqtt/zigbee2mqtt"}"
  '';
  restartUnits = [ "zigbee2mqtt.service" ];
};
```

My own scripts run as `DynamicUser` services. They have no fixed user that could own a file, so systemd passes the secret along:

```nix
serviceConfig = {
  DynamicUser = true;
  LoadCredential = "mqtt-password:${config.sops.secrets."mqtt/pylontech2mqtt".path}";
  ExecStart = "${pylontech2mqtt}/bin/pylontech2mqtt --mqtt-password-file %d/mqtt-password";
};
```

That script used to take `--mqtt-password`. Teaching a handful of scripts to read a file was most of the actual work.

Three things to know before you start:

- **Don't read a secret during evaluation.** `builtins.readFile config.sops.secrets.foo.path` would put the value straight back in the store. Public keys, addresses and other values that Nix needs early are not secret, so they stay ordinary options.
- **`sops edit` writes a decrypted temporary file.** Point `TMPDIR` at `$XDG_RUNTIME_DIR` and that file stays in RAM too.
- **Check with the right key.** sops also tries `~/.config/sops/age/keys.txt`. My first "can this host decrypt its files?" check passed with a broken host key, because sops had quietly used my personal one.

## 4. Why the age keys are post-quantum

Most sops-nix guides convert the SSH host key into an age key with `ssh-to-age`. It is convenient, because every host already has one, and it works unattended. My first version did the same.

The catch is that an ed25519 host key becomes an X25519 key, and a large enough quantum computer breaks X25519. For a signature that is a problem for later. For encryption it is a problem now: whoever copies a file today can keep it until they are able to open it, which is known as *harvest now, decrypt later*. And encrypted files in git are made to be copied.

Two recent changes made the decision easy:

- **NIST set dates.** The final version of [IR 8547](https://nvlpubs.nist.gov/nistpubs/ir/2026/NIST.IR.8547.pdf) (October 2026) deprecates elliptic-curve key establishment after 2030 and disallows it after 2035. It recommends ML-KEM-768 as the default replacement. Those rules are written for US federal systems, not for my NAS, but they are a useful yardstick.
- **age switched its default.** Since [version 1.4.0](https://github.com/FiloSottile/age/releases/tag/v1.4.0) (December 2026), `age-keygen` creates post-quantum keys and `age` [warns about the old ones](https://age-encryption.org/pq-warning). These are hybrid keys that combine ML-KEM-768 with X25519, so an attacker has to break both.

Creating one takes a single command per host (`-pq` is only needed on age 1.3):

```sh
sudo install -d -m 700 /var/lib/sops-nix
sudo nix shell nixpkgs#age -c age-keygen -pq -o /var/lib/sops-nix/key.txt
```

Current sops and sops-nix accept these keys without extra plugins; I tested with sops 3.13.3. The only visible cost is size. A public key is almost 2,000 characters long, so the YAML anchors in `.sops.yaml` are no luxury.

**The weakest recipient decides.** sops encrypts the *same* data key for every recipient. Add one classic key, such as a converted SSH key or an old admin key, and breaking that one opens the whole file, however strong the others are. age refuses to mix the two kinds. sops does it without a warning, although the [sops-nix documentation](https://github.com/Mic92/sops-nix#post-quantum-cryptography-support) does mention it. So check every line of `.sops.yaml`: each recipient should start with `age1pq1`.

This reaches further than the files themselves. WireGuard's own handshake is not post-quantum, and the optional preshared key is what covers that gap. Mine are distributed through sops, so they are only as safe as the file they sit in.

## 5. Testing the unattended boot

In part 3 I argued that a VM cannot tell you whether a real host survived an upgrade. This is the opposite case. "Does it boot without asking anything?" is exactly what a VM can answer, and I did not want to find out with a NAS in another building.

The [test](https://github.com/nathan-gs/nix-conf/blob/main/tests/test-secrets-headless.nix) uses the real modules with throwaway keys that are generated during the build:

```python
with subtest("unattended boot"):
    check_secrets()

with subtest("unattended reboot"):
    machine.shutdown()
    check_secrets()

with subtest("a host that cannot decrypt is still reachable"):
    machine.succeed("touch /var/lib/wrong-age-key")
    machine.shutdown()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_open_port(22)
    machine.fail("systemctl is-active mosquitto.service")
```

`check_secrets()` waits for the MQTT broker and WireGuard, logs in with the right and the wrong password, and confirms that `nobody` cannot read a secret.

The last subtest matters most. If decryption fails, some services stay down, but SSH still has to work so that I can repair it. That is why authorized SSH keys and SSH host keys stay **outside** sops, on purpose.

Afterwards I searched the new builds for every old value. The 39 files became **zero**, on both hosts.[^rotate]

If you do the same, search for the base64 form of each value too. The last one I found was an HTTP Basic Auth header that nginx adds for a device on my network. The password is in there, but a search for the password itself finds nothing.

## What I considered instead

| Option | Why not here |
|--------|--------------|
| agenix | The same idea and just as unattended, but one file per secret and no templates |
| `systemd-creds` with the TPM | Tied to one machine: `hub` could not prepare anything for `nas`, and a dead mainboard takes the secrets with it |
| Vault / OpenBao | Needs unsealing after a restart, and is one more service that has to be up first |
| git-crypt | Decrypts in the checkout, so the values still end up in `/nix/store` |
| Passphrase, YubiKey, GPG agent | Needs a person at the machine |

If all your secrets fit in separate files, agenix is a fine choice. With a team and short-lived credentials, Vault starts to earn its keep.

## What it does not protect against

- **Root.** Whoever becomes root can read `/run/secrets` and the age key.
- **Someone who takes the disk.** The age key is on it, unencrypted, because nobody is there to unlock it. Full-disk encryption with a TPM would narrow that gap.
- **Secrets that services store themselves.** Home Assistant keeps the credentials of its integrations in its own `.storage` directory, and those end up in its backups.

What did change is the much more likely case: a bug in one service now exposes that service's secrets, not everybody's.

## Wrapping up

The series so far, in one list:

1. **[Context (part 1)](/2026/12/24/security-is-a-speed-game/):** the time between disclosure and exploitation has collapsed.
2. **[Attack surface (part 2)](/2026/12/26/shrinking-the-attack-surface-on-nixos/):** put almost everything behind WireGuard, and ban the noise that is left.
3. **[Patching (part 3)](/2026/12/28/automated-nixos-upgrades-with-rollbacks/):** upgrade every night, check the result, and roll back automatically.
4. **[Push 2FA (part 4)](/2026/12/30/push-2fa-with-home-assistant-and-basic-auth/):** add a second factor to the one app that stays public.
5. **Secrets (part 5):** make sure that one compromised service does not hand over the rest.

The full setup is in [`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf), and [`docs/secrets.md`](https://github.com/nathan-gs/nix-conf/blob/main/docs/secrets.md) covers daily use and how to reinstall a host.

[^rotate]: Encrypting a secret does not undo earlier exposure. Old system generations, git history and backups can still hold the previous value, so treat anything that was ever in the store as known and replace it. With sops that is an edit and a commit for most values, but anything that is also stored on a device or with a provider has to change there too.
