let
  EVERY_6H = "*-*-* 00,06,12,18:00:00";

  # default netcup-specific network settings
  netcup = {
    interface = "ens3";
    nameservers = [
      "46.38.225.230"
      "46.38.252.230"
    ];
  };
in
{
  /*
    * username
    *   The username used for the main account on the host.
    * fullname
    *   The account "description" or full name.
    * ip
    *   The tailscale IP address.
    * net
    *   TODO:
    * type
    *   The type(s) of the device. Nested types should be both included in the list.
    *   "headless":  No GUI, just a server.
    *     "external":  Untrusted external server with minimal features.
    *   "desktop":   Any device with a GUI.
    *     "kde":       The GUI of choice is KDE Plasma.
    *     "console":   The device is a "console". (currently just bigscreen tv)
    * accent
    *   Accent color to use in some places. (mainly terminal)
    *   Must be a hex color, catppuccin mocha.
    * ports
    *   List of common ports for shared services.
    * publicKey
    *   1Password URI to the public key for SSH.
    * hostKeys
    *   Server host ssh keys, for known-hosts entries. Satellite repos put
    *   their own machines' keys here; dotfiles hosts must NOT - their keys
    *   stay in `_common/ssh.nix` defaults, since satellite repos merge this
    *   table into their own and would inherit the keys.
    * extraHostNames
    *   Extra names (besides the normal tailscale IP / "[ip]:port") matched against
    *   the host keys.
    * syncID
    *   Syncthing device ID for the host.
    * backupFrequency
    *   The frequency to run rustic backups on the host.
  */

  hosts = {
    # other users
    brayden.ip = "100.64.0.22";
    brayden-cousin.ip = "100.64.0.13";
    # Proxy Server
    ehrman = {
      accent = "#89dceb"; # Sky
      backupFrequency = EVERY_6H;
      ip = "100.64.0.10";
      net = {
        inherit (netcup) interface nameservers;
        gateway = "152.53.52.1";
        gateway6 = "fe80::1";
      };
      ports = {
        beszel-agent = 61753;
        ssh = 39877;
      };
      publicKey = "op://Private/vywbzem32jihjjvgldmz5tr5mu/public key";
      type = [ "headless" ];
      username = "mike";
    };
    # HP Laptop
    flynn = {
      accent = "#cba6f7"; # Mauve
      backupFrequency = "05:00";
      fullname = "Alex";
      ip = "100.64.0.25";
      ports = {
        beszel-agent = 45876;
        discord-ipc = 16655;
        ssh = 19487;
        syncthing = 20399;
      };
      publicKey = "op://Private/kghbljh73rgjxgoyq2rr2frtaa/public key";
      syncID = "46BRBDY-GF66IIA-6N325JU-HU35RNP-KTBRCHR-C72IWB4-DW4L7FH-WXU2PQZ";
      type = [
        "desktop"
        "kde"
      ];
      username = "xela";
    };
    # NetroHost VM
    huell = {
      accent = "#eba0ac"; # Maroon
      backupFrequency = EVERY_6H;
      ip = "100.64.0.20";
      ports = {
        beszel-agent = 49821;
        ssh = 22;
      };
      publicKey = "op://Private/2rjhliu5gsrclcan6bdt6fz4cy/public key";
      type = [
        "external"
        "headless"
      ];
      username = "huell";
    };
    # Main Server
    hyzenberg = {
      accent = "#f38ba8"; # Red
      backupFrequency = EVERY_6H;
      ip = "100.64.0.27";
      net = {
        inherit (netcup) interface nameservers;
        gateway = "152.53.168.1";
        gateway6 = "fe80::1";
      };
      ports = {
        beszel-agent = 59835;
        ssh = 12896;
      };
      publicKey = "op://Private/eka63wejfdkiypenxptm6xky54/public key";
      type = [ "headless" ];
      username = "walt";
    };
    ipad4 = {
      ip = "100.64.0.24";
      ports.ssh = 22;
      publicKey = "op://Private/ufo2p565cqdvpfzf574k4k23hy/public key";
      username = "mobile";
    };
    ipadpro = {
      ip = "100.64.0.1";
      ports.ssh = 22;
      publicKey = "op://Private/tc37c36m3m7h6atgatorajfq4i/public key";
      username = "mobile";
    };
    # Other hosts that arent necessarily NixOS.
    iphone.ip = "100.64.0.6";
    # mac, needs organized
    macintosh = {
      accent = "#b4befe"; # Lavender
      ip = "100.64.0.4";
    };
    # ODROID H4 Ultra
    pete = {
      accent = "#a6e3a1"; # Green
      backupFrequency = "00:00";
      fullname = "TV";
      ip = "100.64.0.16";
      ports = {
        beszel-agent = 59779;
        ssh = 40938;
        syncthing = 20985;
      };
      publicKey = "op://Private/srsyuq6y32smf66o3cz4fxlqwy/public key";
      syncID = "6SU2KAI-UALTXPS-WPX7XVF-73PLPHH-GEZGAMU-VB6SWCX-JQRMDHM-TZ564QO";
      type = [
        "console"
        "desktop"
        "kde"
      ];
      username = "tv";
    };
  };
  # hosts that are trusted to access everything
  trustedHosts = [
    "flynn"
    "ipadpro"
    "iphone"
    "macintosh"
    "pete"
  ];
}
