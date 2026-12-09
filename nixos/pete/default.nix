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

  #!! TEMPORARY FOR TESTING
  #systemd.services.home-manager-tv.serviceConfig.TimeoutStartSec = pkgs.lib.mkForce "10s";

  persist.settings.wipeOnBoot.enable = true;
  persist.ed = {
    persist = {
      directories = [
        "/etc/NetworkManager/system-connections"
        {
          var = {
            lib = [
              "bluetooth"
              "tailscale"
            ];
          };
        }
      ];
    };
  };
}
