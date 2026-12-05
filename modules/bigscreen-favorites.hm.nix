# Declarative plasma-bigscreen home screen favorites.
#
# plasma-bigscreen's homescreen keeps its favorites in a dedicated kconfig
# file, ~/.config/bigscreen-favs ([Favs][N] subgroups with storageId/entryPath/
# desktopPath/name/comment/icon/categories/startupNotify entries; see
# FavsManager in containments/homescreen/plugin/favslistmodel.cpp). The shell
# reads that file once at startup, so we write it before plasmashell starts
# and no restart or post-login fallback pass is needed (unlike kickoff there
# is no kactivitymanagerd database involved, just this one file).
#
# Entries are declared as .desktop storage ids; the display fields are
# resolved from the desktop file at login so store paths (desktopPath, Exec)
# never go stale across rebuilds/GC.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.plasma;

  # manage only when plasma is enabled and a favorites list is declared
  manages = cfg.enable && cfg.bigscreenFavorites != null;

  # declared set, one storage id per line
  favoritesLines = pkgs.writeText "bigscreen-favorites-lines" (
    (lib.concatStringsSep "\n" (lib.unique cfg.bigscreenFavorites)) + "\n"
  );

  kreadconfig6 = lib.getExe' pkgs.kdePackages.kconfig "kreadconfig6";

  ##############################################################################
  # Write bigscreen-favs from the declared storage ids.
  syncScript = pkgs.writeShellScript "bigscreen-favorites-sync" ''
    set -euo pipefail

    favs="${config.xdg.configHome}/bigscreen-favs"
    readconfig="${kreadconfig6}"

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    # print the absolute path of a storage id's desktop file
    # the pre-login user unit doesn't have the full session environment, and
    # /etc/set-environment's XDG_DATA_DIRS carries unexpanded $HOME/$USER, so
    # the hm profile locations are listed explicitly
    find_desktop() {
      local id="$1" root
      local roots=()
      if [ -n "''${XDG_DATA_DIRS:-}" ]; then
        IFS=':' read -ra roots <<< "$XDG_DATA_DIRS"
      fi
      roots+=(
        "$HOME/.local/share"
        "$HOME/.nix-profile/share"
        "/etc/profiles/per-user/${config.home.username}/share"
        "/run/current-system/sw/share"
      )
      for root in "''${roots[@]}"; do
        [ -n "$root" ] || continue
        if [ -f "$root/applications/$id" ]; then
          printf '%s\n' "$root/applications/$id"
          return 0
        fi
      done
      return 1
    }

    # escape a value the way kconfig stores strings (backslash doubled);
    # desktop file values have no embedded newlines for the keys we read,
    # but collapse them just in case
    esc() {
      printf '%s' "$1" | tr '\n' ' ' | sed 's/\\/\\\\/g'
    }

    : > "$tmp/favs_new"
    count=0
    while IFS= read -r storageId; do
      [ -n "$storageId" ] || continue
      if ! desktop="$(find_desktop "$storageId")"; then
        echo "bigscreen favorites: desktop file for '$storageId' not found; skipping" >&2
        continue
      fi

      # read the desktop entry fields (kreadconfig6 exits nonzero on missing keys)
      name="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key Name)" || name=""
      if [ -z "$name" ]; then
        echo "bigscreen favorites: no Name for '$storageId'; skipping" >&2
        continue
      fi
      entryPath="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key Exec)" || entryPath=""
      comment="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key Comment)" || comment=""
      icon="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key Icon)" || icon=""
      categories="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key Categories)" || categories=""
      startupNotify="$("$readconfig" --file "$desktop" --group "Desktop Entry" --key StartupNotify)" || startupNotify=""

      # match the formats the bigscreen UI writes (KService-derived):
      # categories as a comma list, startupNotify a bool defaulting to false
      categories="$(printf '%s' "$categories" | sed 's/;*$//' | tr ';' ',')"
      if [ -z "$startupNotify" ]; then
        startupNotify="false"
      fi

      # fields in kconfig's alphabetical write order (with a blank line
      # between groups, as kconfig writes them), so a UI re-save
      # (FavsManager rewrites the whole [Favs] group) produces no churn
      if [ "$count" -gt 0 ]; then
        printf '\n' >> "$tmp/favs_new"
      fi
      printf '[Favs][%s]\n' "$count" >> "$tmp/favs_new"
      printf 'categories=%s\n' "$(esc "$categories")" >> "$tmp/favs_new"
      printf 'comment=%s\n' "$(esc "$comment")" >> "$tmp/favs_new"
      printf 'desktopPath=%s\n' "$(esc "$desktop")" >> "$tmp/favs_new"
      printf 'entryPath=%s\n' "$(esc "$entryPath")" >> "$tmp/favs_new"
      printf 'icon=%s\n' "$(esc "$icon")" >> "$tmp/favs_new"
      printf 'name=%s\n' "$(esc "$name")" >> "$tmp/favs_new"
      printf 'startupNotify=%s\n' "$(esc "$startupNotify")" >> "$tmp/favs_new"
      printf 'storageId=%s\n' "$storageId" >> "$tmp/favs_new"

      count=$((count + 1))
    done < "${favoritesLines}"

    # apply the new file if it differs
    if ! cmp -s "$favs" "$tmp/favs_new"; then
      mkdir -p "$(dirname "$favs")"
      cp "$tmp/favs_new" "$favs"
    fi
  '';
in
{
  options.programs.plasma.bigscreenFavorites = lib.mkOption {
    type = with lib.types; nullOr (listOf str);
    default = null;
    example = [
      "chromium-browser.desktop"
      "org.kde.dolphin.desktop"
    ];
    description = ''
      Apps pinned to the plasma-bigscreen home screen, in order, as .desktop
      storage ids. Written to the bigscreen-favs kconfig file (the homescreen's
      own favorites store) before plasmashell starts. Entries are resolved
      against the desktop files present at login.
    '';
  };

  config = lib.mkIf manages {
    systemd.user.services.bigscreen-favorites = {
      Unit = {
        Description = "Write declarative plasma-bigscreen favorites";
        # must finish before plasmashell (FavsManager) reads bigscreen-favs
        After = [ "basic.target" ];
        Before = [
          "plasma-plasmashell.service"
          "graphical-session.target"
        ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${syncScript}";
      };
      Install = {
        WantedBy = [ "plasma-core.target" ];
      };
    };
  };
}
