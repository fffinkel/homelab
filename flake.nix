{
  description = "Raspberry Pi 5s that netboot NixOS and run k3s";

  # Raspberry Pi 5 support needs unstable for now (26.05 lacks its boot files).
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      cluster = builtins.fromJSON (builtins.readFile ./cluster.json);
      x86 = nixpkgs.legacyPackages.x86_64-linux;
      arm = nixpkgs.legacyPackages.aarch64-linux;
    in
    {
      # One image, shared by every Pi.
      nixosConfigurations.pi = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit cluster; };
        modules = [
          ./nix/netboot.nix
          ./nix/node.nix
          ./nix/pi5.nix
        ];
      };

      packages.aarch64-linux.image = self.nixosConfigurations.pi.config.system.build.netbootImage;
      # The UDM Pro's file server: a static binary, so it needs nothing from UniFi OS.
      packages.aarch64-linux.udm-server = arm.callPackage ./udm/server/package.nix { };

      # Boots a virtual node from a virtual boot server, using the real scripts.
      checks.x86_64-linux.netboot = x86.callPackage ./tests/netboot.nix { inherit cluster nixpkgs; };

      formatter.x86_64-linux = x86.nixfmt-tree;
    };
}
