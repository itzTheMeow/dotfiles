{
  config,
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  gitSecrets = {
    sops.groups.git_ssh = {
      github_auth = {
        value = "op://Private/royxpwncznclgwwbtp5gq4syle/public key";
        owner = host.username;
      };
      github_signing = {
        value = "op://Private/brpzxia4pb2uk7ujbyf3nj7qci/public key";
        owner = host.username;
      };
      # scoped read-only deploy key for nvstly dotfiles repo
      nvstly_deploy = {
        value = "op://NVSTly/yrzxyhogbfzbaasgginj4j6ria/private key";
        owner = host.username;
      };
    }
    // lib.optionalAttrs (xelib.apps ? forgejo) {
      forgejo = {
        value = "op://Private/hgsv724d4jvdaqfljg664v62aq/public key";
        owner = host.username;
      };
    };
  };

  codeHosts = {
    "github.com" = [
      config.sops.groupPaths.git_ssh.github_auth
      config.sops.groupPaths.git_ssh.github_signing
    ];
  }
  // lib.optionalAttrs (xelib.apps ? forgejo) {
    ${xelib.apps.forgejo.domain} = [
      config.sops.groupPaths.git_ssh.forgejo
      config.sops.groupPaths.git_ssh.github_signing
    ];
  };

  codeHostNames = builtins.attrNames codeHosts;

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
    forge = {
      hostNames = [ "forge.xela.codes" ];
      keys = [
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQChJzqTliWLL2pYsx20F0nWWgZm7bvh9XcdguduLpD9I8Y1o+7ObuK8aXyrC+XcStIWZIVpoDfIaPivCTF9omVvoYRSVr5rE8XW8N6BuhrnMaamAqK0X/qED01RbUbjLycpISkJOyE3+lSXYXaZRCdoWayCgMdjzl/rJH67a0I8tvFttjRBvxvAK6rGq4T2k9vzvuYxgWzpFMCzWu2gil++wDR3U0mpxcr2dV4N4/K/rFpUakK8AMVniFzSP5+Y+1Z2Jxj6XJXP6FOLD2huCzS1skDomVaYBDGTFgzZ186OzSkQcIxghxwZ5w419R2oxoEl1oSbRpHyB6w/LScXTNInE/cb6K9KuoedthaxfoxmX0R/m/1RJTN2SS+AOeNOfh62jG/IUrVUpxY95rDQP2FfeGusTUALlY6gpR09iOjBqKXJvAkSvp75iGXxUTScFDWP3NtX4NpSKjzztjKYh3XrnKur76Ckl0UyCcKmhZ8VXyMujAjMUCMSUJ56DTz03aJe/hJ77HwDB0k3z4WTLtbvQRN1CCofgW3Nwb9shonr494jc/YVDZdKPQpSiVbVO7v7psC58SLqVrBDdc3/S5n1FGtnI/GG76m8nP4j0f8J9KYNLcHgCpYSPcxvlPEDtJ2O6r7P+Omwn7E0UiIw/14ebJKWS3X6tyLOXBG+fKCC/w=="
      ];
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
in
{
  config = lib.mkMerge [
    gitSecrets
    {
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
              user = {
                name = "Meow";
                email = "github@${xelib.domain}";
              };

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
                IdentityFile = codeHosts.${domain};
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
