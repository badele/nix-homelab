{
  config,
  lib,
  pkgs,
  ...
}:
{
  programs.rofi = {
    enable = true;
    # theme = "solarized";
    settings = {
      modi = "drun";
      # stylix (release-26.11) also sets settings.font: our explicit choice wins
      font = lib.mkForce "Source Code Pro 18";
      "show-icons" = true;
      "icon-theme" = "Papirus";
    };

  };
}
