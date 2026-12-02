# CHANGELOG

> All notable changes to this project will be documented in this file.

## [1.X.Y] - 2026-MM-DD

* Added
* Changed
* Fixed
  * proxy: isolate proxy run directory and allowlist for concurrent microVM
    containers.

## [1.3.0] - 2026-11-12

* Added
  * `pi` agent support (`pi`, `pi-bold`).
  * `--gcloud` and `--gcloud-project` options to mount host Google ADC
    read-only and configure Vertex AI.
  * `--no-gcloud` option to bypass gcloud authentication set in the
    configuration file.
  * `--aws`, `--no-aws`, `--aws-profile`, and `--aws-region` options to mount
    host AWS config, credentials, and SSO cache read-only and configure
    Bedrock.
  * Auto-resolution of AWS profile and region from environment variables or
    host AWS configuration.
  * Auto-resolution of GCP project ID and region from environment variables or
    host gcloud configuration.
  * bats testsuite, run on the built script with `./build.sh test`.
* Changed
  * build: rebuild if context changes from build to install.
  * CLI agent arguments override agents defined in configuration file.
  * Removed `google-cloud-cli` dependency from container image, reducing image
    size.
  * Claude and OpenCode authenticate through host ADC instead of running gcloud
    inside the sandbox.
  * opencode: mount host data directory.
  * configuration: parse configuration file one time.
* Fixed
  * build: never evaluate configuration values and paths with the shell.
  * build: abort on a hook failing shellcheck even if a valid one follows it.
  * build: refuse a non-existing `--build-hook`.
  * run: abort on a hook failing shellcheck even if a valid one follows it.
  * run: refuse a non-existing `--run-hook`.
  * run: `--gcloud-project` has priority over the project of the
    configuration and of the environment.
  * run: refuse to start when no Google Cloud project or region is given for
    Vertex AI, instead of forwarding empty values.
  * run: warn that the Vertex settings are not applied to an existing container
    also when gcloud is enabled by `--gcloud` or the configuration.
  * mount: do not report the host config as newer when the filesystem keeps no
    birth time.
  * run: read the interface of a default route written without gateway, so a
    VPN route like `default dev wg0 scope link` aborts the run.
  * verify_mount_dir: verify the dir only if it exists.
  * status: list all images and containers by default or with `--all`.
  * clean: remove all images, containers, and volumes with `--all`.
  * run: create suffixed microVM container if existing container is stopping.
  * clean: remove suffixed containers even if base container is absent.
  * mount: copy host files before creating the mount directory.
  * ro-mount: refuse a missing source, clean the destination and expand `~` and
    `$HOME` in the source.
  * run: quote the arguments of the podman command, so paths with spaces work
    and the values of the configuration are not executed anymore.
  * ro-mount: the destination is the last absolute part of an entry, so a
    source can hold spaces; refuse a `:` or a `|` in a path and a destination
    used by another mount.
  * mount: match the allowed paths on whole path components, `$HOME`, `/tmp`,
    `/var/tmp` and `/opt` themselves are refused.
  * mount: refuse the hidden directories of `$HOME` as workspace or read-only
    mount source.
  * mount: expand only a leading `~`, and fail if a mount point cannot be
    created.
  * run: build the workspace path of the sandbox from the exact `$HOME` prefix.
  * agent: prompt untrusted disclaimer after CLI parsing and handle empty action.
  * save-data: refuse overwriting existing archive with a warning.
  * restore-data: report missing data directory instead of creating it.
  * mount: verify allowed paths without auto-creating the home data directory.

## [1.2.0] - 2026-10-23

* Added
  * proxy commands.
* Changed
  * README installation guide
  * Print only the version when asked
  * Optimize build process by using base image in registry and one multi-stage
    Containerfile.
* Fixed
  * mount_point: Store the realpath in verify functions.

## [1.1.0] - 2026-10-02

* Added
  * verify_mount_dir takes a list of allowed path for mounting directories.
  * no-vpn-protection: Allow, with warnings, to run glaipnir without VPN
    protection.
  * Adapt the build for macos.
* Changed
  * build.sh include recursively all files to include.
  * Documentation re-structuration, added a Troubleshooting and usage files. 
* Fixed

## [1.0.0] - 2026-09-11

* Added
  * build: remove previous images built, whatever their version tag
  * run: copy the agents configuration of the host HOME into the sandbox, so a
    user already authenticated keeps the credentials and the history.
    glaipnir only reads the host, and it never overwrites a sandbox file.
    glaipnir excludes the gcloud ADC, because their reach goes beyond coding
  * run: `--reset-agent-config` copies the agents configuration of the host
    again
  * Create additional podman function helpers to manage containers and images
  * build: always pull published image from registry
  * image: Add version in agent banner
  * Add new commands:
    - `save-data` to save cached agent data into home data dir
    - `restore-data`: restore last saved data from home data dir
    - `clean-data`: remove glaipnir home data dir
    Each commands can override the data dir. And force can be used to
    force the restore.
  * running with custom list of agents.
* Changed
  * remove stopped container in microvm with `--rm` from `podman run`
  * Skills now managed by `sindrai` project
  * Be sure to remove containers before removing images
  * Moving from Makefile to custom buil.sh script, more maintenable.
  * clean the cache is done via a new command `clean-cache`. The `clean --all` 
    now clean only images and containers.
  * conf: look into workspace directory for .glaipnir.conf file.
* Fixed
  * verifying cached workspace to mount
  * guard against missing action
  * image: entrypoint create workspace when not exists

## [1.0.0-rc3] - 2026-08-28

* Added
  * **Path-Preserving Mounts**: The sandbox now mirrors the host's directory
    structure inside `/home/aiuser/` when the workspace is within the user's
    home. This prevents session conflicts for agents like Claude and Gemini.
  * Forward COLOR env var and remove metal aspect of the title banner
  * docs: Installation from RPM package.
  * repos configuration for adding custom packages into the building image.
  * mount directory ".agents"
* Changed
  * If worskpace even for the default points to HOME, the default become a
    directory into the cache.
  * Rewrite the Makefile with GNU convention
  * default cache and workspace mount dir created if not exists.
  * clean --all remove the entire CACHE_D
  * printer.sh: Improve the printer source to deal with a fd 3.
* Fixed
  * run: Add executable /run/agent-tmp tmpfs, opencode failed to start on the
    noexec /tmp tmpfs (openTUI render library).
  * Moves tools checking after checking arguments, to be able to run the helper
    and version action anytime

## [1.0.0-rc2] - 2026-08-14

* Added
  * Prebuilt images: `run` pulls the registry image when no local one exists
  * `build --full` to build entirely from source instead of the registry base
  * `Containerfile.agent` to produce slim per-agent images
  * `clean --image` to remove the generated images
  * Configurable microVM DNS servers (argument or config file)
  * `-vv` to enable podman debug output; build output hidden when quiet
  * `Makefile` (`build`, `install`, `uninstall`, `clean`, `check`) for a
    system-wide install; the installed binary defaults the workspace to `PWD`
  * `run`: offers to add the user to the `kvm` group when it is missing, and
    applies it to the running session without a re-login
  * Troubleshooting note about the user namespace mapping and the traversal
    of the container storage path
  * `claude`: `go-cve-investigator` sub-agent
  * `claude`: `golang-modules` and `shell-scripting` skills
* Changed
  * Renamed the tool to `glaipnir` (`ai-agents-sandbox.sh` → `glaipnir.sh`,
    config in `${XDG_CONFIG_HOME}/glaipnir/glaipnir.conf`); images and
    containers keep the `ai-agents-sandbox` name
  * Run hooks are mounted at run time instead of being baked into the image;
    dropped `image/hooks/run/` and the related build args
  * Agent files (auth, config, skills) are seeded from `image/agents/<agent>`
    into the `agents-mount` cache with `cp -n`, preserving user edits;
    the entrypoint no longer provisions them
  * Network backend switched from `slirp4netns` to `pasta` (`passt`)
  * `clean` and `status` reworked around `_podman_list_img()` /
    `_podman_list_ctn()`
  * Argument and file checks moved into their own action functions
  * `claude` skills no longer pin a model
  * Improved the `backport-patch-packager` agent and skill descriptions
* Fixed
  * `entrypoint`: capabilities leak through `setpriv`
  * `entrypoint`: `setpriv` no longer clears supplementary groups with init
  * `run`: missing `noexec` on tmpfs mounts
  * `run`: user namespace mapping uses `keep-id` only
  * VPN enforcer now covers all common interfaces
  * Updated the Google CLI GPG key in the `Containerfile`
  * `build`: quoting for multiple agents, misplaced braces in the build dir,
    and full build for all agents
  * `backport-patch-packager`: duplicated `cd` during the process
  * Nicer log colors management 

## [1.0.0-rc1] - 2026-07-06

* Added
  * macOS VPN enforcement daemon and route discovery library
  * macOS sandbox integration via `scripts/macos-sandbox.sh`
  * `--no-microvm` argument to skip microVM and run as a standard container
  * `hermes-agent` support (Nous Research, flagged as untrusted)
  * `antigravity-cli` (`agy`) agent support
  * `opencode` Vertex AI runtime configuration
  * `antigravity-cli` agent to the supported list
  * Trusted vs untrusted agent distinction with disclaimer gate
  * Dedicated per-agent authentication directory
  * Build and run hook customisation (`--build-hook`, `--run-hook`)
  * Config file support (`ai-agents-sandbox.conf`) for image customisation
  * Multiple simultaneous microVM sessions support
  * Workspace argument (`-w`) to bind a custom host directory
  * Extra core utilities for AI agent sandbox image
  * `gemini`: helper alias to prefer `~/.gemini/.env` over shell environment
  * Packager agents and skills for Claude Code config
* Changed
  * Refactored `build`: disabled layer cache, removed intermediate artifacts
  * Refactored architecture: consolidated Containerfile scripts
  * Refactored arguments grouping
  * Increased RAM and CPU allocated to krun VM
  * Banner redesign
  * CI: stopped main CI workflow; added workflows for `develop` branch
  * CI: upgraded `actions/checkout` from v4 to v6
  * CI: added `pull_request_target` and write permissions to PR validation
* Fixed
  * Authentication reporting: more accurately reflects Google Vertex AI ADC
  * Host UID/GID mapping to `userai` inside container
  * `krun_vm.json` no longer baked into the image

## [0.9.0] - 2026-05-18

* Added
  * Build a container image per agent or an all-in-one
  * Create a secure and isolated environment for running agents
  * Clean containers running
  * Get the status and version
* Changed
  * None
* Fixed
  * None
