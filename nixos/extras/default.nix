{ config, lib, pkgs, ... }:

let
  cfg = config.tarkin.extras;

  wrap = { name, src, path ? [ ], subst ? { }, dir ? "bin" }:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
      install -Dm755 ${src} $out/${dir}/${name}
      ${lib.concatStrings (lib.mapAttrsToList (k: v: ''
        substituteInPlace $out/${dir}/${name} --replace-fail ${lib.escapeShellArg k} ${lib.escapeShellArg v}
      '') subst)}
      patchShebangs $out/${dir}
      wrapProgram $out/${dir}/${name} \
        --prefix PATH : ${lib.makeBinPath path}:/run/wrappers/bin \
        --suffix PATH : /run/current-system/sw/bin
    '';

  smoothHelper = wrap {
    name = "smooth";
    dir = "libexec/tarkin";
    src = ./files/smooth;
    path = [ pkgs.util-linux pkgs.procps pkgs.coreutils pkgs.gnugrep pkgs.gnused ];
  };

  tarkinSmooth = wrap {
    name = "tarkin-smooth";
    src = ./files/tarkin-smooth;
    subst."@HELPER@" = "${smoothHelper}/libexec/tarkin/smooth";
    path = [ pkgs.util-linux pkgs.procps pkgs.coreutils pkgs.systemd pkgs.gnugrep ];
  };

  audioProfile = lib.attrByPath [ "systemd" "user" "services" "tarkin-audio" "serviceConfig" "ExecStart" ]
    "/run/current-system/sw/bin/true" config;
  ucmDir = lib.attrByPath [ "environment" "variables" "ALSA_CONFIG_UCM2" ]
    "${pkgs.alsa-ucm-conf}/share/alsa/ucm2" config;

  audioTest = wrap {
    name = "tarkin-audio-test";
    src = ./files/tarkin-audio-test;
    subst = {
      "@AP@" = "${audioProfile}";
      "@JACK@" = "${dirOf audioProfile}/audio-jack";
      "@UCM@" = "${ucmDir}/mt8189_rt5650/HiFi.conf";
      "@WAV@" = "${pkgs.alsa-utils}/share/sounds/alsa/Front_Center.wav";
    };
    path = [
      pkgs.pulseaudio pkgs.pipewire pkgs.wireplumber pkgs.alsa-utils pkgs.python3 pkgs.coreutils
      pkgs.gnused pkgs.gnugrep pkgs.systemd pkgs.util-linux pkgs.gawk
    ];
  };

  tools = [
    tarkinSmooth
    audioTest
    (wrap { name = "tarkin-dns"; src = ./files/tarkin-dns; path = [ pkgs.iputils pkgs.coreutils pkgs.systemd pkgs.glibc.bin pkgs.gawk ]; })
    (wrap { name = "tarkin-kbd-backlight"; src = ./files/tarkin-kbd-backlight; path = [ pkgs.brightnessctl pkgs.coreutils ]; })
    (wrap { name = "tarkin-touchpad"; src = ./files/tarkin-touchpad; path = [ pkgs.libinput pkgs.gawk pkgs.gnugrep pkgs.gnused pkgs.coreutils ]; })
    (wrap { name = "tarkin-display"; src = ./files/tarkin-display; path = [ pkgs.systemd pkgs.coreutils ]; })
    (wrap { name = "tarkin-update"; src = ./files/tarkin-update; path = [ pkgs.coreutils pkgs.nix pkgs.git ]; })
    (wrap {
      name = "tarkin-doctor";
      src = ./files/tarkin-doctor;
      path = [
        pkgs.coreutils pkgs.util-linux pkgs.systemd pkgs.procps pkgs.kmod pkgs.iproute2 pkgs.iw
        pkgs.gnugrep pkgs.gnused pkgs.gawk pkgs.alsa-utils
      ];
    })
    (wrap { name = "tarkin-version"; src = ./files/tarkin-version; path = [ pkgs.coreutils pkgs.gnused ]; })
    (wrap { name = "tarkin-sync"; src = ./files/tarkin-sync; path = [ pkgs.coreutils pkgs.git pkgs.rsync ]; })
    (wrap { name = "tarkin-dpms"; src = ./files/tarkin-dpms; path = [ pkgs.kdePackages.libkscreen ]; })
    (wrap { name = "tarkin-lock"; src = ./files/tarkin-lock; path = [ pkgs.systemd ]; })
    (wrap {
      name = "tarkin-diag";
      src = ./files/tarkin-diag;
      path = [
        pkgs.coreutils pkgs.util-linux pkgs.systemd pkgs.procps pkgs.kmod pkgs.iproute2 pkgs.iw pkgs.wpa_supplicant
        pkgs.pciutils pkgs.iputils pkgs.gnugrep pkgs.gnused pkgs.gawk pkgs.bluez pkgs.pulseaudio pkgs.alsa-utils
        pkgs.glibc.bin pkgs.binutils
      ];
    })
  ];

  templogHelper = wrap {
    name = "templog";
    dir = "libexec/tarkin";
    src = ./files/templog;
    path = [ pkgs.coreutils pkgs.gawk ];
  };

  version = lib.removeSuffix "\n" (builtins.readFile ../../VERSION);
  revision = if config.system.configurationRevision == null then "unknown" else config.system.configurationRevision;

  bootcheck = wrap {
    name = "bootcheck";
    dir = "libexec/tarkin";
    src = ./files/bootcheck;
    path = [ pkgs.coreutils pkgs.gnused pkgs.util-linux ];
  };
  bootlog = wrap {
    name = "bootlog";
    dir = "libexec/tarkin";
    src = ./files/bootlog;
    path = [
      pkgs.coreutils pkgs.util-linux pkgs.systemd pkgs.iproute2 pkgs.iw pkgs.wpa_supplicant pkgs.pciutils
      pkgs.kmod pkgs.gnugrep pkgs.gnused pkgs.procps
    ];
  };
in
{
  options.tarkin.extras = {
    smooth = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Smooth mode at every boot: Mali performance governor, GPU minimum 526 MHz and desktop on fast CPU cores (more power and heat).";
    };
    templog.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Write temperatures, GPU frequency, load and free memory every 5 s to /var/lib/tarkin/templog.log (synced to disk), to investigate freezes.";
    };
    publicDns = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Ignore the router's DNS servers and use 1.1.1.1 / 1.0.0.1 (what `tarkin-dns --keep` did on Arch).";
    };
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = tools ++ [ pkgs.brightnessctl pkgs.libinput pkgs.bluez pkgs.kdePackages.libkscreen ];
      services.udev.packages = [ pkgs.brightnessctl ];

      systemd.services.tarkin-bootcheck = {
        description = "Check that this stick stays bootable (kernel partition flags, kernel modules)";
        after = [ "local-fs.target" "systemd-udev-settle.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${bootcheck}/libexec/tarkin/bootcheck";
        };
      };

      systemd.services.tarkin-bootlog = {
        description = "Write a boot report to /var/log/tarkin-boot.log";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${bootlog}/libexec/tarkin/bootlog";
          Nice = 19;
          IOSchedulingClass = "idle";
        };
      };
      systemd.timers.tarkin-bootlog = {
        description = "Write the Tarkin boot report 90 s after boot";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = 90;
          AccuracySec = "1s";
        };
      };

      systemd.services.tarkin-smooth = {
        description = "Tarkin smooth mode (Mali performance governor, GPU minimum 526 MHz, desktop on fast cores)";
        after = [ "display-manager.service" ];
        wantedBy = lib.optional cfg.smooth "multi-user.target";
        serviceConfig = {
          Type = "simple";
          ExecStart = "${smoothHelper}/libexec/tarkin/smooth run";
          ExecStopPost = "${smoothHelper}/libexec/tarkin/smooth stop";
          Restart = "on-failure";
          RestartSec = 10;
        };
      };
    }

    {
      environment.etc."tarkin-release".text = ''
        version=${version}
        revision=${revision}
        desktop=${config.tarkin.desktop}
      '';
      environment.etc."xdg/fastfetch/config.jsonc".text = builtins.toJSON {
        modules = [
          "title" "separator" "os" "host" "kernel" "uptime" "shell" "de" "wm" "cpu" "gpu" "memory" "disk" "battery"
          { type = "command"; key = "Tarkin"; text = "tarkin-version --short"; }
        ];
      };
    }

    (lib.mkIf cfg.templog.enable {
      systemd.services.tarkin-templog = {
        description = "Tarkin temperature log";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${templogHelper}/libexec/tarkin/templog";
          Restart = "always";
          RestartSec = 5;
        };
      };
    })

    (lib.mkIf cfg.publicDns {
      networking.nameservers = [ "1.1.1.1" "1.0.0.1" ];
      systemd.network.networks."20-wlan" = {
        dhcpV4Config.UseDNS = false;
        dhcpV6Config.UseDNS = false;
        ipv6AcceptRAConfig.UseDNS = false;
      };
    })
  ];
}
