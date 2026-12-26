#!/bin/bash
# Run as root on the UDM Pro. Safe to run again, and needed after a firmware
# update, which removes the systemd units but keeps /data.
#   install.sh OWNER/REPO GATEWAY_IP HTTP_PORT     (first time)
#   install.sh                                     (afterwards)
set -euo pipefail

dir=$(cd "$(dirname "$0")" && pwd)
if [ $# -eq 3 ]; then
  printf 'REPO=%s\nADDR=%s\nPORT=%s\n' "$1" "$2" "$3" > "$dir/config"
fi
[ -f "$dir/config" ] || { echo "usage: install.sh OWNER/REPO GATEWAY_IP HTTP_PORT"; exit 1; }
[ -f "$dir/udm-server" ] || { echo "Copy udm-server into $dir first."; exit 1; }
chmod +x "$dir/udm-server" "$dir/sync.sh"
mkdir -p "$dir/images"

cat > /etc/systemd/system/pi-netboot.service <<UNIT
[Unit]
Description=Boot files for the Raspberry Pis

[Service]
EnvironmentFile=$dir/config
ExecStart=$dir/udm-server -dir $dir -addr \${ADDR} -http-port \${PORT}
# The Pi network's address may not exist yet when this starts.
Restart=always
RestartSec=5
ProtectSystem=strict
NoNewPrivileges=true
MemoryMax=128M

[Install]
WantedBy=multi-user.target
UNIT

cat > /etc/systemd/system/pi-netboot-sync.service <<UNIT
[Unit]
Description=Fetch the newest Raspberry Pi image

[Service]
Type=oneshot
Environment=PI_NETBOOT_DIR=$dir
ExecStart=$dir/sync.sh
Nice=10
UNIT

cat > /etc/systemd/system/pi-netboot-sync.timer <<UNIT
[Unit]
Description=Fetch the newest Raspberry Pi image every 10 minutes

[Timer]
OnBootSec=5min
OnUnitActiveSec=10min

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable pi-netboot.service pi-netboot-sync.timer
systemctl restart pi-netboot.service pi-netboot-sync.timer
echo "Installed."
