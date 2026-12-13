{ ... }:
{
  xdg = {
    # manage mimeapps.list and overwrite it if changed
    mimeApps.enable = true;
    configFile."mimeapps.list".force = true;
  };
}
