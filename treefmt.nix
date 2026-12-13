{ ... }:
{
  projectRootFile = "flake.nix";

  # pedantix runs nixfmt
  programs.pedantix = {
    enable = true;
    settings = {
      attrs.sort = false;
      args.sort = true;
      inherits.sort = true; # sort names inside inherit blocks
    };
  };
  programs.gofmt.enable = true;
  programs.prettier.enable = true;
  programs.shfmt.enable = true;
}
