{ ... }:
{
  home = {
    file = {
      ".local/share/user-places.xbel" = {
        force = true;
        source = ./plasma/user-places.xbel;
      };
    };
  };
}
