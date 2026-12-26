#!/bin/bash
set -e
source "${ZEROPOINT_COMMON:-/usr/local/bin/zeropoint-common.sh}"

SYSFS_ROOT="${SYSFS_ROOT:-/sys}"

check_initialized

_log_notice "Starting Root Filesystem Expansion"

ROOT_DEV=$(readlink -f "$(findmnt -n -o SOURCE /)")
ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)
ROOT_PART=$(basename "$ROOT_DEV")
PART_SYSFS="$SYSFS_ROOT/class/block/$ROOT_PART"

if [ -z "$ROOT_PART" ] || [ ! -r "$PART_SYSFS/partition" ]; then
    _log_err "ERROR: Root device $ROOT_DEV is not a partition"
    mark "root-device-detection-failed"
    exit 1
fi

if [ "$ROOT_FSTYPE" != "ext4" ]; then
    _log_err "ERROR: Root filesystem is $ROOT_FSTYPE, expected ext4"
    mark "unsupported-root-filesystem"
    exit 1
fi

# Resolve the parent disk through sysfs so sdX1, nvme0n1p1 and mmcblk0p1 all work.
DEVICE="/dev/$(basename "$(readlink -f "$PART_SYSFS/..")")"
PARTITION=$(cat "$PART_SYSFS/partition")

_log_notice "Detected root device: $ROOT_DEV"
_log_notice "Device: $DEVICE, Partition: $PARTITION"
mark "device-detected"

udevadm settle --timeout=60 || true

_log_notice "Attempting to expand partition $PARTITION on device $DEVICE..."
if GROWPART_OUT=$(growpart "$DEVICE" "$PARTITION" 2>&1); then
    _log_notice "$GROWPART_OUT"
    mark "partition-expanded"
elif grep -q '^NOCHANGE' <<<"$GROWPART_OUT"; then
    _log_notice "Partition already uses the full device"
else
    _log_err "ERROR: growpart failed: $GROWPART_OUT"
    mark "partition-expansion-failed"
    exit 1
fi

udevadm settle --timeout=60 || true

# Always grow the filesystem: an earlier boot may have grown the partition and
# then failed before resize2fs, and resize2fs is a no-op when already full.
_log_notice "Expanding filesystem on $ROOT_DEV"
if ! resize2fs "$ROOT_DEV"; then
    _log_err "ERROR: Failed to expand filesystem"
    mark "filesystem-expansion-failed"
    exit 1
fi

NEW_SIZE=$(df -h / | awk 'NR==2 {print $2}')
_log_notice "Root filesystem size: $NEW_SIZE"
mark "filesystem-expanded"

mark_done
_log_notice "Root Filesystem Expansion Complete"
