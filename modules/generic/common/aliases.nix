{
  config,
  lib,
  pkgs,
  globalArgs,
  ...
}:
let
  nixosConfigPath = globalArgs.nixosConfigPath;
  cdAliases = (
    builtins.listToAttrs (
      map (n: {
        name = lib.concatStrings ([ "cd.." ] ++ (lib.replicate n "."));
        value = lib.concatStrings ([ "cd .." ] ++ (lib.replicate n "/.."));
      }) (builtins.genList (n: n) 10)
    )
  );
in
{
  environment.shellAliases = cdAliases // {
    owo = "echo uwu"; # I owo into the void and the void uwus back
    scrn-ls = ''
      sudo bash -c '
        for home in $(cut -d: -f6 /etc/passwd | grep -v '/var/empty'); do 
          if [ -d $home/.screen ] && [ -x $home/.screen ]; then
            cd $home/.screen && echo $home && ls; 
          fi; 
        done'
    '';
    py-shell = ''
      nix-shell -p python3 virtualenv --command '
        VENV_DIR="/tmp/py-shell-venv-$RANDOM-$RANDOM"
        virtualenv "$VENV_DIR"
        source "$VENV_DIR/bin/activate"
        exec bash'
    '';

    git-pull = "git checkout main && git pull && git submodule update --init --recursive && git submodule foreach 'git checkout main && git pull'";
    git-pull-nixconf = ''oldPwd=$(pwd) && cd ${nixosConfigPath} && git-pull && cd "$oldPwd" '';
    "gitag++" = (
      pkgs.writeScript "git-tag-incr" ''
        #!/usr/bin/env bash
        set -e

        git fetch --tags

        latest_tag=$(git tag --sort=-v:refname | head -n 1)

        if [[ -z "$latest_tag" ]]; then
          next_tag="v0.1.0"
        else
          next_tag=$(echo "$latest_tag" | awk -F. 'BEGIN { OFS="." } {$NF++; print}')
        fi

        echo "Latest tag: $latest_tag"
        echo "Next tag:   $next_tag"

        git tag -a "$next_tag" -m "Release $next_tag"
        git push origin "$next_tag"
      ''
    );

    nix-fup = "nix flake update --flake .?submodules=1";

    # Home only rebuild
    nix-cpd = "bash ${nixosConfigPath}/copy-dotfiles/from-repo-to-home.sh";
    nix-hrb = "export COPY_DOTFILES_SUDOLESS=true && nix-cpd && home-manager switch -b backup --flake ${nixosConfigPath} && nix-cpd";
    # Rebuild
    nix-rb = "sudo sleep 0 && export COPY_DOTFILES_SUDOLESS= && nix-cpd && sudo nixos-rebuild switch --flake ${nixosConfigPath}?submodules=1 && home-manager switch -b backup --flake ${nixosConfigPath}?submodules=1 && nix-cpd";
    "nix-rb1" =
      "sudo sleep 0 && export COPY_DOTFILES_SUDOLESS= && nix-cpd && sudo nixos-rebuild switch --flake ${nixosConfigPath}?submodules=1 --max-jobs 1 && home-manager switch -b backup --flake ${nixosConfigPath}?submodules=1 --max-jobs 1 && nix-cpd";
    # Pull and rebuild
    nix-prb = "sudo sleep 0 && git-pull-nixconf && nix-rb";
    nix-gc = "sudo nix-collect-garbage -d && nix-collect-garbage -d";
    nix-tr = "nix-tree /run/current-system";

    # KDE
    kshutdown = "qdbus-qt6 org.kde.Shutdown /Shutdown org.kde.Shutdown.logoutAndShutdown";
    kreboot = "qdbus-qt6 org.kde.Shutdown /Shutdown org.kde.Shutdown.logoutAndReboot";

    fix-screen-service-perms = ''
      while IFS=: read -r user _ uid gid _ home shell; do
        if [ -d "$home/screen-runs" ]; then
          echo "$home"
          
          sudo chown -R $uid:$gid "$home/screen-runs"
          sudo chmod -R 750 "$home/screen-runs"
        fi
      done < /etc/passwd
    '';
  };

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "nix-sz" ''
      nix path-info -rsSh nixpkgs#$1 | awk '{print $1 "\t" $2 $3 "\t" $4 $5 }' | sort -h -k3 | column -t
    '') # Get the closure filesize of a installed nix package
    (pkgs.writeShellScriptBin "scrn-kill" ''
      screen -X -S $1 quit
    '') # Kill a screen instance

    # Necessary for s below
    pkgs.fzf
  ];

  environment.interactiveShellInit = ''
    # Lists screen sessions and allows the user to select one to attach to. If the session belongs to another user, it will use sudo to attach to it.
    s() {
      sudo -v || return 1

      local selection session_id owner screendir
      selection=$(sudo bash -c '
        list_sessions() {
          local d="$1"
          local u="$2"
          [ -d "$d" ] || return
          SCREENDIR="$d" screen -ls 2>/dev/null | grep -E "^\s+[0-9]+\." | grep -E "Attached|Detached" | while read -r line; do
            sid=$(echo "$line" | awk "{print \$1}")
            echo -e "$sid\t$u\t$d"
          done
        }

        while IFS=: read -r user _ _ _ _ home _; do
          home=''${home%/}
          [ -d "$home/.screen" ] && list_sessions "$home/.screen" "$user"
        done < /etc/passwd

        if [ -d /run/screen ]; then
          for dir in /run/screen/S-*; do
            [ -d "$dir" ] || continue
            u=$(basename "$dir" | sed "s/^S-//")
            list_sessions "$dir" "$u"
          done
        fi
      ' | fzf --height 40% --reverse --delimiter='\t' --with-nth='1,2' --prompt="Screen Session> ")

      if [ -n "$selection" ]; then
          session_id=$(echo "$selection" | cut -f1)
          owner=$(echo "$selection" | cut -f2)
          screendir=$(echo "$selection" | cut -f3)
          
          if [ "$owner" = "$USER" ]; then
              SCREENDIR="$screendir" screen -r "$session_id"
          else
              echo "Attaching to $owner's session ($session_id)..."
              sudo -u "$owner" env TERM="$TERM" SCREENDIR="$screendir" screen -r "$session_id"
          fi
      fi
    }
  '';
}
