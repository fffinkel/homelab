# A virtual boot server runs the real UDM Pro scripts, and a virtual node boots
# from it. Everything here is x86, so this cannot catch Pi hardware problems.
{
  pkgs,
  lib,
  cluster,
  nixpkgs,
  testers,
  ...
}:
let
  node = builtins.head cluster.nodes;
  extra = name: number: {
    inherit name;
    mac = "52:54:00:12:34:${toString number}";
    ip = "${lib.concatStringsSep "." (lib.take 3 (lib.splitString "." node.ip))}.2${toString number}";
  };
  second = extra "test-second" 51;
  worker = extra "test-worker" 52 // {
    worker = true;
  };
  nodes = [
    node
    second
    worker
  ];
  net = cluster.network;

  system = nixpkgs.lib.nixosSystem {
    specialArgs.cluster = cluster // {
      inherit nodes;
    };
    modules = [
      ../nix/netboot.nix
      ../nix/node.nix
      (nixpkgs + "/nixos/modules/testing/test-instrumentation.nix")
      (nixpkgs + "/nixos/modules/profiles/qemu-guest.nix")
      {
        nixpkgs.hostPlatform = "x86_64-linux";
        systemd.services.network-watchdog.environment.REBOOT_AFTER = "9";
        netboot.squashfsCompression = "zstd -Xcompression-level 3";
      }
    ];
  };
  image = system.config.system.build.netbootImage;
  qemu = import (nixpkgs + "/nixos/lib/qemu-common.nix") { inherit (pkgs) lib stdenv; };
in
testers.runNixOSTest {
  name = "netboot";
  globalTimeout = 1100;

  nodes.server =
    { ... }:
    {
      virtualisation.vlans = [ 1 ];
      virtualisation.diskSize = 4096;
      networking.useNetworkd = true;
      networking.firewall.enable = false;
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [ ];
      systemd.network.networks."01-pis" = {
        matchConfig.Name = "eth1";
        address = [ "${net.gateway}/${toString net.prefix}" ];
        networkConfig.DHCPServer = true;
        dhcpServerStaticLeases = map (n: {
          MACAddress = n.mac;
          Address = n.ip;
        }) nodes;
      };
      system.extraDependencies = [ image ];
    };

  testScript = ''
    import os

    server.start()
    server.wait_for_unit("network.target")
    server.wait_until_succeeds("ip addr show eth1 | grep -F ${net.gateway}")

    with subtest("The UDM Pro scripts install an image"):
        # NixOS keeps this directory read-only. On the UDM Pro it is writable.
        server.succeed(
            "cd /etc/systemd && cp -rL system /tmp/system && rm system && mv /tmp/system system"
        )
        server.succeed("ln -s /run/current-system/sw/bin/bash /bin/bash")
        server.succeed("mkdir -p /data/pi-netboot")
        server.succeed("cp ${../udm/install.sh} /data/pi-netboot/install.sh")
        server.succeed("cp ${../udm/sync.sh} /data/pi-netboot/sync.sh")
        server.succeed("cp ${
          lib.getExe' (pkgs.callPackage ../udm/server/package.nix { }) "server"
        } /data/pi-netboot/udm-server")
        server.succeed("bash /data/pi-netboot/install.sh owner/repo ${net.gateway} ${toString net.bootPort}")
        server.succeed("bash /data/pi-netboot/sync.sh ${image}/pi-image.tar")
        server.wait_for_open_port(${toString net.bootPort}, "${net.gateway}")

    with subtest("TFTP serves the first stage and nothing else"):
        server.succeed("${lib.getExe pkgs.curl} -sf --tftp-blksize 1468 tftp://${net.gateway}/initrd -o /tmp/initrd")
        server.succeed("cmp /tmp/initrd /data/pi-netboot/current/tftp/initrd")
        server.fail("${lib.getExe pkgs.curl} -sf --tftp-blksize 1468 tftp://${net.gateway}/../../config -o /tmp/config")

    # Stands in for the Pi's firmware, which QEMU does not have.
    tree = "${system.config.system.build.netbootTree}"

    def netboot_machine(name, mac):
        os.system(f"truncate -s 4G {name}.img")
        return create_machine(
            "exec ${qemu.qemuBinary pkgs.qemu_test} -m 4096 -smp 2 "
            f"-kernel {tree}/tftp/kernel -initrd {tree}/tftp/initrd "
            f'-append "$(cat {tree}/tftp/cmdline.txt)" '
            "-netdev vde,id=net0,sock=$QEMU_VDE_SOCKET_1 "
            f"-device virtio-net-pci,netdev=net0,mac={mac} "
            f"-drive file={os.getcwd()}/{name}.img,if=virtio,format=raw",
            name=name,
        )

    pi = netboot_machine("pi", "${node.mac}")
    second = netboot_machine("second", "${second.mac}")
    worker = netboot_machine("worker", "${worker.mac}")

    with subtest("A node with a blank disk boots, but does not start k3s"):
        pi.start()
        pi.wait_for_unit("multi-user.target")
        pi.succeed("findmnt -no FSTYPE / | grep -x tmpfs")
        pi.succeed("ip addr | grep -F ${node.ip}/")
        t.assertEqual(pi.succeed("hostname").strip(), "${node.name}")
        pi.fail("systemctl is-active k3s")

    with subtest("prepare-disk needs confirmation"):
        pi.fail("echo no | prepare-disk /dev/vda --new-cluster")
        pi.fail("echo /dev/vda | prepare-disk /dev/vda")
        pi.succeed("echo /dev/vda | prepare-disk /dev/vda --new-cluster")

    def reboot():
        pi.shutdown()
        pi.start()
        pi.wait_for_unit("k3s.service")
        pi.wait_until_succeeds("k3s kubectl wait --for=condition=Ready node/${node.name} --timeout=5s")

    with subtest("k3s runs, with etcd on the disk"):
        reboot()
        pi.wait_until_succeeds("k3s kubectl get node ${node.name} | grep etcd", timeout=60)
        pi.succeed("findmnt -no SOURCE /var/lib/rancher | grep vda1")
        pi.succeed("test -d /var/lib/rancher/k3s/server/db/etcd")
        # Argo CD can't install here (no internet), but k3s must have picked it up.
        pi.wait_until_succeeds("k3s kubectl -n kube-system get helmchart argo-cd", timeout=60)
        pi.succeed("k3s kubectl create configmap survives --from-literal=a=b")
        host_key = pi.succeed("cat /state/ssh/ssh_host_ed25519_key.pub")

    with subtest("The cluster survives a reboot"):
        reboot()
        pi.succeed("k3s kubectl get configmap survives")
        t.assertEqual(pi.succeed("cat /state/ssh/ssh_host_ed25519_key.pub"), host_key)

    token = pi.succeed("cat /state/k3s-token").strip()

    def join(machine, name, seen_from):
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.succeed(f"echo /dev/vda | prepare-disk /dev/vda {token}")
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("k3s.service")
        seen_from.wait_until_succeeds(f"k3s kubectl wait --for=condition=Ready node/{name} --timeout=5s", timeout=180)

    with subtest("The first node gets a blank disk and rejoins the same cluster"):
        join(second, "${second.name}", pi)
        second.succeed("k3s kubectl delete node ${node.name}")
        # With two nodes, etcd must have let go of the first before it is switched off.
        second.wait_until_succeeds("journalctl -u k3s | grep -i 'removed member'", timeout=60)
        pi.shutdown()
        os.system("rm pi.img && truncate -s 4G pi.img")
        join(pi, "${node.name}", second)
        pi.succeed("k3s kubectl get configmap survives")
        pi.succeed("k3s kubectl get node ${second.name}")

    with subtest("The cluster comes back after a power cut"):
        # An empty key is what a power cut soon after a start can leave behind.
        pi.succeed("truncate -s 0 /var/lib/rancher/k3s/agent/serving-kubelet.key")
        for machine in [pi, second]:
            machine.succeed("sync")
        pi.crash()
        second.crash()
        pi.start()
        second.start()
        for name in ["${node.name}", "${second.name}"]:
            pi.wait_until_succeeds(f"k3s kubectl wait --for=condition=Ready node/{name} --timeout=5s", timeout=180)
        pi.succeed("k3s kubectl get configmap survives")

    with subtest("A worker joins, without etcd or the control plane"):
        join(worker, "${worker.name}", pi)
        pi.fail("k3s kubectl get node ${worker.name} --no-headers | grep -E 'etcd|control-plane'")
        worker.fail("test -e /var/lib/rancher/k3s/server/db")
        worker.fail("test -e /var/lib/rancher/k3s/server/manifests/argocd.yaml")

    with subtest("A node that loses the network resets its port"):
        dev = worker.succeed("ls -d /sys/class/net/*/device").split("/")[4]
        worker.succeed(f"ip addr flush dev {dev}")
        worker.wait_until_succeeds(f"ip addr show {dev} | grep -F ${worker.ip}/", timeout=180)
        worker.wait_until_succeeds("grep 'The network is back' /state/watchdog.log", timeout=60)

    with subtest("If that does not help, it restarts"):
        worker.succeed(f"iptables -w -I INPUT -i {dev} -j DROP")
        worker.wait_for_shutdown() # QEMU stops at a restart
        worker.start()
        worker.wait_for_unit("k3s.service")
        worker.succeed("grep 'Still no network. Restarting' /state/watchdog.log")
        pi.wait_until_succeeds("k3s kubectl wait --for=condition=Ready node/${worker.name} --timeout=5s", timeout=180)

    # The driver does not stop machines made with create_machine, and would wait for these.
    worker.shutdown()
    second.shutdown()
    pi.shutdown()
  '';
}
