# Reconcile the declarative global shortcut for the Qalculate plasmoid applet.
#
# plasmashell registers a per-widget global shortcut ("Activate <title> Widget")
# keyed by the widget's applet id from plasma-org.kde.plasma.desktop-appletsrc,
# e.g. "activate widget 146=Alt+Shift+Q,none,Activate Qalculate! Widget" in the
# [plasmashell] group of kglobalshortcutsrc. Applet ids are assigned by
# plasmashell at runtime and churn when the widget is removed/re-added (or its
# config is imported/rewritten), leaving the shortcut pointing at a dead id -
# which already happened once (bound against id 121, applet now id 146). After
# such a churn the file holds BOTH the stale bound entry (old id) and the
# freshly registered unbound entry (new id, "=none,...").
#
# This pre-login oneshot scans the (persisted) appletsrc for the qalculate
# applet's current id and reconciles the kglobalshortcutsrc entry, keyed on the
# stable "Qalculate" description text rather than the id:
#   - entry points at the current id     -> no-op if already bound
#                                           (byte-stable, nothing written)
#   - entry points at stale ids          -> dropped; their combo carries over
#                                           to the current id's entry
#   - entry missing or unbound ("none")  -> bound, preferring a combo from a
#                                           stale/duplicate entry, else the
#                                           declared default (Alt+Shift+Q)
#   - no qalculate widget found          -> no-op (never creates phantom entries)
#
# There is no ownership guard on "activate widget <id>": the id is read from
# the qalculate applet itself (applet ids are unique), so that key is this
# widget's action by construction. The script only ever touches lines that
# either carry the current id or a Qalculate description - everything else is
# left untouched.
#
# The Qalculate widget instance itself is GUI-added; both appletsrc and
# kglobalshortcutsrc are persisted via persist.kconfigFiles in default.nix, and
# kglobalshortcutsrc is in plasma-manager's resetFilesExclude, so this script
# owns only the Qalculate entry.
{
  lib,
  pkgs,
  ...
}:
let
  kglobalshortcutsrc = "\${QALC_KGLOBALSHORTRC:-\$HOME/.config/kglobalshortcutsrc}";
  appletsrc = "\${QALC_APPLETSRC:-\$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc}";

  reconcileScript = pkgs.writeShellScript "qalc-widget-shortcut-reconcile" ''
    set -euo pipefail

    plugin="com.dschopf.plasma.qalculate"
    combo="Alt+Shift+Q"
    description="Activate Qalculate! Widget"
    appletsrc="${appletsrc}"
    kglobal="${kglobalshortcutsrc}"

    # appletsrc is only read, but kglobalshortcutsrc must be edited in place:
    # it is an hm out-of-store symlink (persist.kconfigFiles), and sed -i on a
    # symlink path would replace the link and break the persist chain - so
    # resolve to the real persisted file first
    kglobal="$(readlink -f "$kglobal")"
    [ -f "$appletsrc" ] || { echo "qalc shortcut: no appletsrc, skipping" >&2; exit 0; }
    [ -f "$kglobal" ] || { echo "qalc shortcut: no kglobalshortcutsrc, skipping" >&2; exit 0; }

    # current qalculate applet id: the [Applets][N] whose plugin= matches
    # (the plugin line sits directly under the applet section or its
    # [Configuration] subgroup; both share the same id)
    id="$(awk -v plugin="$plugin" '
      /^\[/ { section = $0 }
      $0 == "plugin=" plugin && section ~ /\[Applets\]\[[0-9]+\]/ {
        # take the LAST [Applets][N] in the section name: nested applets
        # (e.g. inside the system tray, [Applets][131][Applets][132]) must
        # yield the innermost id, and [Configuration] subgroups keep
        # [Applets][N] as their last match - so the last match is the
        # applet id in both shapes
        s = section
        while (match(s, /\[Applets\]\[[0-9]+\]/)) {
          id = substr(s, RSTART, RLENGTH)
          s = substr(s, RSTART + RLENGTH)
        }
        gsub(/[^0-9]/, "", id)
        print id
        exit
      }
    ' "$appletsrc")"
    if [ -z "$id" ]; then
      echo "qalc shortcut: no $plugin widget found; leaving kglobalshortcutsrc alone" >&2
      exit 0
    fi

    in_group() { # in_group <group> <regex>: first line matching regex inside group
      awk -v group="$1" -v regex="$2" '
        /^\[/ { g = $0 }
        g == group && $0 ~ regex { print; exit }
      ' "$kglobal"
    }

    # the current widget's own line (its key names this applet's id), plus the
    # first line describing a Qalculate widget (the current entry, or a stale
    # one carrying the user-chosen combo after an id churn)
    target="$(in_group "[plasmashell]" "^activate widget $id=")"
    ours="$(in_group "[plasmashell]" "^activate widget [0-9]+=.*Qalculate")"

    # an existing entry keeps its user-chosen combo; the declared default
    # (re)applies when the entry is missing or unbound ("none", e.g. a
    # freshly registered widget whose action has no shortcut yet)
    combo_use="$combo"
    for line in "$target" "$ours"; do
      [ -n "$line" ] || continue
      c="$(printf '%s' "$line" | cut -d= -f2 | cut -d, -f1)"
      if [ -n "$c" ] && [ "$c" != "none" ]; then
        combo_use="$c"
        break
      fi
    done

    newline="activate widget $id=$combo_use,none,$description"
    hastarget=0
    if [ -n "$target" ]; then
      hastarget=1
    fi

    tmp="$(mktemp "$(dirname "$kglobal")/.qalc-reconcile.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT

    awk -v keyre="^activate widget $id=" -v newline="$newline" -v hastarget="$hastarget" '
      /^\[/ { group = $0 }
      # our widget line: replace in place (position stays alphabetical)
      group == "[plasmashell]" && $0 ~ keyre {
        print newline
        done = 1
        next
      }
      # stale qalculate entry (dead applet id): drop it, its combo was
      # already picked up above for the current entry
      group == "[plasmashell]" && /^activate widget [0-9]+=.*Qalculate/ {
        next
      }
      # target missing: insert before an alphabetically-later anchor line
      # within the group, keeping the sorted-key kconfig shape (see
      # modules/bigscreen-favorites.hm.nix for the byte-stability notes)
      !done && hastarget == 0 && group == "[plasmashell]" && /^clear[- ]?history=/ {
        print newline
        done = 1
      }
      { print }
      END { if (hastarget == 0 && !done) exit 1 }
    ' "$kglobal" > "$tmp" || {
      echo "qalc shortcut: [plasmashell] group or anchor not found; skipping insert" >&2
      exit 0
    }

    # apply only when the file actually changes (idempotent)
    if ! cmp -s "$kglobal" "$tmp"; then
      chmod "$(stat -c %a "$kglobal")" "$tmp"
      mv "$tmp" "$kglobal"
      trap - EXIT
      echo "qalc shortcut: reconciled activate widget $id"
    fi
  '';
in
{
  systemd.user.services.qalc-widget-shortcut-reconcile = {
    Unit = {
      Description = "Reconcile Qalculate widget global shortcut with applet id";
      After = [ "basic.target" ];
      # kglobalacceld is a kded6 module (current plasma has no standalone
      # plasma-kglobalaccel.service) and reads kglobalshortcutsrc when kded6
      # loads it - fix the file before kded6/plasmashell start
      Before = [
        "plasma-kded6.service"
        "plasma-plasmashell.service"
        "graphical-session.target"
      ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${reconcileScript}";
    };
    Install = {
      WantedBy = [ "plasma-core.target" ];
    };
  };
}
