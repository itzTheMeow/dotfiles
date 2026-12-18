# ytdl-sub backfills: YouTube series as Jellyfin TV shows.
#
# Started manually (`systemctl start ytdl-sub-update`); the unit restarts itself
# on failure until every episode is on disk - or until 5 consecutive runs make
# no progress (removed/privated episodes, a bad expectedEpisodes count), at
# which point it stops with an ntfy and waits for a manual restart. No timer.
#
# Design notes:
# - `Jellyfin TV Show Collection` bakes in date-based episode ordering, so the
#   custom `youtube_tv_show` preset swaps in
#   `season_by_collection__episode_by_playlist_index` (episode number = playlist
#   position).
# - `enable_bilateral_scraping: False` + `break_on_existing: False` make reruns
#   re-walk every playlist and retry failed episodes instead of stopping at the
#   newest archived entry (which would hide mid-playlist gaps forever) and
#   without doubling playlist requests via the bilateral reverse walk.
# - YouTube bot-checks datacenter IPs, so the wrapper probes the mullvad
#   exit-node SOCKS5 proxies (nixos/ehrman/mullvad-exit-nodes.nix, socks5 base
#   port + node index, bound to ehrman's tailscale IP) and only runs ytdl-sub
#   once it finds an IP that can currently fetch YouTube metadata. Success is
#   judged by episode-NFO counts, not ytdl-sub's exit code, so a run interrupted
#   by bot-checks simply fails the unit and restarts on a fresh IP.
# - Runs are bound: socket_timeout caps stalled connections per-request,
#   TimeoutStartSec kills a genuinely wedged run so systemd restarts it (see
#   the AGENTS.md rustic-backup lesson), and a completed backfill pings ntfy.
{
  config,
  host,
  lib,
  pkgs,
  xelib,
  ...
}:
let
  configFile = pkgs.writeText "ytdl-sub-config.yaml" ''
    configuration:
      working_directory: "${stateDir}/work"

    presets:
      "youtube_tv_show":
        preset:
          - "jellyfin_tv_show_collection"
          - "season_by_collection__episode_by_playlist_index"
          - "Max Video Quality"
        # decouple the on-disk folder name from the show title
        # (tv_show_name defaults to the subscription name and drives both)
        output_options:
          output_directory: "{tv_show_directory}/{tv_show_folder_name_sanitized}"
  '';
  defaultGenre = "YouTube";
  genres = lib.unique (map (k: shows.${k}.genre or defaultGenre) (lib.attrNames shows));
  # explicit "\n"-joined strings everywhere below: Nix ''-string indentation
  # stripping mixed into nested generators silently misindents the YAML
  # deterministic: attrNames is sorted
  mkGenreGroup =
    genre:
    assert safeYamlStr "genre" genre;
    lib.concatStrings [
      "  = ${genre}:\n"
      (lib.concatMapStrings mkShowYaml (
        lib.filter (k: (shows.${k}.genre or defaultGenre) == genre) (lib.attrNames shows)
      ))
    ];
  mkSeasonYaml =
    seasonIndex: season:
    assert safeYamlStr "season name" season.name;
    lib.concatStrings [
      "      s${pad2 seasonIndex}_name: \"${season.name}\"\n"
      "      s${pad2 seasonIndex}_url:\n"
      (lib.concatMapStrings (
        url:
        assert safeYamlStr "season url" url;
        "        - \"${url}\"\n"
      ) season.urls)
    ];
  mkShowYaml =
    showKey:
    let
      show = shows.${showKey};
    in
    # the attr key is the on-disk show folder and the wrapper's find target, so
    # it must be filesystem-safe and stable through ytdl-sub's "_sanitized"
    # (yt-dlp's sanitize_filename): keep it to this whitelist. Titles/names only
    # need to stay YAML-safe (no quotes/backslashes).
    assert safeKey showKey;
    assert safeYamlStr "show title" (show.title or showKey);
    lib.throwIf (builtins.length show.seasons > 40)
      "show ${showKey} has more than 40 seasons (TV Show Collection preset limit)"
      (
        lib.concatStrings [
          "    \"~${showKey}\":\n"
          "      tv_show_name: \"${show.title or showKey}\"\n"
          "      tv_show_folder_name: \"${showKey}\"\n"
          (lib.concatImapStrings mkSeasonYaml show.seasons)
        ]
      );
  pad2 = n: lib.fixedWidthString 2 "0" (toString n);
  # metadata probe target for pre-flight proxy checks (must be fetchable)
  probeUrl = "https://www.youtube.com/watch?v=2ZOvJd5ckDw";
  # one socks5 URL per exit node, bound to ehrman's tailscale IP
  proxies = map (
    n: "socks5h://${xelib.hosts.ehrman.ip}:${toString (socks5BasePort + n.index)}"
  ) xelib.exitNodes;
  # marker the wrapper rewrites with the chosen proxy before every run
  proxyPlaceholder = "__YTDLSUB_PROXY__";
  # eval-time input guards (asserted in the mk*Yaml generators above)
  # - safeKey: the attr key becomes the on-disk show folder and the wrapper's
  #   find target; it must survive ytdl-sub's "_sanitized" (yt-dlp's
  #   sanitize_filename) unchanged, so restrict it to a safe whitelist
  # - safeYamlStr: titles/names/urls go into double-quoted YAML strings (and
  #   the wrapper's double-quoted bash), so quotes/backslashes/newlines are
  #   forbidden there
  safeKey = s: builtins.match "[A-Za-z0-9 _-]+" s != null;
  safeYamlStr = what: s: builtins.match "[^\"\\\\\r\n]*" s != null;
  # single-quoted inside the wrapper's double-quoted ntfy message (keys are
  # safeKey-whitelisted, so no quoting chars can leak in)
  showList = lib.concatStringsSep ", " (map (k: "'${k}'") (lib.attrNames shows));
  # ── TV show subscriptions ──────────────────────────────────────────────
  # Attr key = on-disk show folder under ${tvDir} (also the subscription name).
  #   title            Jellyfin series title (NFO <title>; defaults to the key)
  #   genre            genre group / NFO <genre> (defaults to "YouTube")
  #   expectedEpisodes episode count the completion gate waits for
  #   seasons          ordered list of { name, urls }; list position = season
  #                    number, urls are any yt-dlp URLs (playlists, channels,
  #                    watch links). Limit: ≤40 seasons (preset cap); urls per
  #                    season are unbounded.
  #
  # File-wide overrides (episode_title/file_title/trimmed_title) trim episode
  # titles to the part after the last " - ". A show needing different logic can
  # override those variables directly inside its own subscription dict.
  shows = {
    "YouTube-SSundee-SkyFactory" = {
      title = "SkyFactory";
      genre = "Gaming";
      expectedEpisodes = 164;
      seasons = [
        {
          name = "SkyFactory";
          urls = [ "https://www.youtube.com/playlist?list=PLN6KTvbR7KD7upIfXPuPVF61NZpk0zZFA" ];
        }
        {
          name = "SkyFactory 2";
          urls = [ "https://www.youtube.com/playlist?list=PLwYFmNBRdCBfDEyqQitAqzFm4nLDsA_wE" ];
        }
        {
          name = "SkyFactory 3";
          urls = [ "https://www.youtube.com/playlist?list=PLmsEMHHH2z7hEiXESe8eb2Jira7UnZF5g" ];
        }
        {
          name = "SkyFactory 4";
          urls = [ "https://www.youtube.com/playlist?list=PLmsEMHHH2z7gjwCaEXhZ1YoCkc9NJAWmb" ];
        }
        {
          name = "SkyFactory 5";
          urls = [ "https://www.youtube.com/playlist?list=PL-9VO91bHiSn6dgLgHuh1TaR-QWPCtjlt" ];
        }
      ];
    };
    "YouTube-SSundee-Raft" = {
      title = "Raft";
      genre = "Gaming";
      expectedEpisodes = 16;
      seasons = [
        {
          name = "Raft";
          urls = [ "https://www.youtube.com/playlist?list=PL2Vk6tuxRlOYJtm9jFMOqHeWCrbNeTd0K" ];
        }
      ];
    };
  };
  # ehrman's `apps.mullvad-exit-nodes.details.basePorts.socks5`, folded across
  # hosts via xelib.apps (same accessor trawl/degoog use on this host)
  socks5BasePort = xelib.apps.mullvad-exit-nodes.details.basePorts.socks5;
  stateDir = "/var/lib/ytdl-sub";
  subscriptionsBody = lib.concatMapStrings mkGenreGroup genres;
  subscriptionsTemplate = pkgs.writeText "ytdl-sub-subscriptions.yaml" ''
    __preset__:
      overrides:
        # the wrapper rewrites ${proxyPlaceholder} with the chosen proxy per run
        proxy_url: "${proxyPlaceholder}"
        tv_show_directory: "${tvDir}"
        # reruns re-walk every playlist forward and retry mid-playlist gaps;
        # the bilateral reverse walk (auto-enabled by the collection preset
        # once a download archive exists) would just double playlist requests
        enable_bilateral_scraping: False
        # episode titles like "Minecraft Modded SkyFactory 1 - TWERKING FOR TREES?"
        # display as just the part after the dash; full title kept as fallback
        episode_title: "{trimmed_title}"
        # file_title default is "{title_sanitized}" (helpers/players.yaml _base)
        file_title: "{trimmed_title}"
        trimmed_title: >-
          {
            %strip(
              %string(
                %array_at(
                  %split( title, " - " ),
                  -1,
                  title
                )
              )
            )
          }
      ytdl_options:
        break_on_existing: False
        # keep the per-request path bounded so a stalled connection can't wedge
        # the run (the unit's TimeoutStartSec catches everything else)
        socket_timeout: 60
        proxy: "{proxy_url}"
        # stretch each IP's lifetime: faster request rates get the IP
        # bot-flagged quickly, which kills the rest of the run
        # (must be bare numbers - quoted strings break yt-dlp's comparisons)
        sleep_interval: 2
        max_sleep_interval: 5

    "youtube_tv_show":
    ${subscriptionsBody}'';
  tvDir = "/mnt/tv";
  wrapper = pkgs.writeShellApplication {
    name = "ytdl-sub-update";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gnused
      ntfy-sh
      util-linux
      ytdl-sub
      yt-dlp
    ];
    # NTFY_CONFIG/NTFY_TOPIC come from the service environment (ntfy publish
    # reads the per-host token from NTFY_CONFIG)
    text = ''
      STATE="${stateDir}"
      TV="${tvDir}"
      mkdir -p "$STATE"

      # run show_status DIRECTLY (not inside $(...)): it must run in this shell
      # so TOTAL survives for the stall detection below - a command substitution
      # would run it in a subshell, and with nounset the later $TOTAL expansion
      # would be a fatal unbound-variable error
      report_status() {
        if show_status > "$STATE/status.out"; then
          COMPLETE=1
        else
          COMPLETE=0
        fi
        STATUS_OUT=$(cat "$STATE/status.out")
      }

      show_status() {
        INCOMPLETE=0
        TOTAL=0
        check_show() {
          folder="$1"
          expected="$2"
          count=$(find "$TV/$folder" -name '*.nfo' ! -name 'tvshow.nfo' 2>/dev/null | wc -l)
          TOTAL=$((TOTAL + count))
          echo "  $folder: $count/$expected episodes"
          if [ "$count" -lt "$expected" ]; then
            INCOMPLETE=1
          fi
        }
      ${
        lib.concatMapStrings (k: "      check_show \"${k}\" ${toString shows.${k}.expectedEpisodes}\n") (
          lib.attrNames shows
        )
      }  if [ "$INCOMPLETE" -eq 1 ]; then
          return 1
        fi
        return 0
      }

      # /mnt/tv must be the rclone mount, not the bare tmpfiles directory
      mountpoint -q "${tvDir}" || {
        echo "${tvDir} is not mounted (rclone mount not up yet)"
        exit 1
      }

      echo "Episode status:"
      report_status
      echo "$STATUS_OUT"
      if [ "$COMPLETE" -eq 1 ]; then
        echo "All episodes present, nothing to do."
        rm -f "$STATE/last-count" "$STATE/stall-streak"
        exit 0
      fi

      # find a proxy whose IP YouTube currently accepts for metadata
      PROXY=""
      ATTEMPTS=$(( ${toString (builtins.length proxies)} * 3 ))
      for _ in $(seq 1 "$ATTEMPTS"); do
        CANDIDATE=$(printf '%s\n' ${toString proxies} | shuf -n 1)
        echo "Probing $CANDIDATE ..."
        if timeout 45 yt-dlp --proxy "$CANDIDATE" --socket-timeout 20 \
            --skip-download --print '%(title)s' --no-warnings "${probeUrl}" >/dev/null 2>&1; then
          PROXY="$CANDIDATE"
          break
        fi
        sleep 5
      done

      if [ -z "$PROXY" ]; then
        echo "No proxy IP was accepted by YouTube this round"
        exit 1
      fi
      echo "Using $PROXY"

      mkdir -p "$STATE"
      sed "s|${proxyPlaceholder}|$PROXY|" ${subscriptionsTemplate} > "$STATE/subscriptions.yaml"

      # completion is judged by the episode counts above, not the exit code
      set +e
      ytdl-sub -c ${configFile} --suppress-colors sub "$STATE/subscriptions.yaml"
      RC=$?
      set -e
      echo "ytdl-sub exited with code $RC"

      echo "Episode status after run:"
      report_status
      echo "$STATUS_OUT"
      if [ "$COMPLETE" -eq 1 ]; then
        echo "Backfill complete"
        rm -f "$STATE/last-count" "$STATE/stall-streak"
        # low-noise signal only: failures would ntfy-spam every RestartSec
        NTFY_TOPIC="$NTFY_TOPIC-ytdlsub" timeout 60 ntfy publish \
          -t "ytdl-sub Backfill Complete" "All shows done: ${showList}"
      else
        # if expectedEpisodes overcounts what YouTube can still serve (removed
        # or privated entries, a miscount), the restart loop would never end;
        # give up with an ntfy after 5 consecutive runs without progress
        LAST=$(cat "$STATE/last-count" 2>/dev/null || echo 0)
        STREAK=$(cat "$STATE/stall-streak" 2>/dev/null || echo 0)
        if [ "$TOTAL" -gt "$LAST" ]; then
          STREAK=0
        else
          STREAK=$((STREAK + 1))
        fi
        echo "$TOTAL" > "$STATE/last-count"
        echo "$STREAK" > "$STATE/stall-streak"
        if [ "$STREAK" -ge 5 ]; then
          echo "No progress in 5 consecutive runs; stopping"
          # clean exit so Restart=on-failure stops the loop; a manual
          # `systemctl restart ytdl-sub-update` starts 5 fresh attempts
          rm -f "$STATE/last-count" "$STATE/stall-streak"
          NTFY_TOPIC="$NTFY_TOPIC-ytdlsub" timeout 60 ntfy publish \
            -t "ytdl-sub Backfill Stalled" "No progress in 5 consecutive runs, giving up. $STATUS_OUT"
          exit 0
        fi
        echo "Backfill incomplete (stall streak $STREAK/5); unit will restart with a fresh proxy"
        exit 1
      fi
    '';
  };
in
{
  systemd.services.ytdl-sub-update = {
    description = "ytdl-sub backfill: YouTube series as Jellyfin TV shows";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # ntfy publish reads the per-host token + topic (see _common/ntfy.nix)
    environment = {
      NTFY_CONFIG = "/home/${host.username}/.config/ntfy/client.yml";
      NTFY_TOPIC = config.environment.sessionVariables.NTFY_TOPIC;
    };
    serviceConfig = {
      Type = "oneshot";
      User = host.username;
      ExecStart = "${wrapper}/bin/ytdl-sub-update";
      # ytdl-sub writes its .ytdl-sub-lock into the cwd; the systemd default
      # (/) isn't writable by this user
      WorkingDirectory = stateDir;
      # each restart re-probes and re-picks a random exit-node IP; flagged IPs
      # need time to cool off, so don't retry too hot
      Restart = "on-failure";
      RestartSec = "5min";
      # bound the run like rustic-backup does (AGENTS.md): a hung oneshot stays
      # "activating" forever and silently swallows later manual starts. Generous
      # enough for a full multi-show pull; the killed unit restarts on a fresh IP.
      TimeoutStartSec = "24h";
      StateDirectory = "ytdl-sub";
    };
  };
}
