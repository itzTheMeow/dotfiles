{ pkgs, ... }:
{
  catppuccin = {
    accent = "mauve";
    flavor = "mocha";
  };
  cursors = {
    name = "Colloid-cursors";
    package = pkgs.colloid-cursors;
    size = 24;
  };
  fonts = {
    code = {
      name = "CommitMono";
      package = pkgs.commit-mono;
    };
    system = {
      name = "Noto Sans";
      package = pkgs.noto-fonts;
      size = 10; # just the default for KDE so we use it everywhere
    };
    terminal = {
      name = "CaskaydiaMono Nerd Font Mono";
      package = pkgs.nerd-fonts.caskaydia-mono;
    };
  };
  icons = {
    name = "Papirus-Dark";
    package = pkgs.papirus-icon-theme;
  };
  # proxy IP ranges to trust
  trustedProxies = [
    "127.0.0.0/8"
    "::1/128"
    "100.64.0.0/10"
  ];
}
