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
        opSecretsPrefix = lib.mkOption {
          default = "op://Private";
          type = lib.types.str;
          description = "Path prepended to secret URIs without one.";
        };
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
                  keys = lib.mkOption {
                    type = lib.types.attrsOf lib.types.str;
                    # handle key prefixes
                    apply =
                      let
                        normalize = lib.mapAttrs (
                          _: uri:
                          if lib.hasPrefix "/" uri then
                            prefix + uri
                          else if lib.hasPrefix "op://" uri then
                            uri
                          else
                            throw "${name}: secret URI `${uri}` is neither an absolute `op://` URL nor a relative `/item/path`"
                        );
                        prefix = config.sops.opSecretsPrefix;
                      in
                      v: builtins.deepSeq (normalize v) (normalize v);
                  };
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
