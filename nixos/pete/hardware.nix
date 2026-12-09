{
  config,
  lib,
  modulesPath,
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
    "sdhci_pci"
  ];
  boot.kernelModules = [ "kvm-intel" ];

  # decrypted luks partition
  boot.initrd.luks.devices.${luksDevice} = {
    device = "/dev/disk/by-uuid/a177fa23-dee1-493e-b864-da868114eecb";
    allowDiscards = true;
  };
  persist.settings.device = "/dev/mapper/${luksDevice}";

  # boot partition
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/B037-F20F";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  swapDevices = [
    {
      device = "/dev/disk/by-partuuid/8a9d2ed2-5172-4e7d-ab08-849f97c3a73f";
      randomEncryption = {
        enable = true;
        cipher = "aes-xts-plain64";
        keySize = 512;
      };
    }
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
  services.btrfs.autoScrub.enable = true;
}
