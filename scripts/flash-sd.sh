#!/usr/bin/env bash
# Flash Raspberry Pi OS Lite (64-bit) to an SD card on macOS and seed
# cloud-init with a hostname, the `pi` user and your SSH public key.
#
# Usage: scripts/flash-sd.sh <hostname> <disk>     e.g. scripts/flash-sd.sh pi1 disk4
#        (find the disk with: diskutil list external)
set -euo pipefail

HOST="${1:?usage: $0 <hostname> <disk>}"
DISK="${2:?usage: $0 <hostname> <disk>}"
DISK="${DISK#/dev/}"
# shellcheck disable=SC2012
PUBKEY_FILE="${PUBKEY_FILE:-$(ls ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub 2>/dev/null | head -1)}"
IMAGE_URL="${IMAGE_URL:-https://downloads.raspberrypi.com/raspios_lite_arm64_latest}"
CACHE="$(cd "$(dirname "$0")/.." && pwd)/images"

[ "$(uname)" = Darwin ] || { echo "macOS only" >&2; exit 1; }
[ -n "$PUBKEY_FILE" ] && [ -f "$PUBKEY_FILE" ] || {
  echo "No SSH public key found. Create one: ssh-keygen -t ed25519" >&2; exit 1; }

# --- Safety: only external, physical disks ---------------------------------
if ! diskutil info "$DISK" | grep -Eq 'Device Location: +External|Removable Media: +Removable'; then
  echo "$DISK is not an external/removable disk. Refusing." >&2; exit 1
fi
diskutil list "$DISK"
read -r -p "ERASE /dev/$DISK and flash it as $HOST? Type the hostname to confirm: " ok
[ "$ok" = "$HOST" ] || { echo "Aborted."; exit 1; }

# --- Download (cached) and verify ------------------------------------------
mkdir -p "$CACHE"
REAL_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$IMAGE_URL")"
IMG_XZ="$CACHE/$(basename "$REAL_URL")"
if [ ! -f "$IMG_XZ" ]; then
  echo ">> Downloading $REAL_URL"
  curl -fL --progress-bar -o "$IMG_XZ.part" "$REAL_URL" && mv "$IMG_XZ.part" "$IMG_XZ"
fi
echo ">> Verifying checksum"
want="$(curl -fsSL "$REAL_URL.sha256" | awk '{print $1}')"
have="$(shasum -a 256 "$IMG_XZ" | awk '{print $1}')"
[ "$want" = "$have" ] || { echo "Checksum mismatch!" >&2; rm -f "$IMG_XZ"; exit 1; }

# --- Flash -------------------------------------------------------------------
echo ">> Flashing (sudo required)"
diskutil unmountDisk "/dev/$DISK"
xz -dc "$IMG_XZ" | sudo dd of="/dev/r$DISK" bs=4m status=progress
sync
sleep 3
diskutil mountDisk "/dev/$DISK" >/dev/null || true
sleep 2

BOOT=/Volumes/bootfs
[ -d "$BOOT" ] || { echo "Boot partition not mounted at $BOOT" >&2; exit 1; }

# --- cloud-init seed (Raspberry Pi OS Trixie+) --------------------------------
PUBKEY="$(cat "$PUBKEY_FILE")"
cat > "$BOOT/meta-data" <<EOF
instance-id: $HOST
local-hostname: $HOST
EOF
cat > "$BOOT/user-data" <<EOF
#cloud-config
hostname: $HOST
manage_etc_hosts: true
users:
  - name: pi
    groups: users,adm,sudo,video,render,gpio
    shell: /bin/bash
    lock_passwd: true
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - $PUBKEY
enable_ssh: true
ssh_pwauth: false
timezone: Etc/UTC
EOF
# Legacy SSH enable flag, harmless on newer images.
touch "$BOOT/ssh"

diskutil eject "/dev/$DISK"
echo ">> $HOST ready. Insert the card, boot the Pi on ethernet, then run: make bootstrap"
