#!/bin/sh

PARTIAL_LIST="f5d93fc7d 4b1f95c13"
PREFER_MOUNT="/mnt/sdb1"
DONE_FILE="/etc/myinit.done"
LOCK_DIR="/tmp/myinit.lock"

[ -f "$DONE_FILE" ] && exit 0

# A boot-time scan also covers disks attached before hotplug provisioning is enabled.
if [ "$#" -eq 0 ]; then
    block info | cut -d: -f1 | while IFS= read -r device; do
        sh "$0" "$device"
        [ -f "$DONE_FILE" ] && break
    done
    exit 0
fi

name=${1#/dev/}
case "$name" in
    ''|.|..|*[!a-zA-Z0-9._-]*) exit 0 ;;
esac
device="/dev/$name"
uuid=$(block info "$device" | sed -n 's/.*[[:space:]]UUID="\([^"]*\)".*/\1/p' | tr 'A-F' 'a-f')
case "$uuid" in
    ''|*[!a-f0-9-]*) exit 0 ;;
esac
matched=false
for fragment in $PARTIAL_LIST; do
    case "$uuid" in
        *"$fragment"*) matched=true; break ;;
    esac
done
[ "$matched" = true ] || exit 0

# A scan and a block event can report the same device.
mkdir "$LOCK_DIR" 2>/dev/null || exit 0
trap 'rmdir "$LOCK_DIR"' EXIT
trap 'exit 1' HUP INT TERM
[ -f "$DONE_FILE" ] && exit 0

log_msg() {
    logger -t DISK_INIT "$1"
    if [ -n "$setup_dir" ] && [ -d "$setup_dir" ]; then
        printf '%s: %s\n' "$(date)" "$1" >> "$setup_dir/boot.log"
    fi
}

mountpoint_in_use() {
    awk -v path="$1" '$2 == path { found = 1; exit } END { exit !found }' /proc/mounts
}

setup_dir=
mount_path=$(awk -v device="$device" '$1 == device { print $2; exit }' /proc/mounts)
if [ -n "$mount_path" ]; then
    final_path=$(printf '%b' "$mount_path")
else
    final_path=$PREFER_MOUNT
    if mountpoint_in_use "$final_path"; then
        final_path="/mnt/disk-$(printf '%.8s' "$uuid")"
    fi
    if mountpoint_in_use "$final_path" || ! mkdir -p "$final_path" || ! mount -t ext4 "$device" "$final_path"; then
        log_msg "Failed to mount $device at $final_path."
        exit 1
    fi
fi

setup_dir="$final_path/setup"
if [ ! -f "$setup_dir/setup.sh" ]; then
    log_msg "Setup script not found on $device."
    exit 1
fi

log_msg "Running setup script from $device."
if ! (cd "$setup_dir" && sh ./setup.sh "$final_path") >> "$setup_dir/setup_output.log" 2>&1; then
    log_msg "Setup failed on $device. It will be retried on the next block event or reboot."
    exit 1
fi
if ! touch "$DONE_FILE"; then
    log_msg "Setup succeeded, but the completion marker could not be written."
    exit 1
fi
log_msg "Setup completed on $device."
