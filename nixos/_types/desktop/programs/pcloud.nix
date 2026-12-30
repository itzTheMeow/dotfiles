{ host, pkgs, ... }: {
  environment.systemPackages = [ pkgs.pcloud ];

  persist.ed.home.userDirectories = [
    ".config/pcloud"
    ".pcloud"
  ];

  home-manager.importUser = [
    (_: {
      # start with system
      xdg.autostart.entries = [ "${pkgs.pcloud}/share/applications/pcloud.desktop" ];
      # make ncdu ignore pcloud
      xdg.configFile."ncdu/config".text = "--exclude pCloudDrive";
      # make baloo ignore pcloud mount
      programs.plasma.configFile."baloofilerc"."General"."exclude folders" =
        "/home/${host.username}/pCloudDrive";

      # auto-maximize window on open
      programs.plasma.window-rules = [
        {
          description = "Always start pCloud maximized";
          match.window-class = {
            value = "(?i)pcloud";
            type = "regex";
            match-whole = false;
          };
          match.window-types = [ "normal" ];
          apply = {
            maximizehoriz = true;
            maximizevert = true;
          };
        }
      ];

      # The window rule alone isn't enough: pCloud (Electron, XWayland)
      # restores its remembered window geometry right after the window is
      # created, which cancels the rule's horizontal maximize (vertical
      # survives only because the remembered height happens to match the
      # maximized height). KWin rules only apply at window open, so they lose
      # that race. This kwin script polls briefly after a pcloud window is
      # added and re-asserts the maximize once the restore has landed; the
      # rule usually wins instantly and the script is a no-op backstop.
      # KWin 6 scripting quirks (KWin 6.8.3): QTimer is a global (no `Qt`
      # object), its signal is `timeout` (not `triggered`), and
      # Window.setMaximize takes two booleans (horizontal, vertical).
      xdg.dataFile."kwin/scripts/pcloud-maximize/contents/code/main.js".text = ''
        const WINDOW_CLASS = "pcloud";
        const POLL_INTERVAL_MS = 120;
        const MAX_POLLS = 15; // ~1.8s window to win the restore race

        function isMaximizedWidth(win) {
          if (!win.output) return true; // can't tell — don't fight it
          return win.frameGeometry.width >= win.output.geometry.width - 1;
        }

        workspace.windowAdded.connect(function (win) {
          if (!(win.resourceClass || "").toLowerCase().includes(WINDOW_CLASS)) return;
          let pollsLeft = MAX_POLLS;
          const timer = new QTimer();
          timer.interval = POLL_INTERVAL_MS;
          timer.timeout.connect(function () {
            let current = null;
            for (const w of workspace.windowList()) {
              if (w === win) current = w;
            }
            if (!current || isMaximizedWidth(current) || pollsLeft <= 0) {
              timer.stop();
              return;
            }
            current.setMaximize(true, true);
            pollsLeft--;
          });
          timer.start();
        });
      '';
      xdg.dataFile."kwin/scripts/pcloud-maximize/metadata.json".text = builtins.toJSON {
        KPackageStructure = "KWin/Script";
        X-Plasma-API = "javascript";
        KPlugin = {
          Id = "pcloud-maximize";
          Name = "pCloud auto-maximize";
          Description = "Maximize pCloud windows after the app restores its remembered geometry";
          Version = "1";
          Icon = "preferences-system-windows-script-test";
          License = "MIT";
        };
      };
      programs.plasma.configFile."kwinrc"."Plugins"."pcloud-maximizeEnabled" = true;
    })
  ];
}
