# plasma-bigscreen: add a "Media" row to the bigscreen homescreen (between
# Recent and Applications) showing apps in the AudioVideo desktop category
# (plexamp, plex-htpc, plezy, vacuum-tube, vlc), and exclude those from the
# Applications row so they don't show twice. plex-htpc gets its Categories
# patched in `nixos/_features/plex` (the snap desktop file has none).
#
# The patch tracks plasma-bigscreen v6.8.4's LauncherHome.qml; rebase it on
# upstream QML when the package bumps.
final: prev: {
  kdePackages = prev.kdePackages // {
    plasma-bigscreen = prev.kdePackages.plasma-bigscreen.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./homescreen-media-row.patch ];
    });
  };
}
