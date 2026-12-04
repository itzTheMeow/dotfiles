# extra config/drivers for usb wifi adapters
{ config, ... }:
let
  #TODO:pr https://github.com/NixOS/nixpkgs/pull/588465 - drop this and go back to normal package
  # 26.11's kmodigest module signing only runs in kbuild's `modules_install`;
  # the driver's custom `install` target just copies the unsigned .ko, leaving
  # no .ko.cer next to it, which the kmod aggregator then hard-fails on when
  # merging external module certificates. Same workaround upstream applies to
  # rtl88x2bu.
  rtl8821cu = config.boot.kernelPackages.rtl8821cu.overrideAttrs (old: {
    # runs before the base prePatch, which rewrites every `$(MODDESTDIR)`
    # occurrence (including the install line this replaces)
    prePatch = ''
      substituteInPlace ./Makefile \
        --replace-fail 'install -p -m 644 $(MODULE_NAME).ko  $(MODDESTDIR)' \
          '$(MAKE) -C $(KSRC) M=$(shell pwd) modules_install'
    ''
    + (old.prePatch or "");
    makeFlags = (old.makeFlags or [ ]) ++ [
      "INSTALL_MOD_PATH=$(out)"
      "INSTALL_MOD_DIR=kernel/net/wireless"
      "INSTALL_MOD_STRIP=1"
      "DEPMOD=true"
    ];
  });
in
{
  boot.extraModulePackages = [
    config.boot.kernelPackages.rtl88x2bu # cudy
    rtl8821cu # odroid
  ];
  boot.kernelModules = [
    "88x2bu"
    "8821cu"
  ];
}
