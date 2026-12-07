{ pkgs, ... }:

{
  imports = [ ./extras ];

  programs.appimage = {
    enable = true;
    binfmt = true;
  };

  tarkin.keymap = "fr";
  tarkin.desktop = "plasma";

  time.timeZone = "Europe/Paris";

  environment.systemPackages = with pkgs; [
    firefox
  ];
}
