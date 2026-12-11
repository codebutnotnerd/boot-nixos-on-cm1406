{ config, lib, pkgs, ... }:

let
  cfg = config.tarkin;

  ucm = pkgs.runCommand "alsa-ucm-conf-tarkin" { } ''
    mkdir -p $out/share/alsa/ucm2
    cp -rL ${pkgs.alsa-ucm-conf}/share/alsa/ucm2/. $out/share/alsa/ucm2/
    chmod -R u+w $out/share/alsa/ucm2
    cp -r ${./files/ucm2}/. $out/share/alsa/ucm2/
  '';
  ucmDir = "${ucm}/share/alsa/ucm2";

  tarkinScripts = pkgs.runCommand "tarkin-scripts"
    { nativeBuildInputs = [ pkgs.makeWrapper pkgs.python3 ]; } ''
    install -Dm755 ${./files/audio-profile} $out/libexec/tarkin/audio-profile
    install -Dm755 ${./files/audio-jack} $out/libexec/tarkin/audio-jack
    install -Dm755 ${./files/touchpad-bind} $out/libexec/tarkin/touchpad-bind
    patchShebangs $out/libexec
    wrapProgram $out/libexec/tarkin/audio-profile \
      --set ALSA_CONFIG_UCM2 ${ucmDir} \
      --prefix PATH : ${lib.makeBinPath [
        pkgs.pulseaudio pkgs.alsa-utils pkgs.util-linux pkgs.coreutils
        pkgs.gawk pkgs.gnugrep pkgs.python3 pkgs.bash
      ]}
    wrapProgram $out/libexec/tarkin/touchpad-bind \
      --prefix PATH : ${lib.makeBinPath [ pkgs.kmod pkgs.coreutils ]}
  '';

  desktopPackages =
    lib.optional (cfg.desktop == "hyprland") pkgs.hyprland
    ++ lib.optional (cfg.desktop == "niri") pkgs.niri;

  isKde = cfg.desktop == "kwin" || cfg.desktop == "plasma";
  desktopCommand =
    if cfg.desktop == "hyprland" then "Hyprland"
    else if isKde then config.tarkin.plasma.sessionCommand
    else "niri";
  gpuCommand = if isKde then "${config.tarkin.plasma.sessionCommand} gpu" else cfg.gpu.desktopCommand;

  consoleLauncher = pkgs.writeShellScript "tarkin-console" ''
    export PATH=${lib.makeBinPath ([ pkgs.coreutils pkgs.cage pkgs.foot ] ++ desktopPackages)}:$PATH
    cd "$HOME" || exit 1
    uid="$(id -u)"
    export XDG_RUNTIME_DIR="/run/user/$uid"
    n=0
    while [ ! -d "$XDG_RUNTIME_DIR" ] && [ "$n" -lt 60 ]; do sleep 1; n=$((n+1)); done
    if [ ! -d "$XDG_RUNTIME_DIR" ]; then
      echo "tarkin-console: $XDG_RUNTIME_DIR missing after $n s (user manager not running? check linger)" >&2
      exit 1
    fi
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    export LIBSEAT_BACKEND=seatd SEATD_VTBOUND=0 LANG=C.UTF-8
    n=0
    until ls /dev/dri/card[0-9] >/dev/null 2>&1 || [ "$n" -ge 20 ]; do sleep 1; n=$((n+1)); done
    card=/dev/dri/card0
    for c in /sys/class/drm/card[0-9]; do
      [ -e "$c" ] && [ -e "/dev/dri/$(basename "$c")" ] || continue
      case "$(readlink -f "$c/device/driver" 2>/dev/null)" in
        *mediatek*) card="/dev/dri/$(basename "$c")"; break ;;
      esac
    done
    unset WAYLAND_DISPLAY DISPLAY LD_PRELOAD LD_LIBRARY_PATH
    export XKB_DEFAULT_LAYOUT=${lib.escapeShellArg cfg.keymap}
    export AQ_DRM_DEVICES="$card" XDG_SESSION_TYPE=wayland
    echo "tarkin-console: display $card, keyboard layout $XKB_DEFAULT_LAYOUT, desktop ${cfg.desktop}"

    run_terminal() {
      unset LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE WLR_RENDERER_ALLOW_SOFTWARE AQ_NO_MODIFIERS
      export WLR_RENDERER=pixman WLR_NO_HARDWARE_CURSORS=1 WLR_DRM_DEVICES="$card"
      exec cage -- foot
    }

    ${if cfg.desktop == "none" then "run_terminal" else ''
      export XDG_CURRENT_DESKTOP=${desktopCommand} XDG_SESSION_DESKTOP=${desktopCommand}
      modes="software"
      ${lib.optionalString cfg.gpu.enable ''
        [ -f /etc/tarkin/console.env ] && . /etc/tarkin/console.env
        if [ -e ${cfg.gpu.readyFile} ] && [ "''${TARKIN_RENDER:-auto}" != software ]; then
          modes="gpu software"
        else
          echo "tarkin-console: Mali GPU not ready (tarkin-gpu-check tells why); using software rendering." >&2
        fi
      ''}
      for mode in $modes; do
        start=$SECONDS
        case "$mode" in
          gpu)
            echo "tarkin-console: starting ${desktopCommand} on the Mali GPU." >&2
            ( unset LD_PRELOAD LD_LIBRARY_PATH LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE WLR_RENDERER WLR_RENDERER_ALLOW_SOFTWARE AQ_NO_MODIFIERS
              ${gpuCommand} ) ;;
          *)
            echo "tarkin-console: starting ${desktopCommand} with software rendering." >&2
            ( export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe MESA_LOADER_DRIVER_OVERRIDE=kms_swrast
              export AQ_NO_MODIFIERS=1 WLR_RENDERER_ALLOW_SOFTWARE=1 WLR_NO_HARDWARE_CURSORS=1
              ${desktopCommand} ) ;;
        esac
        rc=$?
        if [ $((SECONDS - start)) -ge 15 ]; then exit "$rc"; fi
        echo "tarkin-console: ${desktopCommand} ($mode) exited after $((SECONDS - start)) s (code $rc)." >&2
      done
      echo "tarkin-console: the desktop does not start; showing the terminal. See: tarkin-gpu-check" >&2
      run_terminal
    ''}
  '';

  tarkinWifi = pkgs.writeShellApplication {
    name = "tarkin-wifi";
    runtimeInputs = [ pkgs.wpa_supplicant pkgs.coreutils pkgs.gnused pkgs.systemd ];
    text = ''
      if [ "$(id -u)" != 0 ]; then echo "Run it with sudo: sudo tarkin-wifi \"NetworkName\"" >&2; exit 1; fi
      ssid="''${1:?usage: sudo tarkin-wifi NetworkName}"
      printf 'Passphrase for %s (8-63 characters, WPA2): ' "$ssid" >&2
      stty -echo
      IFS= read -r pass || true
      stty echo
      echo >&2
      conf=/var/lib/tarkin/wpa_supplicant.conf
      mkdir -p /var/lib/tarkin
      ( umask 077
        { echo "ctrl_interface=/run/wpa_supplicant"
          echo "update_config=1"
          wpa_passphrase "$ssid" "$pass" | sed '/^[[:space:]]*#psk/d'
        } > "$conf.new"
        mv -f "$conf.new" "$conf" )
      systemctl restart wpa_supplicant-tarkin.service
      echo "Saved. Check with: ip -br addr show wlan0"
    '';
  };
in
{
  imports = [ ./mali.nix ./plasma.nix ];

  options.tarkin = {
    keymap = lib.mkOption {
      type = lib.types.strMatching "[a-z0-9_+-]{2,20}";
      default = "fr";
      description = "Keyboard layout (xkb / console keymap name: fr, us, de, ...).";
    };
    desktop = lib.mkOption {
      type = lib.types.enum [ "none" "hyprland" "niri" "kwin" "plasma" ];
      default = "none";
      description = ''
        What starts at boot. "none" is the on-screen terminal (cage + foot).
        hyprland and niri run on the Mali GPU when libmali is ready (see tarkin.gpu), otherwise with
        software rendering.
      '';
    };
  };

  config = {
    console.keyMap = cfg.keymap;
    i18n.defaultLocale = "en_US.UTF-8";

    users.mutableUsers = false;
    users.users.root.hashedPassword = "!";
    users.groups.alarm.gid = 1000;
    users.users.alarm = {
      isNormalUser = true;
      uid = 1000;
      group = "alarm";
      description = "Tarkin user";
      extraGroups = [ "wheel" "video" "input" "render" "audio" "seat" ];
      hashedPasswordFile = "/var/lib/tarkin/alarm.hash";
    };
    systemd.tmpfiles.rules = [
      "d /var/lib/systemd/linger 0755 root root -"
      "f /var/lib/systemd/linger/alarm 0644 root root -"
    ];

    services.seatd.enable = true;
    systemd.services.seatd.environment.SEATD_VTBOUND = "0";
    hardware.graphics.enable = true;
    fonts.packages = [ pkgs.dejavu_fonts ];
    environment.etc."xdg/foot/foot.ini".text = ''
      [main]
      term=xterm-256color
      font=monospace:size=14
      pad=8x8

      [colors-dark]
      background=1e1e1e
      foreground=e6e6e6
    '';
    programs.hyprland.enable = cfg.desktop == "hyprland";
    programs.niri.enable = cfg.desktop == "niri";

    systemd.services.tarkin-console = {
      description = "Tarkin on-screen terminal (cage + foot)";
      after = [ "systemd-user-sessions.service" "seatd.service" ];
      wants = [ "seatd.service" ];
      wantedBy = [ "multi-user.target" ];
      startLimitIntervalSec = 60;
      startLimitBurst = 5;
      serviceConfig = {
        Type = "simple";
        User = "alarm";
        Group = "alarm";
        SupplementaryGroups = [ "video" "input" "render" "audio" "seat" ];
        ExecStart = "${consoleLauncher}";
        Restart = "always";
        RestartSec = 3;
        StandardInput = "null";
      };
    };

    systemd.services.tarkin-touchpad = {
      description = "Bind the Elan touchpad to hid-multitouch";
      requires = [ "tarkin-modules.service" ];
      after = [ "tarkin-modules.service" "systemd-modules-load.service" "systemd-udev-settle.service" ];
      before = [ "tarkin-console.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${tarkinScripts}/libexec/tarkin/touchpad-bind";
      };
    };

    networking.useDHCP = false;
    networking.useNetworkd = true;
    networking.dhcpcd.enable = false;
    services.resolved.enable = true;
    services.timesyncd.enable = true;
    systemd.network.networks."20-wlan" = {
      matchConfig.Name = "wlan*";
      networkConfig.DHCP = "yes";
    };
    systemd.services.wpa_supplicant-tarkin = {
      description = "WPA supplicant for wlan0 (Tarkin)";
      requires = [ "tarkin-modules.service" ];
      after = [ "tarkin-modules.service" "systemd-modules-load.service" "systemd-udev-settle.service" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = "/var/lib/tarkin/wpa_supplicant.conf";
      serviceConfig = {
        ExecStartPre = pkgs.writeShellScript "wait-wlan0" ''
          n=0
          while [ ! -e /sys/class/net/wlan0 ] && [ "$n" -lt 40 ]; do sleep 1; n=$((n+1)); done
          [ -e /sys/class/net/wlan0 ]
        '';
        ExecStart = "${pkgs.wpa_supplicant}/bin/wpa_supplicant -D nl80211 -i wlan0 -c /var/lib/tarkin/wpa_supplicant.conf";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
    hardware.bluetooth.enable = true;
    hardware.bluetooth.powerOnBoot = true;

    security.rtkit.enable = true;
    environment.variables.ALSA_CONFIG_UCM2 = lib.mkForce ucmDir;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
      wireplumber.extraConfig = {
        "51-tarkin-audio" = {
          "monitor.alsa.rules" = [
            {
              matches = [ { "node.name" = "~alsa_output.platform-soc_sound.*"; } ];
              actions."update-props" = {
                "audio.format" = "S16LE";
                "audio.rate" = 48000;
                "audio.allowed-rates" = [ 48000 ];
              };
            }
          ];
        };
        "52-tarkin-bluetooth" = {
          "wireplumber.profiles".main."monitor.bluez.seat-monitoring" = "disabled";
          "monitor.bluez.rules" = [
            {
              matches = [ { "node.name" = "~bluez_output.*"; } ];
              actions."update-props"."priority.session" = 1400;
            }
          ];
        };
      };
    };
    systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = lib.mkForce ucmDir;
    systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = lib.mkForce ucmDir;
    environment.etc."tarkin/audio.conf".text = ''
      TARKIN_AUDIO_PROFILE=pro-audio
      TARKIN_SPEAKER_VOLUME=60
      TARKIN_HEADPHONE_VOLUME=40
      TARKIN_JACK_SWITCH=1
    '';
    systemd.user.services.tarkin-audio = {
      description = "Built-in sound of the CM1406: routes, default sink, volume, headphone jack switching";
      after = [ "wireplumber.service" "pipewire-pulse.service" ];
      wants = [ "wireplumber.service" "pipewire-pulse.service" ];
      wantedBy = [ "default.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${tarkinScripts}/libexec/tarkin/audio-profile";
        ExecStop = "${tarkinScripts}/libexec/tarkin/audio-profile save";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    environment.systemPackages = [
      tarkinWifi
      pkgs.nano
      pkgs.pciutils
      pkgs.usbutils
      pkgs.iw
      pkgs.wpa_supplicant
      pkgs.alsa-utils
      pkgs.pulseaudio
      pkgs.mkpasswd
      pkgs.git
    ];
  };
}
