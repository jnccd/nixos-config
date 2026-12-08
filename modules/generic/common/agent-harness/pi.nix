{
  inputs,
  config,
  lib,
  pkgs,
  hostArgs,
  system,
  globalArgs,
  ...
}:
let
  enable = hostArgs.piHarness.enabled or false;
in
if !enable then
  { }
else
  {
    imports = [ inputs.pi-flake.nixosModules.default ];

    # Pi needs this to copy its terminal out to clipboard for some reason
    environment.systemPackages = [
      pkgs.wl-clipboard
    ];

    services.pi-coding-agent = {
      enable = true;

      users = map (user: user.name) globalArgs.baseUsers;

      extensions = [
        # Discovery
        "npm:pi-local-server"
        "npm:@maheidem/model-discovery"

        "npm:@yandy0725/pi-sandbox"

        "npm:pi-hide-providers"

        "npm:pi-token-rate"
      ];
    };
  }
