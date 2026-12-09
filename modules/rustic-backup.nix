{
  config,
  host,
  hostname,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  cfg = config.programs.rustic-backup;
  tomlFormat = pkgs.formats.toml { };

  # a password entry is either a plain 1Password URI (sops on the profile's
  # own host) or an attrset with an explicit `sopsHosts` list
  passwordType = types.submodule (
    { name, ... }:
    {
      options = {
        uri = mkOption {
          type = types.str;
          description = "1Password URI of the repository password.";
        };
        sopsHosts = mkOption {
          type = types.listOf types.str;
          # the profile's own host
          default = [ name ];
          description = ''
            Hosts that get the password via sops. All other hosts fall back to
            `password-command = "op read ..."`, resolving through the 1Password CLI.
          '';
        };
      };
    }
  );

  # normalize a password entry
  mkPassword =
    name: entry:
    if builtins.isString entry then
      {
        uri = entry;
        sopsHosts = [ name ];
      }
    else
      entry;
in
{
  options.programs.rustic-backup = {
    enable = mkEnableOption "global rustic profiles in /etc/rustic";

    package = lib.mkPackageOption pkgs "rustic" { };

    profiles = mkOption {
      type = types.attrsOf tomlFormat.type;
      default = { };
      description = "Rustic profiles; each attr becomes `/etc/rustic/<name>.toml`.";
    };

    passwords = mkOption {
      type = types.attrsOf (types.either types.str passwordType);
      default = { };
      description = "Repository password (1Password URI) per profile.";
    };

    runners = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            profile = mkOption {
              type = types.str;
              description = "Rustic profile this runner executes.";
            };
            envFiles = mkOption {
              type = types.listOf types.path;
              default = [ ];
              description = ''
                Env files (with `op://` refs) resolved via `op run` before rustic runs.
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        Wrapper scripts (`rustic-<name>`) that run a profile through `op run`,
        keeping the repository keys gated behind the 1Password CLI.
      '';
    };

    scheduler = {
      enable = mkEnableOption "the rustic-backup systemd service + timer";
      profile = mkOption {
        type = types.str;
        default = hostname;
        description = "Profile the scheduled backup runs.";
      };
      frequency = mkOption {
        type = types.str;
        description = "OnCalendar expression for the timer.";
      };
      timeoutStartSec = mkOption {
        type = types.str;
        default = "12h";
        description = ''
          systemd `TimeoutStartSec` for the service. The oneshot default is
          infinity, and a unit stuck in "activating" silently swallows every
          timer fire until it is killed. Generous enough that real runs
          (minutes) are never cut off.
        '';
      };
      extraEnv = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Extra environment for the service (hooks read e.g. NTFY_CONFIG).";
      };
      check = {
        # on by default: verify repo integrity after every scheduled backup
        enable = mkEnableOption "post-backup repository integrity check" // {
          default = true;
        };
        readDataSubset = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Random subset of pack files to read+verify per run (e.g. `"5%"`,
            requires `--read-data`). Null checks structure only.
          '';
        };
      };
      prune = {
        # on by default: prune snapshots after every successful check. Runs
        # lock-free (`--prune` only marks packs; the next run ≥23h later
        # physically deletes them), so a parallel backup is always safe.
        #
        # The retention layers (for the default 6h schedule):
        #   keep-within 3d  - every snapshot of the last 3 days (12 runs)
        #   keep-daily 7    - last snapshot of each day, but only days 4-7
        #                     (days 1-3 are already covered by keep-within)
        #   keep-weekly 4   - last snapshot of each week, i.e. the newest
        #                     backup of each week for the past month
        #                     (weeks 1-3 are subsumed by the daily keeps)
        #   keep-monthly 6  - last snapshot of each month, reaching back
        #                     half a year (recent months are subsumed by
        #                     the weekly keeps)
        # i.e. dense recent history for disaster recovery, thinning to
        # week- and month-granularity further back.
        enable = mkEnableOption "post-check snapshot prune" // {
          default = true;
        };
        keepWithin = mkOption {
          type = types.nullOr types.str;
          default = "3d";
          # every run within the window, regardless of daily/weekly buckets
          description = "Keep every snapshot within this duration (e.g. ``3d``).";
        };
        keepDaily = mkOption {
          type = types.nullOr types.int;
          default = 7;
          # snapshots within keep-within already count toward this, so the
          # layer effectively extends daily granularity past that window
          description = "Keep the last snapshot of each day, for this many days back.";
        };
        keepWeekly = mkOption {
          type = types.nullOr types.int;
          default = 4;
          description = "Keep the last snapshot of each week, for this many weeks back.";
        };
        keepMonthly = mkOption {
          type = types.nullOr types.int;
          default = 6;
          description = "Keep the last snapshot of each month, for this many months back.";
        };
        extraPruneFlags = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Extra flags for the `forget --prune` run (e.g. `--max-repack`).";
        };
      };
    };
  };

  config =
    let
      # normalized password entries
      allPasswords = lib.mapAttrs mkPassword cfg.passwords;
      # profiles whose password is a sops secret on this host
      sopsProfiles = lib.filterAttrs (_: pw: lib.elem hostname pw.sopsHosts) allPasswords;

      # inject the password wiring into a profile's repository section
      withPassword =
        name: profile:
        let
          pw = allPasswords.${name} or null;
          password =
            if lib.elem hostname pw.sopsHosts then
              { password-file = config.sops.secrets."rusticpw_${name}".path; }
            else
              { password-command = "op read ${pw.uri}"; };
        in
        if pw == null then
          profile
        else
          profile
          // {
            # rustic allows `repository` as a plain string or an attrset;
            # promote a string so the password wiring can be merged in
            repository =
              if builtins.isString (profile.repository or null) then
                password // { repository = profile.repository; }
              else
                lib.recursiveUpdate (profile.repository or { }) password;
          };

      # wrapper scripts for runners
      runnerScripts = lib.mapAttrsToList (
        name: runner:
        pkgs.writeShellScriptBin "rustic-${name}" ''
          eval $(op signin)
          exec op run ${
            lib.concatMapStringsSep " " (env: "--env-file=${env}") runner.envFiles
          } -- ${cfg.package}/bin/rustic -P ${runner.profile} "$@"
        ''
      ) cfg.runners;

      # extra args for the post-backup integrity check; a `null`
      # readDataSubset checks the repository structure only
      checkArgs = lib.optionalString (
        cfg.scheduler.check.readDataSubset != null
      ) "--read-data --read-data-subset=${cfg.scheduler.check.readDataSubset}";

      # snapshot retention for the post-check prune; null entries are skipped
      pruneFlags = lib.optionals cfg.scheduler.prune.enable (
        (lib.optionals (cfg.scheduler.prune.keepWithin != null) [
          "--keep-within=${cfg.scheduler.prune.keepWithin}"
        ])
        ++ (lib.optionals (cfg.scheduler.prune.keepDaily != null) [
          "--keep-daily=${toString cfg.scheduler.prune.keepDaily}"
        ])
        ++ (lib.optionals (cfg.scheduler.prune.keepWeekly != null) [
          "--keep-weekly=${toString cfg.scheduler.prune.keepWeekly}"
        ])
        ++ (lib.optionals (cfg.scheduler.prune.keepMonthly != null) [
          "--keep-monthly=${toString cfg.scheduler.prune.keepMonthly}"
        ])
        ++ cfg.scheduler.prune.extraPruneFlags
      );
      pruneArgs = lib.concatStringsSep " " pruneFlags;

      # the scheduled run: backup -> integrity check -> optional prune.
      # Each step streams its output to the journal as it happens (via tee);
      # a failed step pings ntfy with the error tail and fails the service.
      # Repairs are left to manual runs. Prune only runs after a successful
      # check, so repo integrity is verified before anything is marked for
      # deletion.
      scheduledScript = pkgs.writeShellScript "rustic-backup-scheduled" (
        ''
          set -o pipefail
          tmp=""
          cleanup() { [ -n "$tmp" ] && rm -f "$tmp"; }
          trap cleanup EXIT

          # run a step: stream its output to the journal as it happens and
          # keep it in a temp file for the ntfy error tail
          run_step() {
            title=$1
            desc=$2
            shift 2
            tmp=$(mktemp) || exit 1
            if ! "$@" 2>&1 | tee "$tmp"; then
              NTFY_TOPIC="$NTFY_TOPIC-backups" ${pkgs.coreutils}/bin/timeout 60 ntfy publish \
                -t "Backup ''${title} Failed (${cfg.scheduler.profile})" \
                "''${desc} failed:

          $(tail -n 10 "$tmp")"
              exit 1
            fi
            cleanup
          }

          ${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} backup || exit
          run_step Check "repository integrity check" ${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} check ${checkArgs}
        ''
        + (
          if cfg.scheduler.prune.enable then
            ''
              run_step Prune "snapshot prune" ${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} forget --prune ${pruneArgs}
            ''
          else
            ""
        )
      );
    in
    mkIf cfg.enable {
      # profiles in the global config dir, so the backup scheduler and all
      # users can see them
      environment.etc = lib.mapAttrs' (
        name: profile:
        lib.nameValuePair "rustic/${name}.toml" {
          source = xelib.toTOMLFile "${name}.toml" (withPassword name profile);
        }
      ) cfg.profiles;

      environment.systemPackages = [ cfg.package ] ++ runnerScripts;

      # sops-backed passwords for this host; the sops-build-secrets tool
      # generates the matching `sops/<host>/rustic.yaml`
      sops.opSecrets.rustic.keys = lib.mapAttrs (_: pw: pw.uri) sopsProfiles;
      sops.secrets = lib.mapAttrs' (
        name: _:
        lib.nameValuePair "rusticpw_${name}" {
          sopsFile = config.sops.opSecrets.rustic.fullPath;
          key = name;
          # the user-facing `rustic-<profile>` aliases read the password-file
          # directly, so the host user must be able to read it too
          owner = host.username;
        }
      ) sopsProfiles;

      # aliases for every passworded profile. Foreign profiles resolve the
      # password once via `op read` into `RUSTIC_PASSWORD` (env beats the
      # profile), so followups like the finally-logs hook never re-run op -
      # the signin session can expire during long backups.
      home-manager.importUser = [
        (hm: {
          home.shellAliases = lib.mapAttrs' (
            name: pw:
            lib.nameValuePair "rustic-${name}" (
              if lib.elem hostname pw.sopsHosts then
                "rustic -P ${name}"
              else
                ''eval $(op signin); RUSTIC_PASSWORD="$(op read ${pw.uri})" rustic -P ${name}''
            )
          ) allPasswords;
        })
      ];

      systemd.services.rustic-backup = mkIf cfg.scheduler.enable {
        description = "Rustic backup";
        environment = config.environment.sessionVariables // cfg.scheduler.extraEnv;
        # tools the hooks shell out to
        path = [
          cfg.package
          pkgs.rclone
          pkgs.jq
          pkgs.ntfy-sh
        ];
        unitConfig = {
          # cap in-window retries: 2 failures inside 6h hit the start limit
          # (unit stays failed until the next timer fire), so a persistent
          # failure can't ntfy-spam every RestartSec
          StartLimitIntervalSec = "6h";
          StartLimitBurst = 2;
        };
        serviceConfig = {
          Type = "oneshot";
          # bound the run: a hung script stays "activating" forever, and a
          # oneshot unit in that state silently swallows every timer fire
          TimeoutStartSec = cfg.scheduler.timeoutStartSec;
          # oneshot + Restart=on-failure retries a crashed run in-window
          # instead of waiting for the next timer fire (supported since
          # systemd v244; the default 10s rate-limit window can't trip at
          # this RestartSec). SIGTERM (a manual stop) restarts too, since
          # oneshot counts no signal as a clean exit.
          Restart = "on-failure";
          RestartSec = "15min";
          # refuse to overlap with a running backup: concurrent rustic
          # processes race on the shared cache dir (corrupted packs). A
          # start attempt while the lock is held fails fast and, via
          # Restart above, retries later - no ntfy alert is sent for it.
          ExecStart =
            "${pkgs.util-linux}/bin/flock -n /run/rustic-backup.lock "
            + (
              if cfg.scheduler.check.enable || cfg.scheduler.prune.enable then
                scheduledScript
              else
                "${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} backup"
            );
        };
      };
      systemd.timers.rustic-backup = mkIf cfg.scheduler.enable {
        description = "Rustic backup timer";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.scheduler.frequency;
          Persistent = true;
        };
      };
    };
}
