{
  hostname,
  pkgs,
  xelib,
  ...
}:
let
  # static package-manager app icons
  appIcons = pkgs.linkFarm "apt-mirror-app-icons" [
    {
      name = "cydia.png";
      path = pkgs.fetchurl {
        url = "https://web.archive.org/web/20110826042342im_/http://cydia.saurik.com/icon.png";
        hash = "sha256-STJa0dO86A5/tmSM271qAydycn8IaZOBKXUV91iXbqw=";
      };
    }
    {
      name = "sileo.png";
      path = pkgs.fetchurl {
        url = "https://web.archive.org/web/20261003142242im_/https://getsileo.app/img/icon.png";
        hash = "sha256-zUqseciAkV9iDWkgbHbIKwqV1vZbJUH2RRImaKZey8Q=";
      };
    }
    {
      name = "zebra.png";
      path = pkgs.fetchurl {
        url = "https://web.archive.org/web/20220105021954im_/https://getzbra.com/apple-touch-icon.png";
        hash = "sha256-EqIVyGmFkYfPQLsXH9a2ZgAcnIE2/0k5w4T4IsyTy4w=";
      };
    }
  ];
  dataDir = "/var/lib/apt-mirrors";
  mirror = pkgs.xela-apt-mirror;
  mirrorConfig = pkgs.writeText "apt-mirror-config.json" (
    builtins.toJSON {
      dataDir = dataDir;
      publicUrl = "https://${subdomain}.${xelib.domain}";
      repos = map (r: {
        url = r.url;
        name = r.name or "";
        distribution = r.distribution or "";
        insecure = r.insecure or false;
      }) repos;
    }
  );
  # master repo list
  repos = [
    {
      name = "xelacodes";
      url = "https://apt.${xelib.domain}";
    }
    {
      name = "bigboss";
      url = "http://apt.thebigboss.org/repofiles/cydia";
      distribution = "stable";
    }
    {
      name = "cydia";
      url = "https://apt.saurik.com";
      distribution = "tangelo";
    }
    {
      name = "modmyi";
      url = "http://modmyi.saurik.com";
      distribution = "stable";
    }
    {
      name = "chariz";
      url = "https://repo.chariz.com";
    }
    {
      name = "havoc";
      url = "https://havoc.app";
    }
    {
      name = "victorlobe";
      url = "https://repo.victorlobe.me/";
    }
    {
      name = "invoxiplaygames";
      url = "https://cydia.invoxiplaygames.uk/";
    }
    {
      name = "invoxiplaygames-beta";
      url = "https://cydia.invoxiplaygames.uk/beta";
    }
    {
      name = "igamegod";
      url = "https://igamegod.app/repo";
    }
    {
      name = "zebra";
      url = "https://getzbra.com/repo";
    }
    {
      name = "coolbooter";
      url = "https://coolbooter.com";
    }
    {
      name = "adrienrl1"; # AppDrop
      url = "https://adrienrl1.github.io/cydia";
    }
    {
      name = "zestlabs"; # ReformX
      url = "https://zestlabs.github.io";
    }
    {
      name = "kittymaxine";
      url = "https://kittymaxine.com/repo";
    }
    {
      name = "julioverne";
      url = "https://julioverne.github.io";
    }
    {
      name = "preloading";
      url = "https://cydia.preloading.dev";
    }
    {
      name = "lenglengyu";
      url = "https://lenglengyu.com";
    }
    {
      name = "frida";
      url = "https://build.frida.re";
    }
    {
      name = "ellekit";
      url = "https://ellekit.space";
    }
    {
      name = "opa334";
      url = "https://opa334.github.io";
    }
    {
      name = "palera1n";
      url = "https://repo.palera.in";
    }
    {
      name = "getutm";
      url = "https://cydia.getutm.app";
    }
    {
      name = "dxcool223-repo";
      url = "https://dxcool223-repo.github.io/repo";
    }
    {
      name = "0xilis";
      url = "https://0xilis.github.io/rootless";
    }
    {
      name = "ichitaso";
      url = "https://cydia.ichitaso.com";
    }
    {
      name = "jjolano";
      url = "https://ios.jjolano.me";
    }
    {
      name = "paisseon";
      url = "https://paisseon.github.io";
    }
    {
      name = "poomsmart";
      url = "https://poomsmart.github.io/repo";
    }
    {
      name = "sparkdev";
      url = "https://sparkdev.me";
    }
    {
      name = "hackulous"; # synthetic archive repo, served by ./hackulous
      url = "https://${subdomain}.${xelib.domain}/__synthetic_hackulo.us";
    }
    {
      name = "skyglow";
      url = "https://cydia.skyglow.es";
    }
    {
      name = "rousseaddict";
      url = "https://cydia.rousseaddict.online";
    }
  ]
  # procursus has no toplevel Release a bunch of different dists
  ++ [
    {
      name = "procursus-3000";
      url = "https://apt.procurs.us";
      distribution = "3000";
    }
  ]
  ++
    map
      (v: {
        name = "procursus-${v}";
        url = "https://apt.procurs.us";
        distribution = "iphoneos-arm64/${v}";
      })
      [
        "1500"
        "1600"
        "1700"
        "1800"
      ];
  # private root CA served from the mirror site root
  rootCA = ../../_common/root_ca.crt;
  subdomain = "apt-mirrors";
in
{
  services.nginx.virtualHosts."${subdomain}.${xelib.domain}" = {
    addSSL = true;
    enableACME = true;
    root = dataDir;
    locations."/".extraConfig = ''
      autoindex on;
      index index.html;
      # scheme follow: visitors get links matching their own scheme. The
      # generated pages bake absolute https self-URLs (hrefs, sileo://source/,
      # zbra://, cydia source= param, search.json repos map); the replacement
      # rewrites to $scheme, so https requests resolve to themselves (no-op)
      # and plain-http requests get http — nginx >= 1.9.4 allows variables in
      # the replacement. The tlsroot link is protocol-relative and the
      # xela-codes-root-ca.crt link relative, so both flip on their own; the
      # cydia:// share endpoint is baked http by the mirror tool.
      sub_filter 'https://${subdomain}.${xelib.domain}' '$scheme://${subdomain}.${xelib.domain}';
      sub_filter_once off;
      sub_filter_types application/json;
    '';
  };

  dnszones.list.${xelib.domain}.subdomains.${subdomain} = with xelib.dns; pointHost hostname;

  # needs a dedicated /var/lib directory/user
  # we cant use DynamicUser because it needs to be readable for nginx
  users.users.apt-mirror = {
    isSystemUser = true;
    group = "apt-mirror";
  };
  users.groups.apt-mirror = { };

  systemd.services.apt-mirror = {
    description = "Mirror legacy iOS apt repositories";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment = {
      APTM_WATCHDOG_MAX = "4h";
      # locked-retry rotation: paid/403 debs are re-attempted 16 per sync
      # (cycling through the set) instead of all of them every run
      APTM_LOCKED_RETRY = "16";
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStartPre = [
        "${pkgs.coreutils}/bin/mkdir -p ${dataDir}/assets/apps"
        "${pkgs.coreutils}/bin/cp -f ${appIcons}/cydia.png ${appIcons}/sileo.png ${appIcons}/zebra.png ${dataDir}/assets/apps/"
        # private root CA served from the site root; the link on the landing
        # page is relative so it follows the page scheme. Safe from the
        # mirror's sweep: it only removes non-config repo *directories*.
        "${pkgs.coreutils}/bin/cp -f ${rootCA} ${dataDir}/xela-codes-root-ca.crt"
      ];
      ExecStart = "${mirror}/bin/xela-apt-mirror --config ${mirrorConfig}";
      User = "apt-mirror";
      Group = "apt-mirror";
      StateDirectory = "apt-mirrors";
      StateDirectoryMode = "0755";
      UMask = "0022";
      TimeoutStartSec = "6h";

      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ dataDir ];
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      CapabilityBoundingSet = "";
    };
  };

  systemd.timers.apt-mirror = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "1h";
    };
  };
}
