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
      ]
      # nixos/variant.nix is written by scripts/build-nixos-rootfs.sh (--desktop/--keymap).
      # It pins the installed system to the variant it was built as, so
      # `nixos-rebuild switch --flake /etc/nixos-cm1406#cm1406` keeps the same desktop and keymap.
      ++ nixpkgs.lib.optional (builtins.pathExists ./nixos/variant.nix) ./nixos/variant.nix;
    };
  };
}
