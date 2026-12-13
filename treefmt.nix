{ ... }:
{
  projectRootFile = "flake.nix";

  # pedantix runs nixfmt
  programs.pedantix = {
    enable = true;
    settings = {
      attrs.sort = false;
      attrs.flatten = true; # collapse single attrsets into attrpaths
      args.sort = true;
      inherits.sort = true; # sort names inside inherit blocks
      lets.sort = true; # sorts let...in
      lets.first = [
        "app"
        "cfg"
      ];
      files = [
        {
          pattern = "features.nix";
          lists.sort = true;
        }
      ];
      overrides = [
        {
          path = "hosts.*.type";
          lists.sort = true;
        }
      ];
    };
  };
  programs.gofmt.enable = true;
  programs.prettier.enable = true;
  programs.shfmt.enable = true;
}
