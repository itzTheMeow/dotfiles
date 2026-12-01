{
  config,
  dns,
  hostname,
  lib,
  xelib,
  ...
}:
let
  domain = "itsmeow.cat";
in
lib.mkMerge [
  {
    dnszones.list.${domain} =
      with dns.lib.combinators;
      with xelib.dns;
      lib.mkMerge [
        {
          useOrigin = true;
          inherit SOA NS TTL;
          subdomains = {
            www = pointHost hostname;

            github.CNAME = [ (cname (fqdn "itzthemeow.github.io")) ];
          };
        }
        (pointHost hostname)
        (mailcow {
          dkimKey = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAkUWn8cRmrXI+yTg0kpr1GJaiZLpX+D2M+m2cy8mz8tXgKnVHnqJlBbxmGhSiHe3WgWBXa0GRH1BmPbRS0ZtERyu0HP36epSHGPBnMdH4WbGnpahMvJsI0srLOed5dRtxkd0FlTpZUkS8y3A9EIJyNiKUL57Id9k1jp5K5/d6YuiQrwh/OZrGvA5gI482qSp0vxXgpQjPEmDzUkWyc52OQK3CRBz5MC1S/h7isTWjEd6WvnFh1hqrn3WUFHxqwHkdLr3As3pUt+bFX5rB5ECDgkJGiIzAFVTUbNVJ4bfbZ3ak4y4nZ7dfakzlBZuFbsJBsWauY3NAwCoIFsVzU0dFAQIDAQAB";
        })
      ];
    dnszones.dnssecEnabled = [ domain ];

    nginx.redirects.${domain} = {
      dest = "https://${xelib.domain}$request_uri";
      extraConfig.serverAliases = [ "www.${domain}" ];
    };

    # autoconfig
    nginx.proxy."autoconfig.${domain}" = {
      target = {
        host = xelib.apps.mailcow.ip;
        inherit (xelib.apps.mailcow) port;
      };
      extraConfig = _: {
        serverAliases = [ "autodiscover.${domain}" ];
      };
    };

    # stripe testing for nvstly
    apps.stripe-test-relay-flynn = {
      domain = "stripe-test.itsmeow.cat";
      port = 1973;
      enableDNS = true;
    };
    nginx.proxy."stripe-test.itsmeow.cat".target = {
      host = xelib.hosts.flynn.ip;
      port = config.apps.stripe-test-relay-flynn.port;
    };
  }
  (xelib.mkMtaSts domain)
]
