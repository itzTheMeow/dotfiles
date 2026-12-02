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
            Random subset of pack files to read+verify per run (e.g. `"1%"`,
            requires `--read-data`). Null checks structure only.
          '';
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

      # post-backup integrity check for the scheduled run; a check failure
      # fails the service (and pings ntfy), repairs are left to manual runs.
      # The check output is captured and re-printed so the journal always has
      # the result, with the error tail included in the ntfy alert.
      checkScript = pkgs.writeShellScript "rustic-backup-check" ''
                ${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} backup || exit
                if ! checkOutput=$(${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} check ${checkArgs} 2>&1); then
                  printf '%s\n' "$checkOutput"
                  NTFY_TOPIC="$NTFY_TOPIC-backups" ntfy publish \
                    -t "Backup Check Failed (${cfg.scheduler.profile})" \
                    "repository integrity check failed:

        $(printf '%s\n' "$checkOutput" | tail -n 10)"
                  exit 1
                fi
                printf '%s\n' "$checkOutput"
      '';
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
        serviceConfig = {
          Type = "oneshot";
          ExecStart =
            if cfg.scheduler.check.enable then
              checkScript
            else
              "${cfg.package}/bin/rustic -P ${cfg.scheduler.profile} backup";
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
