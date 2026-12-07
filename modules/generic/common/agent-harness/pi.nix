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

    services.pi-coding-agent = {
      enable = true;

      users = map (user: user.name) globalArgs.baseUsers;

      extensions = [
        "npm:pi-local-server"
        "npm:@maheidem/model-discovery"

        "npm:@yandy0725/pi-sandbox"
      ];
    };
  }
