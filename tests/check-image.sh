#!/bin/bash
set -euo pipefail

# Read-only checks of a finished image's boot identity, mounts and first-boot
# expansion setup. Run as root: tests/check-image.sh images/Amd64-Debian.img

IMG="${1:?usage: check-image.sh IMAGE}"
DEBIAN_CLOUD_ROOT_UUID="4011113a-94a4-4ffd-b133-357cb522b25c"
ROOT_TYPE="4f68bce3-e8cd-4db1-96e7-fbcaf984b709"
ESP_TYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

for tool in losetup partx sfdisk blkid e2fsck fsck.vfat; do
    if ! command -v "$tool" >/dev/null; then
        echo "ERROR: $tool is required (install util-linux, e2fsprogs, dosfstools)" >&2
        exit 2
    fi
done

LOOP=$(losetup -r -P -f --show "$IMG")
MNT=$(mktemp -d)
cleanup() {
    mountpoint -q "$MNT/boot/efi" && umount "$MNT/boot/efi"
    mountpoint -q "$MNT" && umount "$MNT"
    losetup -d "$LOOP"
    rmdir "$MNT"
}
trap cleanup EXIT

part_nr() { partx -g -o NR,TYPE "$LOOP" | awk -v t="$1" 'tolower($2) == t { print $1; exit }'; }
ROOT_DEV="${LOOP}p$(part_nr "$ROOT_TYPE")"
ESP_NR=$(part_nr "$ESP_TYPE")
ESP_DEV="${LOOP}p${ESP_NR}"
for _ in $(seq 20); do [ -b "$ROOT_DEV" ] && [ -b "$ESP_DEV" ] && break; sleep 0.5; done

check "GPT verifies cleanly" "sfdisk --verify '$LOOP' >/dev/null 2>&1"
check "root ext4 passes e2fsck -fn" "e2fsck -fn '$ROOT_DEV' >/dev/null 2>&1"
check "EFI vfat passes fsck.vfat -n" "fsck.vfat -n '$ESP_DEV' >/dev/null 2>&1"

FS_UUID=$(blkid -p -s UUID -o value "$ROOT_DEV")
ESP_PARTUUID=$(partx -g -o UUID -n "$ESP_NR" "$LOOP" | tr 'A-Z' 'a-z')
check "root UUID is not the shared Debian cloud UUID" "[ '$FS_UUID' != '$DEBIAN_CLOUD_ROOT_UUID' ]"

mount -o ro,noload "$ROOT_DEV" "$MNT"
mount -o ro "$ESP_DEV" "$MNT/boot/efi"
R="$MNT"

ROOT_LINE=$(awk '$2 == "/"' "$R/etc/fstab")
check "fstab root is UUID=$FS_UUID" "[ \"\$(awk '{print \$1}' <<<\"$ROOT_LINE\")\" = 'UUID=$FS_UUID' ]"
check "fstab root has no x-systemd.growfs" "! grep -q 'x-systemd.growfs' <<<\"$ROOT_LINE\""
check "fstab root has no discard" "! grep -qw 'discard' <<<\"$ROOT_LINE\""
check "fstab /boot/efi uses the EFI PARTUUID" "grep -qi 'PARTUUID=$ESP_PARTUUID[[:space:]]\+/boot/efi' '$R/etc/fstab'"

LINUX_LINES=$(grep -E '^[[:space:]]*linux[[:space:]]' "$R/boot/grub/grub.cfg")
check "every grub.cfg kernel line boots root=UUID=$FS_UUID" "! grep -v 'root=UUID=$FS_UUID ' <<<\"$LINUX_LINES\" | grep -q ."
check "grub.cfg kernel lines have serial and local consoles" "! grep -v 'console=ttyS0,115200n8 console=tty0' <<<\"$LINUX_LINES\" | grep -q ."
check "grub.cfg searches for the root by its UUID" "grep -q -- '--fs-uuid --set=root $FS_UUID' '$R/boot/grub/grub.cfg'"
check "UEFI GRUB stub searches for the root UUID" "grep -q 'search.fs_uuid $FS_UUID' '$R/boot/efi/EFI/debian/grub.cfg'"
check "BIOS GRUB core is installed" "[ -s '$R/boot/grub/i386-pc/core.img' ] && [ -s '$R/boot/grub/i386-pc/boot.img' ]"
# grub-install omits load.cfg when /boot/grub is on the install disk (prefix is
# relative to the boot drive); when present it must name this root.
check "BIOS GRUB load.cfg, if present, searches for the root UUID" "[ ! -e '$R/boot/grub/i386-pc/load.cfg' ] || grep -q 'search.fs_uuid $FS_UUID' '$R/boot/grub/i386-pc/load.cfg'"
check "removable-media UEFI loader present" "[ -s '$R/boot/efi/EFI/BOOT/BOOTX64.EFI' ]"
check "no file references the Debian cloud root UUID" "! grep -rqs '$DEBIAN_CLOUD_ROOT_UUID' '$R/etc/fstab' '$R/boot/grub/grub.cfg' '$R/boot/grub/i386-pc/load.cfg' '$R/boot/efi/EFI'"

UNIT="$R/etc/systemd/system/zeropoint-resize-rootfs.service"
check "resize unit is enabled" "[ -L '$R/etc/systemd/system/multi-user.target.wants/zeropoint-resize-rootfs.service' ]"
check "resize unit runs after root remount and udev" "grep -q '^After=.*systemd-remount-fs.service.*systemd-udevd.service.*systemd-udev-trigger.service' '$UNIT'"
check "resize unit finishes before local-fs.target" "grep -q '^Before=local-fs.target' '$UNIT'"
check "agent does not depend on a storage setup service" "! grep -q 'setup-storage' '$R/etc/systemd/system/zeropoint-agent.service'"
for svc in setup-storage configure-apt-storage setup-nvidia-drivers setup-nvidia-post-reboot boot-complete; do
    check "zeropoint-$svc is not installed" "[ ! -e '$R/etc/systemd/system/zeropoint-$svc.service' ] && [ ! -e '$R/usr/local/bin/zeropoint-$svc.sh' ]"
done
check "no NVIDIA apt source or driver package" "[ ! -e '$R/etc/apt/sources.list.d/nvidia-container-toolkit.list' ] && ! grep -q '^Package: nvidia-' '$R/var/lib/dpkg/status'"
check "no systemd-growfs instance is enabled" "! ls '$R'/etc/systemd/system/*.wants/systemd-growfs@* >/dev/null 2>&1"
check "growpart and resize2fs are installed" "[ -x '$R/usr/bin/growpart' ] && [ -x '$R/usr/sbin/resize2fs' ]"
check "agent service is enabled" "[ -L '$R/etc/systemd/system/multi-user.target.wants/zeropoint-agent.service' ]"

for timer in apt-daily.timer apt-daily-upgrade.timer; do
    check "$timer is masked" "[ \"\$(readlink '$R/etc/systemd/system/$timer')\" = /dev/null ]"
    check "$timer is not wanted by timers.target" "[ ! -e '$R/etc/systemd/system/timers.target.wants/$timer' ]"
    check "$timer has no persistent stamp" "[ ! -e '$R/var/lib/systemd/timers/stamp-$timer' ]"
done
check "explicit package tools remain installed" "[ -x '$R/usr/bin/apt-get' ] && [ -x '$R/usr/bin/dpkg' ] && [ -x '$R/usr/sbin/update-initramfs' ] && [ -x '$R/usr/sbin/grub-mkconfig' ]"
check "apt-daily services are not masked" "[ ! -L '$R/etc/systemd/system/apt-daily.service' ] && [ ! -L '$R/etc/systemd/system/apt-daily-upgrade.service' ]"

if [ "$FAILURES" -ne 0 ]; then
    echo "$FAILURES image check(s) failed" >&2
    exit 1
fi
echo "All image checks passed"
