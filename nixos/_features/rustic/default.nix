{
  config,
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

  rustic = "${config.programs.rustic-backup.package}/bin/rustic";
  # same data-verification subset as the scheduled runs
  tripCheckArgs = lib.optionalString (
    config.programs.rustic-backup.scheduler.check.readDataSubset != null
  ) "--read-data --read-data-subset=${config.programs.rustic-backup.scheduler.check.readDataSubset}";

  # the detached payload: backup, check, copy, check, then ntfy. Output
  # streams to the journal (tee); a failed step alerts ntfy with the error
  # tail and fails the unit. No prune - trip repos keep every snapshot.
  tripScript = pkgs.writeShellScriptBin "rustic-trip" ''
        set -o pipefail

        # $1 is the env file holding the resolved RS_* secrets (NUL-separated
        # env dump); load and delete it immediately
        envfile=$1
        shift
        tmp=""
        cleanup() {
          [ -n "$tmp" ] && rm -f "$tmp"
          rm -f "$envfile"
        }
        trap cleanup EXIT
        while IFS= read -r -d ''' kv; do
          case "$kv" in RS_*) export "$kv" ;; esac
        done < "$envfile"
        rm -f "$envfile"

        # tools the hooks shell out to (fusermount via wrappers, the rest by
        # store path; coreutils come from current-system)
        export PATH="/run/wrappers/bin:$(dirname "${rustic}"):${pkgs.rclone}/bin:${pkgs.jq}/bin:${pkgs.ntfy-sh}/bin:/run/current-system/sw/bin:/usr/bin:/bin"
        export NTFY_CONFIG="/home/${host.username}/.config/ntfy/client.yml"
        export RCLONE_CONFIG="/home/${host.username}/.config/rclone/rclone.conf"
        export NTFY_TOPIC="${config.environment.sessionVariables.NTFY_TOPIC}-backups"

        # run a step: stream its output to the journal as it happens and keep
        # it in a temp file for the ntfy error tail
        run_step() {
          title=$1
          desc=$2
          shift 2
          tmp=$(mktemp) || exit 1
          if ! "$@" 2>&1 | tee "$tmp"; then
            ntfy publish \
              -t "Trip Failed: ''${title}" \
              "''${desc} failed:

    $(tail -n 10 "$tmp")"
            exit 1
          fi
          cleanup
        }

        SECONDS=0
        run_step Backup "backblaze backup" ${rustic} -P backblaze backup "$@"
        snapid=$(${rustic} -P backblaze snapshots latest --json | jq -r '.[0].snapshots[0].id[0:8]' 2>/dev/null || true)
        # glacier check is structure-only: the cold bucket is DEEP_ARCHIVE, so
        # reading data would mean thawing archive objects
        run_step "Backblaze Check" "backblaze repository check" ${rustic} -P backblaze check ${tripCheckArgs}
        run_step Copy "copy to glacier" ${rustic} -P backblaze copy
        run_step "Glacier Check" "glacier repository check" ${rustic} -P glacier check

        # hours-long trips: render as 2h13m once past the hour mark
        if [ "$SECONDS" -ge 3600 ]; then
          took="$((SECONDS / 3600))h$((SECONDS % 3600 / 60))m"
        else
          took="$((SECONDS / 60))m$((SECONDS % 60))s"
        fi
        ntfy publish \
          -t "Trip Complete (backblaze → glacier)" \
          "all steps green
    snapshot ''${snapid:-unknown}
    took ''${took}"
  '';

  # the foreground entrypoint: unlock 1Password in the terminal, resolve
  # the secrets, detach the trip
  tripWrapper = pkgs.writeShellScriptBin "pcloud-rustic-backup" ''
    # refuse to stack trips
    if systemctl --user is-active --quiet rustic-trip.service; then
      echo "error: a trip is already running (journalctl --user -fu rustic-trip)" >&2
      exit 1
    fi

    # unlock 1Password here, in the terminal
    eval "$(op signin)" || exit 1

    # resolve every op:// ref in the runner env files once, up front
    envfile=$(mktemp "/run/user/$(id -u)/rustic-trip-env.XXXXXX") || exit 1
    if ! op run \
      --env-file="${backblazeENV}" \
      --env-file="${glacierENV}" \
      -- env -0 > "$envfile"; then
      rm -f "$envfile"
      echo "error: resolving 1Password secrets failed" >&2
      exit 1
    fi

    # detach into a transient user unit
    if ! systemd-run --user --unit=rustic-trip --collect \
      --description="Rustic pcloud trip" \
      "${tripScript}/bin/rustic-trip" "$envfile" "$@"; then
      rm -f "$envfile"
      exit 1
    fi
    echo "trip started; follow: journalctl --user -fu rustic-trip"
  '';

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
      asPath ? null,
      extra ? { },
      ignore ? null,
      rclone ? null,
      source,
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

  environment.systemPackages = [ tripWrapper ];
}
