{
  config,
  lib,
  pkgs,
  globalArgs,
  ...
}:
let
  # nginxStable in nixos-26.05 = 1.30.6 (affected). Drop once the channel ships >= 1.30.7.
  # Fixes CVE-2026-123007 CVE-2026-123633 CVE-2026-118899
  patched-nginx = pkgs.nginxStable.overrideAttrs (old: {
    name = "nginx-1.30.7";
    version = "1.30.7";
    nginxVersion = "1.30.7";
    src = pkgs.fetchurl {
      url = "https://nginx.org/download/nginx-1.30.7.tar.gz";
      hash = "sha256-JWW1yDcFDpWPcPsPc8SOK8pFQq00n9NW9G+wxyYQvG4=";
    };
  });
in
{
  services.nginx = {
    enable = true;
    package = patched-nginx;

    recommendedGzipSettings = true;
    recommendedOptimisation = true;
    recommendedTlsSettings = true;
    recommendedProxySettings = true;
  };
}
