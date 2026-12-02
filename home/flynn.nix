{
  pkgs,
  ...
}:
{
  imports = [
    ./common
  ];

  home = {
    packages = with pkgs; [
      # development
      gh
      mongodb-compass
      okteta
      sqlitebrowser
      yaak

      # editing
      blender
      footage
      gimp
      inkscape
      mayo
      pinta
      obs-studio
    ];

    file = {
      ".local/share/user-places.xbel" = {
        force = true;
        source = ./plasma/user-places.xbel;
      };
    };
  };
}
