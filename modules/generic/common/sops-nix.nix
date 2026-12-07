{
  inputs,
  config,
  lib,
  pkgs,
  globalArgs,
  ...
}:
{
  sops = {
    defaultSopsFile = "${inputs.self}/secrets/main.yaml";
    useSystemdActivation = true;

    age = {
      keyFile = globalArgs.sopsKeyFile;
      generateKey = true;
    };
  };
}
