{
  config,
  host,
  pkgs,
  ...
}:
let
  addr = "${host.ip}:19789";
  dataDir = "/var/lib/multi-scrobbler";
  uid = "65532";
  plex = config.apps.plex;

  _meow = "Meow Cat";
  _brayden = "Brayden Baker";

  msConfig = (pkgs.formats.json { }).generate "multi-scrobbler-config.json" {
    sources = [
      {
        type = "plex";
        id = "plex";
        data = {
          url = "http://${plex.ip}:${plex.portString}";
          token = "[[PLEX_TOKEN]]";
          usersAllow = [
            _brayden
            _meow
          ];
        };
      }
    ];
    clients = [
      {
        type = "lastfm";
        id = "unnamed-lfm";
        # legacy name
        name = "unnamed-lfm";
        data = {
          apiKey = "[[LASTFM_API_KEY]]";
          secret = "[[LASTFM_SECRET]]";
          redirectUri = "https://xela.codes/lastfm/callback";
        };
        options.playTransform.preCompare = [
          {
            type = "match";
            user = [ _brayden ];
            onFailureAction = "discard";
          }
        ];
      }
      {
        type = "listenbrainz";
        id = "listenbrainz";
        data.token = "[[LB_TOKEN]]";
        options.playTransform.preCompare = [
          {
            type = "match";
            user = [ _brayden ];
            onFailureAction = "discard";
          }
        ];
      }
      {
        type = "listenbrainz";
        id = "listenbrainz-meow";
        name = "Listenbrainz (Meow)";
        data.token = "[[LB_TOKEN_MEOW]]";
        options.playTransform.preCompare = [
          {
            type = "match";
            user = [ _meow ];
            onFailureAction = "discard";
          }
        ];
      }
    ];
  };
in
{
  virtualisation.oci-containers.containers.multi-scrobbler = {
    image = "docker.io/foxxmd/multi-scrobbler:0.21.4";
    user = "${uid}:${uid}";
    autoStart = true;
    ports = [ "${addr}:9078" ];
    volumes = [
      "${dataDir}:/config"
      "${msConfig}:/config/config.json:ro"
    ];
    environment = {
      TZ = config.time.timeZone;
      BASE_URL = "http://${addr}";
      AUTH_MODE = "disabled";
    };
    environmentFiles = [
      config.sops.secrets.multi-scrobbler.path
    ];
  };

  # open plex in the firewall for docker
  networking.firewall.extraCommands = ''
    iptables -A INPUT -i docker0 -p tcp --dport ${plex.portString} -j ACCEPT
  '';

  sops.envFiles.multi-scrobbler = {
    LASTFM_API_KEY = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/username";
    LASTFM_SECRET = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/credential";
    PLEX_TOKEN = "op://Private/sqrukknhtojit3kzwplkvy3zji/Token";
    LB_TOKEN = "op://Private/znfmpixlwza3yyoimjwwhs22mu/BRAYDEN USER TOKEN";
    LB_TOKEN_MEOW = "op://Private/znfmpixlwza3yyoimjwwhs22mu/User Token";
  };
}
