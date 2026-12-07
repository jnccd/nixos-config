{
  inputs,
  config,
  lib,
  pkgs,
  globalArgs,
  hostname,
  ...
}:
{
  networking.hostName = hostname;

  # --- Imports ---

  imports = [
    ./hardware-configuration.nix

    ../../modules/generic

    (
      let
        folderName = "home";
        secretsFile = "nas-synology.yaml";
        mountUser = globalArgs.mainUser.name;
      in
      lib.custom.mkNasMountModule {
        inherit
          inputs
          lib
          config
          globalArgs
          folderName
          secretsFile
          mountUser
          ;
      }
    )
    (
      let
        folderName = "media";
        secretsFile = "nas-minis.yaml";
        mountUser = globalArgs.mainUser.name;
      in
      lib.custom.mkNasMountModule {
        inherit
          inputs
          lib
          config
          globalArgs
          folderName
          secretsFile
          mountUser
          ;
      }
    )
  ];

  # --- Custom Module Settings ---

  dobikoConf.fcitx5 = {
    layout = "de";
    im = "keyboard-de";
  };
  dobikoConf.postgres.enabled = true;
  dobikoConf.intel_iGPU.enabled = true;
  dobikoConf.media-remote.enabled = true;
  dobikoConf.jellyfin-desktop = {
    enabled = true;
    serverUrl = "http://minis:8096/web/";
  };
  dobikoConf.openHomeRebuild = true;
  dobikoConf.nonEssentialGuiPkgs.enabled = false;
  dobikoConf.semiEssentialGuiPkgs.enabled = true;

  # --- Bootloader ---

  boot.loader = {
    systemd-boot.enable = false;
    grub.enable = true;
    grub.device = "nodev";
    grub.useOSProber = true;
    grub.efiSupport = true;
    efi.canTouchEfiVariables = true;
    efi.efiSysMountPoint = "/boot";
  };

  zramSwap = {
    enable = true;
    algorithm = "zstd"; # zstd provides a good compression ratio
    memoryPercent = 50; # Allocate up to 50% of your physical RAM
  };
}
