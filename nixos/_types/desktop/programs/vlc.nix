{ ... }: {
  programs.vlc.enable = true;

  home-manager.importUser = [
    (_: {
      # disable VLC metadata prompt on startup
      xdg.configFile."vlc/vlcrc".text = ''
        [qt]
        qt-privacy-ask=0
        [core]
        metadata-network-access=1
      '';

      # set VLC as the default handler for every video type it can play
      xdg.mimeApps.defaultApplications = builtins.listToAttrs (
        map
          (mime: {
            name = mime;
            value = "vlc.desktop";
          })
          [
            "video/3gp"
            "video/3gpp"
            "video/3gpp2"
            "video/avi"
            "video/divx"
            "video/dv"
            "video/fli"
            "video/flv"
            "video/mp2t"
            "video/mp4"
            "video/mp4v-es"
            "video/mpeg"
            "video/mpeg-system"
            "video/msvideo"
            "video/ogg"
            "video/quicktime"
            "video/vnd.divx"
            "video/vnd.mpegurl"
            "video/vnd.rn-realvideo"
            "video/webm"
            "video/x-anim"
            "video/x-avi"
            "video/x-flc"
            "video/x-fli"
            "video/x-flv"
            "video/x-m4v"
            "video/x-matroska"
            "video/x-mpeg"
            "video/x-mpeg2"
            "video/x-mpeg-system"
            "video/x-ms-asf"
            "video/x-ms-asf-plugin"
            "video/x-ms-asx"
            "video/x-msvideo"
            "video/x-ms-wm"
            "video/x-ms-wmv"
            "video/x-ms-wmx"
            "video/x-ms-wvx"
            "video/x-nsv"
            "video/x-ogm"
            "video/x-ogm+ogg"
            "video/x-theora"
            "video/x-theora+ogg"
          ]
      );
    })
  ];
}
