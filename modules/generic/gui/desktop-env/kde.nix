{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  tiledmenu-prime = pkgs.stdenv.mkDerivation {
    pname = "tiledmenu-prime";
    version = "1.0.0";
    src = pkgs.fetchzip {
      url = "https://github.com/jnccd/nix-utils/releases/download/v0.0.-1/tiledmenu-prime-v1.3.0.zip";
      sha256 = "sha256-ZA38Y/eBoGqIU9OBv43r020ol3wt0FzbjP0770wanRI=";
    };

    dontBuild = true;

    buildInputs = [ pkgs.unzip ];
    installPhase = ''
      runHook preInstall
      mkdir -p $out/share/plasma/plasmoids/com.github.nirwin81.tiledmenuprime/
      ls
      unzip ./package_v1.3.0.plasmoid -d $out/share/plasma/plasmoids/com.github.nirwin81.tiledmenuprime/
      runHook postInstall
    '';

    passthru.updateScript = pkgs.nix-update-script { };

    meta = with pkgs.lib; {
      description = "A menu based on Windows 10's Start Menu.";
      homepage = "https://store.kde.org/p/2357462/";
      license = lib.licenses.mit;
      platforms = platforms.linux;
    };
  };
in
{
  options.dobikoConf.kde.enabled = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Enable KDE";
  };

  config = lib.mkIf config.dobikoConf.kde.enabled {
    services.xserver.enable = true;
    services.desktopManager.plasma6.enable = true;

    environment.systemPackages = with pkgs; [
      plasma-panel-colorizer
      kdePackages.plasma-browser-integration
      tiledmenu-prime

      inputs.kwin-effects-better-blur-dx.packages.${stdenv.hostPlatform.system}.default # Wayland
      # The .x11 variant is not packaged any more: it builds against
      # kdePackages.kwin-x11, which nixpkgs removed because the X11 session is EOL
      # upstream - evaluating it fails with "kdePackages.kwin-x11 was removed as
      # it is EOL upstream". This host runs the Wayland session, so the default
      # (Wayland) variant above is the one that matters.

      # For KDE Spell Checker
      hunspell
      hunspellDicts.en_US
      hunspellDicts.de_DE

      # Since plasma 6.6 there is OCR support in spectacle, but tesseract needs to be installed manually for it apparently
      tesseract
    ];

    # Spectacle seems to have problems finding the tessdata
    environment.sessionVariables.TESSDATA_PREFIX = "${pkgs.tesseract}/share/tessdata";
  };
}
