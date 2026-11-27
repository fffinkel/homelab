#!/usr/bin/env bash
# Run from your workstation. Installs the netboot hook on the UDM Pro over SSH.
# Idempotent; re-run after every UniFi OS firmware update (they wipe /etc).
#
# Usage: udm/install.sh [root@192.168.1.1] [path/to/key.pub]
set -euo pipefail

cd "$(dirname "$0")"
UDM="${1:-root@$(awk '/^udm_host:/ {print $2}' ../inventory/group_vars/all/main.yml)}"
# shellcheck disable=SC2012
PUBKEY="${2:-$(ls ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub 2>/dev/null | head -1)}"

echo ">> Installing netboot hook on $UDM"
ssh "$UDM" 'mkdir -p /data/homelab /data/tftpboot'
scp -q homelab-netboot.sh homelab-netboot.service "$UDM":/data/homelab/

if [ -n "$PUBKEY" ]; then
  # Persist our key in /data so the hook can restore it after firmware updates.
  ssh "$UDM" 'cat > /data/homelab/authorized_keys' < "$PUBKEY"
fi

ssh "$UDM" '
  set -e
  chmod 755 /data/homelab/homelab-netboot.sh
  cp /data/homelab/homelab-netboot.service /etc/systemd/system/homelab-netboot.service
  systemctl daemon-reload
  systemctl enable homelab-netboot.service
  /bin/sh /data/homelab/homelab-netboot.sh
'
echo ">> Done. Check TFTP with: tftp $(echo "$UDM" | cut -d@ -f2) -c get <serial>/config.txt"
