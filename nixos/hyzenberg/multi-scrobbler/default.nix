{ config, host, ... }:
let
  addr = "${host.ip}:19789";
  dataDir = "/var/lib/multi-scrobbler";
  uid = "65532";
in
{
  virtualisation.oci-containers.containers.multi-scrobbler = {
    image = "docker.io/foxxmd/multi-scrobbler:0.21.0";
    user = "${uid}:${uid}";
    autoStart = true;
    ports = [ "${addr}:9078" ];
    volumes = [ "${dataDir}:/config" ];
    environment = {
      TZ = config.time.timeZone;
      BASE_URL = "http://${addr}";
      AUTH_MODE = "disabled";
      LASTFM_ID = "unnamed-lfm";
      LASTFM_REDIRECT_URI = "https://xela.codes/lastfm/callback";
      PLEX_ID = "plex";
      PLEX_URL = "http://${config.apps.plex.ip}:32400";
      PLEX_USERS_ALLOW = "brayden.indigo";
    };
    environmentFiles = [
      config.sops.secrets.multi-scrobbler.path
    ];
  };

  sops.envFiles.multi-scrobbler = {
    LASTFM_API_KEY = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/username";
    LASTFM_SECRET = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/credential";
    PLEX_TOKEN = "op://Private/sqrukknhtojit3kzwplkvy3zji/Token";
  };

  # ensure correct ownership of data dir
  systemd.tmpfiles.rules = [
    "H ${dataDir} - ${uid} ${uid} -"
  ];
}
