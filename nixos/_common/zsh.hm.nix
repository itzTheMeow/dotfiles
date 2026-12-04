{
  config,
  hm,
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  # if current user is the "main" account and should host the daemon
  atuinEnableDaemon = hm.config.home.username == host.username;

  initExtra = ''
    clear
    # source the secure shellfish file if present
    [ -f "$HOME/.shellfishrc" ] && source "$HOME/.shellfishrc"

    # run fastfetch outside of vscode
    [ "$TERM_PROGRAM" != "vscode" ] && ${pkgs.fastfetch}/bin/fastfetch
  '';
in
{
  programs = {
    bash = {
      enable = true;
      bashrcExtra = initExtra;
      historyControl = [ "ignoreboth" ];
      historyFileSize = 0;
      historySize = 100;
      # auto update window size variables
      shellOptions = [ "checkwinsize" ];
    };
    zsh = {
      enable = true;
      initContent = ''
        bindkey  "^[[H"   beginning-of-line
        bindkey  "^[[F"   end-of-line
        bindkey  "^[[3~"  delete-char

        ${pkgs.nix-your-shell}/bin/nix-your-shell zsh | source /dev/stdin

        ${initExtra}
      '';
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
      history = {
        # actual zsh history is (mostly) disabled so atuin can do its thing
        size = 100;
        save = 0;
        share = false;
      };
    };
    dircolors.enable = true;

    atuin = {
      enable = true;
      daemon.enable = atuinEnableDaemon;
      settings = {
        key_path = config.sops.groupPaths.atuin.key;
        update_check = false;
        sync_frequency = "10s";
        search_mode = "daemon-fuzzy";
        filter_mode_shell_up_key_binding = "host"; # default to current host history
        workspaces = true; # enable git repo filtering
        enter_accept = true;

        # configure non-main daemons to use the main one
        daemon = hm.lib.mkIf (!atuinEnableDaemon) {
          enabled = true;
          socket_path = "/run/user/1000/atuin.sock";
        };
      }
      // lib.optionalAttrs (xelib.apps ? atuin-server) {
        auto_sync = true;
        sync_address = xelib.apps.atuin-server.url;
      };
      forceOverwriteSettings = true;
    };
  };

  # when ATUIN_HOME is set, config.toml is only ever read from $ATUIN_HOME
  # point ATUIN_CONFIG_DIR back at the HM-managed config so it stays
  home.sessionVariables.ATUIN_CONFIG_DIR = "${hm.config.xdg.configHome}/atuin";

  systemd.user.services.atuin-daemon.Service.Environment = [
    "ATUIN_HOME=${config.environment.sessionVariables.ATUIN_HOME}"
    "ATUIN_CONFIG_DIR=${hm.config.home.sessionVariables.ATUIN_CONFIG_DIR}"
  ];
}
