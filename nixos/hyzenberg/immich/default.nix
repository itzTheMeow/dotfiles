{
  config,
  pkgs,
  xelib,
  ...
}:
let
  app = config.apps.immich;
  splitPublicDomain = xelib.dns.splitDomain app.details.publicDomain;
in
{
  apps.immich = {
    domain = "immich.xela";
    port = 12173;
    enableProxy = true;
    details.publicDomain = "immich.xela.codes";
    allowedHosts = [ "brayden" ];

    description = "Photo Organizer";
  };

  services.immich = {
    enable = true;
    package = pkgs.immich;
    host = app.ip;
    inherit (app) port;
    # todo:
    # IMMICH_HELMET_FILE=true
  };
  systemd.services.immich-server.after = [ "tailscale-online.service" ];

  # public-facing domain for shared links
  services.immich-public-proxy = {
    enable = true;
    immichUrl = "http://${app.ip}:${app.portString}";
    port = 12174;
    publicBaseUrl = "https://${app.details.publicDomain}";
  };
  nginx.proxy.${app.details.publicDomain} = {
    target.host = "127.0.0.1";
    target.port = config.services.immich-public-proxy.port;
  };
  dnszones.list."${splitPublicDomain.domain}".subdomains."${splitPublicDomain.subdomain}" =
    xelib.dns.pointHost app.host;
}
