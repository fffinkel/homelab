# Boots NixOS into RAM in two steps: a small kernel + initrd over TFTP, then the
# whole system (one squashfs file) over HTTP.
{
  config,
  lib,
  pkgs,
  modulesPath,
  cluster,
  ...
}:
let
  inherit (config.system.build) toplevel squashfsStore;
  baseUrl = "http://${cluster.network.gateway}:${toString cluster.network.bootPort}";
in
{
  # Supplies the root in RAM, the overlay on /nix/store and squashfsStore.
  imports = [ (modulesPath + "/installer/netboot/netboot.nix") ];

  options.netboot.extraTftpCommands = lib.mkOption {
    type = lib.types.lines;
    default = "";
    description = "Shell commands that add board-specific files to $out/tftp.";
  };

  config = {
    # Upstream packs the store into the initrd. Download it instead.
    fileSystems."/nix/.ro-store" = lib.mkImageMediaOverride {
      device = lib.mkForce "/run/store.squashfs";
    };

    boot.initrd.systemd = {
      network.enable = true;
      network.networks."10-ethernet" = {
        matchConfig.Type = "ether";
        networkConfig.DHCP = "ipv4";
        dhcpV4Config.ClientIdentifier = "mac"; # must match node.nix
      };
      extraBin.curl = lib.getExe pkgs.curlMinimal;

      services.fetch-store = {
        description = "Download the system image";
        requiredBy = [ "sysroot-nix-.ro\\x2dstore.mount" ];
        before = [ "sysroot-nix-.ro\\x2dstore.mount" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "infinity";
        };
        # The boot server may be down or restarting, so keep trying.
        script = ''
          for arg in $(cat /proc/cmdline); do
            case "$arg" in
              netboot.url=*) url=''${arg#*=} ;;
              netboot.sha256=*) sha256=''${arg#*=} ;;
            esac
          done
          until curl -fsS --connect-timeout 5 --speed-time 30 --speed-limit 1000 \
                  -o /run/store.squashfs "$url" \
              && echo "$sha256  /run/store.squashfs" | sha256sum -c -; do
            echo "Could not fetch $url, trying again in 5 seconds"
            sleep 5
          done
        '';
      };
    };

    # What the boot server serves:
    #   id               names this build
    #   tftp/            first stage
    #   store.squashfs   the system
    system.build.netbootTree = pkgs.runCommand "netboot-tree" { } ''
      mkdir -p $out/tftp
      cp ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} $out/tftp/kernel
      cp ${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile} $out/tftp/initrd
      cp ${squashfsStore} $out/store.squashfs
      chmod -R u+w $out
      ${config.netboot.extraTftpCommands}

      sha256=$(sha256sum < $out/store.squashfs | cut -d' ' -f1)
      params="init=${toplevel}/init ${toString config.boot.kernelParams}"
      id=$( (echo "$params"; cd $out; find . -type f | sort | xargs sha256sum) | sha256sum | cut -c1-12)
      echo "$id" > $out/id
      echo "$params netboot.url=${baseUrl}/$id/store.squashfs netboot.sha256=$sha256" > $out/tftp/cmdline.txt
    '';

    system.build.netbootImage = pkgs.runCommand "pi-image" { } ''
      mkdir $out
      tar -C ${config.system.build.netbootTree} --owner=0 --group=0 --mode=u+w -cf $out/pi-image.tar id tftp store.squashfs
    '';
  };
}
