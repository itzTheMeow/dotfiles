{
  attic,
  config,
  pkgs,
  ...
}:
let
  app = config.apps.attic;
in
{
  apps.attic = {
    domain = attic.domain;
    port = 29073;
    enableProxy = true;
    enableDNS = true;
  };

  #? INIT:
  #  local admin token
  #? sudo atticd-atticadm make-token --sub admin --validity '999 years' \
  #?   --create-cache '*' --configure-cache '*' \
  #?   --configure-cache-retention '*' --destroy-cache '*'
  #  actually create the cache (run this on a local machine after attic login)
  #? attic cache create xela-master
  #  make cache public
  #? attic cache configure --public xela-master
  #  get public key for nix config
  #  use public key in nixos/common.nix and flake.nix
  #? attic cache info xela-master
  #  create a token for CI with push perms
  #? sudo atticd-atticadm make-token --sub ci --validity '999 years' --push '*'
  #  store that in GitHub secrets as ATTIC_TOKEN

  services.atticd = {
    enable = true;
    environmentFile = config.sops.secrets.attic.path;
    settings = {
      listen = "${app.ip}:${app.portString}";
      api-endpoint = "${app.url}/";
      allowed-hosts = [ app.domain ];
      "garbage-collection" = {
        interval = "12 hours";
        default-retention-period = "30d";
      };
    };
  };
  systemd.services.atticd.after = [ "tailscale-online.service" ];

  # atticd (unstable, includes attic PR #343's chunk indexes) never runs SQLite
  # ANALYZE; without sqlite_stat1 the planner picks idx-chunk-state-holders for
  # chunk dedup lookups and scans ~all valid chunks per upload, pegging the
  # sqlx worker during pushes (https://github.com/zhaofengli/attic/issues/377). Refresh the stats weekly.
  systemd.services.atticd-analyze = {
    description = "Refresh SQLite query planner statistics for atticd";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.sqlite}/bin/sqlite3 -cmd 'PRAGMA busy_timeout=30000;' /var/lib/atticd/server.db 'ANALYZE;'";
    };
  };
  systemd.timers.atticd-analyze = {
    wantedBy = [ "timers.target" ];
    after = [ "atticd.service" ];
    timerConfig = {
      OnCalendar = "weekly";
      Persistent = true;
      RandomizedDelaySec = "1h";
    };
  };

  environment.systemPackages = [ pkgs.attic-server ];

  # allow big binaries to be pushed
  nginx.proxy.${app.domain}.extraConfig = _: {
    extraConfig = ''
      client_max_body_size 3g;
    '';
  };

  sops.envFiles.attic = {
    ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64 = "op://Private/kbmwv3qqjiufkdffc25svnfvd4/JWT Secret";
  };
}
