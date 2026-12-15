{
  buildGoModule,
  buildPnpmPackage,
  fetchFromGitea,
}:
let
  client = buildPnpmPackage {
    pname = "ytmusic";
    version = "0.0.0";
    inherit src;

    pnpmDepsHash = "sha256-YyLp3IcnqS0h7kaveKLJ+dMlV5sGHN/JhZZpz/Rzztw=";
    pnpmBuildScript = "start";

    # we only want the dist folder
    extraAttrs.postInstall = ''
      find "$out" -mindepth 1 -maxdepth 1 ! -name dist -exec rm -rf {} +
      mv $out/dist/* $out/
      rmdir $out/dist
    '';
  };
  src = fetchFromGitea {
    domain = "forge.xela.codes";
    owner = "xela-archive";
    repo = "YTMusic";
    rev = "60b581a73abb9098ddde9fbb7726ba861ef2da28";
    hash = "sha256-OEv9Yu6/zBPkgigwst+hY5hJCZNux4qNDaOBZdePY5U=";
  };
in
buildGoModule {
  name = "ytmusic";
  version = "0.0.0";
  inherit src;
  vendorHash = "sha256-RCSmCLjvXv7Lgjo8FyaoqRj2QcxO71IEAb0zV9L2t9Q=";
  sourceRoot = "source/server";

  # force ts to disable workspaces
  GOWORK = "off";
  overrideModAttrs = (
    _: {
      GOWORK = "off";
    }
  );

  # we have to copy client dist to be embedded in the final binary
  preBuild = ''
    echo "Injecting frontend assets..."
    cp -r ${client} ./dist
  '';

  postInstall = ''
    mv $out/bin/YTMusic $out/bin/ytmusic
  '';
}
