# Arch Linux Btrfs Installer

Personal Arch Linux installation and recovery framework for x86-64 UEFI systems.
The custom ISO installs one encrypted Btrfs system with Snapper and two signed
Unified Kernel Images (UKIs): the desktop and an independent rescue environment.

```text
UEFI → Linux Boot Manager (systemd-boot)
       ├── arch-linux.efi    Arch Linux   (linux, default)
       └── arch-rescue.efi   Arch Rescue  (linux-lts)
```

| Task | Where to start |
| --- | --- |
| [Build installation media](#build) | Arch Linux host: `sudo ./iso/build.sh` |
| [Erase a disk and install](#installation) | Custom ISO: `install-arch` |
| [Verify the installation](#post-installation-verification) | Installed desktop: first boot |
| [Manage Btrfs and snapshots](#day-to-day-btrfs) | Running desktop: Btrfs Assistant or `snapper` |
| [Save or recover personal files](#manual-home-snapshots) | Running desktop: `snapper -c home` |
| [Undo a package transaction](#undo-a-package-transaction) | Running desktop: `snapper` |
| [Repair, restore or reinstall](#recovery) | Arch Rescue or custom ISO: `rescue-root` |
| [Refresh the installed rescue image](#refresh-the-installed-rescue-image) | Running desktop: build, sign, install and boot-test |

## Build

Run from the repository root on an Arch Linux host. **Save previous builds elsewhere:**
the builder clears `iso/out/` before creating the ISO and removes `artifacts/` on success.

```bash
sudo pacman -Syu
sudo ./iso/build.sh
```

The builder installs dependencies, prompts for a rescue root password and embeds
the unsigned mkosi rescue UKI and current working tree in an Archiso `releng` image.
The installer signs the rescue UKI with the target machine's keys.
Commit first so the recorded Git revision matches the source.

Write `iso/out/arch-btrfs-*.iso` to USB. A stock Arch ISO lacks the required rescue UKI.

## Installation

**A fresh install erases the entire selected disk, including its ESP and all
snapshots. Back up anything you need to another device.** To keep the existing
LUKS container and selected data, use [rescue reinstall](#reinstall-os-preserving-selected-state).

1. Put the firmware in Secure Boot **Setup Mode**. Disabling Secure Boot alone is not sufficient.
2. Boot the custom ISO in UEFI mode and [connect to the internet](#live-networking).
3. Run `install-arch`. Leave `/mnt` unmounted and `/dev/mapper/cryptroot` unused.
4. Choose passphrase-only or FIDO2 + PIN, the Secure Boot policy when offered, and whether to block Bluetooth and Thunderbolt. Set the hostname, timezone, username and password.
5. Select the disk and review the summary. Optional whole-device `blkdiscard` is **not** guaranteed secure erasure. After confirming the install, you can review and delete stale firmware boot entries.
6. For FIDO2, insert your key when prompted. Enter the installation user's password as the existing LUKS passphrase, then follow the PIN and touch prompts.
7. On completion, run `systemctl reboot --firmware-setup`, enable Secure Boot and boot **Linux Boot Manager**.

### Live networking

Use Ethernet or run `iwctl` on the ISO or in Arch Rescue. At the `iwctl`
prompt, substitute your interface and network name:

```text
device list
station wlan0 scan
station wlan0 get-networks
station wlan0 connect "SSID"
exit
```

Retry the action after connecting. A fresh installation does not inherit live Wi-Fi credentials.

### Credentials

| Credential | Purpose |
| --- | --- |
| Rescue root password | Set when building the rescue UKI. Used only to log in to Arch Rescue. |
| User password | Desktop login and `sudo`. Set on install or reinstall. |
| LUKS passphrase | Initially the fresh install's user password. Remains available with FIDO2 unless removed. |
| FIDO2 PIN | Configured on the token. Used with the enrolled key to unlock LUKS. |

Changing the login password or using rescue reinstall does **not** change the LUKS passphrase.

### Secure Boot

The installer checks the TPM event log for pre-boot drivers. If it can trace
all recorded drivers to firmware, it offers owner keys alone or owner keys
plus Microsoft's. Otherwise it includes Microsoft's keys to reduce the risk
of blocking device option ROMs. The log covers only hardware present at boot.

With owner keys alone, a Microsoft signature by itself does not authorize
Windows, shim or USB boot media. You may need to disable Secure Boot to boot
the recovery USB.

`sbctl` creates the owner keys and enrolls the public certificates. Private
keys stay on encrypted `@sbctl`. Before enrollment the installer rechecks
Setup Mode, temporarily clears immutable flags on `KEK` and `db` if necessary,
and attempts to restore those flags even if enrollment fails.

## Post-installation verification

Run these checks from the installed desktop after the first boot, not from the ISO.

```bash
# Boot and security
sudo sbctl status
sudo sbctl verify
sudo bootctl --no-pager list
cat /sys/kernel/security/lockdown
sudo auditctl -s

# Storage and snapshots
lsblk -f
sudo cryptsetup status cryptroot
findmnt -t btrfs -o TARGET,FSROOT,OPTIONS
sudo btrfs device stats /
sudo snapper list-configs
sudo snapper -c root list
sudo snapper -c home list
sudo snapper -c home get-config

# Maintenance, firewall and services
systemctl status greetd
systemctl list-timers --all btrfs-scrub@-.timer fstrim.timer
sudo nft list table inet workstation
systemctl --failed
systemctl --user --failed
```

- [ ] Secure Boot enabled, Setup Mode disabled, all expected EFI files signed. **Arch Linux** is the default and **Arch Rescue** is listed.
- [ ] Lockdown shows `[integrity]`. Audit reports `enabled 2`, `backlog_limit 8192` and `lost 0`.
- [ ] `cryptroot` is active on LUKS2. All 21 [Btrfs mounts](#btrfs-subvolumes) match the table and all device error counters are zero.
- [ ] Snapper lists `root` and `home`. The correct [installation baseline](#installation-baseline) exists under `root`. Home has `TIMELINE_CREATE=no`; only `0` (current) is expected before the first manual snapshot.
- [ ] Scrub and TRIM have upcoming runs. The `inet workstation` chain policies are `drop` for input and forwarding, `accept` for output. Both failed-unit lists are empty.

Finally, [boot Arch Rescue](#recovery) once and choose **Repair installed system** to test unlock and mounting. Follow the printed cleanup steps; no restore or reinstall is needed.

## System configuration

### Disk layout

| GPT partition | Size | Format | Mount |
| --- | --- | --- | --- |
| 1 — EFI System Partition (ESP) | 2 GiB | FAT32 | `/efi` |
| 2 — Root | Remaining space | LUKS2 → `/dev/mapper/cryptroot` → Btrfs | `/` |

The ESP uses `fmask=0137,dmask=0027,nodev,nosuid,noexec`. All Btrfs mounts
use `noatime,compress=zstd:3`. The default Btrfs subvolume is the top level
(ID 5); the system explicitly mounts `subvol=@` as root.

### Btrfs subvolumes

Snapper manages `@` and `@home` independently. **Restore root from snapshot**
replaces only `@`. The last column applies to **rescue reinstall**, not snapshot
restoration. **Recreate** deletes the previous contents, including child subvolumes.

| Subvolume | Mount | Extra mount options | Reinstall |
| --- | --- | --- | --- |
| `@` | `/` | — | Retire and recreate |
| `@snapshots` | `/.snapshots` | `nodev,nosuid,noexec` | Recreate |
| `@home` | `/home` | `nodev,nosuid` | Prompt |
| `@home_snapshots` | `/home/.snapshots` | `nodev,nosuid,noexec` | Recreate |
| `@root` | `/root` | `nodev,nosuid` | Recreate |
| `@var_log` | `/var/log` | `nodev,nosuid,noexec` | Recreate |
| `@var_cache` | `/var/cache` | `nodev,nosuid,noexec` | Recreate |
| `@var_tmp` | `/var/tmp` | `nodev,nosuid` | Recreate |
| `@docker` | `/var/lib/docker` | — | Recreate |
| `@containerd` | `/var/lib/containerd` | — | Recreate |
| `@containers` | `/var/lib/containers` | — | Recreate |
| `@machines` | `/var/lib/machines` | — | Recreate |
| `@portables` | `/var/lib/portables` | — | Recreate |
| `@flatpak` | `/var/lib/flatpak` | — | Recreate |
| `@libvirt` | `/var/lib/libvirt` | — | Recreate |
| `@microsandbox` | `/var/lib/microsandbox` | `nodev,nosuid` | Recreate |
| `@sbctl` | `/var/lib/sbctl` | `nodev,nosuid,noexec` | Preserve |
| `@iwd` | `/var/lib/iwd` | `nodev,nosuid,noexec` | Preserve |
| `@tailscale` | `/var/lib/tailscale` | `nodev,nosuid,noexec` | Preserve |
| `@netbird` | `/var/lib/netbird` | `nodev,nosuid,noexec` | Preserve |
| `@srv` | `/srv` | `nodev,nosuid` | Recreate |

### Microsandbox storage

The installer reserves `/var/lib/microsandbox` for the regular user (mode `0700`).
Install `msb` separately. The base dotfiles set `MSB_HOME=/var/lib/microsandbox`
and `MSB_CONFIG_PATH=$XDG_DATA_HOME/microsandbox/config.json` for the CLI and SDKs.
Check the mount with `findmnt -M /var/lib/microsandbox` and usage with `msb df --verbose`.

Images, sandbox disks, named volumes, snapshots and runtime metadata share one
subvolume outside both Snapper configurations. **Reinstall erases all of them,
even when keeping home.** Keep authoritative data in separately backed-up host
directories and bind-mount it into guests. The subvolume shares the disk's free
space; it is not a quota.

### Boot and security

`systemd-boot` discovers Type #2 UKIs in `/efi/EFI/Linux/` (10-second menu, editor disabled).
Installation and reinstallation replace firmware entries by label (`arch-linux`,
`arch-rescue`, `Linux Boot Manager`), not by disk, and create **Linux Boot Manager**.

| Path | Purpose |
| --- | --- |
| `/efi/EFI/systemd/systemd-bootx64.efi` | Signed boot manager |
| `/efi/EFI/BOOT/BOOTX64.EFI` | Fallback boot manager |
| `/efi/loader/loader.conf` | Menu settings |
| `/etc/cmdline.d/`, `/etc/crypttab` | Kernel arguments and early root unlock |
| `/etc/mkinitcpio.conf`, `/etc/mkinitcpio.d/linux.preset` | Normal UKI build |
| `/etc/mkinitcpio.conf.d/tpm2.conf` | TPM2 device discovery and synchronization in the desktop initramfs |

The TPM2 drop-in lets systemd wait for udev to process the TPM before initializing
NvPCRs in early boot. It does not enroll the TPM for LUKS unlock or change the
selected passphrase or FIDO2 policy.

`sbctl` signs both UKIs and the systemd-boot source. The `sbctl` mkinitcpio hook
signs subsequent desktop UKI rebuilds. The installer signs the fwupd EFI executable
when present and sets `DisableShimForSecureBoot=true`.

The desktop enables `lockdown=integrity`, AppArmor, auditd and kernel hardening.
Swap uses zstd-compressed zram (half of RAM, capped at 4 GiB). Suspend and
hibernation are disabled through systemd.

### Networking and firewall

`iwd` handles Wi-Fi, `systemd-networkd` configures interfaces and
`systemd-resolved` handles DNS. Ethernet has route metric 10, Wi-Fi 20.
The generic profiles use Quad9 and Cloudflare with opportunistic DNS-over-TLS.

Networkd uses the first matching file. `25-wireless.network` intentionally masks
`30-wireless.network`. Swap their priorities for DHCP DNS without TLS on the listed SSIDs.

Run `firewall-profile` to switch persistent nftables profiles. All drop forwarded traffic.

| Profile | Policy |
| --- | --- |
| `drop` (default) | Allow outbound traffic, loopback, tracked replies and essential network control traffic. Drop other inbound traffic. |
| `general` | As `drop`, plus rate-limited ping, IGMP and mDNS on Ethernet-type interfaces. |
| `blackout` | Block IPv4 and IPv6 traffic except loopback. |

### Desktop session

The installer creates a Bash user in `users` and `wheel` and locks the installed
root password. An existing account name causes `useradd` to fail.

Greetd runs on VT1 and uses its built-in `agreety` greeter to start `niri-session`.
The alternative `agreety --cmd start-umbriel` command is included as a comment in
`/etc/greetd/config.toml`. Niri starts Noctalia and Udiskie. Use `Mod+Shift+Return`
for Foot, `Mod+Shift+I` for Impala and `Mod+Shift+/` for shortcuts. Umbriel is also
installed.

## Customization

All `packages/*.conf` files are included. Use one package per line; blank
lines and comments starting with `#` are ignored. The base system also installs
both CPU microcode packages. Pacman uses 10 parallel downloads. `snap-pac` is
installed after Snapper is configured.

| Manifest | Purpose |
| --- | --- |
| `base.conf` | System utilities, security, networking and backup |
| `base-cli.conf` | Command-line and development tools |
| `desktop-base.conf` | Applications, audio, fonts and firmware tools |
| `desktop-custom.conf` | Compositors, Noctalia and session tools |
| `desktop-drivers.conf` | Intel and AMD graphics drivers |

Each system overlay mirrors the target filesystem. For example,
`settings/network/usr/local/sbin/firewall-profile` installs as `/usr/local/sbin/firewall-profile`.
Commands under `/usr/local/bin` and `/usr/local/sbin` always get mode `0755`.

- `settings/optional/` contains the Bluetooth and Thunderbolt module blocks selected during installation.
- `settings/user/` supplies `~/.config/niri/config.kdl` and `~/.config/umbriel/config.toml` only when absent. Existing files and symlinks are kept.
- **`~/.bash_profile` is always replaced**, even when reinstalling with `@home` preserved.

## FIDO2 key management

### Enroll a backup key

Run `sudo cryptsetup status cryptroot`. Use the partition on the `device:` line,
not `/dev/mapper/cryptroot`. Connect only the backup key, with a PIN configured
and support for `hmac-secret` and EdDSA.

```bash
luks_device=/dev/ROOT_PARTITION  # replace with the device path, e.g. /dev/nvme0n1p2
sudo systemd-cryptenroll "$luks_device" \
    --fido2-device=auto \
    --fido2-with-client-pin=yes \
    --fido2-with-user-presence=yes \
    --fido2-credential-algorithm=eddsa
sudo systemd-cryptenroll "$luks_device"
```

Enter the retained LUKS passphrase when prompted. Confirm two `fido2` slots
and the `password` slot. Boot once with only the backup key, then once with
only the original. Verify each unlocks the disk with its PIN and touch.

### Optional: remove the password fallback

**Test both keys separately first.** Recheck `sudo cryptsetup status cryptroot`
after reboot. Removing **all** password slots makes a working key and PIN
mandatory even in rescue unless another recovery method is enrolled.

```bash
luks_device=/dev/ROOT_PARTITION  # replace with the verified partition
sudo systemd-cryptenroll "$luks_device" --wipe-slot=password
sudo systemd-cryptenroll "$luks_device"
```

LUKS header changes survive rollback and do not require a UKI rebuild.

## Day-to-day Btrfs

Use `sudo pacman -Syu` as usual. Check the installed configurations with
`sudo snapper list-configs`. Each has its own snapshot numbers and retention policy.

| Config | Captures | Default triggers | Snapshot storage |
| --- | --- | --- | --- |
| `root` | `@` including `/etc`, `/usr`, login password hashes and the pacman database | Installation baseline, `snap-pac` pre/post pairs, manual | `/.snapshots` |
| `home` | `@home` including user settings, caches, downloads, videos and datasets | **Manual only** | `/home/.snapshots` |

Snapshots do not include other mounts or [sibling subvolumes](#btrfs-subvolumes).
**Keep daily backups on another device.** Exclude `/home/.snapshots` if backing up
all of `/home`; it is already outside `/home/USERNAME`. A disk failure can destroy
both the live files and their snapshots.

### Btrfs Assistant

| Tab | What to use it for |
| --- | --- |
| Overview | Check **Free (Estimated)**, refresh usage and start or monitor a scrub. |
| Subvolumes | Inspect the layout. Do not delete installer subvolumes or manage individual Snapper snapshots here. |
| Snapper | Select `root` for OS snapshots or `home` for personal files. Create, browse and delete snapshots here. |
| Snapper Settings | Timeline creation and cleanup are off by default for both configurations. |
| Btrfs maintenance | Leave scheduled balance off. Do not enable a second scrub schedule here. |

For a **whole-root restore**, use [Arch Rescue](#restore-root-from-snapshot),
not the GUI restore button or `snapper rollback`. This system boots `subvol=@`
explicitly. Rescue replaces that named subvolume and rebuilds and signs the
matching UKI on the ESP.

### Check space and health

```bash
findmnt -t btrfs -o TARGET,FSROOT
sudo btrfs filesystem usage /
sudo btrfs device stats /
```

All subvolumes share one pool of space. **Allocated** is space Btrfs has set
aside for data, metadata and system blocks. The percentage bars show how full
those allocations are, not how full the disk is. Btrfs allocates more as needed.
Use **Free (Estimated)** or `df -h /` for everyday capacity checks.
**Free (Minimum)** is a conservative estimate, not space already consumed.

### Monthly scrub

The installer enables `btrfs-scrub@-.timer` alongside `fstrim.timer`. One scrub
of `/` checks the shared Btrfs filesystem, including home and both snapshot stores.
The timer runs monthly with a randomized delay of up to a week. Check the next
run and the current or last result:

```bash
systemctl list-timers --all btrfs-scrub@-.timer
sudo btrfs scrub status /
```

**You can reboot normally during a scrub.** Systemd interrupts the scan with
`SIGINT`. If status shows an interrupted or canceled scan, use `sudo btrfs scrub resume /`
to continue from saved progress. The timer starts a new scan next month, not an
immediate retry. For an extra check when none is running, use **Scrub → Start**
in Btrfs Assistant or `sudo btrfs scrub start /`.

Scrub can repair corruption only when a good replica exists. On this single-drive
layout, metadata is duplicated but ordinary file data is not. If scrub reports
uncorrectable errors or device error counters increase, verify your backups and
investigate the drive. Routine balance, defragmentation and quotas are unnecessary.

### Installation baseline

After signing and DNS setup, the installer takes a read-only snapshot of `@`.
Select it by description, not number: `snap-pac` may have created an earlier snapshot.

- `Arch Linux - Initial installation` — fresh install
- `Arch Linux - Reinstallation` — rescue reinstall

This is a pre-boot baseline, not an external backup. Restoring it reverts packages
and login password hashes, not LUKS credentials. Update an old baseline after restoring it.

### Manage root snapshots

List all root snapshots or just package transaction pairs:

```bash
sudo snapper -c root list
sudo snapper -c root list --type pre-post
```

Use **Snapper numbers**, not Btrfs subvolume IDs. `0` is the current system.
A `single` snapshot stands alone. A `post` row's **Pre #** points to the state
before that transaction. For example, if snapshot 9 lists **Pre # 8**, the
pair is `8..9` and snapshot 8 is the one to restore to undo that transaction.

Before editing `/etc/pacman.conf`, for example, make a named checkpoint:

```bash
sudo snapper -c root create --read-only --print-number --description "Before editing pacman.conf"
```

After editing, substitute the printed number for `NUMBER`. These checks show
the changed paths and the contents of the change without reverting anything.

```bash
sudo snapper -c root status NUMBER..0
sudo snapper -c root diff NUMBER..0 /etc/pacman.conf
```

To revert **only that file** after reviewing the diff, run
`sudo snapper -c root undochange NUMBER..0 /etc/pacman.conf`. This discards all
later edits to that file. For boot configuration changes, also rebuild and verify
the UKI as shown below.

**Review snapshots periodically**, particularly after large upgrades. Keep the
installation baseline if present, and recent known-good checkpoints. There is no scheduled
cleanup. A `number` label in the Cleanup column does not enable it. A rescue
reinstall erases the entire snapshot history.

Snapshots share unchanged blocks. Older snapshots keep replaced or deleted data
alive, so adding up their apparent sizes is misleading. Delete unneeded snapshots
through Snapper, not `rm`. Choose one command below for a single snapshot or a
matched pair. `--sync` waits for Btrfs to reclaim blocks no longer referenced.

```bash
sudo snapper -c root delete --sync NUMBER
sudo snapper -c root delete --sync PRE POST
```

Roots retained by rescue are separate from Snapper. See [Remove retained roots](#remove-retained-roots).

### Manual home snapshots

Before a large edit or dataset rebuild, save your work and close applications
writing to the files. For DuckDB, finish transactions and close the database
cleanly. Snapshots capture filesystem state, not unsaved application data.

```bash
sudo snapper -c home create --read-only --print-number --description "Before dataset rebuild"
sudo snapper -c home list
```

To recover a file, browse `home` in Btrfs Assistant or copy it under a new name.
Substitute a **home** snapshot number and your actual paths. Compare the recovered
copy before replacing the live file.

```bash
sudo cp -a --no-clobber "/home/.snapshots/NUMBER/snapshot/$USER/Documents/model.xlsx" \
    "$HOME/Documents/model-recovered.xlsx"
```

**Measure space before enabling a schedule.** Check `sudo btrfs filesystem usage /`
before the snapshot and after a representative workload. Rewriting a large DuckDB
file or deleting a movie can leave old blocks pinned until the last referencing
snapshot is gone. To estimate sharing for one snapshot:

```bash
sudo btrfs filesystem du -s /home/.snapshots/NUMBER/snapshot
```

`Total` includes shared data. `Exclusive` estimates unshared extents, not exact
physical bytes recoverable after compression and metadata. Do not sum snapshot
sizes. When you no longer need a checkpoint, delete it and compare free space again:

```bash
sudo snapper -c home delete --sync NUMBER
sudo btrfs filesystem usage /
```

### Optional automatic home snapshots

Only after `sudo snapper list-configs` shows `home` on `/home` and `findmnt -M /home/.snapshots`
shows `@home_snapshots`, run the following **on the installed desktop**. Do not run
`snapper create-config` over the existing mount. This example retains 24 hourly
and two daily points. These are counts, not disk-space limits or guaranteed ages.

```bash
sudo snapper -c home set-config TIMELINE_CREATE=yes TIMELINE_CLEANUP=yes \
    TIMELINE_MIN_AGE=3600 TIMELINE_LIMIT_HOURLY=24 TIMELINE_LIMIT_DAILY=2 \
    TIMELINE_LIMIT_WEEKLY=0 TIMELINE_LIMIT_MONTHLY=0 \
    TIMELINE_LIMIT_QUARTERLY=0 TIMELINE_LIMIT_YEARLY=0
sudo systemctl enable --now snapper-timeline.timer snapper-cleanup.timer
sudo snapper -c home get-config
systemctl list-timers --all snapper-timeline.timer snapper-cleanup.timer
```

The timers are shared. `root` still has timeline and cleanup disabled. Only home
snapshots tagged `timeline` are pruned; the manual checkpoints above are not.
Check `sudo snapper -c home list` after the next hourly run.

To return to manual-only operation without deleting existing snapshots:

```bash
sudo snapper -c home set-config TIMELINE_CREATE=no TIMELINE_CLEANUP=no
```

If no other configuration needs the timers, also run
`sudo systemctl disable --now snapper-timeline.timer snapper-cleanup.timer`.

### Undo a package transaction

For a recent transaction on a bootable system, substitute the matching `PRE` and
`POST` numbers. Review `sudo snapper -c root status PRE..POST` first. Undoing
that pair can overwrite later changes to the same files. If the system won't boot,
[restore the pre snapshot from rescue](#restore-root-from-snapshot) instead.

```bash
sudo snapper -c root undochange PRE..POST
sudo mkinitcpio -P
sudo sbctl verify
```

This reverses file changes, including the pacman database, without resolving
dependencies. Run `sudo systemctl reboot` after a successful rebuild and verification.
Remove a stale `/var/lib/pacman/db.lck` only if no pacman process is running.

## Recovery

Choose **Arch Rescue** in systemd-boot, or request it for the next boot only:

```bash
sudo systemctl reboot --boot-loader-entry=arch-rescue.efi
```

Log in as `root` with the rescue password, or use the custom ISO's live shell
if the ESP or rescue UKI is unavailable. Run `rescue-root` with `/mnt` and
`cryptroot` unused. Choose an action, select the disk and unlock LUKS with
an enrolled FIDO2 key or a valid passphrase/recovery key.

| Menu action | Use when |
| --- | --- |
| [Repair installed system](#repair-installed-system) | Inspect files, chroot or rebuild the UKI. |
| [Restore root from snapshot](#restore-root-from-snapshot) | Replace `@` with a previous snapshot without downloading packages. |
| [Reinstall OS preserving selected state](#reinstall-os-preserving-selected-state) | Install a fresh OS without repartitioning or re-enrolling keys. Requires internet. |

### Repair installed system

Repair mounts `@` read-write at `/mnt` and attempts to mount the ESP and
`@sbctl`. It leaves the system mounted. **Do not rebuild or sign UKIs unless
both mounts are present.** Check from the rescue shell:

```bash
findmnt -R /mnt
arch-chroot /mnt
```

Inside the chroot, use `mount -a` if you need the other subvolumes. To rebuild
and verify the normal UKI:

```bash
mkinitcpio -P
sbctl sign -s /efi/EFI/Linux/arch-linux.efi
sbctl verify
exit
```

Back in the rescue shell, unmount before closing LUKS:

```bash
umount -R /mnt && cryptsetup close cryptroot
```

### Restore root from snapshot

To undo a failed package transaction, select its **pre** snapshot, not the
matching post snapshot. Rescue creates a writable `@new-TIMESTAMP`, rebuilds
and signs its UKI using the ESP and preserved `@sbctl`, then renames the
current root to `@old-TIMESTAMP` and the replacement to `@`.

The source snapshot is kept; sibling subvolumes are not rolled back. A failed
UKI rebuild leaves `@` intact but may overwrite the image on the ESP. Stay in
rescue and try another snapshot or [repair the current root](#repair-installed-system).
If the final rename fails and `@` is missing, restore the retained root before rebooting.

### Reinstall OS preserving selected state

**Reinstallation deletes both root and home snapshots, even when preserving
`@home`.** It recreates all storage marked Recreate in the [subvolume table](#btrfs-subvolumes)
and resets home snapshots to manual only. `@home` is preserved by default;
erasing it requires typing `ERASE` and leaves no copy. The retained root cannot
recover deleted sibling subvolumes.

- Preflight requires `@`, `@home` and the four preserved Btrfs subvolumes, nonempty regular files `@sbctl/keys/db/db.key` and `@sbctl/keys/db/db.pem`, a mountable ESP and at least 16 GiB free on Btrfs.
- The image supplies the package **list** and settings from build time. `pacstrap` downloads packages from the repositories. Check the displayed payload revision before confirming.
- The installer detects FIDO2 from the LUKS header, otherwise uses a passphrase, and refuses a TPM2 enrollment without FIDO2. It leaves the LUKS slots and firmware trust keys intact. Setup Mode is not required.
- The current `@` becomes `@old-reinstall-TIMESTAMP`. Its replacement is created immediately, then each disposable subvolume is recreated in turn.
- Use the original username to reuse an existing home. The installer warns on an ownership mismatch and replaces `~/.bash_profile`.
- The installer signs the new boot files and the existing rescue UKI if present. Reinstall does **not** replace or restore a missing rescue image.

### Interrupted reinstall

For network failures, reconnect and retry. Note the original `@old-reinstall-TIMESTAMP`:
a retry can retire an incomplete root under another name. If an interruption leaves
`@` or `@home` missing, preflight will refuse a retry.

In rescue, start with `/mnt` unmounted. Identify the LUKS partition with `lsblk -f`.
If needed, open it with `cryptsetup open /dev/ROOT_PARTITION cryptroot`, substituting
the actual device. Mount the top level and check the retained root and sibling subvolumes:

```bash
mount -o subvolid=5 /dev/mapper/cryptroot /mnt
btrfs subvolume list -p /mnt
```

**Verify the original root's exact name before proceeding.** Substitute it below.
This sets aside an incomplete `@` rather than deleting it. Stop on any error.

```bash
old=/mnt/@old-reinstall-TIMESTAMP
btrfs subvolume show "$old" &&
    { [ ! -e /mnt/@ ] || mv -T /mnt/@ "/mnt/@incomplete-$(date +%Y%m%d-%H%M%S)"; } &&
    mv -T "$old" /mnt/@
```

Run `umount /mnt && cryptsetup close cryptroot`, then use [Repair installed system](#repair-installed-system)
to rebuild the restored root's UKI before rebooting. This cannot recover erased sibling data.

### Remove retained roots

Only after verifying the new system boots and contains what you expect, mount
the top level on the running desktop with `/mnt` unused:

```bash
sudo mount -o subvolid=5 /dev/mapper/cryptroot /mnt
sudo btrfs subvolume list -p /mnt
```

Delete **only the verified old root**. Replace the example name with the exact
`@old-TIMESTAMP`, `@old-reinstall-TIMESTAMP` or `@incomplete-TIMESTAMP` name:

```bash
sudo btrfs subvolume delete /mnt/@old-TIMESTAMP
sudo umount /mnt
```

## Maintenance

Desktop updates and [ISO builds](#build) do not refresh the installed rescue UKI.
Rebuild the ISO after installer changes or before a fresh install. Boot-test
replacement USBs before relying on them.

### Refresh the installed rescue image

Use this after rescue fixes, relevant kernel or firmware updates, or changes to
the embedded reinstall package lists and settings. Work from the repository root
on the installed desktop. Keep a tested recovery USB: **Snapper cannot restore the ESP.**

1. Check the mounts and free space. `/efi` must be the ESP and `/var/lib/sbctl`
   must be `@sbctl`. Leave room on the ESP for a second rescue image while staging.

   ```bash
   findmnt -M /efi
   findmnt -M /var/lib/sbctl
   df -h /efi
   ```

2. Build from the desired checkout with internet access. The builder installs
   dependencies, asks for the rescue root password and uses mkosi to package
   `linux-lts`, rescue tools and the current reinstall payload. Reuse the old
   password or choose a new one; desktop and LUKS credentials are unaffected.
   This step writes `artifacts/arch-rescue.efi`, not the installed image.

   ```bash
   sudo ./rescue-uki/build.sh
   ```

3. Sign the unsigned artifact with this machine's existing keys. Stage it outside
   the boot menu directory so the current rescue image remains available.

   ```bash
   sudo sbctl sign -o /efi/arch-rescue-next.efi artifacts/arch-rescue.efi
   sudo sbctl verify /efi/arch-rescue-next.efi
   ```

4. **Only after verification reports the staged image is signed**, replace the
   installed rescue UKI. Confirm both UKIs are signed and `Arch Rescue` is listed.

   ```bash
   sudo mv -fT /efi/arch-rescue-next.efi /efi/EFI/Linux/arch-rescue.efi
   sudo sbctl verify
   sudo bootctl --no-pager list
   ```

The filename stays the same. No new firmware entry, key enrollment or desktop
UKI rebuild is needed. [Boot Arch Rescue once](#recovery), log in with the
build password, check `uname -r`, `/usr/lib/os-release` and networking, then use
**Repair installed system** to test unlocking and mounting. Follow the printed
cleanup instructions. No restore or reinstall is needed.

## Repository layout

| Path | Purpose |
| --- | --- |
| `install.bash` | Fresh installation, disk setup and key enrollment |
| `installer-common.bash` | Shared Btrfs layout, provisioning, signing and baseline snapshots |
| `ui.bash` | Shared terminal interface |
| `iso/build.sh` | Custom ISO builder |
| `iso/airootfs/usr/local/bin/` | `install-arch` and `rescue-root` |
| `rescue-uki/` | Standalone mkosi rescue image and builder |
| `packages/`, `settings/` | Target package manifests and configuration overlays |

The reinstall payload lives at `/root/arch-new-install` on the ISO and
`/usr/local/share/arch-new-install` inside the rescue UKI.
