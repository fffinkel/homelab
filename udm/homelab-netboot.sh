#!/bin/sh
# Runs ON the UDM Pro (installed to /data/homelab/ by udm/install.sh).
#
# Enables TFTP in the UDM's built-in dnsmasq (which already serves DHCP)
# and advertises the "Raspberry Pi Boot" PXE option the Pi bootloader wants.
#
# UniFi OS keeps dnsmasq config under /run (tmpfs), so this has to be
# re-applied on every boot; homelab-netboot.service does that.
set -eu

TFTP_ROOT="${TFTP_ROOT:-/data/tftpboot}"
STATE_DIR=/data/homelab
CONF_NAME=homelab-netboot.conf

mkdir -p "$TFTP_ROOT"
chmod -R a+rX "$TFTP_ROOT"

# Restore root's SSH key (firmware updates can reset /root).
if [ -f "$STATE_DIR/authorized_keys" ]; then
  mkdir -p /root/.ssh
  chmod 700 /root/.ssh
  touch /root/.ssh/authorized_keys
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    grep -qxF "$key" /root/.ssh/authorized_keys || echo "$key" >> /root/.ssh/authorized_keys
  done < "$STATE_DIR/authorized_keys"
  chmod 600 /root/.ssh/authorized_keys
fi

# The dnsmasq include dir name has changed across UniFi OS versions.
CONF_DIR=""
for d in /run/dnsmasq.dhcp.conf.d /run/dnsmasq.conf.d; do
  if [ -d "$d" ]; then CONF_DIR="$d"; break; fi
done
if [ -z "$CONF_DIR" ]; then
  echo "homelab-netboot: no dnsmasq conf dir found under /run; is dnsmasq running?" >&2
  exit 1
fi

TMP="$(mktemp)"
cat > "$TMP" <<EOF
# Managed by github.com/fffinkel/homelab - do not edit on the device.
enable-tftp
tftp-root=$TFTP_ROOT
# Raspberry Pi bootloader requires this vendor string in DHCP option 43.
pxe-service=0,"Raspberry Pi Boot"
EOF

if ! cmp -s "$TMP" "$CONF_DIR/$CONF_NAME"; then
  mv "$TMP" "$CONF_DIR/$CONF_NAME"
  chmod 644 "$CONF_DIR/$CONF_NAME"
  echo "homelab-netboot: wrote $CONF_DIR/$CONF_NAME, restarting dnsmasq"
  # UniFi's udapi-server respawns dnsmasq and it re-reads its include dir.
  pkill dnsmasq || true
else
  rm -f "$TMP"
  echo "homelab-netboot: config already current"
fi
