# Gets a node back when it freezes or drops off the network.
{
  lib,
  pkgs,
  cluster,
  ...
}:
{
  # The hardware restarts the Pi if systemd stops answering.
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # The Pi 5's network port can stop sending while its link stays up.
  systemd.services.network-watchdog = {
    description = "Reset the network port, then the node, if the network is lost";
    wantedBy = [ "multi-user.target" ];
    path = with pkgs; [
      iproute2
      iputils
      util-linux
    ];
    environment.REBOOT_AFTER = lib.mkDefault "60"; # failed checks: at least 10 minutes
    serviceConfig.Restart = "always";
    script = ''
      reachable() {
        for ip in ${cluster.network.gateway} ${lib.concatMapStringsSep " " (n: n.ip) cluster.nodes}; do
          ip -o addr | grep -qF " $ip/" && continue # that is this node
          ping -c 1 -W 1 "$ip" > /dev/null 2>&1 && return
        done
        return 1
      }

      # The journal is in RAM, so also write to the disk.
      note() {
        echo "$1"
        mountpoint -q /state || return 0
        { echo "== $(date -u) $1"; ip -s link show "$dev"; dmesg | tail -n 20; } >> /state/watchdog.log
        sync /state/watchdog.log
      }

      dev=$(basename "$(dirname "$(ls -d /sys/class/net/*/device | head -n 1)")")
      lost=0
      while sleep 10; do
        # No link means a cable or the switch, which a reset can't fix.
        [ "$(cat "/sys/class/net/$dev/carrier" 2> /dev/null)" = 1 ] || continue
        if reachable; then
          [ "$lost" -lt 6 ] || note "The network is back."
          lost=0
          continue
        fi
        lost=$((lost + 1))
        if [ "$lost" -ge "$REBOOT_AFTER" ]; then
          note "Still no network. Restarting."
          systemctl reboot
          exit
        elif [ $((lost % 6)) = 0 ]; then
          note "Nothing answers, but the link is up. Resetting $dev."
          ip link set "$dev" down
          ip link set "$dev" up
        fi
      done
    '';
  };
}
