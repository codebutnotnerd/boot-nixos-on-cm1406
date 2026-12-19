{ config, lib, pkgs, ... }:

let
  cfg = config.tarkin;
  isKde = cfg.desktop == "kwin" || cfg.desktop == "plasma";
  isPlasma = cfg.desktop == "plasma";

  stateDir = "/var/lib/tarkin/gpu";
  maliLib = "${stateDir}/mali/lib";
  maliDeps = "${stateDir}/mali/deps";
  mali = import ./mali-pkgs.nix { inherit pkgs stateDir; wsiLayerSrc = null; };

  kdeP = pkgs.kdePackages;
  realKwin = "${lib.getBin kdeP.kwin}/bin/kwin_wayland";

  kwinShadow = pkgs.writeShellScriptBin "kwin_wayland" ''
    set -u
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}:$PATH
    rt="''${XDG_RUNTIME_DIR:-/tmp}"
    log="''${HOME:-/tmp}/tarkin-kde.log"
    say() { echo "tarkin-kwin: $*" >> "$log"; }
    mode="$(cat "$rt/tarkin-kde-render" 2>/dev/null || echo software)"
    [ -e "$rt/tarkin-kde.failed" ] && mode=software

    card=""
    for c in /sys/class/drm/card[0-9]; do
      [ -e "$c" ] || continue
      case "$(readlink -f "$c/device/driver" 2>/dev/null)" in
        *mediatek*) card="/dev/dri/$(basename "$c")"; break ;;
      esac
    done
    card="''${card:-/dev/dri/card0}"
    render=/dev/dri/renderD128
    for r in "/sys/class/drm/$(basename "$card")/device/drm"/renderD*; do
      if [ -e "$r" ]; then render="/dev/dri/$(basename "$r")"; break; fi
    done

    run_gpu() {
      (
        unset LD_PRELOAD LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER MESA_LOADER_DRIVER_OVERRIDE KWIN_COMPOSE QT_QUICK_BACKEND
        export LD_LIBRARY_PATH="${mali.niriEgl}/lib:${maliLib}:${maliDeps}"
        export QUIGON_EGL_SHIM_EXE=kwin_wayland QUIGON_DRM_PRIMARY="$card" QUIGON_DRM_RENDER="$render"
        export KWIN_DRM_DEVICES="$card" KWIN_DRM_USE_MODIFIERS=0
        if [ ! -e "${maliLib}/libgbm.so.1" ]; then export GBM_ALWAYS_SOFTWARE=1; fi
        exec "${realKwin}" "$@" 2>> "$log"
      )
    }

    run_soft() {
      unset LD_PRELOAD LD_LIBRARY_PATH
      export KWIN_COMPOSE=Q KWIN_DRM_DEVICES="$card" QT_QUICK_BACKEND=software
      exec "${realKwin}" "$@" 2>> "$log"
    }

    if [ "$mode" = gpu ]; then
      start=$SECONDS
      say "starting kwin_wayland on the Mali GPU ($card, $render)"
      run_gpu "$@"
      rc=$?
      if [ $((SECONDS - start)) -ge 20 ]; then exit "$rc"; fi
      say "kwin_wayland on the GPU stopped after $((SECONDS - start)) s (code $rc); software rendering from now on"
      : > "$rt/tarkin-kde.failed"
    fi
    say "starting kwin_wayland with software rendering (QPainter)"
    run_soft "$@"
  '';

  launcherSource = pkgs.writeText "kwin-launcher.c" ''
    #include <unistd.h>

    int main(int argc, char **argv)
    {
      (void)argc;
      return execv("${kwinShadow}/bin/kwin_wayland", argv);
    }
  '';

  kwinLauncher = pkgs.runCommandCC "kwin_wayland" { } ''
    mkdir -p $out/bin
    cc -x c -o $out/bin/kwin_wayland ${launcherSource}
  '';

  session = pkgs.writeShellScriptBin "tarkin-kde-session" ''
    set -u
    mode="''${1:-software}"
    rt="$XDG_RUNTIME_DIR"
    log="$HOME/tarkin-kde.log"
    [ -f "$log" ] && mv -f "$log" "$log.old"
    exec 2>> "$log"
    state="$HOME/.local/state/tarkin"
    if [ "$mode" = gpu ] && [ -e "$state/kwin-gpu-hung" ]; then
      echo "tarkin-kde: software rendering, because KWin hung on the GPU before (delete $state/kwin-gpu-hung to try the GPU again)" >&2
      mode=software
    fi
    echo "$mode" > "$rt/tarkin-kde-render"
    rm -f "$rt/tarkin-kde.failed"
    set +u
    [ -r /etc/set-environment ] && . /etc/set-environment
    set -u
    export XDG_CURRENT_DESKTOP=KDE XDG_SESSION_DESKTOP=KDE XDG_SESSION_TYPE=wayland KDE_FULL_SESSION=true
    export QT_QUICK_BACKEND=software LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
    if [ "$mode" = gpu ]; then
      [ -r "$rt/tarkin-kwin-watchdog.pid" ] && kill "$(cat "$rt/tarkin-kwin-watchdog.pid")" 2>/dev/null
      (
        export PATH=${lib.makeBinPath [ pkgs.systemd pkgs.procps pkgs.coreutils pkgs.gnugrep ]}:$PATH
        sleep 90
        fails=0
        gone=0
        while :; do
          if ! pgrep -u "$(id -u)" -f kwin_wayland >/dev/null 2>&1; then
            gone=$((gone + 1))
            [ "$gone" -ge 3 ] && exit 0
            sleep 5
            continue
          fi
          gone=0
          out="$(busctl --user --timeout=5 call org.kde.KWin /KWin org.freedesktop.DBus.Peer Ping 2>&1)" && fails=0 || {
            if echo "$out" | grep -qiE 'timeout|timed out'; then fails=$((fails + 1)); else fails=0; fi
          }
          if [ "$fails" -ge 4 ]; then
            mkdir -p "$state"
            date > "$state/kwin-gpu-hung"
            echo "tarkin-kde: KWin did not answer for about 30 s; restarting the session on software rendering" >&2
            pkill -KILL -u "$(id -u)" -f kwin_wayland
            exit 0
          fi
          sleep 3
        done
      ) &
      echo $! > "$rt/tarkin-kwin-watchdog.pid"
    fi
    ${if isPlasma
      then "exec ${kdeP.plasma-workspace}/bin/startplasma-wayland"
      else "exec ${kwinShadow}/bin/kwin_wayland --exit-with-session ${pkgs.foot}/bin/foot"}
  '';
in
{
  options.tarkin.plasma.sessionCommand = lib.mkOption {
    type = lib.types.str;
    internal = true;
    readOnly = true;
    description = "Command that starts the KDE session (argument: gpu or software).";
    default = "${session}/bin/tarkin-kde-session";
  };

  config = lib.mkMerge [
    (lib.mkIf isKde {
      environment.systemPackages = [ kdeP.kwin pkgs.foot ];

      environment.etc."xdg/kxkbrc".text = ''
        [Layout]
        LayoutList=${cfg.keymap}
        Use=true
      '';
    })

    (lib.mkIf isPlasma {
      services.desktopManager.plasma6.enable = true;
      security.wrappers.kwin_wayland.source = lib.mkForce "${kwinLauncher}/bin/kwin_wayland";
      environment.systemPackages = [ pkgs.fastfetch ];

      environment.etc."xdg/kscreenlockerrc".text = ''
        [Daemon]
        Autolock=false
        LockOnResume=false
        Timeout=0
      '';

      environment.etc."systemd/user/akonadi_control.service".source = "/dev/null";

      environment.etc."xdg/ksplashrc".text = ''
        [KSplash]
        Engine=none
        Theme=None
      '';

      environment.etc."xdg/baloofilerc".text = ''
        [Basic Settings]
        Indexing-Enabled=false
      '';

      environment.etc."xdg/kdeglobals".text = ''
        [General]
        ColorScheme=BreezeDark

        [KDE]
        LookAndFeelPackage=org.kde.breezedark.desktop
        AnimationDurationFactor=0
      '';

      environment.etc."xdg/kwinrc".text = ''
        [Plugins]
        blurEnabled=false
        contrastEnabled=false
        fadeEnabled=false
        fadingpopupsEnabled=false
        scaleEnabled=false
        squashEnabled=false
        slidingpopupsEnabled=false
        loginEnabled=false
        logoutEnabled=false
        maximizeEnabled=false

        [Compositing]
        AllowTearing=false
      '';
      programs.bash.interactiveShellInit = ''
        if [ -n "''${KONSOLE_VERSION:-}" ]; then ${pkgs.fastfetch}/bin/fastfetch; fi
      '';
    })
  ];
}
