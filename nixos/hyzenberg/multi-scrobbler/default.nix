{
  config,
  pkgs,
  xelib,
  ...
}:
let
  dataDir = "/var/lib/multi-scrobbler";
  uid = "65532";
  plex = config.apps.plex;
  flynn = xelib.hosts.flynn;

  # patch discord utils ts
  msSrc = pkgs.fetchFromGitHub {
    owner = "FoxxMD";
    repo = "multi-scrobbler";
    rev = "93cd9b4286598113bae0a7842b8db66c3d655b2d"; # 0.21.4
    hash = "sha256-w/S+gzowl8vaDpIWD5AY7ZwxXFHo9ezG0nS1rFNE1jk=";
  };
  # absolutize relative art URLs so Discord can resolve MS's own art endpoint
  patchedDiscordUtils = pkgs.runCommand "DiscordUtils.ts" { } ''
    cp ${msSrc}/src/backend/common/vendor/discord/DiscordUtils.ts $out
    patch "$out" < ${./discord-art-url.patch}
  '';

  applicationId = "1577934237959458867";
  _meow = "ALEXMEOW4560";
  _brayden = "Brayden Baker";
  matchUser = u: {
    type = "match";
    user = [ u ];
    onFailureAction = "discard";
  };

  msConfig = (pkgs.formats.json { }).generate "multi-scrobbler-config.json" {
    sources = [
      {
        type = "plex";
        id = "plex";
        data = {
          url = "http://${plex.ip}:${plex.portString}";
          token = "[[MY_PLEX_TOKEN]]";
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
          apiKey = "[[BRAYDEN_LASTFM_KEY]]";
          secret = "[[BRAYDEN_LASTFM_SECRET]]";
          redirectUri = "https://xela.codes/lastfm/callback";
        };
        options.playTransform.preCompare = [ (matchUser _brayden) ];
      }
      {
        type = "listenbrainz";
        id = "listenbrainz";
        data = {
          username = "chefsterbaker";
          token = "[[LISTENBRAINZ_TOKEN_BRAYDEN]]";
        };
        options.playTransform.preCompare = [ (matchUser _brayden) ];
      }
      {
        type = "listenbrainz";
        id = "listenbrainz-meow";
        name = "Listenbrainz (Meow)";
        data = {
          username = "ALEXMEOW4560";
          token = "[[LISTENBRAINZ_TOKEN_MEOW]]";
        };
        options.playTransform.preCompare = [ (matchUser _meow) ];
      }
      {
        type = "discord";
        id = "discord-meow";
        name = "Discord (Meow)";
        data = {
          inherit applicationId;
          artwork = [ "itsmeow.cat" ];
          # use home-relay workaround
          ipcLocations = [ "/run/discord-ipc/discord-ipc-0" ];
          #TODO:pr https://github.com/FoxxMD/multi-scrobbler/issues/824 - upstream fix then drop service and:
          # ipcLocations = [ "${flynn.ip}:${toString flynn.ports.discord-ipc}" ];
        };
        options.playTransform.preCompare = [ (matchUser _meow) ];
      }
    ];
  };
in
{
  virtualisation.oci-containers.containers.multi-scrobbler = {
    image = "docker.io/foxxmd/multi-scrobbler:0.21.4";
    user = "${uid}:${uid}";
    autoStart = true;
    ports = [ "${config.apps.multi-scrobbler.ip}:${config.apps.multi-scrobbler.portString}:9078" ];
    volumes = [
      "${dataDir}:/config"
      "${msConfig}:/config/config.json:ro"
      "/run/ms-discord-ipc:/run/discord-ipc:ro"
      "${patchedDiscordUtils}:/app/src/backend/common/vendor/discord/DiscordUtils.ts:ro"
    ];
    environment = {
      TZ = config.time.timeZone;
      BASE_URL = config.apps.multi-scrobbler.url;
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

  apps.multi-scrobbler = {
    port = 19789;
    domain = "rproxy-art.itsmeow.cat";
    enableDNS = true;
  };
  services.nginx.appendHttpConfig = ''
    limit_req_zone $binary_remote_addr zone=multi-scrobbler:10m rate=5r/s;
  '';
  nginx.proxy.${config.apps.multi-scrobbler.domain} = {
    target = {
      host = config.apps.multi-scrobbler.ip;
      port = config.apps.multi-scrobbler.port;
    };
    dontConfigureLocation = true;
    extraConfig = _: {
      locations = {
        "/" = {
          return = "403";
        };
        "~ ^/api/components/[0-9]+/art$" = {
          proxyPass = "http://${config.apps.multi-scrobbler.ip}:${config.apps.multi-scrobbler.portString}";
          extraConfig = ''
            proxy_buffering off;
            limit_req zone=multi-scrobbler burst=20 nodelay;
          '';
        };
      };
    };
  };

  # local unix-socket reverse relay to flynn's Discord IPC relay. MS 0.21.4's
  # file/AIO config validation double-runs the ipcLocations transform, so
  # host:port entries (converted to [port, host] tuples on the first pass)
  # always fail the second pass - a socket path passes through unchanged.
  # mode 0666: container runs as distroless uid 65532; socket only reachable
  # by local processes and this container.
  systemd.services.ms-discord-ipc-relay = {
    description = "Unix socket relay to flynn's Discord IPC";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.socat}/bin/socat UNIX-LISTEN:/run/ms-discord-ipc/discord-ipc-0,fork,mode=0666 TCP:${flynn.ip}:${
        toString flynn.ports."discord-ipc"
      }";
      Restart = "always";
      RestartSec = 5;
      RuntimeDirectory = "ms-discord-ipc";
      RuntimeDirectoryMode = "0755";
    };
  };
  systemd.services.docker-multi-scrobbler = {
    wants = [ "ms-discord-ipc-relay.service" ];
    after = [ "ms-discord-ipc-relay.service" ];
  };

  sops.envFiles.multi-scrobbler = {
    BRAYDEN_LASTFM_KEY = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/username";
    BRAYDEN_LASTFM_SECRET = "op://Private/3mgphqtpmtklwoaud2hbenuyy4/credential";
    MY_PLEX_TOKEN = "op://Private/sqrukknhtojit3kzwplkvy3zji/Token";
    LISTENBRAINZ_TOKEN_BRAYDEN = "op://Private/znfmpixlwza3yyoimjwwhs22mu/BRAYDEN USER TOKEN";
    LISTENBRAINZ_TOKEN_MEOW = "op://Private/znfmpixlwza3yyoimjwwhs22mu/User Token";
  };
}
