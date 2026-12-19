{
  description = "NixOS on the ASUS Chromebook CM1406 (google,tarkin, MediaTek MT8189): boots the ChromeOS kernel from a USB stick";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }: {
    nixosConfigurations.cm1406 = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        ./nixos/cm1406.nix
        ./nixos/tarkin.nix
        ./nixos/configuration.nix
        { system.configurationRevision = self.rev or self.dirtyRev or null; }
      ]
      ++ nixpkgs.lib.optional (builtins.pathExists ./nixos/variant.nix) ./nixos/variant.nix;
    };
  };
}
