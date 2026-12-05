{
  home-manager.importUser = [
    (_: {
      programs.plasma = {
        bigscreenFavorites = [
          "chromium-browser.desktop"
          "org.kde.dolphin.desktop"
          "org.kde.kdenlive.desktop"
          "kitty.desktop"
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

  persist.kconfigFiles = [ ".config/bigscreen-favs" ];
}
