{
  pkgs,
  xelib,
  ...
}:
let
  bare = pkgs.callPackage ./package.nix { };
in
{
  # the poster font follows the global system font
  environment.systemPackages = [
    (pkgs.runCommand "thumb-converter" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
      mkdir -p $out/bin
      makeWrapper ${bare}/bin/thumb-converter \
        $out/bin/thumb-converter \
        --set THUMB2POSTER_FONT ${xelib.globals.fonts.system.package}/share/fonts/noto/NotoSans.ttf
    '')
  ];

  # repo-own tool, no nixpkgs upstream to compare against
  trackPackages.ignore = [ "thumb-converter" ];
}
