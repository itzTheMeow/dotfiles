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
        # Jellyfin series metadata in tvshow.nfo: studio + air timeframe.
        # Empty override defaults are skipped by the nfo_tags plugin, so shows
        # without year fields just omit those tags. SSundee is deliberately not
        # a studio - he's the Creator actor (injected by the wrapper's
        # inject_meta)
        output_directory_nfo_tags:
          tags:
            studio:
              - "YouTube"
            year: "{tv_show_year}"
            premiered: "{tv_show_premiered}"
            enddate: "{tv_show_enddate}"
  '';
  defaultGenre = "YouTube";
  # valid values of tv_show_collection_episode_ordering (tv_show_collection.yaml)
  episodeOrderings = [
    "playlist-index"
    "playlist-index-reversed"
    "upload-year-month-day"
    "upload-year-month-day-reversed"
  ];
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
      # per-show override of the collection episode ordering; the preset
      # defaults to playlist-index, only emit the override when it differs
      ordering = show.episodeOrdering or "playlist-index";
      orderingOverride =
        if ordering == "playlist-index" then
          ""
        else
          "      tv_show_collection_episode_ordering: \"${ordering}\"\n";
      # optional per-show slice for third-party playlists containing foreign or
      # misordered entries (e.g. "1-16"); resolved by the preset's
      # ytdl_options.playlist_items variable. The preset's "1-" default selects
      # every item, so shows without playlistItems are unaffected. (ytdl_options
      # cannot be set inside a "~"-prefixed subscription dict - that whole dict
      # is overrides - so the slice flows through a variable instead.)
      playlistItems = show.playlistItems or "";
      seriesMeta = lib.concatStrings [
        "      tv_show_channel: \"${show.channel or ""}\"\n"
        "      tv_show_year: \"${show.year or ""}\"\n"
        "      tv_show_premiered: \"${show.premiered or ""}\"\n"
        "      tv_show_enddate: \"${show.enddate or ""}\"\n"
      ];
      show = shows.${showKey};
      sliceOverride =
        if playlistItems == "" then "" else "      playlist_items_slice: \"${playlistItems}\"\n";
    in
    # the attr key is the on-disk show folder and the wrapper's find target, so
    # it must be filesystem-safe and stable through ytdl-sub's "_sanitized"
    # (yt-dlp's sanitize_filename): keep it to this whitelist. Titles/names only
    # need to stay YAML-safe (no quotes/backslashes); channel also feeds the
    # wrapper's sed injection, so it must be sed-safe.
    assert safeKey showKey;
    assert safeYamlStr "show title" (show.title or showKey);
    assert safeSedStr "show channel" (show.channel or "");
    assert safeSedStr "show year" (show.year or "");
    assert safeSedStr "show premiered" (show.premiered or "");
    assert safeSedStr "show enddate" (show.enddate or "");
    assert safePlaylistItems "show ${showKey} playlistItems" playlistItems;
    assert lib.elem ordering episodeOrderings;
    lib.throwIf (builtins.length show.seasons > 40)
      "show ${showKey} has more than 40 seasons (TV Show Collection preset limit)"
      (
        lib.concatStrings [
          "    \"~${showKey}\":\n"
          "      tv_show_name: \"${show.title or showKey}\"\n"
          "      tv_show_folder_name: \"${showKey}\"\n"
          seriesMeta
          orderingOverride
          sliceOverride
          (lib.concatImapStrings mkSeasonYaml show.seasons)
          (lib.optionalString (show.specials or null != null) (mkSpecialsYaml show.specials))
        ]
      );
  # optional Season 0 (Jellyfin "specials"); s00 is a first-class season in the
  # TV Show Collection preset (own download blocks + namedseason tag)
  mkSpecialsYaml =
    specials:
    assert safeYamlStr "specials name" specials.name;
    lib.concatStrings [
      "      s00_name: \"${specials.name}\"\n"
      "      s00_url:\n"
      (lib.concatMapStrings (
        url:
        assert safeYamlStr "specials url" url;
        "        - \"${url}\"\n"
      ) specials.urls)
    ];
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
  # - safeYamlStr: titles/names/urls go into double-quoted YAML strings, so
  #   quotes/backslashes/newlines are forbidden there
  # - safeSedStr: channel/year/premiered/enddate additionally land in the
  #   wrapper's sed replacements AND its double-quoted bash call lines, so
  #   &, |, \ (sed) and $, ` (shell expansion) are forbidden too
  safeKey = s: builtins.match "[A-Za-z0-9 _-]+" s != null;
  # yt-dlp's playlist_items slice spec: comma-separated items/ranges of numbers;
  # "" (unset) is allowed and emits nothing
  safePlaylistItems =
    what: s:
    assert safeYamlStr what s;
    s == "" || builtins.match "[0-9,-]+" s != null;
  safeSedStr =
    what: s:
    assert safeYamlStr what s;
    builtins.match "[^&|\\\\$`\r\n]*" s != null;
  safeYamlStr = what: s: builtins.match "[^\"\\\\\r\n]*" s != null;
  # single-quoted inside the wrapper's double-quoted ntfy message (keys are
  # safeKey-whitelisted, so no quoting chars can leak in)
  showList = lib.concatStringsSep ", " (map (k: "'${k}'") (lib.attrNames shows));
  # ── TV show subscriptions ──────────────────────────────────────────────
  # Attr key = on-disk show folder under ${tvDir} (also the subscription name).
  #   title            Jellyfin series title (NFO <title>; defaults to the key)
  #   genre            genre group / NFO <genre> (defaults to "YouTube")
  #   expectedEpisodes episode count the completion gate waits for
  #   channel          Creator person name (NFO <actor><type>Creator</type>;
  #   year/premiered/enddate  series air timeframe (NFO <year>/<premiered>/<enddate>)
  #   seasons          ordered list of { name, urls }; list position = season
  #                    number, urls are any yt-dlp URLs (playlists, channels,
  #                    watch links). Limit: ≤40 seasons (preset cap); urls per
  #                    season are unbounded.
  #   playlistItems    optional yt-dlp playlist_items slice applied to every
  #                    season url of the show (cuts foreign/misordered entries
  #                    out of third-party playlists; works for multi-season
  #                    shows when one shared slice selects the right range of
  #                    each playlist)
  #   specials         optional Season 0 ("Specials" in Jellyfin): { name, urls }
  #   episodeOrdering  episode numbering: "playlist-index" (default),
  #                    "playlist-index-reversed" (newest-first playlists), or
  #                    "upload-year-month-day"(-reversed) — numbering by upload
  #                    date, needed when playlist positions aren't chronological
  #                    or a season mixes playlists with watch urls
  #
  # File-wide overrides (episode_title/file_title/trimmed_title) trim episode
  # titles to the part after the last " - ". A show needing different logic can
  # override those variables directly inside its own subscription dict.
  shows = {
    "YouTube-SSundee-SkyFactory" = {
      title = "SSundee's SkyFactory";
      genre = "Gaming";
      expectedEpisodes = 164;
      channel = "SSundee";
      year = "2014";
      premiered = "2014-08-10";
      enddate = "2021-01-04";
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
      title = "SSundee's Raft";
      genre = "Gaming";
      expectedEpisodes = 16;
      channel = "SSundee";
      year = "2020";
      premiered = "2020-05-19";
      enddate = "2022-07-28";
      seasons = [
        {
          name = "Raft";
          urls = [ "https://www.youtube.com/playlist?list=PL2Vk6tuxRlOYJtm9jFMOqHeWCrbNeTd0K" ];
        }
      ];
    };
    "YouTube-SSundee-Aftermath" = {
      title = "SSundee's Aftermath";
      genre = "Gaming";
      expectedEpisodes = 3;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-01-25";
      enddate = "2016-02-08";
      playlistItems = "1-3";
      seasons = [
        {
          name = "Aftermath";
          urls = [ "https://www.youtube.com/playlist?list=PLuCN5uJINXuLjI9vSHb0ZJSxHFleKHM6y" ];
        }
      ];
    };
    "YouTube-SSundee-DiepIO" = {
      title = "SSundee's Diep.io";
      genre = "Gaming";
      expectedEpisodes = 5;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-05-16";
      enddate = "2016-05-29";
      # the official playlist is newest-first, so reversed numbering
      episodeOrdering = "playlist-index-reversed";
      seasons = [
        {
          name = "Diep.io";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5srkjbHRkQPYEIN570gDE4Qa" ];
        }
      ];
    };
    "YouTube-SSundee-HeadHunter" = {
      title = "SSundee's Head Hunter";
      genre = "Gaming";
      expectedEpisodes = 8;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-04-08";
      enddate = "2016-05-20";
      seasons = [
        {
          name = "Head Hunter";
          urls = [ "https://www.youtube.com/playlist?list=PLJCYy9wQP5gw" ];
        }
      ];
    };
    "YouTube-SSundee-100WaysToDie" = {
      title = "SSundee's 100 Ways To Die";
      genre = "Gaming";
      expectedEpisodes = 27;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-05-22";
      enddate = "2017-03-12";
      # one slice for both seasons: S1 = chronological [1]-[16] (the three
      # private episodes come from Crundee re-uploads), S2's playlist only has
      # 11 entries so 1-16 selects them all with correct indexes
      playlistItems = "1-16";
      seasons = [
        {
          name = "100 Ways To Die";
          urls = [ "https://www.youtube.com/playlist?list=PLP2Ic7QXTS1A" ];
        }
        {
          name = "100 Ways To Die 2";
          urls = [ "https://www.youtube.com/playlist?list=PLh_W0StBeRS4h7WUhhVTUUqVQyZNi0csz" ];
        }
      ];
    };
    "YouTube-SSundee-Astroneer" = {
      title = "SSundee's Astroneer";
      genre = "Gaming";
      expectedEpisodes = 5;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-12-21";
      enddate = "2017-01-18";
      playlistItems = "1-5";
      seasons = [
        {
          name = "Astroneer";
          urls = [ "https://www.youtube.com/playlist?list=PLaeFx4405BNmiKINdH6zTkbLy6M-Pvhss" ];
        }
      ];
    };
    "YouTube-SSundee-MeatCastle" = {
      title = "SSundee's Meat Castle";
      genre = "Gaming";
      expectedEpisodes = 29;
      channel = "SSundee";
      year = "2013";
      premiered = "2013-12-21";
      enddate = "2014-07-20";
      seasons = [
        {
          name = "Meat Castle";
          urls = [ "https://www.youtube.com/playlist?list=PLjlpl840iASU2d7OtBLil5fCI9Ooy_-GD" ];
        }
      ];
    };
    "YouTube-SSundee-BloodNBones" = {
      title = "SSundee's Blood N Bones";
      genre = "Gaming";
      expectedEpisodes = 38;
      channel = "SSundee";
      year = "2014";
      premiered = "2014-04-21";
      enddate = "2014-12-16";
      seasons = [
        {
          name = "Blood N Bones";
          urls = [ "https://www.youtube.com/playlist?list=PLAlkV4yoR7njDU2VFTSJqJInxNjQeebVt" ];
        }
      ];
    };
    "YouTube-SSundee-CrashLanding" = {
      title = "SSundee's Crash Landing";
      genre = "Gaming";
      expectedEpisodes = 15;
      channel = "SSundee";
      year = "2014";
      premiered = "2014-09-05";
      enddate = "2014-12-18";
      seasons = [
        {
          name = "Crash Landing";
          urls = [ "https://www.youtube.com/playlist?list=PLAlkV4yoR7nhYyDzi43XGNMUiRL4v0Guu" ];
        }
      ];
    };
    "YouTube-LanceyPooh-LostInMinecraft" = {
      title = "Lancey & Crainer's Lost in Minecraft";
      genre = "Gaming";
      expectedEpisodes = 12;
      channel = "Lanceypooh";
      year = "2014";
      premiered = "2014-04-13";
      enddate = "2014-07-12";
      # Lancey's official playlist skips Day 6 (the video exists on his channel
      # but was never added to it), so it is combined with the Day 6 watch url
      # and date-based ordering merges both sources chronologically
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Lost in Minecraft";
          urls = [
            "https://www.youtube.com/playlist?list=PLiqjpATYm9mMQGcKr1Zt75_nH_R_Zbnv8"
            "https://www.youtube.com/watch?v=n42yqMeFSzc"
          ];
        }
      ];
    };
    "YouTube-SSundee-TerraTech" = {
      title = "SSundee's Terra Tech";
      genre = "Gaming";
      expectedEpisodes = 14;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-07-23";
      enddate = "2015-09-14";
      # the official playlist is newest-first, so reversed numbering
      episodeOrdering = "playlist-index-reversed";
      seasons = [
        {
          name = "Terra Tech";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5srBASj-RLsMbkm32rVRmBSW" ];
        }
      ];
    };
    "YouTube-SSundee-TerraTech2" = {
      title = "SSundee's Terra Tech 2";
      genre = "Gaming";
      expectedEpisodes = 5;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-09-19";
      enddate = "2016-06-26";
      # the playlist is newest-first and its finale ("WALL-E IS BACK?!") was
      # published 8 months after the rest, so neither playlist order nor its
      # reverse is chronological - date-based ordering instead
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Terra Tech 2";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5sq0aBvzUO0oUKJGdw9Ys-io" ];
        }
      ];
    };
    "YouTube-SSundee-ClashOfClans" = {
      title = "SSundee's Clash of Clans";
      genre = "Gaming";
      expectedEpisodes = 9;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-01-06";
      enddate = "2015-08-04";
      seasons = [
        {
          name = "Clash of Clans";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5soMcG7aqokLAFLkC7R7Aul7" ];
        }
      ];
    };
    "YouTube-SSundee-ShellShockLive" = {
      title = "SSundee's Shell Shock Live";
      genre = "Gaming";
      expectedEpisodes = 15;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-02-16";
      enddate = "2026-04-28";
      # no playlist exists for this series (single videos across 2016-2026);
      # split into the original 2016-17 run and the modern friends-group era,
      # each date-ordered since there are no playlist indices to order by
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Shell Shock Live";
          urls = [
            "https://www.youtube.com/watch?v=Lh7bhg6dsrc"
            "https://www.youtube.com/watch?v=OWwIWtvBCZc"
            "https://www.youtube.com/watch?v=a59DKd68U7Y"
            "https://www.youtube.com/watch?v=3wnAmUMwB6Q"
            "https://www.youtube.com/watch?v=7_wdPACDKPc"
            "https://www.youtube.com/watch?v=IjT95Zy1tbw"
            "https://www.youtube.com/watch?v=j_s88-A-Tj8"
            "https://www.youtube.com/watch?v=DMX1ReeyIsc"
          ];
        }
        {
          name = "Shell Shock Live 2";
          urls = [
            "https://www.youtube.com/watch?v=V6-vePEkJ0g"
            "https://www.youtube.com/watch?v=AITdangLY9s"
            "https://www.youtube.com/watch?v=a5Itb3vjwT8"
            "https://www.youtube.com/watch?v=JxTLZtTJREM"
            "https://www.youtube.com/watch?v=lUOTOdy4FAM"
            "https://www.youtube.com/watch?v=Ec6FcX6J9e4"
            "https://www.youtube.com/watch?v=OBQAt4R80rA"
          ];
        }
      ];
    };
    "YouTube-SSundee-TABS" = {
      title = "SSundee's TABS";
      genre = "Gaming";
      expectedEpisodes = 5;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-07-27";
      enddate = "2019-09-23";
      # no playlist exists for this series (single videos across 2016-2019);
      # date-ordered since there are no playlist indices to order by
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "TABS";
          urls = [
            "https://www.youtube.com/watch?v=bHP3sIGLPKY"
            "https://www.youtube.com/watch?v=GrItB29maXw"
            "https://www.youtube.com/watch?v=ya16epxOSzg"
            "https://www.youtube.com/watch?v=uAhXCs2Sz3Q"
            "https://www.youtube.com/watch?v=JRJZujx6bAc"
          ];
        }
      ];
    };
    "YouTube-SSundee-GoldCobblestone" = {
      title = "SSundee's Gold Cobblestone";
      genre = "Gaming";
      expectedEpisodes = 18;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-11-14";
      enddate = "2016-03-25";
      seasons = [
        {
          name = "Gold Cobblestone";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5srvTlMUL9MHEyoJABZS9NGy" ];
        }
      ];
    };
    "YouTube-SSundee-TrollCraft" = {
      title = "SSundee's TrollCraft";
      genre = "Gaming";
      expectedEpisodes = 42;
      channel = "SSundee";
      year = "2016";
      premiered = "2016-08-27";
      enddate = "2017-04-23";
      # the official playlist is newest-first and no longer complete: 7 later
      # episodes were never added to it (only findable by search - they are
      # also hidden from the channel's uploads tab) and one playlist entry
      # vanished, so playlist-position ordering is unusable; date-based
      # numbering merges playlist + stray watch urls chronologically. The
      # REACTING/BEST-OF videos are not episodes -> Season 0 specials
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "TrollCraft";
          urls = [
            "https://www.youtube.com/playlist?list=PLz7GQsHwn5srxoRoO3fcQnTGlxBp7zcnU"
            "https://www.youtube.com/watch?v=wJq-g5DxqfY"
            "https://www.youtube.com/watch?v=Rl7pE-VRuqc"
            "https://www.youtube.com/watch?v=3Kfq4W8umWU"
            "https://www.youtube.com/watch?v=ZQyTRDYgAIk"
            "https://www.youtube.com/watch?v=gfgLwbzrI1I"
            "https://www.youtube.com/watch?v=hnrzVd-p_2U"
            "https://www.youtube.com/watch?v=kBTSbsx5v_Q"
          ];
        }
      ];
      specials = {
        name = "Specials";
        urls = [
          "https://www.youtube.com/watch?v=DP8qwUoUUfM"
          "https://www.youtube.com/watch?v=rq-dJrwDAPY"
        ];
      };
    };
    "YouTube-SSundee-JailBreak" = {
      title = "SSundee's Jail Break";
      genre = "Gaming";
      expectedEpisodes = 90;
      channel = "SSundee";
      year = "2013";
      premiered = "2013-10-15";
      enddate = "2018-12-04";
      # S3 is the official School Jail Break playlist, which dropped episode
      # [22] ("WE ARE ALL BONED", still live on the channel) - the watch url
      # refills it. S1/S2/S4 use complete third-party curators' playlists
      # (S4's titles are "(Prisons)"). All four playlists are chronological,
      # but one shared date-based ordering is required because S3 mixes
      # playlist positions with a watch url
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Jail Break";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju_O4zlnexsq8ocuLBXOH14E" ];
        }
        {
          name = "Jail Break 2";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju_hXLItM0inzDEvkbcmiRw9" ];
        }
        {
          name = "School Jail Break";
          urls = [
            "https://www.youtube.com/playlist?list=PLz7GQsHwn5sqi9AEUeRripd8uUlEGjrxI"
            "https://www.youtube.com/watch?v=QxQmIV5Ixn8"
          ];
        }
        {
          name = "Prisons";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju_ggWoc-MKc3Fc0C55t5EHS" ];
        }
      ];
    };
    "YouTube-SSundee-CrundeeCraft" = {
      title = "SSundee's CrundeeCraft";
      genre = "Gaming";
      expectedEpisodes = 52;
      channel = "SSundee";
      year = "2015";
      premiered = "2015-07-05";
      enddate = "2016-06-30";
      seasons = [
        {
          name = "CrundeeCraft";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5spi6NZa6pRUsO8LoBi3y1-H" ];
        }
      ];
    };
    "YouTube-SSundee-Factions" = {
      title = "SSundee's Factions";
      genre = "Gaming";
      expectedEpisodes = 69;
      channel = "SSundee";
      year = "2014";
      premiered = "2014-04-09";
      enddate = "2016-05-03";
      # four server eras in one show, ordered by upload date (S1/S2 have no
      # playlist at all - bare watch url lists; S3/S4's official playlists are
      # chronological so date numbering matches their positions)
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Factions";
          urls = [
            "https://www.youtube.com/watch?v=b-y5Q8-exo8"
            "https://www.youtube.com/watch?v=897GBptWp3E"
            "https://www.youtube.com/watch?v=BFnR4IZGT54"
            "https://www.youtube.com/watch?v=WtvHG4NxAio"
            "https://www.youtube.com/watch?v=aBFiScDGDg4"
            "https://www.youtube.com/watch?v=kGafkF4fBkg"
            "https://www.youtube.com/watch?v=oCnWybhQWSk"
            "https://www.youtube.com/watch?v=m0dkWiFFc90"
            "https://www.youtube.com/watch?v=0zcl3oYv0Po"
            "https://www.youtube.com/watch?v=AaDSKmU13pI"
            "https://www.youtube.com/watch?v=dF6OLT6keGw"
            "https://www.youtube.com/watch?v=7OUvIY1yiwo"
            "https://www.youtube.com/watch?v=A7dd1GrN4iU"
            "https://www.youtube.com/watch?v=j8pQkrzGj48"
            "https://www.youtube.com/watch?v=y-24choBUc0"
            "https://www.youtube.com/watch?v=ecwOEr-q2pA"
            "https://www.youtube.com/watch?v=vnDC2ZYEgiA"
            "https://www.youtube.com/watch?v=ZI7gs-tqu6E"
            "https://www.youtube.com/watch?v=VJOurUpSmFY"
          ];
        }
        {
          name = "Factions Battle";
          urls = [
            "https://www.youtube.com/watch?v=C-NUycoVj5Y"
            "https://www.youtube.com/watch?v=OICHy1Nhsyk"
            "https://www.youtube.com/watch?v=FeM3QeFR1Ik"
            "https://www.youtube.com/watch?v=8-OmSKmiTRw"
            "https://www.youtube.com/watch?v=NadGYTm4U2A"
            "https://www.youtube.com/watch?v=iXN-O8ky2Z8"
            "https://www.youtube.com/watch?v=mlAJducMepo"
            "https://www.youtube.com/watch?v=HrgOwldZDuI"
            "https://www.youtube.com/watch?v=Fg7KsnoRwYg"
            "https://www.youtube.com/watch?v=qbDRgF4Astw"
            "https://www.youtube.com/watch?v=73LJp6JQP50"
          ];
        }
        {
          name = "Factions Battle 3.0";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5sqlSk7TSY_FC7kxD5pM-ja2" ];
        }
        {
          name = "Exotic Factions";
          urls = [ "https://www.youtube.com/playlist?list=PLz7GQsHwn5sp5sTARr6akMfoqMVnzaG2s" ];
        }
      ];
    };
    "YouTube-SSundee-SkyRealms" = {
      title = "SSundee's Sky Realms";
      genre = "Gaming";
      expectedEpisodes = 16;
      channel = "SSundee";
      year = "2017";
      premiered = "2017-03-18";
      enddate = "2017-08-24";
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Sky Realms";
          urls = [
            "https://www.youtube.com/playlist?list=PLz7GQsHwn5spikA3gQ-z4nRT6iE3lCuMn"
            "https://www.youtube.com/watch?v=wk7rKxafVxk"
          ];
        }
      ];
    };
    "YouTube-SSundee-Sims4" = {
      title = "SSundee's Sims 4";
      genre = "Gaming";
      expectedEpisodes = 28;
      channel = "SSundee";
      year = "2014";
      premiered = "2014-10-23";
      enddate = "2018-10-15";
      seasons = [
        {
          name = "Sims 4";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju-7iMtoi3n0mrrrc2UdBsDS" ];
        }
        {
          name = "Sims 4 Season 2";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju_X9fEpTAf4gdQXAJZWKQeH" ];
        }
      ];
    };
    "YouTube-SSundee-FarmingValley" = {
      title = "SSundee's Farming Valley";
      genre = "Gaming";
      expectedEpisodes = 13;
      channel = "SSundee";
      year = "2017";
      premiered = "2017-05-18";
      enddate = "2017-09-10";
      seasons = [
        {
          name = "Farming Valley";
          urls = [ "https://www.youtube.com/playlist?list=PLEl5-VPjMju-nqd5M68dB1Jr4PMcVEkXy" ];
        }
      ];
    };
    "YouTube-jacksepticeye-PapersPlease" = {
      title = "Jacksepticeye's Papers, Please";
      genre = "Gaming";
      expectedEpisodes = 17;
      channel = "jacksepticeye";
      year = "2015";
      premiered = "2015-12-18";
      enddate = "2019-06-16";
      playlistItems = "1-12";
      episodeOrdering = "upload-year-month-day";
      seasons = [
        {
          name = "Papers, Please";
          urls = [ "https://www.youtube.com/playlist?list=PLMBYlcH3smRyq8QeLOBjXtvjBldTDf4Zx" ];
        }
        {
          name = "Papers, Please (Revisited)";
          urls = [
            "https://www.youtube.com/watch?v=G9nyuqOS74A"
            "https://www.youtube.com/watch?v=IUurmCdL-i0"
            "https://www.youtube.com/watch?v=2jgHf3pgTXQ"
            "https://www.youtube.com/watch?v=o4liCKvRppE"
            "https://www.youtube.com/watch?v=WzC0Cb4bkZw"
          ];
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
        # plot: full description, source url moved to the end
        # (the preset default leads with the webpage_url)
        episode_plot: >-
          {
            %concat(
              description,
              %unescape("\n"),
              webpage_url
            )
          }
        # per-show series metadata (tvshow.nfo studio/year/premiered/enddate +
        # the wrapper's Creator person injection); empty values are skipped by
        # the nfo_tags plugin
        tv_show_channel: ""
        tv_show_year: ""
        tv_show_premiered: ""
        tv_show_enddate: ""
        # neutral playlist_items default (selects all items, no filtering and
        # no numbering change); shows with playlistItems override this
        playlist_items_slice: "1-"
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
        # per-show slice (shows.youtube-<key>.playlistItems overrides it; the
        # "1-" default selects every item, so no-slice shows are unaffected).
        # ytdl_options cannot be set inside a "~"-prefixed subscription dict
        # (that whole dict is overrides), so this is a variable, not a literal
        playlist_items: "{playlist_items_slice}"
        # stretch each IP's lifetime: faster request rates get the IP
        # bot-flagged quickly, which kills the rest of the run
        # (must be bare numbers - quoted strings break yt-dlp's comparisons)
        sleep_interval: 2
        max_sleep_interval: 5

    "youtube_tv_show":
    ${subscriptionsBody}'';
  thumbConverter = pkgs.callPackage ../../_features/thumb-converter/package.nix { };
  tvDir = "/mnt/tv";
  wrapper = pkgs.writeShellApplication {
    name = "ytdl-sub-update";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gnused
      ntfy-sh
      thumbConverter
      util-linux
      ytdl-sub
      yt-dlp
    ];
    # NTFY_CONFIG/NTFY_TOPIC come from the service environment (ntfy publish
    # reads the per-host token from NTFY_CONFIG)
    text = ''
      STATE="${stateDir}"
      TV="${tvDir}"
      # thumb-converter's poster font (same pin as the _features wrapper)
      THUMB2POSTER_FONT="${xelib.globals.fonts.system.package}/share/fonts/noto/NotoSans.ttf"
      export THUMB2POSTER_FONT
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

      # tvshow.nfo metadata the nfo_tags plugin can't emit: a Creator person
      # needs nested <actor><name>/<type> XML. Idempotent; ytdl-sub rewrites
      # tvshow.nfo whenever it processes entries, so re-ensure after every run.
      # Values are safeSedStr-whitelisted, so the sed replacements are inert.
      inject_meta() {
        folder="$1"
        channel="$2"
        year="$3"
        premiered="$4"
        enddate="$5"
        f="$TV/$folder/tvshow.nfo"
        [ -f "$f" ] || return 0
        # -F: interpolated values must match literally (a "[XYZ]" channel name
        # would otherwise be a regex char class and never match its own tag)
        grep -qF "<studio>YouTube</studio>" "$f" || sed -i "s|</tvshow>|  <studio>YouTube</studio>\n</tvshow>|" "$f"
        if [ -n "$channel" ]; then
          grep -qF "<type>Creator</type>" "$f" || sed -i "s|</tvshow>|  <actor><name>$channel</name><type>Creator</type></actor>\n</tvshow>|" "$f"
        fi
        if [ -n "$year" ]; then
          grep -qF "<year>$year</year>" "$f" || sed -i "s|</tvshow>|  <year>$year</year>\n</tvshow>|" "$f"
        fi
        if [ -n "$premiered" ]; then
          grep -qF "<premiered>$premiered</premiered>" "$f" || sed -i "s|</tvshow>|  <premiered>$premiered</premiered>\n</tvshow>|" "$f"
        fi
        if [ -n "$enddate" ]; then
          grep -qF "<enddate>$enddate</enddate>" "$f" || sed -i "s|</tvshow>|  <enddate>$enddate</enddate>\n</tvshow>|" "$f"
        fi
        return 0
      }

      # Jellyfin posters via thumb-converter. ytdl-sub's own raw poster files
      # are bad sources: poster.jpg is the generic channel avatar, and
      # seasonNN-poster.jpg is the thumbnail of the season's latest_entry -
      # the ONLY thumbnail uid the collection preset supports, i.e. the last
      # episode for oldest-first playlists and the playlist head (often
      # mid-series) for newest-first ones. Derive every poster from the
      # episode thumbnails already on disk instead: the lexically smallest
      # sNN.e* thumb in a season dir is its episode 1 under both numbering
      # schemes (sequential e000001 and date-coded eYYMMDD). folder.png
      # (series poster, no --season -> YouTube badge) comes from season 1's
      # ep 1; seasonNN-poster.png (--season "Season N" -> plain season line)
      # from each season's ep 1. The raw jpgs are fallbacks for seasons with
      # no episode thumbs (mid-backfill) and get deleted once season 1 has
      # episode thumbs, so Jellyfin can't mis-resolve them; fanart.jpg is
      # untouched.
      # Idempotent on the rclone mount: only reconverts when a source is
      # newer than its target png (otherwise just cheap stat reads) - a
      # wrongly-sourced existing png (older than its new source) must be
      # deleted to trigger regeneration.
      # Best-effort: never fails the run or the stall accounting below.
      ensure_posters() {
        show="$TV/$1"
        # convert <src.jpg> <final.png> [extra args...]: thumb-converter
        # always writes "<src stem>-out.png" next to the input, so rename it
        convert() {
          src="$1"
          out="$2"
          shift 2
          if thumb-converter "$src" "$@" >/dev/null 2>&1; then
            mv "''${src%.jpg}-out.png" "$out"
            echo "  poster: $out"
          else
            rm -f "''${src%.jpg}-out.png"
            echo "  poster: conversion failed for $src"
          fi
        }
        # print the episode-1 thumbnail (lexically smallest sNN.e* thumb) of
        # a season dir; empty when the season has no episode thumbs yet
        ep1() {
          local f best=""
          for f in "$1"/s*.e*-thumb.jpg; do
            if [ -e "$f" ] && { [ -z "$best" ] || [ "$f" '<' "$best" ]; }; then
              best="$f"
            fi
          done
          echo "$best"
        }
        for dir in "$show"/Season\ ??; do
          [ -d "$dir" ] || continue
          nn="''${dir##*Season }"
          src=$(ep1 "$dir")
          if [ -n "$src" ]; then
            # the zero-padded dir name "Season 01" matches the s01.e... file
            # prefix and the season01-poster.png target name
            if [ "$src" -nt "$show/season$nn-poster.png" ]; then
              convert "$src" "$show/season$nn-poster.png" --season "Season $((10#$nn))"
            fi
            if [ "$nn" = 01 ] && [ "$src" -nt "$show/folder.png" ]; then
              convert "$src" "$show/folder.png"
            fi
          elif [ -f "$show/season$nn-poster.jpg" ] && [ "$show/season$nn-poster.jpg" -nt "$show/season$nn-poster.png" ]; then
            convert "$show/season$nn-poster.jpg" "$show/season$nn-poster.png" --season "Season $((10#$nn))"
          fi
        done
        # series poster fallback: the avatar, when season 1 has no ep1 thumb
        if [ ! -f "$show/folder.png" ] && [ -f "$show/poster.jpg" ]; then
          convert "$show/poster.jpg" "$show/folder.png"
        fi
        # raw ytdl-sub sources are fallbacks only: once season 1 has episode
        # thumbs, delete them so Jellyfin can't mis-resolve the avatar or a
        # wrong-episode raw jpg over the converted pngs (ytdl-sub re-fetches
        # them on later runs, so clean them every pass)
        if [ -n "$(ep1 "$show/Season 01")" ]; then
          rm -f "$show/poster.jpg" "$show"/season??-poster.jpg
        fi
        return 0
      }

      # ytdl-sub's date-based episode ordering (upload-year-month-day) numbers
      # episodes as YYMMDD plus a 2-digit within-day sequence (16082701), so
      # Jellyfin displays that instead of "episode 1". Rewrite every episode
      # NFO's <episode> to its sequential position within its season, sorted
      # by that code (for playlist-index shows, e000001-style, this is a
      # no-op). The date-coded filenames stay: they remain sortable, and
      # renaming them would churn Jellyfin items and the download archive.
      # Runs after ytdl-sub each pass (it regenerates NFOs with date codes
      # whenever it processes an episode) and self-heals the numbering shift
      # when a late episode lands mid-season. Best-effort like the others.
      renumber_season() {
        dir="$1"
        n=0
        while IFS='|' read -r code nfo; do
          n=$((n + 1))
          grep -qF "<episode>$n</episode>" "$nfo" || {
            sed -i "s|<episode>[0-9]*</episode>|<episode>$n</episode>|" "$nfo"
            echo "  renumber: ''${nfo##*/} -> $n"
          }
        done < <(
          for nfo in "$dir"/s*.e*.nfo; do
            [ -e "$nfo" ] || continue
            base="''${nfo##*/}"
            code="''${base%% - *}"
            code="''${code#*.e}"
            printf '%s|%s\n' "$code" "$nfo"
          done | sort -t'|' -k1,1
        )
        return 0
      }
      renumber_show() {
        for dir in "$TV/$1"/Season\ ??; do
          [ -d "$dir" ] || continue
          renumber_season "$dir"
        done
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
        # posters for shows that completed before this step existed (or since
        # a thumbnail changed); no-op once everything is in sync
      ${
        lib.concatMapStrings (
          k: "        ensure_posters \"${k}\" || true\n        renumber_show \"${k}\" || true\n"
        ) (lib.attrNames shows)
      }        echo "All episodes present, nothing to do."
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
      # metadata injection is best-effort: never let it die before the stall
      # accounting below runs
      ${lib.concatMapStrings (
        k:
        "      inject_meta \"${k}\" \"${shows.${k}.channel or ""}\" \"${shows.${k}.year or ""}\" \"${shows.${k}.premiered or ""}\" \"${shows.${k}.enddate or ""}\" || true\n      ensure_posters \"${k}\" || true\n      renumber_show \"${k}\" || true\n"
      ) (lib.attrNames shows)}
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
