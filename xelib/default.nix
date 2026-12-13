{
  externalApps ? { },
  # hosts/apps/records from satellite dotfiles repos (nvstly)
  externalHosts ? { },
  externalRecords ? [ ],
  hostname,
  # merged hosts table + trust list, passed in by mkEntrypoint
  hosts,
  pkgs,
  self,
  trustedHosts,
  ...
}@inputs:
let
  inherit (pkgs) lib;
in
rec {
  # merged hosts table and trust list
  inherit hosts trustedHosts;
  # satellite repo data - hosts get ssh entries, apps get converted to
  # headscale magicdns records by ehrman
  inherit externalApps externalHosts externalRecords;
  # aggregate apps from all config hosts
  apps = lib.foldAttrs lib.recursiveUpdate { } (
    map (host: self.nixosConfigurations.${host}.config.apps) (
      builtins.attrNames self.nixosConfigurations
    )
  );
  dns = rec {
    Master = "ehrman"; # main ns1
    NS = [
      (fqdn _ns1)
      (fqdn _ns2)
    ];
    # prebuilt zone config
    SOA = {
      adminEmail = "dns@${domain}";
      nameServer = fqdn _ns1;
      serial = self.lastModified; # auto-updating
    };
    TTL = 60 * 60; # 1hr
    _ns1 = "ns1.${domain}";
    _ns2 = "ns2.${domain}";
    # IPs
    addr = {
      ehrman = "152.53.53.232"; # NS1
      hyzenberg = "152.53.171.231"; # NS2
    };
    addr6 = {
      ehrman = "2a0a:4cc0:2000:21ab::1";
      hyzenberg = "2a0a:4cc0:2000:a0bb::1";
    };
    # util functions
    fqdn = d: "${d}.";
    # shorthand for github pages apex DNS
    githubPages = with inputs.dns.lib.combinators; {
      A = [
        (a "185.199.108.153")
        (a "185.199.109.153")
        (a "185.199.110.153")
        (a "185.199.111.153")
      ];
      AAAA = [
        (aaaa "2606:50c0:8000::153")
        (aaaa "2606:50c0:8001::153")
        (aaaa "2606:50c0:8002::153")
        (aaaa "2606:50c0:8003::153")
      ];
    };
    # utils for mailcow domains
    mailcow =
      {
        dkimKey,
        reportAddr ? "reports@${domain}",
        spfAllowed ? [
          "a"
          "mx"
        ],
      }:
      with inputs.dns.lib.combinators;
      {
        DKIM = [
          {
            k = "rsa";
            p = dkimKey;
            s = [ "email" ];
            selector = "dkim";
            t = [ "s" ];
          }
        ];
        DMARC = [
          {
            p = "reject";
            rua = "mailto:${reportAddr}";
            ruf = [ "mailto:${reportAddr}" ];
          }
        ];
        MX = [ (mx.mx 10 (fqdn mail.domain)) ];
        SRV = [
          {
            port = 443;
            proto = "tcp";
            service = "autodiscover";
            target = fqdn mail.domain;
          }
        ];
        TXT = [ (spf.strict spfAllowed) ];
        subdomains = {
          "_smtp._tls".TXT = [ (txt "v=TLSRPTv1; rua=mailto:${reportAddr}") ];
          autoconfig.CNAME = [ (cname (fqdn mail.domain)) ];
          autodiscover.CNAME = [ (cname (fqdn mail.domain)) ];
        };
      };
    pointHost =
      hn: with inputs.dns.lib.combinators; {
        A = [ (a addr.${hn}) ];
        AAAA = [ (aaaa addr6.${hn}) ];
      };
    # public nameservers
    publicNS = rec {
      all = v4 ++ v6;
      default = builtins.elemAt v4 0;
      v4 = [
        "9.9.9.9"
        "1.1.1.1"
        "8.8.8.8"
      ];
      v6 = [
        "2620:fe::fe" # 9.9.9.9
        "2606:4700:4700::1111" # 1.1.1.1
        "2001:4860:4860::8888" # 8.8.8.8
      ];
    };
    splitDomain =
      toSplit: # split a domain into sub/domain
      let
        parts = lib.splitString "." toSplit;
      in
      {
        domain = lib.concatStringsSep "." (lib.takeEnd 2 parts);
        subdomain = lib.concatStringsSep "." (lib.dropEnd 2 parts);
      };
  };
  # main domain used for almost everything
  domain = "xela.codes";
  exitNodes = [
    # comments after `index` are there so global find can find taken ports
    # format: tailscale stun socks5
    {
      city = "Ashburn VA";
      index = 0;
      ip = "100.64.0.2";
      name = "ashburn";
      # 51640 53480 61230
    }
    {
      city = "Atlanta GA";
      index = 1;
      ip = "100.64.0.18";
      name = "atlanta";
      # 51641 53481 61231
    }
    {
      city = "Chicago IL";
      index = 2;
      ip = "100.64.0.21";
      name = "chicago";
      # 51642 53482 61232
    }
  ];
  # import globals
  globals = import ./globals.nix inputs;
  injectCursorsFHS =
    pkg: # add the cursors to the FHS env
    (pkg.override {
      extraEnv = {
        XCURSOR_PATH = "/usr/share/icons:/run/current-system/sw/share/icons";
        XCURSOR_SIZE = globals.cursors.size;
        XCURSOR_THEME = "${globals.cursors.name}";
      };
    }).overrideAttrs
      (oldAttrs: {
        extraInstallCommands = (oldAttrs.extraInstallCommands or "") + ''
          mkdir -p $out/share/icons
          ln -snf ${globals.cursors.package}/share/icons/* $out/share/icons/
        '';
      });
  # if the current host is a desktop
  isDesktop = builtins.elem "desktop" (hosts.${hostname}.type or [ ]);
  # check if a domain is local (.xela or .internal)
  isLocalDomain = domain: builtins.match ".+\\.(xela|internal)$" domain != null;
  location =
    let
      user = hosts.${hostname}.username;
    in
    if user == "root" then "/root/${locationDir}" else "/home/${user}/${locationDir}";
  # location of the dotfiles repo
  locationDir = ".dotfiles";
  mail.domain = "mail.${domain}";
  # make a dolphin context-menu action (kio/servicemenus desktop file) to merge
  # into xdg.dataFile; MimeType defaults to directories so it shows for
  # empty-space and folder right-clicks, TopLevel keeps it out of a submenu
  mkDolphinContextAction =
    {
      action, # action key, e.g. "openKittyHere"
      exec,
      icon, # icon name or absolute path
      menuName, # label shown in the context menu
      mimeTypes ? [ "inode/directory" ],
      name, # desktop file basename
      tryExec ? null,
    }:
    {
      "kio/servicemenus/${name}.desktop".text = lib.concatStringsSep "\n" (
        [
          "[Desktop Entry]"
          "Type=Service"
          "X-KDE-ServiceTypes=KonqPopupMenu/Plugin"
          "MimeType=${lib.concatMapStrings (m: "${m};") mimeTypes}"
          "Actions=${action};"
          "X-KDE-Priority=TopLevel"
          ""
          "[Desktop Action ${action}]"
          "Name=${menuName}"
          "Icon=${icon}"
        ]
        ++ lib.optional (tryExec != null) "TryExec=${tryExec}"
        ++ [ "Exec=${exec}" ]
      );
    };
  # Sets up an `mta-sts` subdomain for a mailcow domain.
  mkMtaSts =
    domain:
    let
      inherit (inputs.dns.lib.combinators) txt;
    in
    {
      dnszones.list.${domain}.subdomains = {
        # bump the ID whenever the policy above changes
        "_mta-sts".TXT = [ (txt "v=STSv1; id=20260910") ];
        mta-sts = dns.pointHost hostname;
      };
      nginx.proxy."mta-sts.${domain}" = {
        dontConfigureLocation = true;
        extraConfig = _: {
          locations."= /.well-known/mta-sts.txt" = {
            alias = mtaStsPolicy;
            extraConfig = "default_type text/plain;";
          };
        };
      };
    };
  # make a remoteview desktop file for dolphin
  mkRemoteView = name: address: {
    ".local/share/remoteview/${name}.desktop".text = ''
      [Desktop Entry]
      Charset=
      Icon=folder-remote
      Name=${name}
      Type=Link
      URL=${address}
    '';
  };
  mkSSHConfig =
    config: machines: hm:
    let
      mkMachine =
        {
          args ? host,
          extraOptions ? { },
          host,
          name ? host,
          ...
        }:
        let
          keyName = sshKeyName name;
        in
        {
          programs.ssh.settings."${host}" = hm.lib.hm.dag.entryBefore [ "*" ] (
            # the 1Password agent serves the private key matching this public key
            lib.optionalAttrs isDesktop {
              IdentitiesOnly = true;
              IdentityFile = config.sops.groupPaths.ssh_pubkeys.${keyName};
            }
            // extraOptions
          );
          # desktop file
          xdg.desktopEntries."ssh-${keyName}" = lib.mkIf isDesktop {
            categories = [
              "System"
              "TerminalEmulator"
            ];
            comment = "Fast, feature-rich, GPU based terminal";
            exec = "kitty --session ${pkgs.writeText "ssh-${keyName}.conf" ''
              cd ~
              focus
              focus_os_window
              os_window_state maximized
              launch --title "${name} (${host})" ${../scripts/sshkitten.sh} ${args}
            ''}";
            genericName = "Terminal emulator";
            icon = "kitty";
            name = "SSH ${name} (${host})";
            type = "Application";
          };
        };
    in
    lib.foldr (lib.recursiveUpdate) { } (map mkMachine machines);
  # make the nixos-side sops secret entries for a list of ssh machines
  mkSSHSecrets =
    machines:
    lib.mkMerge (
      map (
        { name, publicKey, ... }:
        {
          sops.groups.ssh_pubkeys.${sshKeyName name} = {
            # the user needs to read it from ~/.ssh/config
            owner = hosts.${hostname}.username;
            value = publicKey;
          };
        }
      ) machines
    );
  #! dont forget to bump ID below
  mtaStsPolicy = pkgs.writeText "mta-sts.txt" ''
    version: STSv1
    mode: enforce
    mx: ${mail.domain}
    max_age: 86400
  '';
  myDiscordID = "532045776122150913";
  # optionally import a module if it exists
  optionalImport = path: if builtins.pathExists path then [ path ] else [ ];
  # the sops secret key for an ssh entry
  sshKeyName =
    name:
    lib.strings.stringAsChars (c: if builtins.match "[a-z0-9]" c != null then c else "") (
      lib.strings.toLower name
    );
  # convert an attr set to env file
  toENVFile = name: data: pkgs.writeText name (toENVString data);
  # convert an attr set to env string
  toENVString =
    data: builtins.concatStringsSep "\n" (map (k: ''${k}="${data.${k}}"'') (builtins.attrNames data));
  # convert an attr set to `key: value` string
  toKVColonFile = name: data: pkgs.writeText name (toKVColonString data);
  # convert an attr set to `key: value` string
  toKVColonString =
    data:
    lib.generators.toKeyValue {
      listsAsDuplicateKeys = true;
      mkKeyValue = lib.generators.mkKeyValueDefault { } ": ";
    } data;
  # convert an attr set to toml
  toTOMLFile = (pkgs.formats.toml { }).generate;
  # convert string to title case
  toTitleCase =
    str:
    let
      firstChar = builtins.substring 0 1 str;
      rest = builtins.substring 1 (builtins.stringLength str) str;
    in
    (lib.strings.toUpper firstChar) + rest;
  # convert an attr set to yaml
  toYAMLFile = (pkgs.formats.yaml { }).generate;
  # convert an attr set to yaml string
  toYAMLString = data: builtins.readFile (toYAMLFile "file.yaml" data).outPath;
}
