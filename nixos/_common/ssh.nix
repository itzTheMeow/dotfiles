{
  config,
  hostname,
  lib,
  xelib,
  ...
}:
let
  inherit (lib) mkOption types;
  # dotfiles' own machines' server host keys. These must stay module defaults
  # here - do NOT move them into `xelib/hosts.nix`, since satellite repos merge
  # that table into their own and would inherit the keys. Satellite repos put
  # their own machines' keys in `hostKeys`/`extraHostNames` fields on the host
  # entries in their own hosts table instead (consumed here through the merged
  # table).
  defaultKeys = {
    hyzenberg = {
      extraHostNames = [ "hyzenberg.xela.internal" ];
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK30TLONV4Enaj//fcl2OAnqwkXrt13nUOBpSuX0bl7P"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCxUPTWm0+fr0//NIqTXoisP9j+mwbVOp1sgsalU71orpAlX6+CnYFl9AvRqmFiAj6QkmyNLMlZyWOhef8aNIE+uaLUvi9+Rjvinu6b0lIRNlCwDUy/wXK9ChNwDowUaISHTBXAj+BpEFrVjPD5Hy9S4OJkeDHISE4bvGvCnydfGgSsbF9Z9HFTlbZUjfrJdDnBuhF/8StUwa+ClQNRXPLpACIR/9rt0XXAxsda58VIJFLoIbQkyV7dkz17kgiwp7c6A4u2pCTcGwFn6A17h0DH38dckz0IuwlDHSbOmIfmHUNwaORkLoo/y6juzSNvAX3iML09UT94Xy9H6LUlOpNunHqah8bAF9G7kUCUEhcKeu8mlNnnVFnF42XvpClR7RfcXoi4g2IIajbi9PjXo9GOmlfBYgnyRfHQnsaCG+be4OZ2jPWFpFtWpKQUUN+7IPPvAG07ZP1Nyf7CT0Qp/H+tBnyYanEONK6KHeaoAx8v8cAe1Zbv/+LdzqUCMgypVYe9JTgvLKWlKnzT1cm/3JpKQmBJOeRHcqXQQoKvnxBRBGKyLtZEEJiZbIlP6UAXKU3MvHPrjb5MPrMvLjHI8sbMAYlZeEJlxuRvkfk3WwKP7n+VMNUHJDZQdNM6VrXsynQqvOsfC3asvXfJacdyJqm6hgh4MuxP0LIuAYMMZT5ocQ=="
      ];
    };
    ehrman = {
      extraHostNames = [ ];
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBD0+XbZ0KxrY6kQWC4dcp1yJPgSpVAPQZPaKJaVdPVO"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCYfS5YyXLkKIXGwsBbjupa6zROj7rPYGIsml+g2a21QAomDKdnC74OzKcP63WOQQ8vmmfSjxLTByjh44vwVFutpWHb/BmXsEhKA55C6eId/dxUuDp+4IOZLZjbrNQyCAmUCLVWMJmr43NCCXRgZMIxsC+w68WeQseCQA1Z8sz1Y/BK5G7A8KZQCjdhCet7eBO0YhQgKgX6VYHKjhNQ/reRuritGMaI4HMRWUNAMAJy1MDVjaxIlsLKTnxW7AJDjGHcEajKGbRRH4B45Z6i3MmRqKD70gRBjTinYX/izE4ObA/je7XesiEPUEcRX9fyVxd7GqQlGGNcIZmVEYeyzxme/dFGRfhT+8ynSS7M460LJjmPA/BQZgguybDEopGSdVc7SY1OAHAu6XUAdUFBUW+wO/KnejqCuqTTZNGZP8fyhyCbH/szc/xSYkb9F9egq0gUdalRjXjy3T8FI8ReXhbSkyQSamHB6RjAx6E0gte8MMavGsMHNqZlDMa5TpE/6lgk19lCc0QLdPzBbzeSXSb6/1q/PR+NiAf6luKEYeahYT8lRxwDn9eP5eByNgWsJ0dsU+M3DNKtPjjkdKJM02UhxCfmFZYj+dR2xLREh+GA5gHuHB0wG8EAm9yUpKuZ285c3tsOAXB3iduvoQszwa5nkhOt8MFFENd3hGjixta9cQ=="
      ];
    };
    huell = {
      extraHostNames = [
        "[usest1.netro.host]:2034"
      ];
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILQe6DBzsttU2XUeDBRK3GjLM12tZkc7rN7pJ/zP5EqV"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDcJbJjSlIPVSCcQTUU4whz7sdeFOpYEaL0EsArDG4yYJLCauAzymJi/02hy9J48GrRSzpdW858fM5hrVNf9zGFwu/iUj41MUnL59XnyEVbaBt8AlF4+fXE/vdeAtaZSdPxpKIw85Mt/MOW4nGmCsxWGOTUT5lnrnTi8dYFNIziwV4k3SozI80xjtRe3N1VI+4auUrA0QnBII72LAzOS6NTiUSWQHMkQvB6VS0qcm8e6sbO0pfKP5fR7WnTabGvzu0ZnuRQD32hTDWysTETYGkLrezq+09RAV+T+NTkWxypLMTUxYYAyNO4+iHs2pTpcyUvn3C1mwb5J9IhyxRWrdX8+00rIZpH/wWKMXioXwW6TQD+GtEsGE+dUSYaCCZ6VrwCjIiwXnTN0c2h2FmAGNlx1+dVxRbapqiRrH7bEVWZ8skJfwPhN5d5PHNqT4ZCOrt7ck8O79zu4yqLlFkwn81Nkpr6OUYsZx6no4R+y0ZgupObnA6LUL20snjRL68dqYk="
      ];
    };
    ipadpro = {
      extraHostNames = [
        "ipad.xela.internal"
        "ipad"
      ];
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEhEokfH+t3YUnT2icqpIDyxi5crFsezn7loimRknZVg"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCcmjWjLhRRPzL1EiYqVU6Kl17FrBJUBCsddOQ+4wG1qinTFJpb4uIyeIxFsBjHJluYcH678VGtf6CCfFhTMYHSQzbKtDqKxcFMCs99BwiuguKoUeh0o6MIXvnP8JCtn0r0ueWUyHljHGlP9+ldNvBmRFiWK5EDJtB+SFDkSl3kcFw/zZg6ayvmGJE+7ExOypRA/kdjhlfACsrNnZ8G7Z9Ej9szHdYjkzRWxnBCn0tUt8dN2UMuvKfmOrHQ177xqMyR11/aMOAErS8va6pTRJh6tM+ELQBj+8Nv9CIoMgMBNObiVb6siI3ek29l4H7GLG2N8HsrWaPd7qHx5bs69FLeMxVdqGQy4jStSJqtQnEELWFVmQF+tKgUeC6aMJ+NdJYD2VdNofkPSI79qaO2AoLaV10lHkJwS5M5qRxKRxbJFhvNTuJFD1sC3eE/czNZeRpssMqRZOfIMJHwb17QCD5EOA135Jve0Zlf3qxwlOiOPloTM+75eGqcAiXhGpp2sEk="
        "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB7WQKG2dZ+edTlhQ1jpA3lK3RzZUHYeeUVGRH9sLY6rx9zTWMIu1n317umbr0MlAj1HG+kYt/E+aQFB+dKJmW8="
      ];
    };
    ipad4.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHka5ed13UZzVbDEM8B2Om9tUqw+ZMYzcQqmVHNgTEra"
    ];
  };
  # dotfiles' default machine entries - gated wholesale by `ssh.useDefaults`
  # (each entry drives sops secrets + ssh config blocks + launchers, so a
  # satellite wants none of them)
  defaultMachines = [
    (mkHostSSHItem "pete" { })
    (mkHostSSHItem "hyzenberg" { })
    (mkHostSSHItem "ehrman" { })
    (mkHostSSHItem "huell" { })
    (mkHostSSHItem "ipadpro" { name = "iPad Pro"; })
    (mkHostSSHItem "ipad4" {
      name = "iPad 4";
      extraOptions = {
        # ipad openssh version isnt new enough for this
        WarnWeakCrypto = false;
      };
    })
    # macintosh has no full hosts-table entry (no username/ports)
    {
      name = "Macintosh";
      host = "macintosh.xela.internal";
      args = "meow@macintosh.xela.internal";
      publicKey = "op://Private/Macintosh SSH Key/public key";
      hostNames = [ "macintosh.xela.internal" ];
      hostKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGHUwBI0096zBxAW2jSCMwrmW5sTpYVCwqQhzK/j26sB"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDd4Ej+AyiqLjmx9xONc8eQeZjWNFLGqbHigoan/zzmuO8SGTG04T6syMP7tp9QWHVXoQ5MPAcTJw9yd4KsqTl8a44L4VT7TZZtBJWqtxQas3yCcg4wDablOAeYXj0O801HrsHFCIWKtll6snb+3euZ+iaSoSflvd74yTQ2cRWgViPbsswUGTMWOtH+y/GhtfyACHXR3SGDYiw9J1mbVBMjcv42F2prhs4RYwspyYSIqYZ5xpYcbZLuEX5n6DE1L8vwFuR7IVI0zie0A4nctRIG1CMlYqf2fAgg43tLSkdHTqifmtWGfo9DGfpGCFHosFz+ISCjumaGFQQojGjd1Ndwi3DoEbAtYNaSCqZqZCPo60qrgYGsA7B2inDAZY+rdG3fDSpxg2i2jgY4VuXXdErC+4nIIbGoOCS7qSbgiTFWPzfyv3yaxDmHLrm+CTjsqEn/LEkTSL64Z56IZ/BWEtEn5vjtAACqxKkXcTLaHh/PSr2s41lT7ehwrRqffbWz690="
        "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBFSEhvxJ6MLlRISR/56g/u1hrzO6rI2k5m5Oze9EgR1NRXVZC4naGPbmuP/OFxM1CfdKI58XfKKMo+DA1USslfE="
      ];
    }
  ];
  # user-level known_hosts copy, needed for FHS-wrapped apps
  knownHostsText = lib.concatStrings (
    lib.concatMap (m: map (key: "${lib.concatStringsSep "," m.hostNames} ${key}\n") m.hostKeys) (
      lib.filter (m: m.hostKeys != [ ]) machines
    )
  );
  # machine sops entries
  machineSecrets = lib.listToAttrs (
    map (
      { name, publicKey, ... }:
      lib.nameValuePair (xelib.sshKeyName name) {
        owner = xelib.hosts.${hostname}.username;
        value = publicKey;
      }
    ) machines
  );
  machines =
    lib.optionals config.ssh.useDefaults defaultMachines
    # machines from satellite dotfiles repos, defined in its hosts.nix
    ++ map (id: mkHostSSHItem id { }) (builtins.attrNames xelib.externalHosts)
    ++ map (m: mkHostSSHItem m.id { inherit (m) extraOptions name; }) config.ssh.machines;
  # ssh machine item for a hosts-table host; `opts` may override `name` and add
  # `extraOptions`. Server keys come from the module defaults (see above) plus
  # the host's own `hostKeys`/`extraHostNames` fields.
  mkHostSSHItem =
    id: opts:
    let
      extraHostNames = (defaultKeys.${id}.extraHostNames or [ ]) ++ (table.extraHostNames or [ ]);
      keys = (defaultKeys.${id}.keys or [ ]) ++ (table.hostKeys or [ ]);
      sshPort = table.ports.ssh or 22;
      table = xelib.hosts.${id};
    in
    {
      name = if (opts.name or null) == null then xelib.toTitleCase id else opts.name;
      host = table.ip;
      args = "${table.username}@${table.ip}";
      inherit (table) publicKey;
      # entries are looked up as "[host]:port" for non-default ports
      hostNames = [
        table.ip
      ]
      ++ lib.optional (sshPort != 22) "[${table.ip}]:${toString sshPort}"
      ++ extraHostNames;
      hostKeys = keys;
      extraOptions = {
        Port = table.ports.ssh;
        ForwardAgent = true;
      }
      // (opts.extraOptions or { });
    };
  # one knownHosts entry per key type
  mkKnownHostEntries =
    m:
    map (
      key:
      lib.nameValuePair "${xelib.sshKeyName m.name}-${lib.head (lib.splitString " " key)}" {
        inherit (m) hostNames;
        publicKey = key;
      }
    ) m.hostKeys;
in
{
  options.ssh = {
    # dotfiles' own machines; satellite repos disable these
    useDefaults = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to declare the dotfiles' own machine ssh entries and their
        server host keys. Satellite repos set this false and declare their own
        machines via `ssh.machines` (server keys come from `hostKeys`/
        `extraHostNames` fields in their hosts table).
      '';
    };
    machines = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            id = mkOption {
              type = types.str;
              description = "Host id in the hosts table.";
            };
            name = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Display name; defaults to the title-cased id.";
            };
            extraOptions = mkOption {
              type = types.attrs;
              default = { };
              description = "Extra ssh_config directives for the machine block.";
            };
          };
        }
      );
      default = [ ];
      description = ''
        This repo's own ssh machines. Each becomes a sops `ssh_pubkeys` entry
        (from the host's `publicKey` op URI), an ssh config block and, on
        desktops, a kitty launcher + known-hosts entry.
      '';
    };
  };

  config = lib.mkMerge [
    {
      sops.groups.ssh_pubkeys = machineSecrets;

      programs.ssh.knownHosts = lib.listToAttrs (
        lib.concatMap mkKnownHostEntries (lib.filter (m: m.hostKeys != [ ]) machines)
      );

      home-manager.importUser = [
        (
          hm:
          let
            sshConfig = xelib.mkSSHConfig config machines hm;
          in
          {
            programs.ssh = {
              enable = true;
              enableDefaultConfig = false;
              # machine blocks and code hosts all entryBefore "*", so this ends up last
              settings = sshConfig.programs.ssh.settings // {
                "*" = lib.optionalAttrs xelib.isDesktop {
                  IdentityAgent = "~/.1password/agent.sock";
                };
              };
            };
            xdg.desktopEntries = sshConfig.xdg.desktopEntries;

            # keep the config user-owned, ssh refuses to read it otherwise
            home.hijackEditable.".ssh/config".mode = "600";

            # same for user hosts
            home.file.".ssh/known_hosts".text = knownHostsText;
            home.hijackEditable.".ssh/known_hosts".mode = "600";
          }
        )
      ];
    }
  ];
}
