{
  config,
  inputs,
  pkgs,
  xelib,
  ...
}:
{
  home = {
    stateVersion = "25.11"; # not to be changed
    #TODO:pr https://github.com/nix-community/home-manager/pull/8865 i insist - this can be disabled once merged
    enableNixpkgsReleaseCheck = false;
    shellAliases = {
      # basic
      ls = "ls --color=auto";
      la = "ls -A";
      ll = "ls -alF";
      grep = "grep --color=auto";
      txz = "tar -cJf";
      qmv = "qmv -ospaces"; # use spaces for qmv
      cdtemp = "cd $(mktemp -d) && pwd";

      # shortcuts
      sc = "sudo systemctl";
      scu = "systemctl --user";
    };
  };
  programs.home-manager.enable = true; # manage itself
  # catppuccin settings
  catppuccin = {
    enable = true;
    autoEnable = false;
    inherit (xelib.globals.catppuccin) accent flavor;
    # use whiskers from nixpkgs
    sources = inputs.catppuccin.packages.${pkgs.stdenv.hostPlatform.system}.overrideScope (
      _: _: {
        whiskers = pkgs.catppuccin-whiskers;
      }
    );
  };
}
