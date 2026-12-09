{
  config,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  luksDevice = "cryptroot";
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot.initrd.availableKernelModules = [
    "xhci_pci"
    "ahci"
    "nvme"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.kernelModules = [ "kvm-intel" ];

  # bluetooth gets screwed during deep sleep so we have to sleep lighter
  boot.kernelParams = [
    "mem_sleep_default=s2idle"
    "rtw88_core.disable_lps_deep=1"
    "btusb.enable_autosuspend=0"
  ];
  # bluetooth also dies if this is on....
  networking.networkmanager.wifi.powersave = false;

  # resume can also wedge the bt firmware: hci0 stays up and reports powered,
  # but every scan finds nothing until btusb is reloaded. the wifi half shares
  # the card's firmware and spews h2c errors either way, so there is no usable
  # signal to test for - just reload btusb after every resume.
  powerManagement.resumeCommands = ''
    ${pkgs.coreutils}/bin/sleep 2
    for _ in 1 2 3; do
      ${pkgs.kmod}/bin/modprobe -r btusb 2>/dev/null && break
      ${pkgs.coreutils}/bin/sleep 1
    done
    ${pkgs.kmod}/bin/modprobe btusb 2>/dev/null || true
  '';

  # decrypted luks partiton
  boot.initrd.luks.devices.${luksDevice} = {
    device = "/dev/disk/by-uuid/bc39c959-30e1-4cbc-8664-def6a02336a6";
    allowDiscards = true;
  };
  persist.settings.device = "/dev/mapper/${luksDevice}";

  # boot partition
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/ADAA-A009";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  swapDevices = [
    {
      device = "/dev/disk/by-partuuid/c8192f07-ba95-4d2f-926a-89b98a20e373";
      randomEncryption = {
        enable = true;
        # best based on performance
        cipher = "aes-xts-plain64";
        keySize = 512;
      };
    }
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
  services.btrfs.autoScrub.enable = true;
}
