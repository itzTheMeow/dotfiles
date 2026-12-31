{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.siyuan ];

  # 1Password unlock plugin
  environment.sessionVariables.SIYUAN_MASTER_PASSWORD_OP = "op://Private/65oqfbkcvggpgjuufzn44pj5ei/password";
  home-manager.importUser = [
    (hm: {
      xdg.dataFile."siyuan-data/data/plugins/siyuan-op-unlock" = {
        source = pkgs.siyuan-op-unlock;
        recursive = true;
      };

      # keep plugin enable state out of workspace sync
      xdg.dataFile."siyuan-data/data/.siyuan/syncignore".text = ''
        /storage/petal/petals.json
        /storage/bazaar.json
      '';
      # needs to be editable
      home.hijackEditable."${hm.config.xdg.dataHome}/siyuan-data/data/.siyuan/syncignore" = { };
    })
  ];

  persist.ed.home.userDirectories = [
    ".config/siyuan" # app settings
    ".config/SiYuan-Electron" # electron data
    ".local/share/siyuan-data" # actual workspace data
  ];
}
