#!/usr/bin/env bash

clear
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS_DIR="$SCRIPT_DIR/settings"
RESCUE_UKI_SOURCE="$SCRIPT_DIR/artifacts/arch-rescue.efi"

# shellcheck source=installer-common.bash
# shellcheck disable=SC1091
source "$SCRIPT_DIR/installer-common.bash"
# shellcheck source=ui.bash
# shellcheck disable=SC1091
source "$SCRIPT_DIR/ui.bash"

if [[ ${EUID:-0} -ne 0 ]]; then
    show_error "This script must be run as root."
    exit 1
fi

if [[ ! -d /sys/firmware/efi/efivars ]]; then
    show_error "This installer requires UEFI boot mode. Legacy BIOS is not supported."
    exit 1
fi

if findmnt -rn /mnt >/dev/null 2>&1; then
    show_error "/mnt is already mounted. Unmount it before running the installer."
    exit 1
fi

if [[ -e /dev/mapper/cryptroot ]]; then
    show_error "An installer mapper already exists. Close cryptroot before running."
    exit 1
fi

ensure_network() {
    if have_network; then
        show_info "Internet connection OK"
        return 0
    fi

    rfkill unblock wifi 2>/dev/null || true
    systemctl start iwd.service 2>/dev/null || true
    show_warn "No internet connection detected. The installer needs internet to download packages."
    show_wifi_instructions install-arch
    echo "Alternatively, plug in an ethernet cable and run install-arch again."
    exit 1
}

ensure_network

if timedatectl set-ntp true &>/dev/null; then
    show_info "NTP synchronization enabled"
else
    show_warn "Could not enable NTP with timedatectl; continuing. Fix the clock manually if pacman reports signature errors."
fi

sed -Ei 's/^#?(ParallelDownloads).*/\1 = 10/' /etc/pacman.conf
show_info "Refreshing pacman databases and archlinux-keyring"
pacman -Sy --needed --noconfirm archlinux-keyring

cleanup() {
    local line=$1
    local command=$2
    local status=$3

    show_error "Installation failed at line $line (exit $status): $command"
    umount -R /mnt 2>/dev/null || true
    cryptsetup close cryptroot 2>/dev/null || true
    exit "$status"
}
trap 'cleanup "$LINENO" "$BASH_COMMAND" "$?"' ERR
trap 'cleanup "$LINENO" "interrupted" 130' INT TERM

validate_disk_target() {
    local device_path=$1
    local device_type mountpoints

    if [[ ! -b "$device_path" ]]; then
        show_error "$device_path is not a block device"
        return 1
    fi

    if ! device_type=$(lsblk --nodeps --noheadings --output TYPE "$device_path"); then
        show_error "Could not determine device type for $device_path"
        return 1
    fi

    if [[ "$device_type" != "disk" ]]; then
        show_error "$device_path is not a disk"
        return 1
    fi

    if ! mountpoints=$(lsblk --noheadings --output MOUNTPOINTS "$device_path"); then
        show_error "Could not inspect mount points on $device_path"
        return 1
    fi

    if [[ "$mountpoints" =~ [^[:space:]] ]]; then
        show_error "$device_path or one of its partitions is mounted"
        return 1
    fi
}

preflight_validate_rescue_uki() {
    if [[ ! -f "$RESCUE_UKI_SOURCE" ]]; then
        show_error "Missing rescue UKI artifact: $RESCUE_UKI_SOURCE"
        show_error "Build the installer ISO with ./iso/build.sh so artifacts/arch-rescue.efi is included."
        exit 1
    fi
}

# Device option ROMs are checked against the Secure Boot database and are
# normally signed by Microsoft, so a machine that carries one must keep
# Microsoft's keys. Drivers stored in the firmware itself (FvVol paths) are
# not checked against it. Passes only when this boot's TPM event log decodes
# and every pre-boot driver in it came from the firmware; otherwise prints
# the reason and fails. The log only covers the hardware attached during
# this boot.
firmware_has_no_option_roms() {
    local log=${1:-/sys/kernel/security/tpm0/binary_bios_measurements} decoded

    if [[ ! -r "$log" ]]; then
        echo "the firmware TPM event log is not available"
        return 1
    fi
    if ! decoded=$(tpm2_eventlog "$log" 2>/dev/null); then
        echo "the firmware TPM event log could not be decoded"
        return 1
    fi
    awk '
        function close_event() {
            if (driver && path !~ /^["\047]?FvVol\(/) {
                foreign++
                if (first == "") first = (path == "" ? "origin not recorded" : path)
            }
            driver = 0; path = ""
        }
        /^- EventNum:/ { close_event(); events++ }
        /EventType: EV_EFI_(BOOT|RUNTIME)_SERVICES_DRIVER/ { driver = 1 }
        /^ +DevicePath:/ { path = $0; sub(/^ +DevicePath: */, "", path) }
        END {
            close_event()
            if (events == 0) {
                print "the firmware TPM event log could not be decoded"
                exit 1
            }
            if (foreign > 0) {
                printf "%d pre-boot driver(s) could not be traced to the firmware itself and may be device option ROMs (first: %s)\n", foreign, first
                exit 1
            }
        }
    ' <<<"$decoded"
}

require_secure_boot_setup_mode() {
    local var=/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c
    local setup_mode
    if ! setup_mode=$(od -An -t u1 -j4 -N1 "$var" | tr -d ' ') || [[ "$setup_mode" != 1 ]]; then
        show_error "Cannot confirm Secure Boot Setup Mode. Check the firmware Secure Boot settings."
        exit 1
    fi
}

# Setup Mode can leave KEK and db present but immutable in efivarfs. Only
# unlock those exact variables, and restore their flags even if sbctl fails.
enroll_secure_boot_keys() (
    trap - ERR  # The parent handles installation cleanup if this subshell fails.
    local var attrs
    local -a relock=()

    require_secure_boot_setup_mode
    trap 'for var in "${relock[@]}"; do
        chattr +i "$var" || show_warn "Could not restore the immutable flag on $var"
    done' EXIT

    for var in /sys/firmware/efi/efivars/KEK-8be4df61-93ca-11d2-aa0d-00e098032b8c \
               /sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f; do
        [[ -e "$var" ]] || continue
        attrs=$(lsattr -d "$var")
        if [[ "${attrs%% *}" == *i* ]]; then
            show_info "Temporarily clearing the immutable flag on ${var##*/}"
            relock+=("$var")
            chattr -i "$var"
        fi
    done

    target_chroot sbctl enroll-keys "$@"
)

# Fresh-install-only steps: rescue UKI copy, LUKS token enrollment, and
# Secure Boot key creation/enrollment. Rescue reinstall keeps the rescue UKI,
# tokens, and keys that already exist.
enroll_unlock_and_secure_boot() {
    install -D -m 0644 "$RESCUE_UKI_SOURCE" "/mnt$RESCUE_UKI_TARGET"

    if [[ "$unlock_method" == fido2 ]]; then
        show_section "LUKS Token Enrollment"
        show_action "Action required: insert FIDO2 key" \
            "Insert your FIDO2 key now." \
            "Press Enter when the key is ready."
        read -r
        show_action "Action required: LUKS passphrase" \
            "When asked for the existing LUKS passphrase," \
            "enter the password for $username." \
            "The password slot remains available as a fallback." \
            "Remove it after enrolling and testing a backup FIDO2 key."
        target_chroot systemd-cryptenroll "$root_part" \
            --fido2-device=auto \
            --fido2-with-client-pin=yes \
            --fido2-credential-algorithm=eddsa
        show_success "FIDO2 + PIN enrolled for LUKS unlock; passphrase fallback retained."
    fi

    show_section "Secure Boot Enrollment"
    target_chroot sbctl create-keys
    if [[ "$secure_boot_keys" == own ]]; then
        # sbctl's own option ROM check also counts drivers stored in the
        # firmware, so it refuses even after firmware_has_no_option_roms
        # passed; the flag skips only that check.
        enroll_secure_boot_keys --yes-this-might-brick-my-machine
    else
        enroll_secure_boot_keys -m
    fi
    install_and_sign_boot_manager

    finalize_target_dns
}

show_header "Arch Linux Installer" "LUKS · Btrfs · UKI · systemd-boot"

loadkeys "$kblayout" || show_warn "Could not load keymap $kblayout (no console access?); continuing"

show_section "LUKS Unlock"
unlock_method_label=$(gum choose --header "Select mandatory LUKS unlock method:" "FIDO2 + PIN" "Passphrase only")
case "$unlock_method_label" in
    "FIDO2 + PIN") unlock_method=fido2 ;;
    "Passphrase only") unlock_method=passphrase ;;
esac

show_section "Secure Boot"
require_secure_boot_setup_mode
show_info "Secure Boot setup is mandatory and firmware Setup Mode is enabled"
if option_rom_reason=$(firmware_has_no_option_roms); then
    show_info "Checked the firmware boot log: this machine can start with only your private Secure Boot keys"
    show_note "Which Secure Boot keys should this machine trust?" \
        "Your private keys only (stricter)" \
        "Only this system and its rescue image can start. Windows, other" \
        "Linux systems and most bootable USB sticks are refused until you" \
        "turn Secure Boot off in firmware setup." \
        "" \
        "Your private keys and Microsoft's" \
        "Those can start too, because Microsoft has signed them."
    secure_boot_keys_label=$(gum choose --header "Select Secure Boot keys to enroll:" "Your private keys only" "Your private keys and Microsoft's")
else
    show_action "Microsoft Secure Boot keys required" \
        "This machine cannot be confirmed to start with only your private" \
        "keys:" \
        "$option_rom_reason." \
        "" \
        "Microsoft's keys will be enrolled alongside your private keys." \
        "Enrolling only your private keys could leave the machine unable to" \
        "start."
    secure_boot_keys_label="Your private keys and Microsoft's"
fi
case "$secure_boot_keys_label" in
    "Your private keys only") secure_boot_keys=own ;;
    "Your private keys and Microsoft's") secure_boot_keys=microsoft ;;
esac
show_info "Kernel lockdown integrity mode is mandatory"

prompt_system_settings

show_section "Target Disk"
devices=$(lsblk --nodeps --paths --list --noheadings --sort=size --output=name,size,type,model | awk '$3 == "disk"')
if [[ -z "$devices" ]]; then
    show_error "No target disks found"
    exit 1
fi
while true; do
    target_disk=$(printf '%s\n' "$devices" | gum choose --header "Select disk to fully erase and install Arch onto:" | awk '{print $1}')
    if validate_disk_target "$target_disk"; then
        break
    fi
done

collect_selected_packages
preflight_validate_packages
preflight_validate_rescue_uki

wipe_mode=none
if gum confirm "Discard all blocks on $target_disk with blkdiscard before partitioning? This is destructive but not guaranteed secure erasure."; then
    wipe_mode=discard
fi

show_section "Installation Summary"
ui_box "$UI_BLUE" "" \
    "Target disk:     $target_disk" \
    "Block discard:   $wipe_mode" \
    "Unlock method:   $unlock_method_label" \
    "Secure Boot:     $secure_boot_keys_label" \
    "Bluetooth off:   $disable_bluetooth" \
    "Thunderbolt off: $disable_thunderbolt" \
    "Hostname:        $hostname" \
    "Timezone:        $timezone" \
    "Username:        $username"

show_danger "Destructive operation" \
    "All data on $target_disk will be destroyed."
if ! gum confirm "Erase $target_disk and begin installation?"; then
    show_info "Installation cancelled"
    exit 0
fi

if gum confirm "Review/delete existing EFI firmware boot entries before install?"; then
    manage_efi_boot_entries
fi

show_section "Disk Setup"
if [[ "$wipe_mode" == "discard" ]]; then
    show_info "Discarding all blocks on $target_disk"
    blkdiscard -f "$target_disk"
fi

show_info "Creating declarative full-disk GPT layout with sfdisk"
sfdisk --wipe always --wipe-partitions always "$target_disk" <<'EOF'
label: gpt
size=2GiB, type=uefi, name=ESP
type=linux, name=ROOT
EOF
partprobe "$target_disk"
udevadm settle

efi_part=$(partition_path "$target_disk" 1)
root_part=$(partition_path "$target_disk" 2)

show_info "Formatting ESP $efi_part"
mkfs.fat -F 32 -n EFI "$efi_part"

show_info "Encrypting root partition $root_part"
printf '%s' "$userpass" | cryptsetup -q -c aes-xts-plain64 -s 512 -h sha512 luksFormat "$root_part" -d -
printf '%s' "$userpass" | cryptsetup open "$root_part" cryptroot -d -
root_device=/dev/mapper/cryptroot

mkfs.btrfs -f -L linux "$root_device"

show_info "Mounting target filesystems"
mount "$root_device" /mnt
while read -r subvolume; do
    btrfs subvolume create "/mnt/$subvolume"
done < <(layout_subvolumes recreate keep ask)
umount /mnt

mount_target_layout

install_target_system
enroll_unlock_and_secure_boot
unset userpass userpass2

show_section "Finalizing Installation"
create_install_snapshot "Arch Linux - Initial installation"
if ! umount -R /mnt; then
    show_error "Failed to unmount /mnt cleanly. Close open files on it, then run: umount -R /mnt"
fi
if ! cryptsetup close cryptroot; then
    show_error "Failed to close cryptroot. Close it manually before rebooting: cryptsetup close cryptroot"
fi

show_done "Installation complete" \
    "Reboot into firmware and enable Secure Boot:" \
    "systemctl reboot --firmware-setup"
