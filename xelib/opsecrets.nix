let
  opt =
    isNixOS:
    {
      config,
      hostname,
      lib,
      self,
      ...
    }:
    {
      options.sops = {
        opSecrets = lib.mkOption {
          default = { };
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }@module:
              {
                options = {
                  format = lib.mkOption {
                    default = config.sops.defaultSopsFormat;
                    # type of file to use
                    type = lib.types.enum [
                      "yaml"
                      "json"
                      "dotenv"
                    ];
                  };
                  # full path derived from the relative one, for ease of use
                  fullPath = lib.mkOption {
                    default = "${self}/${module.config.path}";
                    readOnly = true;
                    type = lib.types.str;
                  };
                  keys = lib.mkOption { type = lib.types.attrsOf lib.types.str; }; # secret URIs
                  # file path, relative to the root of the repo
                  path = lib.mkOption {
                    default = "sops/${hostname}/${lib.optionalString (!isNixOS) "user_"}${name}.${
                      # set extension to .env for dotenv
                      if module.config.format == "dotenv" then "env" else module.config.format
                    }";
                    type = lib.types.str;
                  };
                };
              }
            )
          );
        };
      };
    };
in
{
  homeManagerModule = opt false;
  nixosModule = opt true;
}
