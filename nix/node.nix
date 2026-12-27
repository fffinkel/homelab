# What every node runs. Everything is in RAM except the "cluster-state" disk.
{
  config,
  lib,
  pkgs,
  modulesPath,
  cluster,
  ...
}:
let
  servers = lib.filter (n: !(n.worker or false)) cluster.nodes;
  k3sArgs =
    n:
    if n.worker or false then
      "agent"
    else
      "server " + lib.concatMapStringsSep " " (s: "--tls-san=${s.ip}") servers;
  peers = n: lib.concatMapStringsSep " " (s: s.ip) (lib.filter (s: s.name != n.name) servers);
  # Disk directory -> where it is mounted.
  state = {
    rancher = "/var/lib/rancher"; # etcd, certificates, container images (a cache)
    node = "/etc/rancher/node"; # this node's k3s password
    kubelet = "/var/lib/kubelet"; # pods' scratch space
    pod-logs = "/var/log/pods";
  };

  prepare-disk = pkgs.writeShellApplication {
    name = "prepare-disk";
    runtimeInputs = with pkgs; [
      e2fsprogs
      gptfdisk
      util-linux
    ];
    text = ''
      # Usage: prepare-disk DISK TOKEN           joins the cluster that has this token
      #        prepare-disk DISK --new-cluster   starts a new, empty cluster
      if [ $# -ne 2 ]; then echo "usage: prepare-disk DISK TOKEN|--new-cluster"; exit 1; fi
      disk=$1
      token=$2
      if [ "$token" = --new-cluster ]; then
        token=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
        new_cluster=1
        if grep -q '^K3S_ARGS=agent' /run/node.env; then echo "A worker can't start a cluster."; exit 1; fi
      fi
      [ "$(id -u)" = 0 ] || { echo "Run this with sudo."; exit 1; }
      [ "$(lsblk -dno TYPE "$disk")" = disk ] || { echo "$disk is not a whole disk."; exit 1; }
      if lsblk -no MOUNTPOINTS "$disk" | grep -q .; then echo "$disk is in use."; exit 1; fi

      lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$disk"
      read -rp "This erases everything on $disk. Type $disk to continue: " answer
      [ "$answer" = "$disk" ] || { echo "Nothing changed."; exit 1; }

      wipefs -af "$disk"
      sgdisk --zap-all --new=1:0:0 --change-name=1:cluster-state "$disk"
      udevadm settle
      part=$(lsblk -lnpo NAME,TYPE "$disk" | awk '$2 == "part" { print $1; exit }')
      mkfs.ext4 -qF -L cluster-state "$part"
      udevadm settle # it re-reads the disk after each change, which can make mount fail

      mnt=$(mktemp -d)
      mount -t ext4 "$part" "$mnt"
      mkdir -p "$mnt"/ssh ${lib.concatMapStringsSep " " (d: ''"$mnt"/${d}'') (lib.attrNames state)}
      (umask 077; echo "$token" > "$mnt/k3s-token")
      if [ -n "''${new_cluster:-}" ]; then touch "$mnt/new-cluster"; fi
      umount "$mnt"
      echo "Done. Reboot to start k3s."
    '';
  };

  start-k3s = pkgs.writeShellScript "start-k3s" ''
    # A power cut can leave new files empty, and k3s waits forever on an empty key.
    # It recreates missing ones.
    find /var/lib/rancher/k3s/agent /var/lib/rancher/k3s/server/tls \
      -maxdepth 1 -type f -size 0 \( -name '*.key' -o -name '*.crt' \) -print -delete 2>/dev/null

    if [ -e /state/new-cluster ]; then
      set -- --cluster-init
    else
      # Join through any control plane node that answers. k3s ignores this, and
      # --cluster-init, once the node has its etcd data.
      for ip in $K3S_PEERS; do
        set -- --server "https://$ip:6443"
        ${lib.getExe pkgs.curlMinimal} -ks --max-time 3 "$2/ping" | grep -q pong && break
      done
    fi
    # Linked here, not by services.k3s.manifests, because the disk is only mounted now.
    if [ "$K3S_ARGS" != agent ]; then
      mkdir -p /var/lib/rancher/k3s/server/manifests
      ln -sfn ${./argocd.yaml} /var/lib/rancher/k3s/server/manifests/argocd.yaml
    fi
    exec ${lib.getExe config.services.k3s.package} $K3S_ARGS --token-file /state/k3s-token "$@"
  '';
in
{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
    ./watchdog.nix
  ];

  system.stateVersion = "27.05";
  warnings = lib.optional (
    cluster.sshKeys == [ ]
  ) "cluster.json has no sshKeys, so nobody can log in.";

  # Nodes are never changed in place, so leave out the tools for it. This keeps
  # the image, which lives in RAM, small.
  system.disableInstallerTools = true;
  nixpkgs.flake.setNixPath = false;
  nixpkgs.flake.setFlakeRegistry = false;

  networking.useNetworkd = true;
  systemd.network.networks."10-ethernet" = {
    matchConfig.Type = "ether";
    matchConfig.Kind = "!*"; # leave k3s's virtual interfaces alone
    networkConfig.DHCP = "ipv4";
    # Every boot makes a new machine id. Identify by MAC, or the DHCP server sees
    # a stranger asking for an address that is already taken.
    dhcpV4Config.ClientIdentifier = "mac";
  };
  networking.firewall = {
    allowedTCPPorts = [
      6443 # Kubernetes API
      2379 # etcd
      2380
      10250 # kubelet
    ];
    allowedUDPPorts = [ 8472 ]; # pod network
    trustedInterfaces = [
      "cni0"
      "flannel.1"
    ];
  };

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    hostKeys = [
      {
        type = "ed25519";
        path = "/state/ssh/ssh_host_ed25519_key";
      }
    ];
  };
  systemd.services.sshd-keygen.unitConfig.WantsMountsFor = "/state";
  users.users.admin = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = cluster.sshKeys;
  };
  security.sudo.wheelNeedsPassword = false;

  # nofail: a node whose disk is missing or blank still boots, so you can log in and fix it.
  fileSystems = {
    "/state" = {
      device = "/dev/disk/by-label/cluster-state";
      fsType = "ext4";
      options = [
        "noatime"
        "nofail"
        "x-systemd.device-timeout=15s"
      ];
    };
  }
  // lib.mapAttrs' (
    dir: target:
    lib.nameValuePair target {
      device = "/state/${dir}";
      fsType = "none";
      options = [
        "bind"
        "nofail"
        "x-systemd.requires-mounts-for=/state"
      ];
    }
  ) state;

  services.journald.settings.Journal.Storage = "volatile";
  environment.systemPackages = [ prepare-disk ];
  environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";

  # All nodes boot the same image, so each finds its own name by MAC address.
  networking.hostName = "";
  systemd.services.node-identity = {
    description = "Set this node's name from cluster.json";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.hostname ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for mac in $(cat /sys/class/net/*/address); do
        case "$mac" in
          ${lib.concatMapStrings (n: ''
            ${lib.toLower n.mac}) name=${n.name} args="${k3sArgs n}" peers="${peers n}" ;;
          '') cluster.nodes}
        esac
      done
      if [ -z "''${name:-}" ]; then
        echo "No node in cluster.json has one of these MAC addresses:" /sys/class/net/*/address
        cat /sys/class/net/*/address
        exit 1
      fi
      hostname "$name"
      {
        echo "K3S_NODE_NAME=$name"
        echo "K3S_ARGS=$args"
        echo "K3S_PEERS=$peers"
      } > /run/node.env
    '';
  };

  services.k3s = {
    enable = true;
    environmentFile = "/run/node.env";
  };
  systemd.services.k3s = {
    requires = [ "node-identity.service" ];
    after = [ "node-identity.service" ];
    # Whether a node is a server or a worker is only known once it has booted.
    serviceConfig.ExecStart = lib.mkForce start-k3s;
    serviceConfig.SyslogIdentifier = "k3s";
    # Without the disk, k3s must not start: it would create a new cluster in RAM.
    unitConfig.RequiresMountsFor = [ "/state" ] ++ lib.attrValues state;
  };
}
