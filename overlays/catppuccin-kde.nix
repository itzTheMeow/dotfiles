final: prev: {
  catppuccin-kde = prev.catppuccin-kde.overrideAttrs (old: {
    # show the Plasma logo instead of the Catppuccin one
    postInstall = (old.postInstall or "") + ''
      for splash in $out/share/plasma/look-and-feel/*/contents/splash; do
        install -m644 ${final.kdePackages.plasma-workspace}/share/plasma/look-and-feel/org.kde.breeze.desktop/contents/splash/images/plasma.svgz \
          "$splash/images/plasma.svgz"
        substituteInPlace "$splash/Splash.qml" --replace-fail "images/Logo.png" "images/plasma.svgz"
      done
    '';
  });
}
