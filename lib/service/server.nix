{ pkgs, lib, ... }:
with (import ./base.nix { inherit pkgs lib; });
rec {
  mkOnTagUpdatingGitBasedService =
    {
      serviceName,
      repoName,
      repoUrl,
      serviceUser,
      defineEnvVarsScript,
    }:
    mkWrappedScreenService {
      sessionName = serviceName;
      username = serviceUser;
      scriptDirName = serviceName;
      script = pkgs.writeScript "script" ''
        git clone ${repoUrl} || true
        ${scriptForceRefreshGitRepo "./${repoName}"}

        ${defineEnvVarsScript}

        while true; do
          nix develop ./${repoName}#service -c bash ${pkgs.writeScript "script" ''
            cd ${repoName}
            bash start_service.sh
          ''}
          
          ${scriptForceRefreshGitRepo "./${repoName}"}
        done
      '';
    }
    // mkWrappedScreenService {
      sessionName = "${serviceName}-updater";
      username = serviceUser;
      scriptDirName = "${serviceName}-updater";
      script = pkgs.writeScript "script" ''
        sleep 60
        cd ../${serviceName}/${repoName}

        while true; do
          (git reset --hard && git fetch --tags) || (echo "Error fetching updates!" && sleep 120 && continue)

          LOCAL_TAG=$(git describe --tags --abbrev=0 2>/dev/null)
          REMOTE_TAG=$(git describe --tags --abbrev=0 origin 2>/dev/null)

          if [ "$LOCAL_TAG" != "$REMOTE_TAG" ]; then
            echo "Local $LOCAL_TAG / Remote $REMOTE_TAG"
            echo "$(date): New tag(s) available. Sending Ctrl-C to ${serviceName}."
            screen -S "${serviceName}" -X stuff $'\003'
          else
            echo "$(date): No new tag(s)."
          fi

          sleep 120
        done
      '';
    };
  # Simple build/deploy split for tag based git services.
  #
  # The updater owns a normal checkout of the repo. On a new tag it resets to
  # that commit, runs build_service.sh, and writes <service>/deploy-ready.
  # It then interrupts the service screen session. The service loop removes the
  # marker, copies the configured artifacts from the updater checkout into
  # <service>/<repoName> (preserving artifactPath), and runs
  # start_service_artifacts.sh from there.
  #
  # Project contract:
  #   - build_service.sh: required. Runs in the updater checkout and produces
  #     artifactPath. It is normal build code, not deployment code.
  #   - start_service_artifacts.sh: required. Runs from <service>/<repoName>
  #     and starts the deployed artifacts. Local development can keep using
  #     start_service.sh; this function never calls that script.
  #   - artifactPath: directory inside the checkout to copy. It is copied to
  #     the same relative path under <service>/<repoName>. "." copies the
  #     whole checkout into <service>/<repoName>.
  #   - defineBuildEnvVarsScript: optional environment for the build phase.
  #     Empty by default; defineEnvVarsScript is only exported to the service.
  #   - retryDelay: delay before restarting the same artifacts after failure.
  #     A newly built artifact is deployed immediately.
  #
  # Layout, under the service user's home directory:
  #
  #   ~/screen-runs/<service>/
  #   ├── deploy-ready               # transient: successful build waiting
  #   ├── DEPLOYED_TAG
  #   ├── DEPLOYED_COMMIT
  #   ├── DEPLOYED_ARTIFACT_PATH
  #   └── <repoName>/
  #       ├── <artifactPath>/...          # copied build output, same path
  #       ├── start_service_artifacts.sh  # copied from the build checkout
  #       └── ...runtime config/state left in place...
  #
  #   ~/screen-runs/<service>-updater/<repoName>/
  #   └── ...git checkout + build output...
  #
  # Files that only exist in the service directory (JSON configs, caches,
  # local state) are untouched because artifacts are copied over the existing
  # tree, never by replacing the directory.
  mkOnTagUpdatingGitBasedBuildAndDeployServices = # Experimental and AI generated, probably a good idea to move in this direction though, compared to mkOnTagUpdatingGitBasedService this trades simplicity and lower disk usage for less downtime and possibly more reliability since failed builds dont take the service down.
    {
      serviceName,
      repoName,
      repoUrl,
      serviceUser,
      defineEnvVarsScript,
      devShell ? "service",
      buildScript ? "bash build_service.sh",
      defineBuildEnvVarsScript ? "",
      startScript ? "bash start_service_artifacts.sh",
      pollInterval ? 120,
      retryDelay ? 30,
      artifactPath ? ".",
    }:
    let
      serviceDir = "$HOME/screen-runs/${serviceName}";
      serviceRepoDir = "${serviceDir}/${repoName}";
      buildDir = "$HOME/screen-runs/${serviceName}-updater/${repoName}";
      readyFile = "${serviceDir}/deploy-ready";
      deployedTagFile = "${serviceDir}/DEPLOYED_TAG";
      deployedCommitFile = "${serviceDir}/DEPLOYED_COMMIT";
      deployedArtifactPathFile = "${serviceDir}/DEPLOYED_ARTIFACT_PATH";

      buildScriptFile = pkgs.writeScript "build-service-script" ''
        set -e
        ${defineBuildEnvVarsScript}
        ${buildScript}
      '';

      startScriptFile = pkgs.writeScript "start-service-script" ''
        ${defineEnvVarsScript}
        ${startScript}
      '';
    in
    mkWrappedScreenService {
      sessionName = serviceName;
      username = serviceUser;
      scriptDirName = serviceName;
      script = pkgs.writeScript "deploy-script" ''
        umask 027

        serviceDir="${serviceDir}"
        serviceRepoDir="${serviceRepoDir}"
        buildDir="${buildDir}"
        readyFile="${readyFile}"
        deployedTagFile="${deployedTagFile}"
        deployedCommitFile="${deployedCommitFile}"
        deployedArtifactPathFile="${deployedArtifactPathFile}"
        artifactPath="${artifactPath}"

        # A deploy request is a Ctrl-C from the updater. It must stop the
        # running child, not this loop.
        trap 'echo "$(date): Restart requested."' INT

        deploy_ready() (
          set -e
          # The updater may resend Ctrl-C while this copy is running. Do not
          # abort an in-place overlay halfway through because of that.
          trap "" INT

          readyTag="$1"
          readyCommit="$2"
          artifactSource="$buildDir/$artifactPath"

          if [ -z "$readyCommit" ] || [ ! -d "$artifactSource" ]; then
            echo "$(date): Build marker or artifact path '$artifactPath' is missing."
            return 1
          fi

          echo "$(date): Copying '$artifactPath' from $readyTag into $serviceRepoDir..."
          mkdir -p "$serviceRepoDir"

          if [ "$artifactPath" = "." ]; then
            cp -a "$buildDir/." "$serviceRepoDir/"
            rm -rf "$serviceRepoDir/.git"
          else
            mkdir -p "$serviceRepoDir/$artifactPath"
            cp -a "$artifactSource/." "$serviceRepoDir/$artifactPath/"
          fi

          if [ -f "$buildDir/start_service_artifacts.sh" ]; then
            cp -a "$buildDir/start_service_artifacts.sh" "$serviceRepoDir/start_service_artifacts.sh"
          fi

          printf '%s\n' "$readyTag" > "$deployedTagFile"
          printf '%s\n' "$readyCommit" > "$deployedCommitFile"
          printf '%s\n' "$artifactPath" > "$deployedArtifactPathFile"

          rm -f "$readyFile"
        )

        while true; do
          if [ -f "$readyFile" ]; then
            if ! read -r readyTag readyCommit < "$readyFile"; then
              echo "$(date): Invalid deploy marker; removing it."
              rm -f "$readyFile"
              sleep ${toString retryDelay}
              continue
            fi

            if ! deploy_ready "$readyTag" "$readyCommit"; then
              echo "$(date): Deployment failed; retrying in ${toString retryDelay}s."
              sleep ${toString retryDelay}
              continue
            fi
          elif [ ! -f "$deployedCommitFile" ]; then
            echo "$(date): Waiting for the first successful build..."
            sleep 10
            continue
          fi

          echo "$(date): Starting deployed artifacts..."
          (
            cd "$serviceRepoDir"
            nix develop "$buildDir#${devShell}" -c bash ${startScriptFile}
          )

          echo "$(date): Service exited."
          if [ -f "$readyFile" ]; then
            echo "$(date): New build ready; deploying immediately."
          else
            echo "$(date): Retrying the same artifacts in ${toString retryDelay}s."
            sleep ${toString retryDelay}
          fi
        done
      '';
    }
    // mkWrappedScreenService {
      sessionName = "${serviceName}-updater";
      username = serviceUser;
      scriptDirName = "${serviceName}-updater";
      script = pkgs.writeScript "build-deploy-script" ''
        umask 027

        serviceDir="${serviceDir}"
        buildDir="${buildDir}"
        readyFile="${readyFile}"
        deployedTagFile="${deployedTagFile}"
        deployedCommitFile="${deployedCommitFile}"
        deployedArtifactPathFile="${deployedArtifactPathFile}"

        mkdir -p "$serviceDir" "$(dirname "$buildDir")"

        if [ ! -d "$buildDir/.git" ]; then
          echo "$(date): Cloning ${repoUrl}"
          rm -rf "$buildDir"
          until git clone "${repoUrl}" "$buildDir"; do
            echo "$(date): Clone failed; retrying."
            rm -rf "$buildDir"
            sleep ${toString pollInterval}
          done
        fi

        cd "$buildDir"

        request_restart() {
          screen -S "${serviceName}" -X stuff $'\003' || true
        }

        force_update=0
        trap 'echo "$(date): Ctrl-C received; forcing a rebuild."; force_update=1' INT

        while true; do
          if ! git fetch --tags --force --prune --prune-tags origin; then
            echo "$(date): Could not fetch updates."
            sleep ${toString pollInterval}
            continue
          fi

          # A successful build is waiting for the service loop. Do not rebuild
          # over it; just make sure the loop has been signalled.
          if [ -f "$readyFile" ]; then
            echo "$(date): A build is already waiting for deployment; signalling."
            request_restart
            force_update=0
            sleep ${toString pollInterval}
            continue
          fi

          forced=0
          if [ "$force_update" -eq 1 ]; then
            forced=1
            force_update=0
          fi

          git remote set-head origin --auto >/dev/null 2>&1 || true
          defaultRef="refs/remotes/origin/HEAD"
          remoteTag="$(git describe --tags --abbrev=0 "$defaultRef" 2>/dev/null || true)"
          deployedTag="$(cat "$deployedTagFile" 2>/dev/null || true)"
          deployedCommit="$(cat "$deployedCommitFile" 2>/dev/null || true)"
          deployedArtifactPath="$(cat "$deployedArtifactPathFile" 2>/dev/null || true)"

          if [ -z "$remoteTag" ]; then
            if [ -n "$deployedCommit" ] && [ "$forced" -eq 0 ]; then
              echo "$(date): No tag on the remote default branch."
              sleep ${toString pollInterval}
              continue
            fi

            if [ "$forced" -eq 1 ]; then
              echo "$(date): No tag; forcing a rebuild from the default branch."
            else
              echo "$(date): No tag yet; building the default branch once."
            fi
            targetTag="untagged"
            targetCommit="$(git rev-parse "$defaultRef")"
          else
            targetTag="$remoteTag"
            targetCommit="$(git rev-parse "$remoteTag^{commit}")"
          fi

          if [ "$forced" -eq 0 ] \
            && [ "$targetTag" = "$deployedTag" ] \
            && [ "$targetCommit" = "$deployedCommit" ] \
            && [ "$deployedArtifactPath" = "${artifactPath}" ]; then
            echo "$(date): No new tag (still $deployedTag)."
            sleep ${toString pollInterval}
            continue
          fi

          if [ "$forced" -eq 1 ]; then
            echo "$(date): Forced rebuild of $targetTag ($targetCommit)..."
          else
            echo "$(date): New tag $targetTag ($targetCommit). Building..."
          fi

          # Do not let a Ctrl-C abort an update that is already in progress.
          # The parent shell still records the request and will rebuild again
          # if this attempt fails.
          if ! (
            trap "" INT
            set -e
            git reset --hard "$targetCommit"
            git submodule update --init --recursive --force
            nix develop ".#${devShell}" -c bash ${buildScriptFile}
            [ -d "$buildDir/${artifactPath}" ]
          ); then
            echo "$(date): Build/checkout failed; keeping the current service."
            sleep ${toString pollInterval}
            continue
          fi

          printf '%s %s\n' "$targetTag" "$targetCommit" > "$readyFile.tmp"
          mv -f "$readyFile.tmp" "$readyFile"
          force_update=0
          echo "$(date): Build ready; signalling service loop."
          request_restart

          sleep ${toString pollInterval}
        done
      '';
    };
  mkUpdatingContainerService =
    {
      screenSessionName,
      serviceName,
      imageName,
      serviceUser,
      defineEnvVarsScript,
      envVarsToPass,
    }:
    mkWrappedScreenService {
      sessionName = screenSessionName;
      username = serviceUser;
      scriptDirName = serviceName;
      script = pkgs.writeScript "script" ''
        ${defineEnvVarsScript}
        while true; do
          docker pull ${imageName}
          docker run -i --restart=always ${
            builtins.concatStringsSep " " (
              lib.concatMap (x: [
                "-e"
                x
              ]) envVarsToPass
            )
          } --replace --name ${serviceName} ${imageName}
        done
      '';
      cleanupScript = ''
        docker stop ${serviceName} || true
        docker rm ${serviceName} || true
      '';
    }
    // mkWrappedScreenService {
      sessionName = "${screenSessionName}-updater";
      username = serviceUser;
      scriptDirName = "${serviceName}-updater";
      script = pkgs.writeScript "script" ''
        old_digest=$(docker inspect --format='{{index .RepoDigests 0}}' ${imageName} 2>/dev/null || echo "")
        while true; do
          docker pull ${imageName} || (echo "Error fetching updates!" && sleep 120 && continue)
          new_digest=$(docker inspect --format='{{index .RepoDigests 0}}' ${imageName})

          if [ "$old_digest" != "$new_digest" ]; then
              echo "New image version detected: $new_digest"
              screen -S ${screenSessionName} -X stuff $'\003'
              old_digest=$new_digest
          else
              echo "No update found."
          fi
          sleep 120
        done
      '';
    };
  mkOnCommitUpdatingNodeWebsiteModule =
    {
      websiteName,
      websiteUrl,
      repoName,
      repoUrl,
      serviceUser,
      buildServiceName,
      firewallPorts,
      isNginxDefault ? false,
    }:
    {
      # - Firewall -
      networking.firewall.allowedTCPPorts = firewallPorts;

      # - Nginx -
      services.nginx = {
        enable = true;

        # Certs go here: /var/lib/acme/[domain]/
        virtualHosts."${websiteUrl}" = {
          default = isNginxDefault;
          addSSL = true;
          enableACME = true;
          root = "/etc/www/${websiteName}/";
        };
      };

      # - Service -
      systemd.services =
        mkWrappedScreenService {
          sessionName = buildServiceName;
          username = serviceUser;
          scriptDirName = buildServiceName;
          script = pkgs.writeScript "website-build-script" ''
            build_site() {
              echo "Rebuilding site..."
              nix develop .#service -c bash -c "npm run build"
              rm -r /etc/www/${websiteName}/*
              cp -r dist/* /etc/www/${websiteName}/
            }

            echo "Startup..."
            git clone ${repoUrl} || echo "Using existing repo"
            cd ${repoName}

            git fetch origin
            if [ $(git rev-list HEAD...origin/main --count) -gt 0 ]; then # This assumes that the default branch is main which is kinda shit but whatever
              echo "Found new commits."
              git pull
              build_site
            else
              echo "No new commits on the remote branch."
            fi

            while true; do
              read -p "Press enter to rebuild"
              git pull

              build_site
            done
          '';
        }
        // mkWrappedScreenService {
          sessionName = "build-${websiteName}-trigger";
          username = serviceUser;
          scriptDirName = "build-${websiteName}-trigger";
          script = pkgs.writeScript "script" ''
            sleep 60
            cd ../${buildServiceName}/${repoName}

            while true; do
              (git reset --hard && git fetch) || (echo "Error fetching updates!" && sleep 120 && continue)

              LOCAL=$(git rev-parse @)
              REMOTE=$(git rev-parse @{u})
              BASE=$(git merge-base @ @{u})

              if [ "$LOCAL" = "$BASE" ] && [ "$REMOTE" != "$BASE" ]; then
                echo "Base $BASE / Local $LOCAL / Remote $REMOTE"
                echo "$(date): New commit(s) available. Sending enter to ${buildServiceName}."
                screen -S "${buildServiceName}" -X stuff $'\n'
              else
                echo "$(date): No new commit(s)."
              fi

              sleep 120
            done
          '';
        };
      environment.etc."www/${websiteName}/.mkdir" = {
        text = "create";
      };
      systemd.tmpfiles.rules = [ "d /etc/www/${websiteName}/ 0770 ${serviceUser} nginx" ];
    };
}
