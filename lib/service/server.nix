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
  # Build/deploy split for tag based git services.
  #
  # The updater runs build_service.sh in an isolated release checkout. When the
  # build succeeds, <state>/current is swapped atomically and the service loop
  # is signalled. The service loop then overlays the new artifact into
  # <state>/prod and starts start_service.sh from prod. The running service is
  # only stopped for the artifact copy + restart, not for git or the build.
  #
  # Project contract:
  #   - start_service.sh: required. Runs the service; it must not pull/build.
  #   - build_service.sh: optional. Restores/compiles the project in the
  #     release checkout. If it is missing, the release checkout is the
  #     artifact and old projects keep working.
  #   - defineBuildEnvVarsScript: optional environment for the build phase.
  #     Empty by default; defineEnvVarsScript is only exported to the running
  #     service so build code does not automatically receive service secrets.
  #   - artifactPath: directory inside the release checkout whose *contents*
  #     are copied to prod. Defaults to ".", i.e. deploy the whole checkout.
  #   - keepReleases: number of release checkouts kept for rollback/debugging.
  #     0 keeps every release. The version currently being built/deployed is
  #     always kept.
  #   - retryDelay: seconds to wait before restarting the same failed release.
  #     A newly available release is deployed immediately without this delay.
  #
  # Layout, under the service user's home directory:
  #
  #   ~/screen-runs/<service>/
  #   ├── current -> releases/<full-commit>
  #   ├── prod/
  #   │   ├── ...contents of artifactPath...
  #   │   ├── ...runtime files/config that are not in the artifact...
  #   │   ├── REVISION_TAG
  #   │   ├── REVISION_COMMIT
  #   │   └── ARTIFACT_PATH
  #   └── releases/
  #       └── <full-commit>/     # git worktree, shares the cache object store
  #           ├── .git           # file pointing at the updater cache
  #           ├── .build-complete
  #           ├── REVISION_TAG
  #           ├── REVISION_COMMIT
  #           ├── ARTIFACT_PATH
  #           └── ...source + build output...
  #
  #   ~/screen-runs/<service>-updater/<repoName>/
  #   └── .git/                  # clone --no-checkout, shared object store
  #
  # `current` is a symlink; `prod` and `releases/<commit>` are ordinary
  # directories. `prod` is updated in place by copying the new artifact over
  # it, so files created at runtime (JSON configs, caches, local state) are
  # preserved across updates. With artifactPath = "." the whole release is
  # overlaid; otherwise only the artifact directory contents plus
  # start_service.sh are overlaid.
  #
  # Both scripts run inside `nix develop .#service`.
  mkOnTagUpdatingGitBasedBuildAndDeployService = # Experimental and AI generated, probably a good idea to move in this direction though, compared to mkOnTagUpdatingGitBasedService this trades simplicity and lower disk usage for less downtime and possibly more reliability since failed builds dont take the service down.
    {
      serviceName,
      repoName,
      repoUrl,
      serviceUser,
      defineEnvVarsScript,
      devShell ? "service",
      buildScript ? null,
      defineBuildEnvVarsScript ? "",
      startScript ? "bash start_service.sh",
      pollInterval ? 120,
      retryDelay ? 30,
      artifactPath ? ".",
      keepReleases ? 1,
    }:
    let
      stateDir = "$HOME/screen-runs/${serviceName}";
      releasesDir = "${stateDir}/releases";
      currentLink = "${stateDir}/current";
      prodDir = "${stateDir}/prod";
      cacheDir = "$HOME/screen-runs/${serviceName}-updater/${repoName}";

      buildCommand =
        if buildScript != null then
          buildScript
        else
          ''
            if [ -f build_service.sh ]; then
              echo "$(date): Building $(pwd)"
              bash build_service.sh
            else
              echo "$(date): No build_service.sh found; deploying the checkout as-is."
            fi
          '';

      buildScriptFile = pkgs.writeScript "build-service-script" ''
        set -e
        ${defineBuildEnvVarsScript}
        ${buildCommand}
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

        stateDir="${stateDir}"
        currentLink="${currentLink}"
        prodDir="${prodDir}"
        artifactPath="${artifactPath}"

        # A deploy request is a Ctrl-C from the updater. It must stop the
        # running child, not this loop.
        trap 'echo "$(date): Restart requested."' INT

        deploy_release() (
          set -e

          # The updater can resend Ctrl-C while this overlay is in progress.
          # Do not abort the copy halfway through because of that.
          trap "" INT

          release="$1"
          releaseTag="$2"
          releaseCommit="$3"
          releaseArtifactPath="$4"
          artifactSource="$release/$releaseArtifactPath"

          if [ ! -d "$artifactSource" ]; then
            echo "$(date): Artifact path '$releaseArtifactPath' is missing in $release."
            return 1
          fi

          echo "$(date): Overlaying '$releaseArtifactPath' from $releaseTag into prod..."
          mkdir -p "$prodDir"

          # Copy over the existing prod tree instead of replacing it. Files that
          # only exist at runtime (configs, caches, local state) are preserved.
          if [ "$releaseArtifactPath" = "." ]; then
            cp -a "$release/." "$prodDir/"
          else
            cp -a "$artifactSource/." "$prodDir/"
            if [ -f "$release/start_service.sh" ]; then
              cp -a "$release/start_service.sh" "$prodDir/start_service.sh"
            fi
          fi

          printf '%s\n' "$releaseTag" > "$prodDir/REVISION_TAG"
          printf '%s\n' "$releaseCommit" > "$prodDir/REVISION_COMMIT"
          printf '%s\n' "$releaseArtifactPath" > "$prodDir/ARTIFACT_PATH"
        )

        while true; do
          if [ ! -e "$currentLink" ]; then
            echo "$(date): Waiting for the first completed build..."
            sleep 10
            continue
          fi

          release="$(readlink -f "$currentLink")"
          releaseTag="$(cat "$release/REVISION_TAG" 2>/dev/null || echo unknown)"
          releaseCommit="$(cat "$release/REVISION_COMMIT" 2>/dev/null || echo unknown)"
          releaseArtifactPath="$(cat "$release/ARTIFACT_PATH" 2>/dev/null || echo "$artifactPath")"
          prodCommit="$(cat "$prodDir/REVISION_COMMIT" 2>/dev/null || true)"
          prodArtifactPath="$(cat "$prodDir/ARTIFACT_PATH" 2>/dev/null || true)"

          if [ -d "$prodDir" ] \
            && [ "$prodCommit" = "$releaseCommit" ] \
            && [ "$prodArtifactPath" = "$releaseArtifactPath" ]; then
            echo "$(date): Prod already contains $releaseTag."
          elif ! deploy_release "$release" "$releaseTag" "$releaseCommit" "$releaseArtifactPath"; then
            if [ -d "$prodDir" ]; then
              echo "$(date): Deploy failed; keeping the existing prod release."
            else
              echo "$(date): Deploy failed and no prod release exists yet."
              sleep ${toString retryDelay}
              continue
            fi
          fi

          echo "$(date): Starting $releaseTag from $prodDir"

          (
            cd "$prodDir"
            nix develop "$release#${devShell}" -c bash ${startScriptFile}
          )

          echo "$(date): Service exited."
          currentCommit="$(cat "$currentLink/REVISION_COMMIT" 2>/dev/null || true)"
          if [ "$currentCommit" = "$releaseCommit" ]; then
            echo "$(date): Retrying the same release in ${toString retryDelay}s."
            sleep ${toString retryDelay}
          else
            echo "$(date): New release available; restarting immediately."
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

        stateDir="${stateDir}"
        releasesDir="${releasesDir}"
        currentLink="${currentLink}"
        prodDir="${prodDir}"
        cacheDir="${cacheDir}"

        mkdir -p "$stateDir" "$releasesDir" "$(dirname "$cacheDir")"

        if [ ! -d "$cacheDir/.git" ]; then
          echo "$(date): Cloning ${repoUrl}"
          rm -rf "$cacheDir"
          until git clone --no-checkout "${repoUrl}" "$cacheDir"; do
            echo "$(date): Clone failed; retrying."
            rm -rf "$cacheDir"
            sleep ${toString pollInterval}
          done
        fi

        cd "$cacheDir"

        request_restart() {
          screen -S "${serviceName}" -X stuff $'\003' || true
        }

        cleanup_releases() {
          if [ "${toString keepReleases}" -le 0 ]; then
            return 0
          fi

          activeRelease="$(readlink -f "$currentLink" 2>/dev/null || true)"
          activeCommit="$(cat "$currentLink/REVISION_COMMIT" 2>/dev/null || true)"
          prodCommit="$(cat "$prodDir/REVISION_COMMIT" 2>/dev/null || true)"

          # Only delete old releases once prod is actually running the active
          # commit. Otherwise the service loop may still be copying from one.
          if [ -z "$activeRelease" ] || [ "$prodCommit" != "$activeCommit" ]; then
            return 0
          fi

          find "$releasesDir" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' \
            | sort -rn \
            | tail -n +${toString (keepReleases + 1)} \
            | cut -d' ' -f2- \
            | while IFS= read -r oldRelease; do
                if [ "$oldRelease" = "$activeRelease" ]; then
                  continue
                fi
                echo "$(date): Removing old release $oldRelease"
                git worktree remove --force "$oldRelease" >/dev/null 2>&1 || rm -rf "$oldRelease"
                git worktree prune
              done
        }

        while true; do
          if ! git fetch --tags --force --prune --prune-tags origin; then
            echo "$(date): Could not fetch updates."
            sleep ${toString pollInterval}
            continue
          fi

          cleanup_releases

          git remote set-head origin --auto >/dev/null 2>&1 || true
          defaultRef="refs/remotes/origin/HEAD"
          remoteTag="$(git describe --tags --abbrev=0 "$defaultRef" 2>/dev/null || true)"
          deployedTag="$(cat "$currentLink/REVISION_TAG" 2>/dev/null || true)"
          deployedCommit="$(cat "$currentLink/REVISION_COMMIT" 2>/dev/null || true)"
          deployedArtifactPath="$(cat "$currentLink/ARTIFACT_PATH" 2>/dev/null || true)"
          prodCommit="$(cat "$prodDir/REVISION_COMMIT" 2>/dev/null || true)"
          prodArtifactPath="$(cat "$prodDir/ARTIFACT_PATH" 2>/dev/null || true)"

          if [ -n "$deployedCommit" ] \
            && { [ "$prodCommit" != "$deployedCommit" ] \
              || [ "$prodArtifactPath" != "$deployedArtifactPath" ]; }; then
            echo "$(date): Current release is not in prod yet; signalling the service loop."
            request_restart
          fi

          if [ -z "$remoteTag" ]; then
            if [ -n "$deployedCommit" ]; then
              echo "$(date): No tag on the remote default branch."
              sleep ${toString pollInterval}
              continue
            fi

            echo "$(date): No tag yet; deploying the default branch once."
            targetTag="untagged"
            targetCommit="$(git rev-parse "$defaultRef")"
          else
            targetTag="$remoteTag"
            targetCommit="$(git rev-parse "$remoteTag^{commit}")"
          fi

          if [ "$targetTag" = "$deployedTag" ] && [ "$targetCommit" = "$deployedCommit" ]; then
            echo "$(date): No new tag (still $deployedTag)."
            sleep ${toString pollInterval}
            continue
          fi

          echo "$(date): New tag $targetTag ($targetCommit). Building..."
          releaseDir="$releasesDir/$targetCommit"
          releaseArtifactPath="$(cat "$releaseDir/ARTIFACT_PATH" 2>/dev/null || true)"

          if [ ! -f "$releaseDir/.build-complete" ] \
            || [ "$releaseArtifactPath" != "${artifactPath}" ] \
            || [ ! -d "$releaseDir/${artifactPath}" ]; then
            rm -rf "$releaseDir"
            git worktree remove --force "$releaseDir" >/dev/null 2>&1 || true
            git worktree prune

            if ! git worktree add --detach --force "$releaseDir" "$targetCommit"; then
              echo "$(date): Could not create the release checkout."
              sleep ${toString pollInterval}
              continue
            fi

            if ! (
              set -e
              cd "$releaseDir"
              git submodule update --init --recursive --force
              nix develop ".#${devShell}" -c bash ${buildScriptFile}
            ); then
              echo "$(date): Build failed; keeping the current release."
              rm -rf "$releaseDir"
              git worktree prune
              sleep ${toString pollInterval}
              continue
            fi

            if [ ! -d "$releaseDir/${artifactPath}" ]; then
              echo "$(date): Build finished but artifact path '${artifactPath}' is missing."
              rm -rf "$releaseDir"
              git worktree prune
              sleep ${toString pollInterval}
              continue
            fi

            touch "$releaseDir/.build-complete"
          fi

          printf '%s\n' "$targetTag" > "$releaseDir/REVISION_TAG"
          printf '%s\n' "$targetCommit" > "$releaseDir/REVISION_COMMIT"
          printf '%s\n' "${artifactPath}" > "$releaseDir/ARTIFACT_PATH"

          # Atomic swap: the service sees either the old complete release or
          # the new complete release, never a partially built checkout.
          ln -sfn "$releaseDir" "$currentLink.next"
          mv -Tf "$currentLink.next" "$currentLink"
          echo "$(date): Activated $targetTag."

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
