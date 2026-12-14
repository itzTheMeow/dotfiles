{
  config,
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  inherit (lib) mkOption types;
  codeHostNames = builtins.attrNames codeHosts;
  # invert `git.keys`: domain -> sops secret field names
  codeHosts = lib.zipAttrsWith (_: lib.concatLists) (
    builtins.attrValues (
      lib.mapAttrs (keyName: key: lib.genAttrs key.hosts (_: [ keyName ])) config.git.keys
    )
  );
  # dotfiles' own code-host keys - satellite repos set `git.useDefaultKeys`
  # false and provide their own via `git.keys`
  defaultKeys = {
    github_auth = {
      hosts = [ "github.com" ];
      uri = "/royxpwncznclgwwbtp5gq4syle/public key";
    };
    github_signing = {
      hosts = [ "github.com" ] ++ lib.optional (xelib.apps ? forgejo) xelib.apps.forgejo.domain;
      uri = "/brpzxia4pb2uk7ujbyf3nj7qci/public key";
    };
  }
  // lib.optionalAttrs (xelib.apps ? forgejo) {
    forgejo = {
      hosts = [ xelib.apps.forgejo.domain ];
      uri = "/hgsv724d4jvdaqfljg664v62aq/public key";
    };
  };
  knownHosts = lib.concatMapAttrs (
    name:
    { hostNames, keys }:
    lib.listToAttrs (
      map (
        key:
        lib.nameValuePair "${name}-${lib.head (lib.splitString " " key)}" {
          inherit hostNames;
          publicKey = key;
        }
      ) keys
    )
  ) sshHostKeys;
  # user-level known_hosts
  knownHostsText = lib.concatStrings (
    lib.concatMap (
      { hostNames, keys }: map (key: "${lib.concatStringsSep "," hostNames} ${key}\n") keys
    ) (lib.attrValues sshHostKeys)
  );
  # code host ssh keys
  sshHostKeys = {
    github = {
      hostNames = [ "github.com" ];
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk="
        "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg="
      ];
    };
    forgejo-xela = {
      hostNames = [ "forge.xela.codes" ];
      keys = [
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQChJzqTliWLL2pYsx20F0nWWgZm7bvh9XcdguduLpD9I8Y1o+7ObuK8aXyrC+XcStIWZIVpoDfIaPivCTF9omVvoYRSVr5rE8XW8N6BuhrnMaamAqK0X/qED01RbUbjLycpISkJOyE3+lSXYXaZRCdoWayCgMdjzl/rJH67a0I8tvFttjRBvxvAK6rGq4T2k9vzvuYxgWzpFMCzWu2gil++wDR3U0mpxcr2dV4N4/K/rFpUakK8AMVniFzSP5+Y+1Z2Jxj6XJXP6FOLD2huCzS1skDomVaYBDGTFgzZ186OzSkQcIxghxwZ5w419R2oxoEl1oSbRpHyB6w/LScXTNInE/cb6K9KuoedthaxfoxmX0R/m/1RJTN2SS+AOeNOfh62jG/IUrVUpxY95rDQP2FfeGusTUALlY6gpR09iOjBqKXJvAkSvp75iGXxUTScFDWP3NtX4NpSKjzztjKYh3XrnKur76Ckl0UyCcKmhZ8VXyMujAjMUCMSUJ56DTz03aJe/hJ77HwDB0k3z4WTLtbvQRN1CCofgW3Nwb9shonr494jc/YVDZdKPQpSiVbVO7v7psC58SLqVrBDdc3/S5n1FGtnI/GG76m8nP4j0f8J9KYNLcHgCpYSPcxvlPEDtJ2O6r7P+Omwn7E0UiIw/14ebJKWS3X6tyLOXBG+fKCC/w=="
      ];
    };
  };
in
{
  options.git = {
    user = {
      name = mkOption {
        type = types.str;
        default = "Meow";
        description = "Git committer name.";
      };
      email = mkOption {
        type = types.str;
        default = "github@${xelib.domain}";
        description = "Git committer email.";
      };
    };
    useDefaultKeys = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to declare the dotfiles' default code-host keys.
        Satellite repos set this false and provide their own via `git.keys`.
      '';
    };
    keys = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            hosts = mkOption {
              type = types.listOf types.str;
              description = "Code host domains that offer this key as an identity.";
            };
            uri = mkOption {
              type = types.str;
              description = "1Password URI for the key.";
            };
          };
        }
      );
      default = { };
      description = ''
        Code-host ssh keys for this repo. Every key is declared as a
        `sops.groups.git_ssh` entry (owner: host user) and offered as an
        ssh identity under each of its `hosts` on desktops.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf config.git.useDefaultKeys {
      git.keys = lib.mkDefault defaultKeys;
    })
    {
      sops.groups.git_ssh = {
        # scoped read-only deploy key for nvstly dotfiles repo - needed by every consumer
        nvstly_deploy = {
          value = "op://NVSTly/yrzxyhogbfzbaasgginj4j6ria/private key";
          owner = host.username;
        };
      }
      // lib.mapAttrs (_: key: {
        value = key.uri;
        owner = host.username;
      }) config.git.keys;

      programs.ssh.knownHosts = knownHosts;

      # putting system-wide git-related packages here too
      environment.systemPackages = with pkgs; [
        lazygit
      ];

      # system-wide so both user and root (nix daemon) git fetches can resolve the repo URL
      programs.ssh.extraConfig = ''
        Host nvstly-dotfiles
          HostName github.com
          User git
          HostKeyAlias github.com
          IdentityFile ${config.sops.groupPaths.git_ssh.nvstly_deploy}
          IdentitiesOnly yes
          StrictHostKeyChecking accept-new
      '';

      home-manager.importUser = [
        (_: {
          programs.git = {
            enable = true;
            settings = {
              inherit (config.git) user;

              pull.rebase = false;
              init.defaultBranch = "master";
            };
          };
        })
        (hm: {
          programs.ssh.settings = lib.optionalAttrs xelib.isDesktop (
            lib.genAttrs codeHostNames (
              domain:
              hm.lib.hm.dag.entryBefore [ "*" ] {
                IdentityFile = map (key: config.sops.groupPaths.git_ssh.${key}) codeHosts.${domain};
                IdentitiesOnly = true;
              }
            )
          );

          # common/ssh makes this hijackEditable
          home.file.".ssh/known_hosts".text = knownHostsText;
        })
      ];
    }
  ];
}
