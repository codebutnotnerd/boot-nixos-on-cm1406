{ config, lib, pkgs, ... }:

let
  cfg = config.tarkin;
  gpu = cfg.gpu;

  stateDir = "/var/lib/tarkin/gpu";
  maliLib = "${stateDir}/mali/lib";
  maliDeps = "${stateDir}/mali/deps";

  wsiLayerSrc = builtins.fetchGit {
    url = "https://gitlab.freedesktop.org/mesa/vulkan-wsi-layer.git";
    rev = "f5148d4f8c541f8aeddc88170b9e2dbbea2e8b43";
    allRefs = true;
  };

  mali = import ./mali-pkgs.nix {
    inherit pkgs stateDir;
    wsiLayerSrc = if gpu.gpuapp.enable then wsiLayerSrc else null;
  };

  depDirs = map (p: "${lib.getLib p}/lib") ([
    pkgs.stdenv.cc.cc
    pkgs.libdrm
    pkgs.wayland
    pkgs.libffi
    pkgs.zlib
    pkgs.expat
  ] ++ gpu.extraLibraries);

  pythonLief = pkgs.python3.withPackages (ps: [ ps.lief ]);
  patcher = ./src/patch-relr.py;
  toolsPath = lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.binutils ];

  keyTools = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.unsafeDiscardStringContext
    (builtins.concatStringsSep " " (map baseNameOf [ pythonLief.outPath "${patcher}" mali.probes.outPath mali.eglShim.outPath ]))));

  fromTemplate = name: template: vars: pkgs.runCommand name { } ''
    mkdir -p $out/bin
    substitute ${template} $out/bin/${name} ${lib.concatStringsSep " " (lib.mapAttrsToList
      (k: v: "--subst-var-by ${k} ${lib.escapeShellArg (toString v)}") ({ bash = pkgs.bash; } // vars))}
    chmod 755 $out/bin/${name}
    patchShebangs $out/bin
  '';

  rawLibmali = gpu.librarySource;

  maliSetup = fromTemplate "tarkin-mali-setup" ./src/mali-setup.in {
    SRC = rawLibmali;
    STATE = stateDir;
    TOOLS = toolsPath;
    KEY = keyTools;
    PATCHER = "${patcher}";
    PROBES = mali.probes;
    SHIM = "${mali.eglShim}/lib/egl-mali-shim.so";
    DEPDIRS = lib.concatStringsSep " " depDirs;
    PYTHON = "${pythonLief}/bin/python3";
  };

  hyprlandMali = fromTemplate "hyprland-mali" ./src/hyprland-mali.in {
    MALI = maliLib;
    DEPS = maliDeps;
    SHIM = "${mali.eglShim}/lib/egl-mali-shim.so";
    HYPRLAND = config.programs.hyprland.package;
  };

  niriStart = fromTemplate "niri-start" ./src/niri-start.in {
    EGL_DIR = "${mali.niriEgl}/lib";
    DEPS = maliDeps;
    PATH = lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep config.programs.niri.package config.programs.hyprland.package ];
  };

  gpuCheck = fromTemplate "tarkin-gpu-check" ./src/gpu-check.in {
    TOOLS = toolsPath;
    STATE = stateDir;
    SRC = rawLibmali;
    PROBES = mali.probes;
    SHIM = "${mali.eglShim}/lib/egl-mali-shim.so";
    WRAPPER = if cfg.desktop == "hyprland" then "${hyprlandMali}/bin/hyprland-mali" else "/nonexistent/hyprland-mali";
  };

  vkRoot = pkgs.runCommand "tarkin-vulkan" { } ''
    mkdir -p $out
    ln -s ${mali.icdJson} $out/mali_icd.json
    ln -s ${mali.wsiLayer}/layer $out/layer
  '';
  gpuapp = fromTemplate "gpuapp" ./src/gpuapp.in { VK = vkRoot; DEPS = maliDeps; };
  firefoxGpu = pkgs.writeShellScript "gpuapp-firefox" ''
    mkdir -p "$HOME/.mozilla/gpuapp"
    export MOZ_NO_REMOTE=1
    exec ${gpuapp}/bin/gpuapp firefox --no-remote --profile "$HOME/.mozilla/gpuapp" "$@"
  '';
in
{
  options.tarkin.gpu = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Prepare the Mali-G57 driver (libmali copied from ChromeOS by the installer) at boot, and let the
        desktop (tarkin.desktop = "hyprland" or "niri") use the GPU when it is ready.
      '';
    };
    librarySource = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/tarkin/libmali-chromeos.so";
      description = "Where the installer put the raw ChromeOS libmali.";
    };
    extraLibraries = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ pkgs.llvmPackages.libcxx ];
      example = lib.literalExpression "[ pkgs.libgbm ]";
      description = ''
        Packages providing libraries that libmali needs and that are not already available
        (tarkin-mali-setup lists the missing ones in /var/lib/tarkin/gpu/failed).
      '';
    };
    gpuapp.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        `gpuapp PROGRAM`: run one Wayland program on the GPU (Mesa Zink on libmali's Vulkan driver, through
        ARM's vulkan-wsi-layer, fetched from gitlab.freedesktop.org at build time). Needs
        /dev/dma_heap/system in the kernel.
      '';
    };

    gpuapp.firefoxLauncher = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        With gpuapp.enable: add a "Firefox (GPU)" menu entry. It uses its own profile
        (~/.mozilla/gpuapp), so it runs next to the normal Firefox without joining it.
      '';
    };
    gpuapp.launchers = lib.mkOption {
      default = [ ];
      example = lib.literalExpression ''[ { name = "mpv (GPU)"; command = "mpv --gpu-context=wayland"; icon = "mpv"; } ]'';
      description = "With gpuapp.enable: extra menu entries, each one runs `gpuapp COMMAND`.";
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption { type = lib.types.str; };
          command = lib.mkOption { type = lib.types.str; };
          icon = lib.mkOption { type = lib.types.str; default = "applications-graphics"; };
        };
      });
    };

    readyFile = lib.mkOption { type = lib.types.str; internal = true; readOnly = true; default = "${stateDir}/ready"; };
    desktopCommand = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      description = "Command that starts the desktop on the Mali GPU (empty when tarkin.desktop = none).";
      default =
        if cfg.desktop == "hyprland" then "${hyprlandMali}/bin/hyprland-mali"
        else if cfg.desktop == "niri" then "env LD_LIBRARY_PATH=${maliLib} LD_PRELOAD=${mali.eglShim}/lib/egl-mali-shim.so ${niriStart}/bin/niri-start"
        else "";
    };
  };

  config = lib.mkIf gpu.enable {
    systemd.tmpfiles.rules = [ "d /var/lib/tarkin 0755 root root -" ];

    systemd.services.tarkin-mali-setup = {
      description = "Prepare the Mali-G57 userspace driver (libmali from ChromeOS)";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" "tarkin-modules.service" "systemd-udev-settle.service" "systemd-modules-load.service" ];
      before = [ "tarkin-console.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${maliSetup}/bin/tarkin-mali-setup";
        TimeoutStartSec = 300;
      };
    };

    environment.systemPackages = [ maliSetup gpuCheck ]
      ++ lib.optionals gpu.gpuapp.enable (
        lib.optional gpu.gpuapp.firefoxLauncher (pkgs.makeDesktopItem {
          name = "gpuapp-firefox";
          desktopName = "Firefox (GPU)";
          exec = "${firefoxGpu} %U";
          icon = "firefox";
          categories = [ "Network" "WebBrowser" ];
        })
        ++ map (l: pkgs.makeDesktopItem {
          name = "gpuapp-" + lib.toLower (lib.replaceStrings [ " " "(" ")" ] [ "-" "" "" ] l.name);
          desktopName = l.name;
          exec = "${gpuapp}/bin/gpuapp ${l.command}";
          icon = l.icon;
          categories = [ "Utility" ];
        }) gpu.gpuapp.launchers
      )
      ++ lib.optional cfg.gpu.gpuapp.enable gpuapp
      ++ lib.optionals cfg.gpu.gpuapp.enable [ pkgs.mesa-demos pkgs.vulkan-tools ]
      ++ lib.optional (cfg.desktop == "hyprland") hyprlandMali;

    services.udev.extraRules = lib.mkIf gpu.gpuapp.enable ''
      SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="video", MODE="0660"
    '';
  };
}
