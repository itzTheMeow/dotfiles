#TODO:pr - theres no pr but needs bumped to unstable once a release is made
final: prev:
let
  base = prev.galaxy-buds-client.override {
    # master targets net11.0 and global.json pins SDK 11.0.100, which nixpkgs
    # ships as the stable sdk_11_0_1xx in both nixos-26.05 and nixos-unstable.
    dotnetCorePackages = prev.dotnetCorePackages // {
      sdk_10_0_1xx = prev.dotnetCorePackages.sdk_11_0_1xx;
      runtime_10_0 = prev.dotnetCorePackages.runtime_11_0;
    };
    # nugetDeps isn't a drv attr, so swap it through the buildDotnetModule
    # call itself; deps were regenerated for master via passthru.fetch-deps
    buildDotnetModule =
      attrs:
      prev.buildDotnetModule (
        attrs
        // {
          nugetDeps = ./deps.json;
        }
      );
  };
in
{
  galaxy-buds-client = base.overrideAttrs (old: {
    version = "5.2.1-unstable-2026-11-21";
    src = final.fetchFromGitHub {
      owner = "timschneeb";
      repo = "GalaxyBudsClient";
      rev = "85dfc8bb39fc45d3c30ecf71ab2c663fb1d41729";
      hash = "sha256-tOWndSMLp8eAXDhE/ajiv0AY91JvhhxjkY/vduQE/Oo=";
    };
    # global.json pins the SDK to stable 11.0.100, but nixpkgs still ships
    # the 11.0.100-rc.3 SDK on the pinned nixos-26.05 (upstream breakage
    # blocks bumping). dotnet's host rejects a stable pin against a
    # prerelease install even with allowPrerelease=true, while resolving
    # fine with no pin at all. Drop it: the nix env has exactly one SDK
    # installed (the wrapped one), so resolution is deterministic for both
    # GA and RC installs.
    postPatch = (old.postPatch or "") + ''
      rm -f global.json
    '';
  });
}
