# Glaipnir Usage Guide

This guide covers the basic use cases and practical workflows for running AI
coding agents in an isolated sandbox with **Glaipnir**.

---

## Table of Contents

- [1. Create a simple environment with one agent](#1-create-a-simple-environment-with-one-agent)
- [2. Config the environment](#2-config-the-environment)
- [3. Use a multi-agents environment](#3-use-a-multi-agents-environment)
- [4. Dedicated environment with custom tools](#4-dedicated-environment-with-custom-tools)
- [5. Mount an additional directory into the environment](#5-mount-an-additional-directory-into-the-environment)
- [6. Inspect what has been built and is running](#6-inspect-what-has-been-built-and-is-running)
- [7. Clean up containers, images, and cache](#7-clean-up-containers-images-and-cache)
- [8. Safely Running Host Commands from the Sandbox](#8-safely-running-host-commands-from-the-sandbox)
- [9. Configuration Image and Container](#9-configuration-image-and-container)
  - [Build Hooks](#build-hooks)
  - [Run Hooks](#run-hooks)
- [Additional Operations](#additional-operations)
  - [Reusing and Resetting Host Agent Authentication](#reusing-and-resetting-host-agent-authentication)
  - [Google Cloud Vertex AI Authentication](#google-cloud-vertex-ai-authentication)
  - [AWS Bedrock Authentication](#aws-bedrock-authentication)
  - [Backup and Restore Agent Data](#backup-and-restore-agent-data)
  - [Connecting to Host Services (Local MCP Servers)](#connecting-to-host-services-local-mcp-servers)

---

## 1. Create a simple environment with one agent

You do not need to build anything before running your first agent. Glaipnir
automatically pulls the official slim prebuilt image from the openSUSE
container registry on first use.

### Choose where to run the agent

You can launch the sandbox from any directory. By default, Glaipnir uses your
current working directory as the workspace (mounted inside the sandbox at
`/home/aiuser/<same/path>`).

### Launch the agent with `--workspace`

You do not need to `cd` into your project directory before launching Glaipnir.
Use the `--workspace` (or `-w`) option to specify the project root directly:

```bash
glaipnir run claude --workspace ~/src/my-project
```

Or using the short option:

```bash
glaipnir run claude -w ~/src/my-project
```

Inside the sandbox, `/home/aiuser/src/my-project` directly points to your host
project directory, allowing the agent to inspect and edit files seamlessly.

---

## 2. Config the environment

Instead of passing command-line arguments repeatedly, the best practice is to
define your preferences in a configuration file.

### Configuration can be per project

Glaipnir supports per-project configuration as well as global user defaults:

* **Per-project config:** Place a `.glaipnir.conf` file in the root of your
  project workspace. When you run `glaipnir run -w <dir>`, Glaipnir
  automatically looks for `<dir>/.glaipnir.conf`.
* **Global config:** If no local project file exists, Glaipnir reads the global
  file at `${XDG_CONFIG_HOME:-~/.config}/glaipnir/glaipnir.conf` (or default
  `glaipnir.conf`).
* **Custom config path:** You can explicitly provide any configuration file
  using `--conf <path>`:
  ```bash
  glaipnir run claude --conf /path/to/custom.conf
  ```

### Example `.glaipnir.conf`

```conf
# Preferred agents (e.g. claude, gemini, copilot, opencode, antigravity, pi, hermes)
AGENTs=claude

# Target workspace directory
WORKSPACE=/home/user/workspace/my-app

# Enable microVM isolation (1: microVM via libkrun, 0: standard container)
USE_MICROVM=1

# Custom package repositories to add during build (optional)
REPOS=(
    https://download.opensuse.org/repositories/home:/vlefebvre:/agent-skills/openSUSE_Tumbleweed/home:vlefebvre:agent-skills.repo
)

# Additional development packages to install during build
PACKAGES=(
    git
    ripgrep
    jq
    sindrai
)

# Additional host directories to bind mount read-only
RO_MOUNTS=(
    /opt/shared-libraries
    ${HOME}/reference-docs:/home/aiuser/reference-docs:ro
)

# Forward host TCP ports into the sandbox (e.g. for local MCP servers)
PORTS=(
    8000
    8080
)

# Custom build hook (script or directory) executed as root during image build
BUILD_HOOK=./hooks/build.d/

# Custom run hook (script or directory) executed as aiuser during container startup
RUN_HOOK=./hooks/run.d/

# Custom DNS servers when microVM is enabled
DNS="1.1.1.1 8.8.8.8"
```

---

## 3. Use a multi-agents environment

When your workflow requires more than one agent (for example, pairing Claude
with Gemini), follow the **configs -> build -> run** workflow.

### Step 1: Config

Declare the desired agents in your `.glaipnir.conf`:

```conf
AGENTs=(
    gemini
    claude
)
```

*(Alternatively, you can pass multiple agent names directly as command-line
arguments).*

### Step 2: Build

Build the composite image combining all selected agents:

```bash
glaipnir build gemini claude
```

Glaipnir normalizes and sorts the agent names, automatically building a
composite image tagged `ai-agents-sandbox-claude-gemini:latest`.

### Step 3: Run

Start the container with the combined agents:

```bash
glaipnir run gemini claude -w ~/src/my-project
```

Both agents are provisioned and authenticated inside the same sandbox.

---

## 4. Dedicated environment with custom tools

If your project requires specific compilers, system headers, or utilities
(such as C/C++ dev patterns, `quilt`, or `osc`), use the
**Config PKGS/REPOS -> build -> run** workflow.

### Step 1: Config PKGS / REPOS

In your project's `.glaipnir.conf`, specify the required packages:

```conf
AGENT=claude
WORKSPACE=/home/user/src/kernel-patching

PACKAGES=(
    patterns-devel-C-C++-devel_C_C++
    osc
    quilt
    cmake
    ninja
)
```

If you need custom package repositories or custom system setup steps during
image creation, configure a **build hook**:

```bash
# Executed as root during image build (one-time setup)
glaipnir build claude --build-hook ./scripts/setup-custom-repo.sh
```

### Step 2: Build

Trigger the image build to layer your packages onto the base container:

```bash
glaipnir build claude
```

Pass `--full` if you prefer building the entire base image from the root
`Containerfile` rather than layering on the prebuilt registry image:

```bash
glaipnir build claude --full
```

### Step 3: Run

Run your dedicated environment:

```bash
glaipnir run claude -w ~/src/kernel-patching
```

All configured tools, packages, and compilers are now available inside the
sandbox.

---

## 5. Mount an additional directory into the environment

When the agent needs access to external assets, documentation, or libraries
located outside the workspace, use `--ro-mount`.

### Use `--ro-mount` in run

Mount an extra directory from your host into the sandbox:

```bash
glaipnir run claude --ro-mount /path/to/host/dir
```

* **Default destination:** If no destination is specified, Glaipnir mounts the
  directory at `/home/aiuser/<basename of host dir>`:
  ```bash
  glaipnir run claude --ro-mount /opt/shared-libs
  # Accessible inside container at: /home/aiuser/shared-libs
  ```
* **Explicit destination:** Specify a custom destination path inside the
  sandbox:
  ```bash
  glaipnir run claude --ro-mount /opt/shared-libs:/home/aiuser/libs:ro
  ```
* **Paths:** The host path can contain spaces. A destination is an absolute
  path, and a mount cannot use the destination of another mount of the sandbox
  (the workspace, the agent configuration...). The characters `:` and `|` are
  not supported in a path, and the hidden directories of your home (`~/.ssh`,
  `~/.config`...) cannot be mounted.
* **Multiple mounts:** You can repeat `--ro-mount` multiple times on the
  command line:
  ```bash
  glaipnir run claude \
    --ro-mount /opt/shared-libs \
    --ro-mount ~/docs/api-specs:/home/aiuser/api-specs:ro \
    -w ~/src/my-project
  ```

> **Security Guarantee:** Mounts specified with `--ro-mount` are strictly
> read-only. No action taken by the AI agent can modify or delete files in host
> paths mounted this way.

---

## 6. Inspect what has been built and is running

To inspect existing sandboxes, built images, and active containers:

```bash
glaipnir status
```

This command reports:
* Built sandbox images and their tags (e.g. `ai-agents-sandbox-claude:latest`)
* Created containers and their states (`running`, `exited`)
* Associated mount paths and cache information

---

## 7. Clean up containers, images, and cache

Glaipnir provides fine-grained commands to clean up containers, images, and
caches without accidentally losing your workspace or host credentials.

### Remove a specific container

Removes the container for the specified agent. Your workspace files and
authentication tokens are preserved:

```bash
glaipnir clean claude
```

### Remove built images for an agent

Removes the local image built for a given agent:

```bash
glaipnir clean --image claude
```

### Remove all containers and images

Removes all sandbox containers and locally built images:

```bash
glaipnir clean --all
# or
glaipnir clean -a
```

### Clean runtime cache and saved data

* Remove the entire credential cache directory:
  ```bash
  glaipnir clean-cache
  ```
* Remove saved backup archives:
  ```bash
  glaipnir clean-data
  ```

---

## 8. Safely Running Host Commands from the Sandbox

Sometimes, your AI coding assistant needs to use tools already configured on
your computer (such as `git` to check branch status, or `osc` to build packages)
without putting your computer at risk.

Glaipnir allows you to securely share specific commands with the sandbox while
keeping your system safe.

### How to Use It

You decide exactly which commands the sandbox is allowed to run.

#### Method 1: Using the Command Line (`--cmd`)

Pass the `--cmd` flag when launching your agent:

```bash
# Allow only the safe "git status" command:
glaipnir run claude --cmd "git status"

# Allow multiple specific commands:
glaipnir run claude --cmd "git status" --cmd "git diff" --cmd "osc status"

# Allow all git commands:
glaipnir run claude --cmd "git"
```

#### Method 2: In your `.glaipnir.conf` Configuration File

For regular projects, add the commands to your project's `.glaipnir.conf` file:

```conf
Single command
CMD="git status"

Or a list of allowed commands
CMDS=(
    "git status"
    "git diff"
    "osc"
)
```

### Why is this 100% Safe?

You might wonder: *Does this mean the AI can take over my computer?* **No.**
Glaipnir uses several protective barriers:

* **Strict Whitelist (Zero Trust):** The AI can **never** run arbitrary
  commands. If you only permit `git status`, any attempt to run `git push`,
  `rm`, or any other command is blocked instantly.
* **Locked to your Project Folder:** Even for approved commands, the tool is
  strictly restricted to your current workspace directory. It can never read,
  modify, or reach outside files (like your personal documents, SSH keys, or
  photos).
* **Single-Use Security Token:** Every time you start Glaipnir, a random
  cryptographic key is created for that session only. As soon as you exit, the
  communication bridge is permanently destroyed.
* **Your Passwords and Keys Stay Safe:** Your personal credentials (tokens,
  private keys, API secrets) are never sent into the sandbox. The tool runs on
  your machine on behalf of the sandbox under strict guard rails.

---

## 9. Configuration Image and Container

Glaipnir provides **hooks** to customize both the container image build process
and the container runtime environment. Hooks are custom shell scripts that run
at specific points in the sandbox lifecycle.

Hooks can be provided as either a **single script** or a **directory of scripts**:

* **Single script:** Pass the path directly (e.g. `--build-hook ./my-hook.sh`).
* **Directory of scripts:** Pass the folder path (e.g.
  `--build-hook ./build-hooks.d/`). Glaipnir automatically processes all scripts
  matching the pattern `[0-9][0-9]-*.sh` (such as `10-repo.sh`, `20-pkgs.sh`)
  in numerical order. Any files not matching this format are ignored.

Hooks can be specified via:
* **Configuration file (`BUILD_HOOK` / `RUN_HOOK`):** Define hooks in your
  `.glaipnir.conf` or global `glaipnir.conf`. Relative paths are automatically
  resolved relative to the directory containing the configuration file.
* **Command-line flags (`--build-hook` / `--run-hook`):** Provide hooks on the
  command line. CLI flags always override settings in configuration files.

> **Script Validation & Quality:** If `shellcheck` is installed on your host,
> Glaipnir validates every hook script before execution using
> `shellcheck -S warning`. If any hook contains syntax errors or warnings, the
> command aborts immediately. Ensure scripts start with a valid shebang (e.g.
> `#!/bin/sh`) and exit with status `0` upon success.

### Summary: Build Hooks vs. Run Hooks

| Feature | Build Hooks (`--build-hook`) | Run Hooks (`--run-hook`) |
| :--- | :--- | :--- |
| **Command** | `glaipnir build` | `glaipnir run` |
| **Executed As** | `root` inside build context | `aiuser` (unprivileged UID 1000) |
| **Execution Phase** | During image build (one-time) | On every container startup |
| **Persistence** | Baked permanently into the image | Mounted dynamically at runtime |
| **Image Rebuild?** | Required to apply changes | Not required (updates take effect immediately) |
| **Common Use Cases** | System packages, repos, certificates, build tools | Agent configs, user dotfiles, shell aliases, tokens |

---

### Build Hooks

Build hooks allow you to customize the container image during `glaipnir build`.
Because they run as **`root`** inside the container build context, they are
designed for system-level modifications that cannot be achieved via standard
package lists alone.

#### Typical Use Cases

* Adding custom package repositories (such as openSUSE Build Service repos).
* Installing specialized or proprietary compilers, libraries, and dev tools.
* Installing custom SSL/TLS certificates or enterprise root CA bundles.
* Modifying system-wide configuration files in `/etc`.

#### How to Use

Pass `--build-hook` when building your agent image:

```bash
# Using a single script:
glaipnir build claude --build-hook ./scripts/setup-custom-repo.sh

# Using a directory of numbered scripts:
glaipnir build claude --build-hook ./hooks/build.d/
```

#### Directory Layout Example

When pointing `--build-hook` to a directory, name your scripts with a two-digit
numeric prefix:

```text
build.d/
├── 10-add-obs-repo.sh       # Executed first (as root)
├── 20-install-packages.sh   # Executed second (as root)
└── README.md                # Ignored (does not match [0-9][0-9]-*.sh)
```

#### Example Build Hook Script

The following hook adds a custom repository and installs an extra package
during the image build:

```sh
#!/bin/sh
# 10-add-obs-repo.sh — install tools from a custom OBS repository
set -e

echo "Adding custom OBS repository..."
zypper --non-interactive addrepo \
    https://download.opensuse.org/repositories/home:/val4oss/openSUSE_Tumbleweed/ \
    home:val4oss
zypper --non-interactive --gpg-auto-import-keys refresh home:val4oss
zypper --non-interactive install --no-recommends customize-ps1

# Clean zypper cache to keep the container image lean
zypper clean --all
rm -rf /var/cache/zypp/*
```

---

### Run Hooks

Run hooks execute inside the sandbox every time you start a session with
`glaipnir run`. They are executed by the container entrypoint before the agent
launches.

Key characteristics of run hooks:
* **Run as unprivileged `aiuser`:** They run under the regular sandbox user
  account (UID 1000), not as root.
* **Dynamic runtime mounts:** Run hooks are copied to your cache directory and
  mounted into `/usr/local/bin/ai-agents-sandbox-run-hooks/` at container launch.
  They are **not baked into the container image**, meaning you do not need to
  rebuild the image when you make changes.
* **Per-session setup:** They run on every container start, making them ideal
  for seeding configuration files, setting environment variables, or creating
  symlinks.

#### Typical Use Cases

* Provisioning agent configuration files (e.g. `~/.claude/settings.json`,
  `~/.gemini/config.json`) dynamically.
* Adding custom shell configuration or aliases to `~/.bashrc`.
* Preparing project-specific environment settings or auth helpers.
* Downloading or updating agent skills and plugins at launch.

#### How to Use

Pass `--run-hook` when launching your agent:

```bash
# Using a single script:
glaipnir run claude --run-hook ./scripts/init-claude-settings.sh

# Using a directory of numbered scripts:
glaipnir run claude --run-hook ./hooks/run.d/
```

#### Directory Layout Example

```text
run.d/
├── 10-setup-claude-settings.sh   # Executed first (as aiuser)
├── 20-setup-bashrc.sh            # Executed second (as aiuser)
└── notes.txt                     # Ignored (does not match [0-9][0-9]-*.sh)
```

#### Example Run Hook Scripts

**1. Provisioning agent settings (`10-setup-claude-settings.sh`):**

```sh
#!/bin/sh
# 10-setup-claude-settings.sh — configure Claude Code at runtime
set -e

CLAUDE_DIR="${HOME}/.claude"
mkdir -p "${CLAUDE_DIR}"

if [ ! -f "${CLAUDE_DIR}/settings.json" ]; then
    cat <<'EOF' > "${CLAUDE_DIR}/settings.json"
{
  "permissions": {
    "defaultMode": "default"
  },
  "env": {
    "CLAUDE_CODE_USE_VERTEX": "1",
    "CLOUD_ML_REGION": "global"
  },
  "model": "sonnet"
}
EOF
fi
```

**2. Customizing user environment (`20-setup-bashrc.sh`):**

```sh
#!/bin/sh
# 20-setup-bashrc.sh — add session shell aliases
set -e

cat <<'EOF' >> "${HOME}/.bashrc"
alias ll='ls -la --color=auto'
alias gs='git status'
EOF
```


---

## Additional Operations

### Reusing and Resetting Host Agent Authentication

On first run, Glaipnir securely copies agent credentials (e.g. `~/.config/gh`,
`~/.claude`, `~/.gemini`) into an isolated cache mount so that existing logins
work inside the sandbox without prompting.

* **Re-sync host credentials:** To refresh the sandbox cache from your current
  host credentials (for instance, after switching accounts or re-authenticating
  on the host):
  ```bash
  glaipnir run claude --reset-agent-config
  ```
* *Note:* Cloud master credentials like `~/.config/gcloud` are intentionally
  never copied to preserve host security. To use Google Cloud Vertex AI,
  use the dedicated `--gcloud` option described below.

### Google Cloud Vertex AI Authentication

When running agents backed by Google Cloud Vertex AI (such as Claude Code or
OpenCode), the `gcloud` CLI is not required inside the sandbox container.
Instead, authenticate once on your host machine and mount your credentials
read-only into the sandbox:

1. **Authenticate on your host:**
   ```bash
   gcloud auth application-default login
   ```

2. **Launch with `--gcloud`:**
   ```bash
   glaipnir run claude --gcloud
   ```
   Glaipnir mounts your host's `application_default_credentials.json` directly as
   read-only (`:ro`) and automatically resolves the GCP project ID and region
   from your host environment or active `gcloud` configuration.

3. **Specify or override a project ID explicitly:**
   ```bash
   glaipnir run claude --gcloud --gcloud-project my-project-id
   ```
   Without `--gcloud-project`, the project is the first one found in
   `GCLOUD_PROJECT` (configuration or environment), `GOOGLE_CLOUD_PROJECT`,
   `ANTHROPIC_VERTEX_PROJECT_ID`, then `gcloud config get-value project`.
   The region comes from `GCLOUD_REGION`, `VERTEX_LOCATION`,
   `ANTHROPIC_VERTEX_LOCATION`, `GOOGLE_CLOUD_REGION` or `CLOUD_ML_REGION`.
   Glaipnir asks for what it does not find, and refuses to start without them.

4. **Persist in configuration:**
   In your workspace `.glaipnir.conf` or global configuration file:
   ```conf
   USE_GCLOUD=1
   GCLOUD_PROJECT=my-project-id
   GCLOUD_REGION=global
   ```

5. **Bypass a configured gcloud setup:**
   `glaipnir run claude --no-gcloud` forces `USE_GCLOUD=0` for this run,
   whatever the configuration files say.

### AWS Bedrock Authentication

When running agents backed by AWS Bedrock (such as Claude Code or OpenCode),
the AWS CLI is not required inside the sandbox container. Instead, authenticate
once on your host machine and mount your credentials read-only into the sandbox:

1. **Authenticate on your host:**
   ```bash
   aws sso login  # OR: aws configure
   ```

2. **Launch with `--aws`:**
   ```bash
   glaipnir run claude --aws
   ```
   Glaipnir mounts only the strictly necessary files from your host (`~/.aws/config`,
   `~/.aws/credentials`, and `~/.aws/sso/cache`) as read-only (`:ro`) and
   automatically forwards `AWS_PROFILE`, `AWS_REGION`, and Bedrock environment
   variables to the container.

3. **Specify or override a profile or region explicitly:**
   ```bash
   glaipnir run claude --aws --aws-profile my-profile --aws-region us-east-1
   ```
   Without options, the profile defaults to `default` (or `AWS_PROFILE` in config/env).
   The region is resolved from `--aws-region`, `AWS_REGION`, `AWS_DEFAULT_REGION`,
   or the profile's region in `~/.aws/config`. Glaipnir interactively prompts for the
   region if it is not found.

4. **Persist in configuration:**
   In your workspace `.glaipnir.conf` or global configuration file:
   ```conf
   USE_AWS=1
   AWS_PROFILE=my-profile
   AWS_REGION=us-east-1
   ```

5. **Bypass a configured AWS setup:**
   `glaipnir run claude --no-aws` forces `USE_AWS=0` for this run,
   whatever the configuration files say.

* Notes:
  * `bedrock` or other authentication tool are not forwarded in the securised
    environment, if an authentication automous process is set it will not work.
    For example in `claude/settings.json`, do not use:

    ```json
    "awsAuthRefresh": "bedrock login --profile bedrock-sso",
    ```

    Instead run the login sso in your host. The token will be refreshed

    ```bash
    bedrock login
    ```

### Backup and Restore Agent Data

To safely preserve or migrate your agent configurations and session histories:

```bash
# Archive agent configuration cache to ~/.local/share/glaipnir/
glaipnir save-data

# Restore the most recent backup into the cache
glaipnir restore-data

# Overwrite existing cache on restore
glaipnir restore-data --force

# Use a custom archive path
glaipnir save-data --data-dir /path/to/backup
glaipnir restore-data --data-dir /path/to/backup --force
```

### Connecting to Host Services (Local MCP Servers)

If you run local services on your host machine—such as a Model Context Protocol
(MCP) server, local documentation server, or development API—you can forward
those host TCP ports into the sandbox.

Inside the container or microVM, connections to `127.0.0.1:<port>` are
transparently forwarded to `127.0.0.1:<port>` on your host machine via user-mode
port mapping (`pasta -T`), while preserving VPN leak protection for external
traffic.

#### Using CLI arguments

Pass `--port <port>` when starting the sandbox (can be repeated):

```bash
# Forward a single host port (e.g., local MCP server on 8000)
glaipnir run claude --port 8000

# Forward multiple host ports
glaipnir run claude --port 8000 --port 8080
```

#### Persisting in configuration

Add `PORT` or `PORTS` to your `.glaipnir.conf` or global configuration file:

```conf
# Single port
PORT=8000

# Multiple ports (space-separated or block syntax)
PORTS="8000 8080"

# Or using block syntax:
PORTS=(
    8000
    8080
)
```

#### Security Considerations for Local MCP Servers

Exposing host ports connects the sandbox to services running with your host
user's privileges:

* **Resource Scoping:** Ensure the MCP server only exposes resources and tools
  strictly needed by the agent. If an MCP server exposes arbitrary file read/write
  or shell execution on the host, the sandboxed agent can use it to access host
  files outside `/home/aiuser/workspace`.
* **Loopback Only:** Services should bind to `127.0.0.1` on the host to avoid
  unintended exposure to the local network.
