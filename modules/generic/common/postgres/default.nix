{
  config,
  lib,
  pkgs,
  globalArgs,
  ...
}:
{
  imports = [ ./postgres.nix ];
}
