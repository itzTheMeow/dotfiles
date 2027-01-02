{
  config,
  host,
  ...
}:
{
  home-manager.importUser = [
    (_: {
      programs.thunderbird = {
        enable = true;
        profiles.default.isDefault = true;
      };
      catppuccin.thunderbird.enable = true;
    })
  ];

  persist.sync.thunderbird = ".thunderbird";
  # dont sync the profile's locks
  systemd.tmpfiles.rules = [
    "f ${config.persist.settings.dir}/sync/thunderbird/.stignore 0644 ${host.username} users - lock\\n.parentlock\\nparent.lock"
  ];
}
