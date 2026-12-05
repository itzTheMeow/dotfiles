{
  config,
  host,
  lib,
  ...
}:
let
  bigscreenfavs = "home/${host.username}/.config/bigscreen-favs";
in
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
  ]
  # bigscreen-favs is kconfig-managed (temp file + rename writes),
  # so it needs the same out-of-store symlink treatment as appletsrc
  ++ lib.optionals (config.persist.settings.device != null) [
    (hm: {
      home.file.".config/bigscreen-favs".source =
        hm.config.lib.file.mkOutOfStoreSymlink "${config.persist.ed.home.path}/${bigscreenfavs}";
    })
  ];

  # basically the same as appletsrc
  persist.orphanIgnore = [ "home/${bigscreenfavs}" ];
  systemd.tmpfiles.rules = lib.mkIf (config.persist.settings.device != null) [
    "f ${config.persist.ed.home.path}/${bigscreenfavs} 0644 ${host.username} users - -"
  ];
}
