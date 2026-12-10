{
  host,
  lib,
  pkgs,
  ...
}:
{
  boot.loader = {
    systemd-boot = {
      enable = true;
      memtest86.enable = true;
    };
    timeout = 3;
    efi.canTouchEfiVariables = true;
  };

  # most of this is from this PR: https://github.com/NixOS/nixpkgs/pull/428353
  # and this VM: https://git.allpurposem.at/mat/bigscreen-waydroid-vm/src/commit/d5a30a4cc69065a84c4ae16b59b54d8b06174347/configuration.nix
  services = {
    displayManager = {
      autoLogin = {
        enable = true;
        user = host.username;
      };
      defaultSession = "plasma-bigscreen-wayland";
      sessionPackages = [ pkgs.kdePackages.plasma-bigscreen ];
    };
  };

  # custom hostname for this device
  networking.hostName = lib.mkForce "tv2";

  xdg.portal.configPackages = [ pkgs.kdePackages.plasma-bigscreen ];
  environment.systemPackages = [ pkgs.kdePackages.plasma-bigscreen ];
  programs.kdeconnect.enable = true; # required for bigscreen to launch

  persist.settings.wipeOnBoot.enable = true;

  # allow emergency recovery without enabling normal root login
  boot.initrd.systemd.emergencyAccess = true;
  systemd.services = {
    emergency.environment.SYSTEMD_SULOGIN_FORCE = "1";
    rescue.environment.SYSTEMD_SULOGIN_FORCE = "1";
  };

  persist.ed = {
    home = {
      userDirectories = [
        ".local"
        ".wine"
        "Documents"
        "Downloads"
        "Pictures"
        "Videos"
      ];
    };
  };
}
