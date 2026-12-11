{
  host,
  pkgs,
  xelib,
  ...
}:
let
  plexHtpc = xelib.injectCursorsFHS pkgs.plex-htpc;
in
{
  environment.systemPackages = [
    pkgs.plexamp

    # plex, depending on the type of device
    (
      if (builtins.elem "console" host.type) then
        (pkgs.symlinkJoin {
          name = "plex-htpc-final";
          paths = [ plexHtpc ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          # add category to the desktop file
          postBuild = ''
            f=$out/share/applications/plex-htpc.desktop
            rm "$f"
            if grep -q '^Categories=' "${plexHtpc}/share/applications/plex-htpc.desktop"; then
              sed 's|^Categories=.*|Categories=AudioVideo;|' \
                "${plexHtpc}/share/applications/plex-htpc.desktop" > "$f"
            else
              cp "${plexHtpc}/share/applications/plex-htpc.desktop" "$f"
              printf 'Categories=AudioVideo;\n' >> "$f"
            fi
          '';
        })
      else
        (xelib.injectCursorsFHS pkgs.plex-desktop)
    )
  ];

  # configure input map for controller
  home-manager.importUser = [
    (hm: { xdg.dataFile."plex/inputmaps/keyboard.json".source = ./inputmap-keyboard.json; })
  ];

  persist.ed.home.userDirectories = [
    ".config/Plexamp"
  ];
}
