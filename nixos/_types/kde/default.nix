{
  config,
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  appletsrc = "home/${host.username}/.config/plasma-org.kde.plasma.desktop-appletsrc";
in
{
  # actually enable kde
  services.displayManager.sddm.enable = true;
  services.desktopManager.plasma6.enable = true;

  # set up qt styling
  qt = {
    enable = true;
    platformTheme = "kde";
    style = "breeze";
  };

  # portal settings
  xdg.portal = {
    enable = true;
    extraPortals = [ pkgs.kdePackages.xdg-desktop-portal-kde ];
    config.common.default = "kde";
  };

  environment.systemPackages =
    # kde system utils
    (with pkgs.kdePackages; [
      kate
      kclock
      kdenlive
      krfb
      partitionmanager
      plasma-browser-integration
    ])
    ++ (with pkgs; [
      # applets
      #TODO:pr https://github.com/NixOS/nixpkgs/pull/568875 - switch to use unstable for package once merged, also delete overlay
      plasma-applet-qalculate

      # desktop theme
      (catppuccin-kde.override {
        flavour = [ xelib.globals.catppuccin.flavor ];
        accents = [ xelib.globals.catppuccin.accent ];
        winDecStyles = [ "classic" ];
      })
    ]);
  environment.sessionVariables = {
    GTK_USE_PORTAL = "1";
  };

  home-manager.importUser = [
    ./plasma.hm.nix
  ]
  # needs persisted so the favorites writer can read it on boot
  # persisted via a symlink so kconfig can write it - only when persistence enabled
  ++ lib.optionals (config.persist.settings.device != null) [
    (hm: {
      home.file.".config/plasma-org.kde.plasma.desktop-appletsrc".source =
        hm.config.lib.file.mkOutOfStoreSymlink "${config.persist.ed.home.path}/${appletsrc}";
    })
  ];
  # ignore this file from the orphan checker since its persisted a different way
  persist.orphanIgnore = [
    "home/${appletsrc}"
  ];
  # ensure empty config file exists
  systemd.tmpfiles.rules = lib.mkIf (config.persist.settings.device != null) [
    "f ${config.persist.ed.home.path}/${appletsrc} 0644 ${host.username} users - -"
  ];

  /*
    disabled bc we have rustdesk now - will probably remove eventually
    # VNC server on Tailscale
    systemd.user.services.krfb = {
      description = "KDE Remote Frame Buffer (VNC Server)";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      environment = {
        DISPLAY = ":0";
        QT_QPA_PLATFORM = "wayland";
      };
      serviceConfig = {
        ExecStart = "${pkgs.kdePackages.krfb}/bin/krfb --nodialog";
        Restart = "on-failure";
        RestartSec = "5s";
        BusName = "org.kde.krfb";
      };
    };
    systemd.user.services.flatpak-krfb-permissions = {
      description = "Authorize KRFB for Remote Desktop";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      path = [ pkgs.flatpak ];
      # authorize the krfb service to connect to the desktop
      # https://develop.kde.org/docs/administration/portal-permissions/
      script = ''
        flatpak permission-set kde-authorized remote-desktop org.kde.krfb yes
        echo "Authorized."
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
    };
    plasma-manager:
    # allow unattended access for krfb
    configFile."krfbrc"."Security"."allowUnattendedAccess" = "true";
  */
}
