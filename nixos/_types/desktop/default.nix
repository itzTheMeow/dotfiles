{
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
{
  imports =
    (xelib.umport { path = ./programs; })
    ++ lib.optional (!(builtins.elem "console" host.type)) ./not-console.nix;

  environment.systemPackages = with pkgs; [
    # desktop themeing
    xelib.globals.cursors.package
    xelib.globals.icons.package

    # base gui apps
    qalculate-qt
    qdiskinfo
  ];

  services.xserver = {
    enable = true;
    # keyboard map
    xkb = {
      layout = "us";
      variant = "";
    };
  };

  # enable sound with pipewire
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # enable bluetooth
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };

  # hardware accel
  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  # enable usbmuxd service
  services.usbmuxd.enable = true;

  # allow access to apple devices
  services.udev.extraRules = ''
    SUBSYSTEM=="usb", ATTR{idVendor}=="05ac", MODE:="0666", TAG+="uaccess"
  '';

  # fonts
  fonts = {
    fontconfig.enable = true;
    packages =
      (with pkgs; [
        corefonts
        montserrat
      ])
      ++ (map (f: f.package) (builtins.attrValues xelib.globals.fonts));
  };

  # wireless tv remote remaps, applied at the kernel level via hwdb
  # (scancodes are the full HID usages incl. the consumer page 0x0C, as
  # reported by the keys' MSC_SCAN events - HID keycode remaps match on
  # usage|page, so the bare usage numbers fail EVIOCSKEYCODE with EINVAL):
  # - OK -> enter: the raw key (KEY_SELECT) has no keysym mapping in wayland,
  #   so apps like the flutter-based plezy never see a selection key
  # - voice command -> Super (KEY_LEFTMETA): returns to the bigscreen shell
  services.udev.extraHwdb = ''
    evdev:input:b0003v1915p1001*
      KEYBOARD_KEY_c0041=enter
      KEYBOARD_KEY_c00cf=leftmeta
  '';

  services.tailscale = {
    # enable usage of exit nodes
    useRoutingFeatures = "client";
    # allow LAN access (helps with 30sec takedown time)
    extraSetFlags = [ "--exit-node-allow-lan-access" ];
  };

  # tailscale system tray
  systemd.user.services.tailscale-systray = {
    description = "Tailscale System Tray";
    wantedBy = [ "plasma-workspace.target" ];
    after = [ "plasma-workspace.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.tailscale}/bin/tailscale systray";
      Restart = "always";
      RestartSec = "5s";
    };
  };

  persist.ed = {
    persist.directories = [
      "/etc/NetworkManager/system-connections" # saved wifi networks
      "/var/lib/bluetooth" # bluetooth devices
    ];
    home = {
      userDirectories = [
        ".config/session" # used by apps to store session data
      ];
      userFiles = [
        "Desktop/.directory" # only keep the fact that it exists. nothing on desktop is kept
      ];
    };
    cache.userDirectories = [
      ".local/share/Trash" # global trash folder
    ];
  };

  home-manager.importUser = [
    (hm: {
      # manage autostart
      xdg.autostart.enable = true;

      # GTK theme configuration
      gtk = {
        enable = true;
        gtk2.enable = false; # drop gtk2
        iconTheme = xelib.globals.icons;
        cursorTheme = xelib.globals.cursors;
        font = {
          inherit (xelib.globals.fonts.system) name size;
        };
      };

      # let kde-gtk-config's gtkconfig kded module own these files at runtime so they can write settings
      home.hijackEditable = {
        "${hm.config.xdg.configHome}/gtk-3.0/settings.ini" = { };
        "${hm.config.xdg.configHome}/gtk-4.0/settings.ini" = { };
      };
    })
  ];
}
