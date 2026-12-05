{
  config,
  dns,
  host,
  hostname,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  app = config.apps.mailcow;
  # stuff has to be in this dir
  dataDir = "/opt/mailcow-dockerized";

  mkMailSRV = service: port: {
    inherit service port;
    proto = "tcp";
    target = xelib.dns.fqdn xelib.mail.domain;
  };

  updateModule = import ./update.nix {
    inherit
      config
      dataDir
      lib
      pkgs
      ;
  };

  # env for checker services
  home = "/home/${host.username}";
  Environment = [
    "HOME=${home}"
    "NTFY_CONFIG=${home}/.config/ntfy/client.yml"
    "NTFY_TOPIC=${config.environment.sessionVariables.NTFY_TOPIC}"
    "NTFY_TAGS=mail"
  ];
in
lib.mkMerge [
  updateModule
  {
    apps.mailcow = {
      domain = "mail.xela.codes";
      port = 8099; # set in mailcow.conf
      enableProxy = true;

      description = "Email Service";
    };

    # open required ports
    # https://docs.mailcow.email/getstarted/prerequisite-system/#incoming-ports
    networking.firewall.allowedTCPPorts = [
      25 # SMTP
      465 # SMTPS
      587 # Submission
      143 # IMAP
      993 # IMAPS
      110 # POP3
      995 # POP3S
      4190 # ManageSieve
    ];

    # nightly check that the DANE-TA pin still matches the served chain
    systemd.services.mailcow-dane-check =
      let
        daneCheck = pkgs.writeShellApplication {
          name = "check-dane";
          runtimeInputs = with pkgs; [
            coreutils
            dnsutils
            gawk
            ntfy-sh
            openssl
          ];
          text = builtins.readFile ./check-dane.sh;
        };
      in
      {
        description = "Verify DANE-TA pin for ${app.domain}";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${daneCheck}/bin/check-dane ${app.domain}";
          inherit Environment;
        };
      };
    systemd.timers.mailcow-dane-check = {
      description = "Nightly DANE-TA pin check for ${app.domain}";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 00:00:00";
        Persistent = true;
      };
    };

    systemd.services.mailcow-dkim-check =
      let
        dkimCheck = pkgs.writeShellApplication {
          name = "check-dkim";
          runtimeInputs = with pkgs; [
            coreutils
            docker
            dnsutils
            gawk
            gnused
            ntfy-sh
            openssl
          ];
          text = builtins.readFile ./check-dkim.sh;
        };
      in
      {
        description = "Verify DNS DKIM keys match rspamd signing keys";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${dkimCheck}/bin/check-dkim";
          inherit Environment;
        };
      };
    systemd.timers.mailcow-dkim-check = {
      description = "Nightly DKIM key check (DNS vs rspamd signing keys)";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 02:00:00";
        Persistent = true;
      };
    };

    # copy over new ssl certs when generated
    security.acme.certs.${app.domain}.postRun =
      let
        docker = "${pkgs.docker}/bin/docker";
      in
      ''
        cp fullchain.pem ${dataDir}/data/assets/ssl/cert.pem
        cp key.pem ${dataDir}/data/assets/ssl/key.pem

        # restart required services
        # https://docs.mailcow.email/post_installation/firststeps-ssl/#how-to-use-your-own-certificate
        ${docker} restart ${
          pkgs.lib.concatStringsSep " " (
            pkgs.lib.map (name: "$(${docker} ps -qaf name=${name})") [
              "postfix-mailcow"
              "nginx-mailcow"
              "dovecot-mailcow"
            ]
          )
        }
      '';

    dnszones.list.${xelib.domain} =
      with dns.lib.combinators;
      with xelib.dns;
      lib.mkMerge [
        {
          SRV = [
            (mkMailSRV "caldavs" 443)
            (mkMailSRV "carddavs" 443)
            (mkMailSRV "imaps" 993)
            (mkMailSRV "imap" 143)
            (mkMailSRV "smtps" 465)
            (mkMailSRV "submission" 587)
          ];
          subdomains = {
            mail = (pointHost hostname) // {
              # needed for email bounce notifications sent from the subdomain and not the apex
              TXT = [ (spf.strict [ "a" ]) ];
            };
            "_25._tcp.mail".TLSA = [
              {
                certUsage = "dane-ta";
                selector = "spki";
                matchingType = "sha256";
                certificate = "6ebcefb4210b088654a38b03fea3d7d1c711b4fb1ddc363a45f9b1a4e53da01e";
              }
            ];
            "_caldavs._tcp".TXT = [ (txt "path=/SOGo/dav/") ];
            "_carddavs._tcp".TXT = [ (txt "path=/SOGo/dav/") ];
          };
        }
        (mailcow {
          dkimKey = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA4jfJcUS5R4jBnpASGygt/ZSo6vq8Un6CPpv2cpo/hODH9nfUqqBaby19kcZRvvd6WZ2ubgkEJ61oW0zldS4Xa40LbXk8vCprZ611K0D1eOZHFymc5sXrdpmkqrUsAJSuIFnKkiAYUTmqwgQ+Q6stiRAYk5mxk/mvPWevzRvsCmVu+2BL8Sq1kRt5oZJ0WfK4Mm37L9789azyRDDz47JBcH6doL5g82yUJmD5H9rk42uPUYoq9OnZQ0vJQzysCunbxsspL33zUgazTXlqvoz9IZHbUMsdftZmBQajz2vOqVrtgAwAsmXa0qFFYuOorgEEQ6AT/kj7Gz8kE+BAekTHbQIDAQAB";
        })
      ];

    # add autoconfig/autodiscover to the ssl/proxy
    nginx.proxy.${app.domain}.extraConfig = _: {
      serverAliases = [
        "autoconfig.${xelib.domain}"
        "autodiscover.${xelib.domain}"
      ];
    };

    persist.ed.lib.directories = [ dataDir ];
  }
  (xelib.mkMtaSts xelib.domain)
]
