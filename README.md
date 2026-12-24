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
| [Undo a package transaction](#undo-a-package-transaction) | Running desktop: `snapper` |
| [Repair, restore or reinstall](#recovery) | Arch Rescue or custom ISO: `rescue-root` |
| [Refresh the installed rescue image](#maintenance) | Running desktop: `sudo ./rescue-uki/build.sh` |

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

Only `@` is rolled back by Snapper. It includes `/var/lib/pacman` and
`/etc/shadow`. The last column applies to **rescue reinstall**, not snapshot
restoration. **Recreate** deletes the previous contents, including child subvolumes.

| Subvolume | Mount | Extra mount options | Reinstall |
| --- | --- | --- | --- |
| `@` | `/` | — | Retire and recreate |
| `@snapshots` | `/.snapshots` | `nodev,nosuid,noexec` | Recreate |
| `@home` | `/home` | `nodev,nosuid` | Prompt |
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
| `@sbctl` | `/var/lib/sbctl` | `nodev,nosuid,noexec` | Preserve |
| `@iwd` | `/var/lib/iwd` | `nodev,nosuid,noexec` | Preserve |
| `@tailscale` | `/var/lib/tailscale` | `nodev,nosuid,noexec` | Preserve |
| `@netbird` | `/var/lib/netbird` | `nodev,nosuid,noexec` | Preserve |
| `@srv` | `/srv` | `nodev,nosuid` | Recreate |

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

On TTY1, `~/.bash_profile` starts Niri instead of sourcing `~/.bashrc`. Niri starts
Noctalia and Udiskie. Use `Mod+Shift+Return` for Foot, `Mod+Shift+I` for Impala
and `Mod+Shift+/` for shortcuts. Umbriel is also installed.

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

## Snapshots and rollback

### Installation baseline

After signing and DNS setup, the installer takes a read-only snapshot of `@`.
Select it by description, not number: `snap-pac` may have created an earlier snapshot.

- `Arch Linux - Initial installation` — fresh install
- `Arch Linux - Reinstallation` — rescue reinstall

This is a pre-boot baseline, not an external backup. Restoring it reverts packages
and login password hashes, not LUKS credentials. Update an old baseline after restoring it.

### Manage snapshots

`snap-pac` creates pre/post pairs for package transactions. Timeline snapshots
and scheduled cleanup are disabled. Snapshots remain until manually deleted
or until reinstall recreates `@snapshots`.

```bash
sudo snapper -c root list
sudo snapper -c root list --type pre-post
```

To delete a single snapshot or a pair, substitute numbers from the list:

```bash
sudo snapper -c root delete NUMBER
sudo snapper -c root delete PRE POST
```

### Undo a package transaction

For a recent transaction on a bootable system, review the changes first.
Replace `PRE` and `POST` with the matching snapshot numbers.

```bash
sudo snapper -c root status PRE..POST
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

**Reinstallation deletes all existing Snapper snapshots and every storage area
marked Recreate in the [subvolume table](#btrfs-subvolumes).** `@home` is
preserved by default; erasing it requires typing `ERASE` and leaves no copy.
The retained root cannot recover deleted sibling subvolumes.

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

Update the desktop with `sudo pacman -Syu`. [Rebuild the ISO](#build) after
installer changes or before a new install. Neither replaces the rescue UKI on the ESP.

To refresh **only the installed rescue UKI**, run from the desired checkout
on the installed desktop with `/efi` and `/var/lib/sbctl` mounted:

```bash
sudo ./rescue-uki/build.sh
sudo sbctl sign -o /efi/EFI/Linux/arch-rescue.efi artifacts/arch-rescue.efi
sudo sbctl verify
sudo bootctl list
```

Keep a tested recovery USB. Boot [Arch Rescue](#recovery) with the new password,
check `uname -r`, `/usr/lib/os-release` and networking, then use **Repair installed system**
to test unlocking and mounting. Follow the printed cleanup instructions. Boot-test
replacement USBs the same way; no restore or reinstall is needed.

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
