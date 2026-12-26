#!/bin/bash
set -euo pipefail

# Give a built image its own root filesystem UUID and GPT GUIDs, then reinstall
# GRUB so BIOS, UEFI, fstab and the kernel command line all agree on them.
#
# The Debian generic-cloud base ships one fixed root UUID and fixed partition
# GUIDs, so every ZeroPoint build (and any other disk made from that base) would
# otherwise be indistinguishable to GRUB, the kernel and fstab when two are
# attached. The UUID can only be changed offline, which pimod does not offer,
# so this runs on the finished image. Run as root.

IMG="${1:?usage: finalize-image.sh IMAGE}"
ROOT_TYPE="4f68bce3-e8cd-4db1-96e7-fbcaf984b709"
ESP_TYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: finalize-image.sh must run as root" >&2
    exit 1
fi

new_uuid() { cat /proc/sys/kernel/random/uuid; }

LOOP=$(losetup -P -f --show "$IMG")
MNT=$(mktemp -d)
cleanup() {
    for path in run sys proc dev boot/efi ""; do
        if mountpoint -q "$MNT/$path"; then umount "$MNT/$path"; fi
    done
    losetup -d "$LOOP"
    rmdir "$MNT"
}
trap cleanup EXIT

part_nr() {
    partx -g -o NR,TYPE "$LOOP" | awk -v t="$1" 'tolower($2) == t { print $1; exit }'
}
part_uuid() { partx -g -o UUID -n "$1" "$LOOP" | tr 'A-Z' 'a-z'; }

ROOT_NR=$(part_nr "$ROOT_TYPE")
ESP_NR=$(part_nr "$ESP_TYPE")
if [ -z "$ROOT_NR" ] || [ -z "$ESP_NR" ]; then
    echo "ERROR: could not find the root and EFI partitions in $IMG" >&2
    exit 1
fi
ROOT_DEV="${LOOP}p${ROOT_NR}"
ESP_DEV="${LOOP}p${ESP_NR}"
for _ in $(seq 20); do [ -b "$ROOT_DEV" ] && [ -b "$ESP_DEV" ] && break; sleep 0.5; done

OLD_FS_UUID=$(blkid -p -s UUID -o value "$ROOT_DEV")
OLD_ESP_PARTUUID=$(part_uuid "$ESP_NR")

# tune2fs refuses to change a UUID until the filesystem has been checked.
e2fsck -fp "$ROOT_DEV" || [ $? -le 1 ]
NEW_FS_UUID=$(new_uuid)
tune2fs -U "$NEW_FS_UUID" "$ROOT_DEV"

sfdisk --quiet --disk-id "$LOOP" "$(new_uuid)"
for nr in $(partx -g -o NR "$LOOP"); do
    sfdisk --quiet --part-uuid "$LOOP" "$nr" "$(new_uuid)"
done
partx -u "$LOOP" || true
NEW_ESP_PARTUUID=$(part_uuid "$ESP_NR")

mount "$ROOT_DEV" "$MNT"
mount "$ESP_DEV" "$MNT/boot/efi"
for path in dev proc sys run; do mount --bind "/$path" "$MNT/$path"; done

sed -i -e "s/$OLD_FS_UUID/$NEW_FS_UUID/g" -e "s/$OLD_ESP_PARTUUID/$NEW_ESP_PARTUUID/gI" "$MNT/etc/fstab"

chroot "$MNT" grub-install --target=i386-pc "$LOOP"
chroot "$MNT" grub-install --target=x86_64-efi --no-nvram --uefi-secure-boot --force-extra-removable
chroot "$MNT" update-grub
# grub-mkconfig falls back to a /dev path when /dev/disk/by-uuid is missing.
sed -Ei "/^[[:space:]]*linux[[:space:]]/ s#root=[^ ]+#root=UUID=${NEW_FS_UUID}#" "$MNT/boot/grub/grub.cfg"

STALE=$(grep -rlis -e "$OLD_FS_UUID" -e "$OLD_ESP_PARTUUID" \
    "$MNT/etc/fstab" "$MNT/boot/grub/grub.cfg" "$MNT/boot/grub/i386-pc/load.cfg" \
    "$MNT/boot/efi/EFI" || true)
if [ -n "$STALE" ]; then
    echo "ERROR: old identity still referenced in:" >&2
    echo "$STALE" >&2
    exit 1
fi

echo "root filesystem UUID: $OLD_FS_UUID -> $NEW_FS_UUID"
echo "EFI partition PARTUUID: $OLD_ESP_PARTUUID -> $NEW_ESP_PARTUUID"
