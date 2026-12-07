{ config, lib, pkgs, ... }:

{
  boot.kernel.enable = false;
  boot.initrd.enable = false;
  boot.kexec.enable = false;
  boot.loader.grub.enable = false;
  boot.loader.initScript.enable = false;
  system.build.installBootLoader = lib.mkForce "${pkgs.coreutils}/bin/true";

  boot.kernelModules = lib.mkForce [ "i2c-hid" "hid-multitouch" ];

  system.systemBuilderCommands = ''
    ln -sfn / $out/kernel-modules
  '';

  networking.hostName = "asus-cm1406";

  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS";
    fsType = "ext4";
    options = [ "noatime" ];
  };

  boot.postBootCommands = ''
    if [ -f /nix-path-registration ]; then
      ${config.nix.package.out}/bin/nix-store --load-db < /nix-path-registration \
        && touch /etc/NIXOS \
        && rm -f /nix-path-registration
    fi
  '';

  boot.kernel.sysctl = {
    "kernel.hung_task_panic" = 0;
    "kernel.hung_task_timeout_secs" = 120;
    "vm.dirty_background_bytes" = 8388608;
    "vm.dirty_bytes" = 33554432;
    "kernel.panic" = 10;
  };

  services.logind.settings.Login = {
    HandleSuspendKey = "ignore";
    HandleHibernateKey = "ignore";
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
    IdleAction = "ignore";
  };

  environment.etc."libinput/local-overrides.quirks".source = ./files/local-overrides.quirks;

  networking.firewall.enable = false;

  environment.etc."sysctl.d/55-nixos-aslr-entropy.conf".source = lib.mkForce (pkgs.writeText "empty" "");

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  documentation.nixos.enable = false;

  system.stateVersion = "26.11";
}
