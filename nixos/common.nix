{
  attics,
  config,
  host,
  hostname,
  impureOverlays,
  inputs,
  lib,
  localDir,
  pkgs,
  self,
  xelib,
  ...
}:
let
  commonFiles = builtins.readDir ./_common;

  # impure nixpkgs overlays, relative to /etc; see the nixpkgs-overlays NIX_PATH entry
  impureOverlaysDir = "nix/nixpkgs-overlays";

  mkSopsWrapper =
    name: dir:
    pkgs.writeShellScriptBin name ''
      set -e
      repo=${lib.escapeShellArg dir}
      prev=""
      for arg in "$@"; do
        case "$prev" in --repo) repo="$arg" ;; esac
        case "$arg" in --repo=*) repo="''${arg#--repo=}" ;; esac
        prev="$arg"
      done
      case "$repo" in ~) repo="$HOME" ;; "~"/*) repo="$HOME/''${repo#\~/}" ;; esac
      ${lib.getExe pkgs.sops-build-secrets} --repo "$repo" --config "$repo/sops.json" "$@"
      if [ -d "$repo/sops" ]; then
        (cd "$repo" && ${lib.getExe pkgs.nix} fmt sops)
      fi
    '';
in
{
  system.stateVersion = "25.11";

  home-manager.importAll = [
    ./common.hm.nix
  ]
  # local config is a committed stub (skip-worktree hides local edits);
  # import unconditionally - pure-eval pathExists cant see untracked files
  ++ lib.optionals (localDir != null) [ (localDir + "/home-manager.nix") ];
  home-manager.importUser = [ ./common.user.hm.nix ];

  # back up files that would be clobbered by home-manager
  home-manager.backupFileExtension = "hm-clobbered";

  imports =
    # import all .nix files in common
    map (name: ./_common + "/${name}") (
      builtins.filter (
        name:
        # all nix files
        commonFiles.${name} == "regular"
        && builtins.match ".*\\.nix" name != null
        # ignore home-manager modules
        && builtins.match ".*\\.hm\\.nix" name == null
      ) (builtins.attrNames commonFiles)
    )
    # import type configs
    ++ map (name: ./_types + "/${name}") host.type;

  # base nix settings
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    auto-optimise-store = true;
    trusted-users = [ "@wheel" ];
  };
  nix.nixPath = [
    "nixpkgs=${inputs.nixpkgs}"
    "nixpkgs-unstable=${inputs.nixpkgs-unstable}"
  ]
  ++ lib.optionals impureOverlays [ "nixpkgs-overlays=/etc/${impureOverlaysDir}" ];
  nix.channel.enable = false;

  # adds custom overlays to system nixpkgs
  environment.etc = lib.optionalAttrs impureOverlays (
    {
      "${impureOverlaysDir}/zz-unstable.nix".text = ''
        final: prev: {
          unstable = import <nixpkgs-unstable> {
            system = final.stdenv.hostPlatform.system;
            config.allowUnfree = true;
            # required, else nixpkgs re-applies these overlays inside the unstable instance
            # and `unstable.*` recurses forever
            overlays = [ ];
          };
        }
      '';
    }
    // lib.listToAttrs (
      map (name: {
        name = "${impureOverlaysDir}/${name}";
        value.text = ''import "${../overlays}/${name}"'';
      }) (builtins.attrNames (builtins.readDir ../overlays))
    )
  );

  # garbage collection for derivations
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 7d";
  };
  boot.loader.systemd-boot.configurationLimit = 5;

  # link current nix config to /run/current-system/src
  system.systemBuilderCommands = ''
    ln -s ${self.outPath} $out/src
  '';

  # VM settings
  virtualisation.vmVariant = {
    virtualisation = {
      memorySize = 6 * 1024;
      cores = 5;
    };
    # qemu-vm.nix overrides fileSystems (mkOverride 10), so the host's
    # btrfs/LUKS persistence stack cant exist in the VM; disable it wholesale
    persist.settings.device = lib.mkVMOverride null;
    # autoScrub derives its mount list from fileSystems (empty in the VM)
    services.btrfs.autoScrub.enable = lib.mkVMOverride false;
    # sops key isn't available in a VM, so use a throwaway password instead
    users.users.${host.username} = {
      hashedPasswordFile = lib.mkVMOverride null;
      hashedPassword = "$6$Z6Ybkx.lhl89HAmY$wQwytvEkcYJ36224facMtxdP5UMHAoLXgegefqLURo.mrB7b2nUlElx6xs7j0u9qN4.5kXhy8eWXEtD7sjV94."; # "meep"
    };
  };

  # timezone should be synced
  time.timeZone = "America/New_York";

  # english language
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_US.UTF-8";
    LC_IDENTIFICATION = "en_US.UTF-8";
    LC_MEASUREMENT = "en_US.UTF-8";
    LC_MONETARY = "en_US.UTF-8";
    LC_NAME = "en_US.UTF-8";
    LC_NUMERIC = "en_US.UTF-8";
    LC_PAPER = "en_US.UTF-8";
    LC_TELEPHONE = "en_US.UTF-8";
    LC_TIME = "en_US.UTF-8";
  };

  # passwordless sudo
  security.sudo.wheelNeedsPassword = false;

  # configure ACME for cert management
  security.acme = {
    acceptTerms = true;
    defaults = {
      email = "ca@xela.codes";
      webroot = "/var/lib/acme/acme-challenge";
      group = "nginx";
    };
  };

  users = {
    # enable declarative users / passwords
    mutableUsers = false;
    users = {
      root = {
        # disable root login
        hashedPassword = null;
        # enable user sessions since we cant log in
        linger = true;
      };

      # configure default user
      ${host.username} = {
        isNormalUser = true;
        description = if (host ? fullname) then host.fullname else xelib.toTitleCase host.username;
        linger = true; # start user sessions on machine boot
        extraGroups = [
          "networkmanager"
          "wheel"
        ];
        hashedPasswordFile = config.sops.groupPaths.system.password;
      };
    };
  };
  # default user password via sops
  sops.groups.system.password = {
    value = "op://Private/${hostname} User Password/credential";
    neededForUsers = true;
  };

  # clear /tmp on boot
  boot.tmp.cleanOnBoot = true;

  # bootvine for cleaner startup look
  services.bootvine = {
    enable = true;
    kmscon.enable = true;
  };
  services.kmscon = {
    useXkbConfig = true;
    config.font-name = xelib.globals.fonts.terminal.name;
  };
  # bootvine's unit churns every generation (kmscon/config/font store paths),
  # so every switch re-activates it - and kmscon's --switchvt then yanks the
  # VT out from under the running session for ~1s (kwin drops/regains DRM,
  # audio endpoints re-register). skip re-runs when the boot transaction is
  # already over: ExecCondition exit 1 skips ExecStart without failing the
  # unit, and at real boot the boot transaction is still open so behavior is
  # unchanged. bootvine's own "boot already finished" guard runs inside
  # kmscon's login shell - too late, the VT switch already happened.
  # TODO:pr fold this guard (and restartIfChanged) into bootvine's module,
  # then drop this override
  systemd.services.bootvine = {
    restartIfChanged = false;
    serviceConfig.ExecCondition = pkgs.writeShellScript "bootvine-boot-guard" ''
      # same signal bootvine itself uses: FinishTimestampMonotonic is 0
      # while the boot transaction is still open, non-zero afterwards.
      # no awk/sed - the unit's PATH has no text tools; bare bash parsing.
      # DBUS_SYSTEM_BUS_ADDRESS is set to "null" on the unit (bootvine has
      # no bus use), so point busctl at the real system bus explicitly
      prop=$(
        DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket \
          "${config.systemd.package}/bin/busctl" get-property \
          org.freedesktop.systemd1 /org/freedesktop/systemd1 \
          org.freedesktop.systemd1.Manager FinishTimestampMonotonic \
          2>/dev/null
      ) || exit 0 # busctl unavailable: fail open, same as before this guard
      finished=''${prop##* }
      if [ -n "$finished" ] && [ "$finished" != 0 ]; then
        # boot transaction over (a switch, not a boot): leave the console alone
        exit 1
      fi
    '';
  };
  # font defaults for the boot console - desktop can override
  fonts = {
    fontconfig.enable = lib.mkDefault true;
    packages = lib.mkDefault [ xelib.globals.fonts.terminal.package ];
  };

  # enable zram
  zramSwap = {
    enable = true;
    memoryPercent = 100; # ~100% of RAM as compressed-in-RAM swap (zstd, ~4:1)
  };
  boot.kernel.sysctl = {
    "vm.swappiness" = 10; # keep working set in RAM, spill only cold pages
    "vm.page-cluster" = 0; # 1 page per swap fault
  };

  # networking settings
  networking = {
    hostName = hostname;
    networkmanager.enable = true;
  }
  # manually configure network for supported hosts
  // lib.optionalAttrs (host ? net) {
    nameservers = host.net.nameservers ++ xelib.dns.publicNS.all;
    defaultGateway = {
      address = host.net.gateway;
      inherit (host.net) interface;
    };
    defaultGateway6 = {
      address = host.net.gateway6;
      inherit (host.net) interface;
    };
    interfaces.${host.net.interface} = {
      ipv4.addresses = [
        {
          address = xelib.dns.addr.${hostname};
          prefixLength = 22;
        }
      ];
      ipv6.addresses = [
        {
          address = xelib.dns.addr6.${hostname};
          prefixLength = 64;
        }
      ];
    };
  };

  environment.systemPackages = with pkgs; [
    # system-level utilities
    ## basic deps
    curl
    git
    git-filter-repo
    jq
    killport
    openssl
    ripgrep
    wev
    wget
    xela-utils

    ## build tools
    check
    cloc
    gcc
    gnumake
    just
    pkg-config

    ## nix-related
    attic-client
    home-manager
    nix-diff
    nixpkgs-review
    xela-nx
    xela-outdated
    # sops-build-secrets wrappers (personal + nvstly) that add formatting
    (mkSopsWrapper "sops-build-secrets" xelib.location)
    (mkSopsWrapper "sops-build-secrets-nvstly" "~/Documents/nvstly-dotfiles")

    ## editors
    nano

    ## system
    dnsutils
    e2fsprogs
    pciutils
    usbutils

    ## file management
    renameutils
    tree
    xela-download-organizer

    ## ffmpeg/typesetting/yt-dlp
    ffmpeg-full
    typst
    pandoc
    texliveSmall
    unstable.yt-dlp # this pretty much stays unstable because it needs to update often

    ## networking
    dig
    net-tools
    tcpdump

    ## archiving
    p7zip
    unar
    unrar
    unzip
    xela-codearchive

    ## performance
    speedtest-cli

    kitty.kitten
    kitty.terminfo # needed so ssh will work from kitty
    rclone # used by some core services
    screen
  ];

  environment.sessionVariables = {
    DOTFILES = xelib.location;
    HOSTNAME = hostname;
    NIXPKGS_ALLOW_UNFREE = "1";
  };
  # exclude default KDE apps from plasma
  environment.plasma6.excludePackages = with pkgs; [
    kdePackages.elisa
  ];

  programs.fuse = {
    enable = true;
    userAllowOther = true;
  };

  # default ssh settings
  services.openssh.settings = {
    PermitRootLogin = "no";
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
  };

  # ensure /mnt exists
  systemd.tmpfiles.rules = [ "d /mnt 0755 root root - -" ];

  # install 1password cli
  programs._1password.enable = true;
  # persist CLI config
  persist.ed.home.userDirectories = [ ".config/op" ];

  # sops doesnt need rsa keys
  sops.gnupg.sshKeyPaths = [ ];

  # trust nixos and attic caches
  nix.settings = {
    substituters = [
      "https://cache.nixos.org/"
    ]
    ++ map (a: "https://${a.domain}/${a.cacheName}") attics;
    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
    ]
    ++ map (a: a.publicKey) attics;
  };

  # catppuccin settings
  catppuccin = {
    enable = true;
    autoEnable = false;
    inherit (xelib.globals.catppuccin) accent flavor;
    # use whiskers from nixpkgs
    sources = inputs.catppuccin.packages.${pkgs.stdenv.hostPlatform.system}.overrideScope (
      _: _: {
        whiskers = pkgs.catppuccin-whiskers;
      }
    );
  };

  persist.orphanIgnore = [ "cache" ]; # ignore cache dirs from persistence
  # dont snapshot regenerable caches
  persist.settings.wipeOnBoot.clearPaths = [
    "/root/.cache"
    "/home/${host.username}/.cache"
  ];
  persist.ed.persist = {
    directories = [
      # nix cache for root
      "/root/.cache/nix"
      {
        var = {
          lib = [
            "nixos" # nix state info
            "systemd/coredump"
          ];
          log = [ ];
        };
      }
    ];
    files = [
      # keep trust settings for rebuilds
      "/root/.local/share/nix/trusted-settings.json"
      {
        etc = [
          # keep ssh host keys
          {
            ssh = [
              "ssh_host_ed25519_key.pub"
              "ssh_host_ed25519_key"
              "ssh_host_rsa_key.pub"
              "ssh_host_rsa_key"
            ];
          }
          # and machine ID
          "machine-id"
          # and sops key
          "sops/age/keys.txt"
        ];
      }
    ];
    # keep dotfiles repo and nix cache
    userDirectories = [
      xelib.locationDir
      ".cache/nix"
    ];
  };
  #? INIT: create the host's pq sops age identity:
  #? generate new keys with `age-keygen -pq` and store in 1p
  #? `mkdir -p <path>` (one of the two below)
  #? `op read "op://Private/<host item uuid>/identity" > <path>/keys.txt`
  #? `chmod 600 <path>/keys.txt`
  #? run `sops-build-secrets`
  # sops needs direct access to the key if impermanence is enabled
  sops.age.keyFile =
    if config.persist.settings.device != null then
      "${config.persist.ed.persist.path}/etc/sops/age/keys.txt"
    else
      "/etc/sops/age/keys.txt";

  # pname => nixpkgs attr fixes for the outdated tracker
  trackPackages.aliases = {
    "1password" = "_1password-gui";
    "1password-cli" = "_1password-cli";
    Pinta = "pinta";
    ShellCheck = "shellcheck";
    attic = "attic-client";
    "atticd-atticadm" = "attic-client";
    "bash-interactive" = "bashInteractive";
    cpupower = "linuxPackages.cpupower";
    "dejavu-fonts" = "dejavu_fonts";
    "flutter-wrapped" = "flutter";
    "freefont-ttf" = "freefont_ttf";
    "gcc-wrapper" = "gcc";
    gdtoolkit = "python3Packages.gdtoolkit_4";
    garage = "garage_2";
    "liberation-fonts" = "liberation_ttf";
    libreoffice = "libreoffice-qt";
    "nerd-fonts-caskaydia-mono" = "nerd-fonts.caskaydia-mono";
    numpy = "python3Packages.numpy";
    "pandoc-cli" = "pandoc";
    "pkg-config-wrapper" = "pkg-config";
  };
  # generated wrappers and repo-own/service-built packages with no nixpkgs
  # upstream to compare against - never resolvable, so drop them from the
  # report instead of showing permanent n/a rows
  trackPackages.ignore = [
    # xela ssh/kitty launchers
    "ssh-ehrman.desktop"
    "ssh-huell.desktop"
    "ssh-hyzenberg.desktop"
    "ssh-ipad4.desktop"
    "ssh-ipadpro.desktop"
    "ssh-jade.desktop"
    "ssh-macintosh.desktop"
    "ssh-odroid.desktop"
    "ssh-pete.desktop"
    "ssh-raspberrypi.desktop"
    # repo-own tools
    "ai-test-vm"
    "ai-test-vm.desktop"
    "bootvine"
    "codearchive"
    "copyparty-hash"
    "degoog"
    "download-organizer"
    "mailcow-update"
    "nx"
    "pcloud-rustic-backup"
    "restart-mullvad-exit-node"
    "rustic-backblaze"
    "rustic-glacier"
    "sops-build-secrets"
    "sops-build-secrets-nvstly"
    "timefinder-electron"
    "xela-outdated"
    "xela-utils"
    # service-built / module-wrapped instances
    "matrix-synapse"
    "matrix-synapse-register_new_matrix_user"
    "nginx"
    "paperless-manage"
    "paperless-ngx"
    "plex-htpc-final"
    "plexmediaserver"
    "postgresql"
    "postgresql-and-plugins"
    # buildEnv wrappers / docs / bundling noise
    "beszel-agent.conf"
    "dummy-fc-dir1"
    "dummy-fc-dir2"
    "dummy-xdg-mime-dirs1"
    "dummy-xdg-mime-dirs2"
    "extra-hwdb-file"
    "extra-udev-rules"
    "fallback-cursor-theme"
    "geoclue"
    "glibc-locales"
    "hm-session-vars.sh"
    "home-configuration-reference-manpage"
    "home-manager-path"
    "hostname-debian"
    "hyphen-dict-en-us"
    "hunspell-dict-en-us-large-wordlist"
    "ipv6-privacy-extensions.rules"
    "kde"
    "kio5-plugins-only"
    "nix-info"
    "nixos-build-vms"
    "nixos-container"
    "nixos-enter"
    "nixos-install"
    "nixos-configuration-reference-manpage"
    "nixos-generate-config"
    "nixos-help"
    "nixos-manual-html"
    "nixos-version"
    "speech-dispatcher"
    "stdenv-linux"
    "steam-devices-udev-rules"
    "system-path"
    "texinfo-interactive"
    "texlive"
    "tkinter"
  ];
}
