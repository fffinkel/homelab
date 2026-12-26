# Raspberry Pi 5: its firmware loads the kernel straight from TFTP.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  configTxt = pkgs.writeText "config.txt" ''
    arm_64bit=1
    kernel=kernel.gz
    initramfs initrd followkernel
    # The firmware otherwise refuses kernels it does not recognise as Raspberry Pi ones.
    os_check=0
    # Kernel messages on the debug connector between the HDMI ports.
    enable_uart=1
    disable_overscan=1
  '';
in
{
  nixpkgs.hostPlatform = "aarch64-linux";

  # The standard kernel comes prebuilt. Raspberry Pi's own would be compiled for hours.
  boot.kernelPackages = pkgs.linuxPackages;
  boot.kernelParams = [
    "console=ttyAMA10,115200"
    "console=tty1"
  ];

  # Ethernet, USB and NVMe sit behind PCIe on a Pi 5.
  boot.initrd.availableKernelModules = [
    "pcie-brcmstb"
    "irq-bcm2712-mip"
    "clk-rp1"
    "pinctrl-rp1"
    "rp1_pci"
    "broadcom"
  ];

  # Without a battery, a Pi's clock starts years off and k3s would make bad
  # certificates. Wait for the time, but not forever, in case the internet is down.
  systemd.additionalUpstreamSystemUnits = [ "systemd-time-wait-sync.service" ];
  systemd.services.systemd-time-wait-sync = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig.TimeoutStartSec = "2min";
  };
  systemd.services.k3s = {
    wants = [ "time-sync.target" ];
    after = [
      "time-sync.target"
      "systemd-time-wait-sync.service"
    ];
  };

  netboot.extraTftpCommands = ''
    gzip -9n < $out/tftp/kernel > $out/tftp/kernel.gz
    rm $out/tftp/kernel
    cp ${configTxt} $out/tftp/config.txt
    # Two board revisions exist. The firmware asks for the one it needs.
    cp ${config.boot.kernelPackages.kernel}/dtbs/broadcom/bcm2712{,-d}-rpi-5-b.dtb $out/tftp/
  '';
}
