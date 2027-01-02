---
layout: post
title: "Encrypting an offsite NAS: LUKS under btrfs, unlocked from my phone"
categories:
tags:
 - Security
 - NixOS
 - Linux
 - Architecture
 - Home Assistant
excerpt: |
  My offsite NAS holds a copy of everything, in a building where I am not. Here is how I put LUKS under a live btrfs mirror, one disk at a time and without visiting the machine, why it asks my phone for permission after every restart, and how a partition that was seven sectors too long stopped the first attempt right after the erase.
---

*This is part 6 of a series on practical security. [Part 5](/2027/01/01/secrets-on-headless-nixos-with-sops-and-age/) moved the secrets of two headless NixOS machines to sops-nix. It ended with a list of what that does not protect against, and one of the items was someone who takes the disk. This part is about that someone.*

My NAS (`nas`) is the offsite backup of my home server (`hub`). It holds the same documents and photos, on two 8 TB disks in a btrfs mirror, in another building. Firewalls, fast patching and a second factor do nothing for those files once somebody walks out with the box under their arm.

It does not even take a burglar. When a disk fails under warranty, I would be sending all of that to a repair centre.

So the disks had to be encrypted. That sounds like ticking a box in an installer, but this machine was already installed, full, and a drive away.

#### Contents

- [Three requirements](#three-requirements)
- [1. Encrypt the data, not the system](#1-encrypt-the-data-not-the-system)
- [2. LUKS under btrfs](#2-luks-under-btrfs)
- [3. A cipher for a CPU without AES](#3-a-cipher-for-a-cpu-without-aes)
- [4. Who is allowed to unlock](#4-who-is-allowed-to-unlock)
- [5. Locked is a normal state](#5-locked-is-a-normal-state)
- [6. Converting a live mirror](#6-converting-a-live-mirror)
- [7. Seven sectors too many](#7-seven-sectors-too-many)
- [What I considered instead](#what-i-considered-instead)
- [What it does not protect against](#what-it-does-not-protect-against)
- [Wrapping up](#wrapping-up)

## Three requirements

1. **SSH and WireGuard always come up.** A NAS that waits for a passphrase before it joins the network is a NAS I have to drive to.
2. **It never unlocks by itself.** Whoever steals it might plug it in, and it will happily dial home from there.
3. **It does not depend on `hub`.** If my home server is what burned down, the backup has to open without it.

Part 5 had the opposite starting point: secrets must decrypt without anyone being there. The difference is how often it happens and what is at stake. A service needs its password at every start. This NAS rarely restarts, and I am fine with being asked.

## 1. Encrypt the data, not the system

`nas` boots from a small separate disk, and the two big disks only hold data. I left the system disk as it is and encrypted the other two.

That one decision takes care of the first requirement. The machine boots completely, joins WireGuard and accepts SSH, and only then does anyone have to think about a key. There is no SSH server in the initrd to maintain, and a nightly kernel update cannot leave it waiting at a prompt that nobody sees.

The price is that the system disk stays readable. I come back to that [below](#what-it-does-not-protect-against).

## 2. LUKS under btrfs

btrfs cannot encrypt by itself yet. There is a [patch series](https://patchew.org/linux/20260513085340.3673127-1-neelx@suse.com/) for it, but the [status page](https://btrfs.readthedocs.io/en/latest/Status.html) of btrfs, now based on Linux 7.3, does not list encryption. So it goes underneath, with one LUKS2 container per disk:

```mermaid
flowchart TB
    Vol["/media/documents, /media/media, …<br/>(btrfs subvolumes)"] --> Mirror["btrfs RAID1<br/>(checksums, repair, snapshots)"]
    Mirror --> L1["LUKS2, disk 1"]
    Mirror --> L2["LUKS2, disk 2"]
    L1 --> D1[("8 TB disk")]
    L2 --> D2[("8 TB disk")]
```

The order matters. btrfs still sees two separate devices, so when a checksum is wrong on one disk it repairs the block from the other. Mirror first and encrypt on top of that, and btrfs would see a single device with nothing to repair from.

Two details in the mounts:

- **Mount by label.** `/dev/disk/by-label/…` points to the btrfs filesystem whether it sits on a plain partition or an unlocked one. The configuration is the same before, during and after the conversion.
- **Never mount `degraded` automatically.** I used to have that option, so the NAS would survive a dead disk. With encryption it is a trap. If only one of the two disks unlocks, half a mirror mounts without complaint, and the other half silently falls behind.

For the same reason unlocking is all or nothing. If the second disk refuses the key, the first one is closed again.

## 3. A cipher for a CPU without AES

The usual advice is AES-XTS, and on almost any machine that is right: `hub` reaches about 2,300 MiB/s with it. But `nas` runs on an old Atom D2701 without AES instructions, and doing AES in software on that is slow.

[Adiantum](https://eprint.iacr.org/2018/720) was designed by Google for this situation, to encrypt phones with cheap processors. It is built on ChaCha and has been in the kernel since 5.0. Check what your CPU does before choosing:

```sh
grep -c -w aes /proc/cpuinfo     # 0 means no AES instructions
cryptsetup benchmark --cipher xchacha12,aes-adiantum-plain64 --key-size 256
```

The Atom does **114 MiB/s**, which is more than its internet connection can deliver. Adiantum works best on 4096-byte sectors. Remember that number, it comes back in [section 7](#7-seven-sectors-too-many).

Readers of part 5 may wonder about quantum computers. They are a threat to key exchange and signatures, and a disk key is neither. [Symmetric keys don't have to change](https://words.filippo.io/128-bits/). What does matter is how the key is stored and sent. It is stored under the post-quantum age keys from part 5, and sent over SSH, where a post-quantum key exchange has been the default since OpenSSH 9.0.

## 4. Who is allowed to unlock

Each disk has two keys:

| Key | Where it lives | Used for |
|-----|----------------|----------|
| Random, 256 bits | In the sops file of `hub`, which `nas` cannot decrypt | The normal case, from my phone |
| Recovery passphrase | My password manager, and offline | When `hub` or my phone is not there |

After a restart, Home Assistant sees that the disks are locked and sends the same kind of [actionable notification](/2025/03/20/interactive-ha-notifications/) that approves logins in [part 4](/2026/12/30/push-2fa-with-home-assistant-and-basic-auth/):

> **Unlock the disks of nas?**<br/>
> nas restarted and its disks are locked. It connects from 203.0.113.7, the same address as before. Approve only if it is still where it belongs.

```mermaid
sequenceDiagram
    participant N as nas
    participant H as hub
    participant P as My phone
    N->>H: WireGuard is up, disks are locked
    H->>P: Unlock the disks of nas?
    P->>H: Unlock
    H->>N: key, on stdin over SSH
    N->>N: open both disks, mount
    N->>H: unlocked
```

The address is there to help me decide. Home Assistant only learns the usual address **while the disks are open**, so a stolen NAS cannot sit somewhere else for a week until its new address looks normal.

Every step gets as little power as possible:

- The phone only says yes. It never has the key.
- Home Assistant cannot read the key either. All it does is create an empty file, and a systemd path unit takes it from there.
- On `nas`, the SSH key that `hub` uses is limited to a fixed list of commands. It can unlock the disks, but not open a shell.
- The key arrives on stdin, so it never appears in a process list or on the disk.

The recovery passphrase is the answer to the third requirement. `hub` is a convenience, not a dependency. The moment to prove that is the restart after the first disk: type the passphrase instead of tapping the button. The second disk is still plain then, so if the passphrase turns out to be wrong, nothing is lost.

One more thing can lose the data: the LUKS header. It is a small area at the start of each disk that holds the encrypted master key. If it gets damaged, no passphrase helps. So `hub` fetches a copy of the headers after I unlock from my phone, encrypted to an age key that neither machine has. Keep in mind that an old header copy still opens with the *old* passphrase, also after you have changed it.

## 5. Locked is a normal state

Until now, disks that did not mount were a fault. From now on it happens after every restart, possibly for hours, and everything on the machine has to be fine with that.

The worst candidate is the cloud sync. If `/media/documents` is not mounted, it is just an empty directory on the small system disk. At best, a sync client fills that disk. At worst, it concludes that I deleted everything.

systemd can check for it:

```nix
systemd.services.onedrive = {
  after = [ "media-documents.mount" ];
  partOf = [ "media-documents.mount" ];
  unitConfig.ConditionPathIsMountPoint = "/media/documents";
};
```

When a condition is not met, systemd **skips** the unit, and it does not count as a failure. But adding only that line was not enough. The unit still had `RequiresMountsFor=/media/documents`, and systemd handles requirements before it looks at conditions: it waited two minutes for the locked disk, gave up, and reported an error. So order the unit after the mount and check the condition, but don't *require* the mount.

Snapshots and scrubs got the same condition, and the script that receives the backups refuses to write when nothing is mounted.

## 6. Converting a live mirror

I could have formatted both disks and copied 4.7 TB from `hub` again. That leaves a single copy of everything while it runs, and throws away the older snapshots, which exist only on `nas`. But a mirror has a useful property: you can take half of it away. Each disk is emptied, encrypted, and filled again from the other one. Simplified, and with the volumes offline:

```sh
# 1. Make room for the LUKS header, while the mirror is still complete
btrfs filesystem resize "$devid:-32M" /media/documents
umount /media/documents

# 2. Encrypt the first disk
wipefs -a "$part"
cryptsetup luksFormat --type luks2 --cipher xchacha12,aes-adiantum-plain64 \
  --key-size 256 --sector-size 4096 --key-file "$key" "$part"
cryptsetup open --key-file "$key" "$part" "luks-$disk"

# 3. Mount the other half, and rebuild onto the encrypted disk
mount -o degraded,subvolid=5 "$other_part" /run/disks-convert
btrfs replace start -B "$devid" "/dev/mapper/luks-$disk" /run/disks-convert

# 4. Mirror what was written while one disk was away
btrfs balance start -dconvert=raid1,soft -mconvert=raid1,soft /run/disks-convert
```

`btrfs replace` copies only the space that is in use, and verifies the checksum of everything it reads. If the power fails half way, the other disk is still complete, and the kernel continues the copy at the next mount.[^interrupt]

While this runs, `nas` has only one copy. That is acceptable because `hub` has another, and because the script refuses to start unless the last scrub finished without errors, the error counters are zero, and every block is mirrored. Check the copy on the other machine too. It is the one you will need if the remaining disk dies.

**Limit the speed.** At full speed, the copy leaves this CPU no time for SSH and WireGuard. `nice` and `ionice` do not help, because kernel threads do the work. btrfs has its own limit, made for scrubs, and it also applies to a replace:

```sh
echo 60M | tee /sys/fs/btrfs/$uuid/devinfo/*/scrub_speed_max
```

At 40M the CPU was 59% idle. At 60M that dropped to 21%, and logging in over SSH still took less than a second, so I left it there. That makes about **21 hours** for the first disk. Don't use the percentage that `btrfs replace status` prints to predict the end: it is a position on the disk, not a share of the data. At 0.8%, mine had copied 15 of the 4,700 GB.

## 7. Seven sectors too many

I had tested the whole procedure in virtual machines, as in part 5. The [test](https://github.com/nathan-gs/nix-conf/blob/main/tests/test-disk-encryption.nix) encrypts a mirror disk by disk, with all control going over SSH through WireGuard. It cuts the power half way, tries a wrong key, destroys a LUKS header and restores it, and takes a disk away. Everything passed.

Then I ran it on the real NAS:

```
Device size is not aligned to requested sector size.
```

The partition was 15,628,051,087 sectors of 512 bytes. That is not a multiple of eight, so it cannot be divided into blocks of 4096 bytes. It was seven sectors too long. My virtual disks had nice round sizes.

The error itself is harmless. The timing was not: `wipefs` had already run, so btrfs no longer recognised the disk, and the volumes were offline.

Nothing was lost. `wipefs` does not wipe a disk, it only overwrites the few bytes by which a filesystem is recognised. For btrfs those are the eight characters `_BHRfS_M`, 65,600 bytes into the partition. I rebuilt the situation in a virtual machine, confirmed that writing them back was enough, and then did it on the NAS:

```sh
printf _BHRfS_M | dd of="$part" bs=1 seek=65600 conv=notrunc,fsync
```

The mirror mounted again, complete and without errors. (`wipefs --backup` saves those bytes for you. I know that now.)

Three changes came out of it:

1. **Rehearse before erasing.** The script now creates an empty sparse file with exactly the size of the partition, and runs the complete encryption on that first. That costs hardly any time or space, and if `cryptsetup` objects to anything, the disk is still untouched.
2. **Undo on failure.** If it stops before the erase, it mounts the volumes again.
3. **Test with ugly numbers.** The virtual disks now have a partition that does not add up either.

A test environment that is tidier than reality mostly tests the tidiness.

## What I considered instead

| Option | Why not here |
|--------|--------------|
| Encrypting the system disk too | Needs a working network and SSH server in the initrd. One mistake there, and I have to drive |
| TPM | Made for the other threat. It unlocks for whoever takes the whole machine |
| Clevis and Tang | Unlocks when a server on the network answers. `nas` brings its own tunnel to that network, so it would also work from a thief's living room |
| `cryptsetup reencrypt` | Encrypts in place and also overwrites the old data, but goes through the full 8 TB and does not verify btrfs checksums |
| Encrypting the files (gocryptfs, age) | Extra layer for every service that reads them |

If your NAS stays inside your own network, Tang is worth a look: it does protect against someone who takes the machine away from that network.

## What it does not protect against

- **The system disk.** A thief can still read it, including the WireGuard key and the secrets of `nas` itself. My plan for that day is to not tap Unlock, remove the peer, and replace those secrets. Thanks to part 5 it is a short list.
- **A running machine.** While the disks are open, root can read them. Encryption is for when the power goes off.
- **Somebody who has time.** Whoever can change the system disk unnoticed can wait for me to unlock it. An unexpected restart is therefore a reason to ask questions first.
- **What was there before.** `btrfs replace` only writes the space that is in use. The rest of the disk can still hold pieces of old, unencrypted files until something overwrites them.
- **Mistakes.** Deleted is deleted, encrypted or not. That is what the snapshots and the second copy are for.

## Wrapping up

As I write this, the first disk is being copied at a steady 60 MB/s. I am following its log from home, and SSH and WireGuard behave as if nothing is going on. The second disk follows once the first one has proven that it opens.

What I would tell anyone who starts on this:

1. Decide first **what has to work while the disks are locked**, and keep that off the encrypted disks.
2. **Ask a person** before unlocking a machine that stands somewhere else.
3. Make sure it opens **without your other server**, and test that.
4. **Rehearse on the exact size** of the real disk before you erase anything.

The configuration is in [`nathan-gs/nix-conf`](https://github.com/nathan-gs/nix-conf): the [script](https://github.com/nathan-gs/nix-conf/blob/main/ext/disks-luks.sh), the [NixOS module](https://github.com/nathan-gs/nix-conf/blob/main/modules/disks.nix), and [`docs/disk-encryption.md`](https://github.com/nathan-gs/nix-conf/blob/main/docs/disk-encryption.md) with every step, including the ones for when it goes wrong.

[^interrupt]: That is how it behaves on kernel 6.18, which I run, and what my test checks. Since 6.19, suspending the machine or interrupting the command [cancels the replace](https://btrfs.readthedocs.io/en/latest/btrfs-replace.html), and you have to start it again.
