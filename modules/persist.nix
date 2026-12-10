{
  config,
  host,
  hostname,
  lib,
  self,
  utils,
  xelib,
  ...
}:
let
  inherit (lib)
    listToAttrs
    mapAttrsToList
    mkIf
    mkOption
    nameValuePair
    types
    ;

  cfg = config.persist;
  usingSyncthing = cfg.sync != { };
  syncthingRelay = xelib.apps.syncthing-relay;

  syncthingGuiAddress = "127.0.0.1:8384";
  syncthingApiKey = builtins.substring 0 32 (
    builtins.hashString "sha256" "syncthing-tray-${toString self.lastModified}-${hostname}"
  );

  pathTreeType =
    let
      self = lib.types.nullOr (
        lib.types.oneOf [
          lib.types.str
          (lib.types.listOf (
            lib.types.oneOf [
              lib.types.str
              self
            ]
          ))
          (lib.types.attrsOf self)
        ]
      );
    in
    self;

  # clean path joiner
  joinPath =
    prefix: suffix:
    if prefix == "" then
      # root key should be an absolute path
      if lib.hasPrefix "/" suffix then suffix else "/${suffix}"
    else
    # make sure theres no double-slash path
    if lib.hasSuffix "/" prefix || lib.hasPrefix "/" suffix then
      "${prefix}${suffix}"
    else
      "${prefix}/${suffix}";

  flattenPathTree =
    prefix: value:
    # if value is null, return nothing
    if isNull value then
      [ ]
    # attrsets get flattened into paths at the current prefix
    else if builtins.isAttrs value then
      lib.concatLists (
        lib.mapAttrsToList (name: child: flattenPathTree (joinPath prefix name) child) value
      )
    # lists get expanded into paths
    else if builtins.isList value then
      # if a list is empty, then just use the prefix as the file
      if value == [ ] then
        # if at the root level, return nothing
        (if prefix == "" then [ ] else [ prefix ])
      else
        # expand the list at the current prefix
        lib.concatLists (map (item: flattenPathTree prefix item) value)
    else
      # strings get joined to the current prefix
      [ (joinPath prefix (toString value)) ];

  flattenPaths = value: flattenPathTree "" value;

  mkBtrfsMount = subvolume: {
    device = cfg.settings.device;
    fsType = "btrfs";
    options = [
      "subvol=${subvolume}"
      "compress-force=zstd:5"
      "noatime"
    ];
    neededForBoot = true;
  };

  # sync directories that dont start with a `/` are relative to user
  mkSyncPath = path: if lib.hasPrefix "/" path then path else "/home/${host.username}/${path}";

  mkPersistence = entry: {
    hideMounts = true;
    allowTrash = true;
    directories = flattenPaths entry.directories;
    files = flattenPaths entry.files;
    users.${host.username} = {
      directories = map (lib.removePrefix "/") (flattenPaths entry.userDirectories);
      files = map (lib.removePrefix "/") (flattenPaths entry.userFiles);
    };
  };

  # storage paths under settings.dir that the current config links into the live system
  mkStoragePaths =
    entry:
    let
      usr = p: "${entry.path}/home/${host.username}/${lib.removePrefix "/" p}";
    in
    {
      dirs = lib.concatLists [
        (map (p: entry.path + p) (flattenPaths entry.directories))
        (map usr (flattenPaths entry.userDirectories))
      ];
      files = lib.concatLists [
        (map (p: entry.path + p) (flattenPaths entry.files))
        (map usr (flattenPaths entry.userFiles))
      ];
    };
in
{
  options.persist = {
    settings = mkOption {
      type = types.submodule (
        { ... }:
        {
          options = {
            device = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Block device used for persisted files. If unset the module will be disabled.";
            };

            dir = mkOption {
              type = types.str;
              default = "/z";
              description = "Base directory for persistent subvolumes.";
            };

            wipeOnBoot = mkOption {
              type = types.submodule (
                { ... }:
                {
                  options = {
                    enable = mkOption {
                      type = types.bool;
                      default = false;
                      description = "Whether to wipe and recreate the root subvolume on boot.";
                    };

                    keepCount = mkOption {
                      type = types.int;
                      default = 5;
                      description = "How many old root subvolumes to keep.";
                    };

                    clearPaths = mkOption {
                      type = types.listOf types.str;
                      default = [ ];
                      description = "Paths inside the root subvolume to delete before it is moved into old_roots (regenerable state like caches that would otherwise be snapshotted and kept keepCount times).";
                    };
                  };
                }
              );
              default = { };
              description = "Boot-time root wiping settings.";
            };
          };
        }
      );
      default = { };
      description = "Global persistence settings.";
    };

    ed = mkOption {
      type = types.attrsOf (
        types.submodule (
          { name, ... }:
          {
            options = {
              path = mkOption {
                type = types.str;
                readOnly = true;
                default = "${cfg.settings.dir}/${name}";
                description = "Persistent storage path for this entry.";
              };

              directories = mkOption {
                type = pathTreeType;
                default = null;
                description = "Directories to persist.";
              };

              files = mkOption {
                type = pathTreeType;
                default = null;
                description = "Files to persist.";
              };

              userDirectories = mkOption {
                type = pathTreeType;
                default = null;
                description = "User directories to persist.";
              };

              userFiles = mkOption {
                type = pathTreeType;
                default = null;
                description = "User files to persist.";
              };

              # unused today: btrfs compression opts are fs-wide, and the
              # per-inode btrfs.compression xattr accepts `algo:level` but the
              # kernel only honors the algorithm (level falls back to the mount
              # option's). once per-inode levels land, emit a tmpfiles `t` rule
              # setting the xattr on the entry's subvol root instead.
              # TODO:pr https://lwn.net/Articles/1090549
              compression = mkOption {
                type = types.int;
                default = 3;
                description = ''
                  Btrfs zstd compression level for this subvolume. Currently unused.
                '';
              };
            };
          }
        )
      );
      default = { };
      description = "Persistent storage entries.";
    };

    sync = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = ''
        Directories to be synced with syncthing. Automatically creates 'sync' as a persistent dir if enabled.
        Attr name is syncthing folder name, value is the path to sync.
        If the path starts with a /, it is absolute, otherwise it is relative to the user home directory.
      '';
    };

    orphanIgnore = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Paths under settings.dir that are managed without bind mounts or symlinks and should be skipped by orphan checks.
      '';
    };

    kconfigFiles = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        kconfig-managed files (temp file + rename writes) to persist, relative
        to the host user's home. Impermanence file binds break those writes, so
        each is exposed via a home-manager out-of-store symlink into the 'home'
        storage entry, with an empty seed file and an orphan-check exemption.
      '';
    };

    linkPaths = mkOption {
      type = types.submodule (
        { ... }:
        {
          options = {
            dirs = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Storage paths of bind-mounted directories.";
            };
            files = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Storage paths of bind-mounted files.";
            };
            ignore = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Storage paths to skip in orphan checks.";
            };
          };
        }
      );
      default = { };
      internal = true;
      description = "Storage paths under settings.dir that the current impermanence config links into the live system.";
    };
  };

  config = mkIf (cfg.settings.device != null) {
    # internal linkPaths for orphaned script
    persist.linkPaths =
      let
        storagePaths = lib.mapAttrsToList (_: entry: mkStoragePaths entry) cfg.ed;
      in
      {
        dirs =
          lib.concatLists (map (v: v.dirs) storagePaths)
          ++ lib.optionals usingSyncthing (
            map (name: "${cfg.ed.sync.path}/${name}") (builtins.attrNames cfg.sync)
          );
        files = lib.concatLists (map (v: v.files) storagePaths);
        ignore = map (p: "${cfg.settings.dir}/${p}") cfg.orphanIgnore;
      };

    # kconfig files get a home-manager out-of-store symlink into the home
    # storage entry (kconfig's temp-file + rename writes fail on file bind
    # mounts), an orphan-check exemption for the storage file, and an empty
    # seed file so the link target always exists. user entries under /home
    # store at <path>/home/<user>/... (impermanence appends the mount's name),
    # so the exemption path is derived from the same storage expression.
    persist.orphanIgnore = map (
      file: lib.removePrefix "${cfg.settings.dir}/" "${cfg.ed.home.path}/home/${host.username}/${file}"
    ) (lib.unique cfg.kconfigFiles);

    home-manager.importUser = map (file: hm: {
      home.file.${file}.source =
        hm.config.lib.file.mkOutOfStoreSymlink "${cfg.ed.home.path}/home/${host.username}/${file}";
    }) (lib.unique cfg.kconfigFiles);
    # the empty seed files are merged into the single tmpfiles.rules
    # definition below (two definitions of the same option are an error
    # within one module), alongside the syncthing dir rules

    # switches that add/remove persist.ed entries are inhibited: the new
    # (or removed) mount units need the btrfs subvolume to exist, which is
    # only created by the ensure-subvolumes initrd service below at next
    # boot. use `nixos-rebuild boot` + reboot instead, or force the switch
    # with NIXOS_NO_CHECK=1. the set of names is folded into one key's value
    # because the inhibitor comparator only diffs keys present in BOTH
    # generations — added/removed keys are invisible to it.
    system.switch.inhibitors.persist-ed-entries = lib.concatStringsSep "," (
      lib.naturalSort (builtins.attrNames cfg.ed)
    );

    boot.initrd.supportedFilesystems = [ "btrfs" ];

    environment.persistence = listToAttrs (
      mapAttrsToList (_: entry: nameValuePair entry.path (mkPersistence entry)) cfg.ed
    );

    # these volumes always should exist
    fileSystems = {
      "/" = mkBtrfsMount "root";
      "/nix" = mkBtrfsMount "nix";
    }
    # mount custom persistent btrfs volumes
    // listToAttrs (mapAttrsToList (name: entry: nameValuePair entry.path (mkBtrfsMount name)) cfg.ed)
    # syncthing bind mounts for directories
    // lib.optionalAttrs usingSyncthing (
      listToAttrs (
        mapAttrsToList (
          name: value:
          nameValuePair (mkSyncPath value) {
            device = "${config.persist.ed.sync.path}/${name}";
            fsType = "none";
            options = [ "bind" ];
            depends = [ config.persist.ed.sync.path ];
          }
        ) cfg.sync
      )
    );

    boot.initrd.systemd.services.wipe-file-systems = mkIf cfg.settings.wipeOnBoot.enable {
      unitConfig.DefaultDependencies = false;
      serviceConfig.Type = "oneshot";
      wantedBy = [ "initrd.target" ];
      before = [ "sysroot.mount" ];

      requires = [ "${utils.escapeSystemdPath cfg.settings.device}.device" ];
      after = [
        "${utils.escapeSystemdPath cfg.settings.device}.device"
        "local-fs-pre.target"
      ];

      script = ''
        mkdir /btrfs_tmp
        # subvolid=5 so this works on the fs root even if a default subvol is set
        mount -o subvolid=5 ${cfg.settings.device} /btrfs_tmp
        mkdir -p /btrfs_tmp/old_roots

        if [[ -e /btrfs_tmp/root ]]; then
          if btrfs subvolume show /btrfs_tmp/root >/dev/null 2>&1; then
            # clear /tmp before saving to avoid preserving it in old roots
            rm -rf /btrfs_tmp/root/tmp
            # drop regenerable paths before snapshotting
            ${lib.concatMapStringsSep "\n" (
              p: "rm -rf -- \"/btrfs_tmp/root/${lib.removePrefix "/" p}\""
            ) cfg.settings.wipeOnBoot.clearPaths}

            timestamp=$(date --date="@$(stat -c %Y /btrfs_tmp/root)" "+%Y-%m-%d_%H-%M-%S")
            mv /btrfs_tmp/root "/btrfs_tmp/old_roots/$timestamp"
          else
            # never put a plain directory into old_roots: the prune loop
            # below can only delete subvolumes with btrfs(8)
            echo "not a btrfs subvolume, removing instead of preserving: /btrfs_tmp/root" >&2
            rm -rf /btrfs_tmp/root
          fi
        fi

        # delete oldest roots beyond keepCount; tolerate plain directories
        # left behind by older/broken wipe runs
        count=$(ls -1d /btrfs_tmp/old_roots/*/ 2>/dev/null | wc -l)
        if (( count > ${toString cfg.settings.wipeOnBoot.keepCount} )); then
          for i in $(ls -1d -t /btrfs_tmp/old_roots/*/ | tail -n +${
            toString (cfg.settings.wipeOnBoot.keepCount + 1)
          }); do
            if btrfs subvolume show "$i" >/dev/null 2>&1; then
              btrfs subvolume delete -R "$i"
            else
              echo "removing non-subvolume old root: $i" >&2
              rm -rf "$i"
            fi
          done
        fi

        btrfs subvolume create /btrfs_tmp/root
        umount /btrfs_tmp
        rmdir /btrfs_tmp
      '';
    };

    # create any missing btrfs subvolumes
    # runs after wipe-file-systems so a just-created empty root isn't snapshotted by it
    boot.initrd.systemd.services.ensure-subvolumes = {
      unitConfig.DefaultDependencies = false;
      serviceConfig.Type = "oneshot";
      wantedBy = [ "initrd.target" ];
      before = [ "sysroot.mount" ];

      requires = [ "${utils.escapeSystemdPath cfg.settings.device}.device" ];
      after = [
        "${utils.escapeSystemdPath cfg.settings.device}.device"
      ]
      ++ lib.optionals cfg.settings.wipeOnBoot.enable [ "wipe-file-systems.service" ];

      script = ''
        mkdir /btrfs_tmp
        mount -o subvolid=5 ${cfg.settings.device} /btrfs_tmp

        ensure_subvolume() {
          local path="$1"
          if [ -e "$path" ] && ! btrfs subvolume show "$path" >/dev/null 2>&1; then
            # a plain directory/file at the subvolume path would otherwise
            # make the existence check pass and break sysroot.mount; preserve
            # its contents out of the way rather than silently deleting them
            local backup="$path.not-subvol.$(date +%s)"
            echo "not a btrfs subvolume, moving aside: $path -> $backup" >&2
            mv "$path" "$backup"
          fi
          if [ ! -e "$path" ]; then
            echo "creating missing btrfs subvolume: $path"
            btrfs subvolume create "$path"
          fi
        }

        ${lib.concatMapStringsSep "\n"
          (name: ''
            ensure_subvolume /btrfs_tmp/${name}
          '')
          (
            lib.unique (
              [
                "root"
                "nix"
              ]
              ++ builtins.attrNames cfg.ed
            )
          )
        }

        umount /btrfs_tmp
        rmdir /btrfs_tmp
      '';
    };

    # syncthing secrets
    sops = mkIf usingSyncthing {
      groups.syncthing =
        let
          s = value: {
            inherit value;
            owner = host.username;
          };
        in
        {
          cert = s "op://Private/Syncthing ${hostname}/cert";
          key = s "op://Private/Syncthing ${hostname}/key";
          password = s "op://Private/txjsx55u5llawardzjrgttafdi/password";
        };
    };
    # enable /z/sync but dont persist anything from it
    persist.ed.sync = mkIf usingSyncthing { };
    # make sure bind mounted directories exist on the persistent dir, and seed
    # empty kconfig seed files so their out-of-store symlinks are never dangling
    systemd.tmpfiles.rules =
      map (file: "f+ ${cfg.ed.home.path}/home/${host.username}/${file} 0644 ${host.username} users - -") (
        lib.unique cfg.kconfigFiles
      )
      ++ lib.optionals usingSyncthing (
        map (name: "d+ ${config.persist.ed.sync.path}/${name} 0755 ${host.username} users -") (
          builtins.attrNames cfg.sync
        )
      );
    # set up local syncthing service, using home-manager bc its user-scoped
    home-manager.users.${host.username} = mkIf usingSyncthing {
      services.syncthing = {
        enable = true;
        tray.enable = true;
        guiAddress = syncthingGuiAddress;
        cert = config.sops.groupPaths.syncthing.cert;
        key = config.sops.groupPaths.syncthing.key;

        overrideDevices = true;
        overrideFolders = true;

        settings = lib.recursiveUpdate {
          gui.apiKey = syncthingApiKey;
          options.listenAddresses = [ "tcp://${host.ip}:${toString host.ports.syncthing}" ];
          # connect to the relay server
          devices.relay = {
            inherit (syncthingRelay.details) id;
            addresses = [ "tcp://${syncthingRelay.ip}:${toString syncthingRelay.details.syncPort}" ];
          };
          folders = lib.mapAttrs (name: _: {
            path = config.persist.ed.sync.path + "/" + name;
            devices = [
              {
                name = "relay";
                encryptionPasswordFile = config.sops.groupPaths.syncthing.password;
              }
            ];
            ignorePerms = false;
          }) cfg.sync;
        } syncthingRelay.details.settings;
      };

      # declarative syncthing-tray config so it auto-connects
      xdg.configFile."syncthingtray.ini".text = ''
        [General]
        v=2.1.0

        [tray]
        connections\size=1
        connections\1\label=Primary instance
        connections\1\syncthingUrl=http://${syncthingGuiAddress}
        connections\1\apiKey=${syncthingApiKey}
        connections\1\authEnabled=false
        connections\1\autoConnect=true
        connections\1\reconnectInterval=30000
        connections\1\requestTimeout=60000
        connections\1\longPollingTimeout=60000
        connections\1\trafficPollInterval=5000
        connections\1\devStatsPollInterval=60000
        connections\1\errorsPollInterval=30000
        connections\1\diskEventLimit=200
        connections\1\forceSuspend=false
        connections\1\pauseOnMetered=false
        connections\1\localPath=
        connections\1\httpsCertPath=
        connections\1\statusComputionFlags=127
        showTraffic=true
        showDownloads=false
        showTabTexts=true
        showStIcons=true
        windowType=0
        frameStyle=16
        tabPos=1
        defaultTab=0
        lastTab=0
        trayMenuSize=@Size(575 475)
        ignoreInavailabilityAfterStart=15
        notifyOnDisconnect=true
        notifyOnErrors=true
        notifyOnLauncherErrors=true
        notifyOnLocalSyncComplete=false
        notifyOnRemoteSyncComplete=false
        showSyncthingNotifications=true
        notifyOnNewDeviceConnects=false
        notifyOnNewDirectoryShared=false
        preferIconsFromTheme=false
        distinguishTrayIcons=false
        usePaletteForStatusIcons=false
        usePaletteForTrayIcons=false
        dbusNotifications=false
      '';

      systemd.user.services.syncthingtray = {
        Unit = {
          After = [ "syncthing-init.service" ];
          Requires = [ "syncthing-init.service" ];
        };
      };
    };
  };
}
