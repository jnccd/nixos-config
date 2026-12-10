{
  inputs,
  config,
  lib,
  pkgs,
  system,
  ...
}:
{
  config = {
    environment.systemPackages =
      with pkgs;
      [
        # Browser
        firefox
      ]
      ++ (
        if
          (config.dobikoConf.nonEssentialGuiPkgs.enabled || config.dobikoConf.semiEssentialGuiPkgs.enabled)
        then
          [
            # Multimedia
            vlc
            yt-dlp
            gifsicle

            # Clipboard utilities
            wl-clipboard
            xclip
            xsel

            # Tools
            kdePackages.filelight
            kdePackages.kcalc

            # Monitoring
            qdiskinfo

            # Productivity
            libreoffice-qt
            thunderbird
            anki-bin

            # Fonts
            plemoljp-nf # Neovim fonts
            orbitron
          ]
        else
          [ ]
      )
      ++ (
        if config.dobikoConf.nonEssentialGuiPkgs.enabled then
          [
            # Multimedia
            inkscape-with-extensions
            kdePackages.kdenlive
            blender
            obs-studio
            krita
            libresprite
            jellyfin-desktop
            songrec
          ]
        else
          [ ]
      );
  };
}
