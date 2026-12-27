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

  # Newer boards have a revised chip ("D0"). The bootloader detects it and asks for
  # this overlay by name. Without it, Linux drives the pins wrongly and may not boot.
  d0Overlay = pkgs.writeText "bcm2712d0.dts" ''
    /dts-v1/;
    /plugin/;
    &pinctrl {
      compatible = "brcm,bcm2712d0-pinctrl";
      reg = <0x7d504100 0x20>;
    };
    &pinctrl_aon {
      compatible = "brcm,bcm2712d0-aon-pinctrl";
      reg = <0x7d510700 0x1c>;
    };
    &gio_aon { brcm,gpio-bank-widths = <15 6>; };
    &uart10 { interrupts = <0 120 4>; };
  '';
in
{
  nixpkgs.hostPlatform = "aarch64-linux";

  # The standard kernel comes prebuilt. Raspberry Pi's own would be compiled for hours.
  boot.kernelPackages = pkgs.linuxPackages;
  boot.consoleLogLevel = 7; # show the boot on a connected screen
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
    # Some bootloader versions ask for the "-d" file on newer boards instead of the overlay.
    cp ${config.boot.kernelPackages.kernel}/dtbs/broadcom/bcm2712{,-d}-rpi-5-b.dtb $out/tftp/
    mkdir $out/tftp/overlays
    ${lib.getExe pkgs.buildPackages.dtc} -q -@ -I dts -O dtb -o $out/tftp/overlays/bcm2712d0.dtbo ${d0Overlay}
  '';
}
