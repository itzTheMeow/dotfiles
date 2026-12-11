# Declarative plasma-bigscreen app hiding, keep-list driven.
#
# The bigscreen homescreen's blocklist (~/.config/applications-blacklistrc,
# [Applications] blacklist=) hides apps from the home rows (Applications,
# Games, Recent) but KRunner search still finds them — that's the point.
# This module inverts the flow: instead of listing apps to hide, declare the
# apps to KEEP (bigscreenVisibleApps) and it computes the blocklist from
# every installed app at login, so nothing needs maintaining when apps come
# and go. The file is written before plasmashell starts (ApplicationListModel
# reads it at shell startup).
#
# We write the bare ~/.config/applications-blacklistrc (not the
# plasma-bigscreen/-prefixed file envmanager seeds via XDG_CONFIG_DIRS) so
# kconfig resolves ours first and the computed list stays authoritative.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.plasma;

  # manage only when plasma is enabled and a keep list is declared
  manages = cfg.enable && cfg.bigscreenVisibleApps != null;

  # keep list, one storage id per line
  visibleLines = pkgs.writeText "bigscreen-visible-apps-lines" (
    (lib.concatStringsSep "\n" (lib.unique cfg.bigscreenVisibleApps)) + "\n"
  );

  ##############################################################################
  # Write applications-blacklistrc from the installed apps minus the keep list.
  # Blocklist values are KService desktop entry names = desktop file basenames
  # without the .desktop suffix (applicationlistmodel.cpp matches against
  # service->desktopEntryName()).
  hideScript = pkgs.writeShellScript "bigscreen-app-hiding-sync" ''
    set -euo pipefail

    rc="${config.xdg.configHome}/applications-blacklistrc"
    keep="${visibleLines}"

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    # the pre-login user unit doesn't have the full session environment, and
    # /etc/set-environment's XDG_DATA_DIRS carries unexpanded $HOME/$USER, so
    # the hm profile locations are listed explicitly (same roots as the
    # favorites sync script)
    roots=()
    if [ -n "''${XDG_DATA_DIRS:-}" ]; then
      IFS=':' read -ra roots <<< "$XDG_DATA_DIRS"
    fi
    roots+=(
      "$HOME/.local/share"
      "$HOME/.nix-profile/share"
      "/etc/profiles/per-user/${config.home.username}/share"
      "/run/current-system/sw/share"
    )

    # collect the id of every desktop file visible to this user (including
    # dynamically generated ones, e.g. waydroid's per-Android-app entries)
    : > "$tmp/ids"
    for root in "''${roots[@]}"; do
      [ -n "$root" ] || continue
      for f in "$root/applications/"*.desktop; do
        [ -f "$f" ] || continue
        basename "$f" .desktop >> "$tmp/ids"
      done
    done
    sort -u "$tmp/ids" > "$tmp/all"

    # print the first data dir that provides an id's desktop file
    first_file() {
      for root in "''${roots[@]}"; do
        [ -n "$root" ] || continue
        if [ -f "$root/applications/$1.desktop" ]; then
          printf '%s\n' "$root/applications/$1.desktop"
          return 0
        fi
      done
      return 1
    }

    # everything not kept goes into the blocklist; already-NoDisplay'd files
    # are skipped (they never show anywhere anyway)
    : > "$tmp/blocklist"
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      if grep -qxFe "$id" "$keep"; then
        continue
      fi
      if first="$(first_file "$id")" && grep -q '^NoDisplay=true' "$first"; then
        continue
      fi
      printf '%s\n' "$id" >> "$tmp/blocklist"
    done < "$tmp/all"

    # kconfig list entries are comma-separated
    blocklist="$(paste -sd, "$tmp/blocklist")"

    # apply the new file if it differs
    if ! cmp -s "$rc" <(printf '[Applications]\nblacklist=%s\n' "$blocklist"); then
      mkdir -p "$(dirname "$rc")"
      printf '[Applications]\nblacklist=%s\n' "$blocklist" > "$rc"
    fi
  '';
in
{
  options.programs.plasma.bigscreenVisibleApps = lib.mkOption {
    type = with lib.types; nullOr (listOf str);
    default = null;
    example = [
      "org.kde.dolphin"
      "kitty"
    ];
    description = ''
      Apps to keep visible on the plasma-bigscreen home screen, as .desktop
      storage ids (without the .desktop suffix). Every other installed app
      gets added to applications-blacklistrc (hidden from the homescreen
      rows, still findable in search). Set to null to not manage app hiding.
    '';
  };

  config = lib.mkIf manages {
    systemd.user.services.bigscreen-app-hiding = {
      Unit = {
        Description = "Write declarative plasma-bigscreen app blocklist";
        # must finish before plasmashell (ApplicationListModel) reads the file
        After = [ "basic.target" ];
        Before = [
          "plasma-plasmashell.service"
          "graphical-session.target"
        ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${hideScript}";
      };
      Install = {
        WantedBy = [ "plasma-core.target" ];
      };
    };
  };
}
