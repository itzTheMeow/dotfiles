{
  config,
  lib,
  pkgs,
  xelib,
  ...
}:
{
  # bootvine for cleaner startup look
  services = {
    bootvine = {
      enable = true;
      kmscon.enable = true;
    };
    kmscon = {
      useXkbConfig = true;
      config.font-name = xelib.globals.fonts.terminal.name;
    };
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
}
