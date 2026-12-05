{
  host,
  hostname,
  lib,
  pkgs,
  xelib,
  ...
}@inputs:
let
  # hosts that should have less games
  minimalGamesHosts = [ ];
  # specific games to include for "minimal" installs
  minimalGames = [
    "pvz-fusion"
    "prism-launcher"
  ];

  dir = builtins.readDir ./.;
  gameDirs = builtins.filter (
    name:
    dir.${name} == "directory"
    && (!(builtins.elem hostname minimalGamesHosts) || builtins.elem name minimalGames)
  ) (builtins.attrNames dir);

  # shared utilities between all games
  utils = {
    # download any asset
    dl =
      url: hash:
      pkgs.fetchurl {
        inherit url;
        sha256 = if hash == "" then lib.fakeHash else hash;
        curlOpts = "--retry 5 --retry-delay 5 --retry-all-errors";
      };
    # download an asset from SteamGridDB by asset type + id
    #   type: "grid" | "hero" | "logo" | "icon"
    #   id:   numeric id from the steamgriddb.com/<type>/<id> URL
    #   hash: optional flat sha256 of the asset; "" to discover it
    sgdb =
      type: id: hash:
      pkgs.runCommand "sgdb-${type}-${toString id}"
        {
          outputHashMode = "flat";
          outputHashAlgo = "sha256";
          outputHash = if hash == "" then lib.fakeHash else hash;
          nativeBuildInputs = with pkgs; [
            cacert
            curl
            jq
          ];
        }
        ''
          url=$(curl -sfL "https://www.steamgriddb.com/api/public/asset/${type}/${toString id}" \
            | jq -r '.data.asset.url')
          if [ -z "$url" ] || [ "$url" = "null" ]; then
            echo "sgdb: no '${type}' asset with id ${toString id}" >&2
            exit 1
          fi
          curl -sfL "$url" -o "$out"
        '';
  };

  winebin = "${pkgs.wineWow64Packages.staging}/bin/wine";
  wineprefix = ".wine";
  wineprefixAbsolute = "/home/${host.username}/${wineprefix}";
in
{
  # enable steam
  programs.steam = {
    enable = true;
    package = pkgs.steam.override {
      # steam needs access to the cursor theme
      extraPkgs = _: [ xelib.globals.cursors.package ];
    };
  };
  # set global wineprefix for clarity
  environment.sessionVariables.WINEPREFIX = wineprefixAbsolute;
  # create user folder
  #systemd.tmpfiles.rules = [
  #  "d ${wineprefixAbsolute}/user 0755 ${host.username} users -"
  #];

  # set up syncing for the wine prefix user directory
  persist.sync.wine = "${wineprefixAbsolute}/user";

  # the HM activation runs as a system service without an active session, so
  # logind denies its sleep inhibitor by default - allow it for just that unit
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.login1.inhibit-block-sleep"
          && subject.user == "${host.username}"
          && subject.system_unit == "home-manager-${host.username}.service") {
        return polkit.Result.YES;
      }
    });
  '';

  # minecraft/prism
  environment.systemPackages = with pkgs; [ prismlauncher ];
  persist.sync.prismlauncher = "/home/${host.username}/.local/share/PrismLauncher";

  # pegasus persistence
  persist.ed.home.userFiles = [
    ".config/pegasus-frontend/stats.db"
  ];

  home-manager.importUser = [
    (hm: {
      # link in the wine prefix files
      home.file = {
        # C drive is all linked from the store
        "${wineprefix}/drive_c" = {
          source = "${pkgs.xela-wine-prefix}/drive_c";
          recursive = true;
        };
        # except for the user folder for appdata
        "${wineprefix}/drive_c/users/${host.username}" = {
          source = hm.config.lib.file.mkOutOfStoreSymlink "${wineprefixAbsolute}/user";
        };
        # set up drive links
        "${wineprefix}/dosdevices/c:".source =
          hm.config.lib.file.mkOutOfStoreSymlink "${wineprefixAbsolute}/drive_c";
        "${wineprefix}/dosdevices/z:".source = hm.config.lib.file.mkOutOfStoreSymlink "/";
      };
      # this updates wine with the new prefix only when it changes
      home.activation.updateWinePrefix = hm.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        stateFile="${wineprefixAbsolute}/.wine-state"
        currentState="${pkgs.xela-wine-prefix}"
        savedState=""

        if [ -f "$stateFile" ]; then
          savedState=$(cat "$stateFile")
        fi

        if [ "$currentState" != "$savedState" ]; then
          ${pkgs.systemd}/bin/systemd-inhibit --what="sleep" \
            ${pkgs.xvfb-run}/bin/xvfb-run -a ${pkgs.bash}/bin/bash -c ${pkgs.writeScript "updateWinePrefix" ''
              export WINEDEBUG="-all" # disable debugging
              export WINEDLLOVERRIDES="mscoree=n" # disable mono popup

              # initial update
              ${winebin}boot -u
              ${winebin}server -w

              # register any DLLs that didnt get registered on the 32 bit system
              # NOTE: mmdevapi.dll registers fine but its process never exits -
              # it wedges waiting on the audio service in winedevice (assert in
              # staging's wine_unix_call). the registration is already persisted
              # in system.reg by then, so guard with a timeout instead of
              # trusting the exit code
              for dll in mmdevapi.dll wbemprox.dll; do
                timeout -k 5 60 ${winebin} 'C:\windows\syswow64\regsvr32.exe' /s $dll || true
              done

              # register the dotnet version
              ${winebin} regedit ${pkgs.writeText "setup.reg" ''
                Windows Registry Editor Version 5.00

                [HKEY_LOCAL_MACHINE\Software\dotnet\Setup\InstalledVersions\x64\sharedhost]
                "Path"="C:\\Program Files\\dotnet\\"
                "Version"="${builtins.head (builtins.attrNames (builtins.readDir "${pkgs.xela-wine-prefix}/drive_c/Program Files/dotnet/shared/Microsoft.NETCore.App"))}"
              ''}

              # kill the lingering wine services so wineserver actually exits -
              # the wedged audio winedevice makes a bare `wineserver -w` hang
              ${winebin}server -k
              ${winebin}server -w
            ''} < /dev/null
          echo "$currentState" > "$stateFile"
        fi
      '';

      # manage pegasus-frontend
      programs.pegasus-frontend = {
        enable = true;
        package = pkgs.pegasus-frontend;
        theme = {
          package = pkgs.pegasus-theme-gameos-fire-skye;
          settings = {
            "Allow video thumbnails" = "No";
            "Always show titles" = "No";
            "Blur Background" = "Yes";
            "Collection 1 - Thumbnail" = "Tall";
            "Collection 1" = "Recently Launched";
            "Collection 2 - Thumbnail" = "Tall";
            "Collection 2" = "Favorites";
            "Collection 3 - Thumbnail" = "Tall";
            "Collection 3" = "Most Time Spent";
            "Collection 4 - Thumbnail" = "Tall";
            "Collection 4" = "Randomly Picked";
            "Default to full details" = "Yes";
            "Enable mouse hover" = "No";
            "Game Background" = "Screenshot";
            "Game Logo" = "Show";
            "Hide button help" = "Yes";
            "Randomize Background" = "Yes";
            "Show scanlines" = "No";
            "Use posters for grid" = "Yes";
            "Video preview" = "No";
          };
        };
        enableProviders = [
          "pegasus_media"
          "steam"
        ];
        keybinds = {
          accept = "Return,Enter,GamepadA,Select";
          cancel = "Esc,Backspace,GamepadB,Back";
          menu = "F1,GamepadStart,Menu";
        };

        collections."PC" = {
          shortname = "nix";
        };
        games = map (name: import ./${name}/default.nix (inputs // { inherit utils; })) gameDirs;
      };
    })
  ];
}
