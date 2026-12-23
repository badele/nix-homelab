{
  pkgs,
  ...
}:
{
  imports = [
  ];

  # Yubikey
  services.udev.packages = [ pkgs.yubikey-personalization ];

  # Yubikey GPG card mode
  services.pcscd.enable = true;

  security.sudo.wheelNeedsPassword = false;
  security.pam.services = {
    swaylock = { };
  };
  # NixOS 26.11: FUSE (fusermount3 wrapper, /etc/fuse.conf) is now opt-in,
  # userAllowOther alone no longer has any effect.
  programs.fuse.enable = true;
  programs.fuse.userAllowOther = true;

  environment.systemPackages = with pkgs; [
    cryptsetup
  ];
}
