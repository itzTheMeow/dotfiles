{ ... }:
{
  projectRootFile = "flake.nix";
  programs = {
    # pedantix runs nixfmt
    pedantix = {
      enable = true;
      settings = {
        attrs = {
          sort = false;
          flatten = true; # collapse single attrsets into attrpaths
          #merge = true; # fold shared attrpath prefixes into nested sets
        };
        args.sort = true;
        inherits.sort = true; # sort names inside inherit blocks
        lets = {
          sort = true; # sorts let...in
          first = [
            "app"
            "cfg"
          ];
        };
        files = [
          {
            pattern = "features.nix";
            lists.sort = true;
          }
          {
            pattern = "xelib/globals.nix";
            attrs.sort = true;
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
    gofmt.enable = true;
    prettier.enable = true;
    shfmt.enable = true;
  };
}
