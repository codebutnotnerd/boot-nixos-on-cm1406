{ config, lib, pkgs, ... }:

{
  boot.kernel.enable = false;
  boot.initrd.enable = false;
  boot.kexec.enable = false;
  boot.loader.grub.enable = false;
  boot.loader.initScript.enable = false;
  system.build.installBootLoader = lib.mkForce "${pkgs.coreutils}/bin/true";

  boot.kernelModules = lib.mkForce [ "i2c-hid" "hid-multitouch" "mt7925e" ];

  system.systemBuilderCommands = ''
    ln -sfn / $out/kernel-modules
  '';

  systemd.services.tarkin-modules = {
    description = "Unpack compressed ChromeOS kernel modules";
    wantedBy = [ "sysinit.target" ];
    before = [ "sysinit.target" "systemd-modules-load.service" "systemd-udev-trigger.service" "wpa_supplicant-tarkin.service" ];
    after = [ "local-fs.target" ];
    unitConfig.DefaultDependencies = false;
    path = [ pkgs.kmod pkgs.gzip pkgs.xz pkgs.zstd pkgs.findutils pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      dir="/lib/modules/$(uname -r)"
      [ -d "$dir" ] || exit 0
      changed=0
      while IFS= read -r f; do
        case "$f" in
          *.ko.gz) gzip -df "$f" ;;
          *.ko.xz) xz -df "$f" ;;
          *.ko.zst) zstd -dfq --rm "$f" ;;
        esac
        changed=1
      done < <(find "$dir" \( -name '*.ko.gz' -o -name '*.ko.xz' -o -name '*.ko.zst' \) -type f)
      fw=/lib/firmware/updates
      if [ -d "$fw" ]; then
        find "$fw" -type f \( -name '*.xz' -o -name '*.zst' \) | while IFS= read -r f; do
          case "$f" in
            *.xz) xz -df "$f" ;;
            *.zst) zstd -dfq --rm "$f" ;;
          esac
        done
      fi
      if [ "$changed" = 1 ] || [ ! -e "$dir/modules.dep" ]; then
        depmod -a "$(uname -r)"
      fi
    '';
  };

  zramSwap.enable = true;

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
