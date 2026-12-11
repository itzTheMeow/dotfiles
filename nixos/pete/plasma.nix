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

        # the remote's menu button emits the "Menu" keysym; upstream's
        # "Toggle Bigscreen Tasks Overview" action (bound to it by default)
        # is registered but orphaned in 6.8.x - nothing consumes the emitted
        # toggleTasksOverlay signal - so free the key and use it to close the
        # current window instead
        shortcuts = {
          plasmashell."Toggle Bigscreen Tasks Overview" = "none,Menu,Toggle Bigscreen Tasks Overview";
          kwin."Window Close" = "Alt+F4\tMenu,Alt+F4,Window Close";
        };
      };
    })
  ];

  persist.kconfigFiles = [
    ".config/bigscreen-favs"
    ".config/applications-blacklistrc"
  ];
}
