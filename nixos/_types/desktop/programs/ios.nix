# various tools for ios devices
{ host, pkgs, ... }: {
  environment.systemPackages =
    with pkgs;
    [
      libimobiledevice
      ideviceinstaller
      ifuse
    ]
    ++ lib.optional (!(builtins.elem "console" host.type)) pkgs.palera1n;
}
