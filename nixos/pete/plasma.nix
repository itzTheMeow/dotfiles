{
  home-manager.importUser = [
    (hm: {
      programs.plasma = {
        bigscreenFavorites = [
          "chromium-browser.desktop"
          "org.kde.dolphin.desktop"
          "kitty.desktop"
        ];

        # apps to keep visible on the homescreen
        bigscreenVisibleApps = [
          "chromium-browser"
          "org.kde.dolphin"
          "kitty"
          "steam"
          "vlc"
          "plexamp"
          "plex-htpc"
          "VacuumTube"
          "plezy"
          "org.pegasus_frontend.Pegasus"
          "org.prismlauncher.PrismLauncher"
          "systemsettings"
        ];

        configFile.plasmabigscreenrc.General = {
          # enable UI navigation sound effects
          navigationSoundEnabled = true;
          # disable sleep during playback
          pmInhibitionEnabled = true;
        };
      };
    })
  ];

  persist.kconfigFiles = [
    ".config/bigscreen-favs"
    ".config/applications-blacklistrc"
  ];
}
