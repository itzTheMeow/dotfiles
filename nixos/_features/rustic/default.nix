{
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  mkHook =
    name: "${pkgs.writeShellScriptBin name (builtins.readFile ./hooks/${name}.sh)}/bin/${name}";
  hookFinallyLogs = mkHook "finally-logs";
  hookFinallyUnmount = mkHook "finally-unmount";

  # runner env files
  backblazeENV = xelib.toENVFile "backblaze.env" {
    RS_B2_PWD = "op://Private/uysjliggwgwtjvqltlc222cagu/password";
    RS_B2_APPLICATION_KEY_ID = "op://Private/sjv2yzz6fspta7y7ikrc42l2jq/Application Keys/xela-codes-nas-id";
    RS_B2_APPLICATION_KEY = "op://Private/sjv2yzz6fspta7y7ikrc42l2jq/Application Keys/xela-codes-nas-applicationKey";
  };
  glacierENV = xelib.toENVFile "glacier.env" {
    RS_S3_PWD = "op://Private/qwz2w5hvt4jezzxhz4yastqyoe/password";
    RS_S3_ACCESS_KEY_ID = "op://Private/wp6url7tpsrnfpldzwd5fputfa/Application Keys/rustic";
    RS_S3_SECRET_ACCESS_KEY = "op://Private/wp6url7tpsrnfpldzwd5fputfa/Application Keys/rustic-key";
  };

  profileData = {
    flynn = {
      source = "/z";
      password = "op://Private/lfnh7z2hy74wewuw2tqdrxfhsq/password";
      ignore = [ "/z/cache" ];
    };
    hyzenberg = {
      source = "/";
      password = "op://Private/o3c3kzrri5dlyphag2smig3vpa/password";
      ignore = [
        "/var/lib/forgejo/data/repo-archive"
        "/var/cache/downloads"
        "/var/lib/downloads-archive"
        "/var/lib/recoll"

        "/z/lib/var/lib/forgejo/data/repo-archive"
        "/z/lib/var/lib/downloads-archive"
        "/z/lib/var/lib/recoll"

        # docker images/layers are re-pullable, only volumes hold real data
        "/var/lib/docker/overlay2"
        "/var/lib/docker/image"
        "/var/lib/docker/containerd"
        "/var/lib/docker/containers"
        "/var/lib/docker/buildkit"
        "/var/lib/docker/tmp"
        "/var/lib/docker/runtimes"
        "/z/lib/var/lib/docker/overlay2"
        "/z/lib/var/lib/docker/image"
        "/z/lib/var/lib/docker/containerd"
        "/z/lib/var/lib/docker/containers"
        "/z/lib/var/lib/docker/buildkit"
        "/z/lib/var/lib/docker/tmp"
        "/z/lib/var/lib/docker/runtimes"

        # regenerable git caches (rewritten constantly by git maintenance)
        "/var/lib/forgejo/repositories/**/objects/pack/multi-pack-index"
        "/var/lib/forgejo/repositories/**/objects/info/commit-graph"
        "/var/lib/forgejo/repositories/**/objects/info/commit-graphs"
        "/z/lib/var/lib/forgejo/repositories/**/objects/pack/multi-pack-index"
        "/z/lib/var/lib/forgejo/repositories/**/objects/info/commit-graph"
        "/z/lib/var/lib/forgejo/repositories/**/objects/info/commit-graphs"
      ];
    };
    ehrman = {
      source = "/";
      password = "op://Private/4bs7irl4o4rkmzv7dp25zufsxu/password";
    };

    downloads = {
      source = "/var/lib/downloads-archive";
      password = "op://Private/al7fqilf35fjhnas4t2ix6zrxy/password";
      # hyzenberg schedules this run, so it needs headless access
      sopsHosts = [ "hyzenberg" ];
      asPath = "/";
      extra = {
        mount = {
          path-template = "[{id}]";
          mount-point = "/mnt/rustic-downloads";
        };
      };
    };

    ipadpro = {
      source = "/mnt/ipad";
      password = "op://Private/7kaur74rgd5da4kfcabgy3ahb4/password";
      ignore = [
        "/mnt/ipad/Library/Audio/Tunings"
        "/mnt/ipad/System"
      ];
      /*
        rclone = {
          remote = "ipad:/";
          args = {
            "vfs-read-chunk-size" = "128M";
            "vfs-read-chunk-size-limit" = "off";
            "buffer-size" = "128M";
            "transfers" = "16";
            "checkers" = "16";
            "sftp-concurrency" = "16";
          };
        };
      */
    };
  };

  # build a host-style profile: backs up `source` into the profile's own repo
  mkProfile =
    name:
    {
      source,
      ignore ? null,
      asPath ? null,
      rclone ? null,
      extra ? { },
      ...
    }:
    let
      hasRclone = rclone != null;
      # unmounts the rclone source if it is still mounted
      umount = pkgs.writeShellScript "rustic-rclone-unmount" ''
        if mountpoint -q "${source}"; then
          fusermount -u "${source}" || umount -l "${source}" || true
        fi
        exit 0
      '';
    in
    lib.recursiveUpdate {
      global.use-profiles = [ "default" ];
      repository.repository = "rclone:pcloud:/Misc/Backups/Rustic/${name}";
      backup = {
        host = name;
        glob-files = [
          "${./default.glob}"
        ]
        ++ lib.optional (ignore != null) (
          pkgs.writeText "rustic-${name}-ignore.glob" (
            lib.concatMapStringsSep "\n" (item: "!${item}") ignore + "\n"
          )
        );
        snapshots = [
          (
            {
              sources = [ source ];
            }
            // (lib.optionalAttrs hasRclone { as-path = "/"; })
            // (lib.optionalAttrs (asPath != null) { as-path = asPath; })
          )
        ];
        hooks = {
          run-before = lib.optionals hasRclone [
            # ensure backup directory exists
            "mkdir -p ${source}"
            # unmount if needed
            umount
            # mount it
            (pkgs.writeShellScript "run-before-mount" "rclone mount ${rclone.remote} ${source} ${
              lib.cli.toCommandLineShellGNU { } (
                {
                  "daemon" = true;
                  "read-only" = true;
                }
                // rclone.args
              )
            }")
          ];
          run-finally = (lib.optionals hasRclone [ umount ]) ++ [ "${hookFinallyLogs} ${name}" ];
        };
      }
      // (lib.optionalAttrs hasRclone { set-xattrs = "no"; });
    } extra;
in
{
  programs.rustic-backup = {
    enable = true;

    scheduler = {
      enable = true;
      frequency = host.backupFrequency;
      check.readDataSubset = "5%";
      # keep scheduled prunes cheap on the rclone remotes (which are
      # themselves backed up, so pack churn gets copied downstream):
      # - --no-resize disables prune's pack-size repacking; rustic's dynamic
      #   target pack size grows with repo size, so without this it rewrites
      #   large amounts of perfectly fine packs for size conformity alone
      #   (even at 0% unused data)
      # - --max-repack bounds the repack volume per run, keeping host
      #   scratch space (cache dir) and remote churn small; real repacking
      #   only happens when unused data exceeds the --max-unused 5% default
      prune.extraPruneFlags = [
        "--no-resize"
        "--max-repack=2%"
      ];
      extraEnv = {
        # required by the hooks
        NTFY_CONFIG = "/home/${host.username}/.config/ntfy/client.yml";
        RCLONE_CONFIG = "/home/${host.username}/.config/rclone/rclone.conf";
      };
    };

    passwords = lib.mapAttrs (
      name: data:
      if data ? sopsHosts then
        {
          uri = data.password;
          inherit (data) sopsHosts;
        }
      else
        data.password
    ) profileData;

    profiles = {
      # default config shared by all profiles
      default = {
        webdav = {
          address = "localhost:18898";
          path-template = "[{hostname}]/{time}";
          time-template = "%Y-%m-%d_%H-%M-%S";
        };
      };

      # backblaze config
      backblaze = {
        global = {
          profile-substitute-env = true;
          use-profiles = [
            "default"
            "backblaze_secrets"
          ];
        };
        repository = {
          repository = "opendal:b2";
          options = {
            bucket = "xela-codes-nas";
            bucket_id = "7040eaf12da21a4599af0417";
          };
        };
        backup = {
          host = "backblaze";
          glob-files = [ "${./default.glob}" ];
          snapshots = [
            {
              sources = [ "/mnt/pcloud" ];
              as-path = "/";
            }
          ];
          hooks = {
            run-before = [ (mkHook "backblaze-before") ];
            run-finally = [
              "${hookFinallyUnmount} /mnt/pcloud"
              "${hookFinallyLogs} backblaze"
            ];
          };
          set-xattrs = "no";
        };
        copy.targets = [ "glacier" ];
      };
      backblaze_secrets.repository = {
        password = "$RS_B2_PWD";
        options = {
          application_key_id = "$RS_B2_APPLICATION_KEY_ID";
          application_key = "$RS_B2_APPLICATION_KEY";
        };
      };

      # s3 glacier config
      glacier = {
        global = {
          profile-substitute-env = true;
          use-profiles = [
            "default"
            "glacier_secrets"
          ];
        };
        repository = {
          repository = "opendal:s3";
          repo-hot = "opendal:s3";
          options = {
            region = "us-east-2";
            root = "/";
          };
          options-cold = {
            bucket = "xela.codes-nas-cold";
            default_storage_class = "DEEP_ARCHIVE";
          };
          options-hot = {
            bucket = "xela.codes-nas-hot";
            default_storage_class = "STANDARD";
          };
        };
      };
      glacier_secrets.repository = {
        password = "$RS_S3_PWD";
        options = {
          access_key_id = "$RS_S3_ACCESS_KEY_ID";
          secret_access_key = "$RS_S3_SECRET_ACCESS_KEY";
        };
      };
    }
    // (lib.mapAttrs (
      name: data:
      mkProfile name (
        removeAttrs data [
          "password"
          "sopsHosts"
        ]
      )
    ) profileData);

    runners = {
      # backblaze copies to glacier, so both env files are needed
      backblaze = {
        profile = "backblaze";
        envFiles = [
          backblazeENV
          glacierENV
        ];
      };
      glacier = {
        profile = "glacier";
        envFiles = [ glacierENV ];
      };
    };
  };
}
