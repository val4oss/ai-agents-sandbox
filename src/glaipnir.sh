#!/bin/sh
# GlAIpnir - AI Agents Sandbox - Manage a secure, isolated environment for
# running agents.
# Copyright (C) 2026  val4oss <val4oss@pm.me>
# 
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
# 
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANYWARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
# 
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# ================
# Global variables
# ----------------

# Return codes
SUCCESS=0
FAILURE=1

# Main variables
PRJ_ID="glaipnir"
SANDBOX_ID="ai-agents-sandbox"

# Path variables
ROOT_D="$(cd "$(dirname "$0")/.." && pwd)"
DATA_D="${ROOT_D}"
SCRIPT_P="$(realpath "$0")"
IMG_D="${DATA_D}/image"
CONF_P_DEFAULT="${XDG_CONFIG_HOME:-${HOME}/.config}/${PRJ_ID}/${PRJ_ID}.conf"
CONF_P="${CONF_P_DEFAULT}"
CACHE_D_DEFAULT="${XDG_CACHE_HOME:-${HOME}/.cache}/${PRJ_ID}"
CACHE_D="${CACHE_D_DEFAULT}"
HOME_DATA_D_DEFAULT="${XDG_DATA_HOME:-${HOME}/.local/share}/${PRJ_ID}"
HOME_DATA_D="${HOME_DATA_D_DEFAULT}"
SANDBOX_D_DEFAULT="${CACHE_D_DEFAULT}/workspace"
SANDBOX_D="${PWD}"
BUILD_HOOK_ARG=""
RUN_HOOK_ARG=""

# Proxy variables
PROXY_D="${DATA_D}/proxy"
PROXY_WRAPPER_P="${PROXY_D}/proxy-wrapper.sh"
PROXY_BIN_P="${PROXY_D}/proxy-bin.sh"
PROXY_RUN_D=""
PROXY_PID=""
PROXY_PORT=""
PROXY_TOKEN=""

# Container variables
DEFAULT_IMG_REPO="registry.opensuse.org/home/vlefebvre/container-images/containers/opensuse"
IMG_NAME="${SANDBOX_ID}"
CTN_NAME="${SANDBOX_ID}"
IMG_TAG="1.3.0"
TRUSTED_AGENTS="copilot claude gemini opencode antigravity agy pi"
UNTRUSTED_AGENTS="hermes-agent"
UNTRUSTED_AGENTS_SENSITIVE_ACTIONS="build run"
AI_USER_NAME="aiuser"
AI_USER_UID=1000
AI_USER_GID=1000
AI_USER_WORKSPACE="/home/${AI_USER_NAME}/workspace"
PKGS=""
REPOS=""
PROXY_CMDS=""

# argument variables
AGENT=""
_CLI_AGENT_SET=0
USE_MICROVM=1
VPN_PROTECTION=1
ACTION=""
DEBUG=0
BUILD_FULL=0
ALL=0
CLEAN_IMG=0
RESET_AGENT_CONF=0
FORCE=0
DNS_LIST=""
RO_MOUNTS=""
FORWARD_PORTS=""
USE_GCLOUD=0
NO_GCLOUD=0
CLI_GCLOUD_PROJECT=""
USE_AWS=0
NO_AWS=0
CLI_AWS_PROFILE=""
CLI_AWS_REGION=""
AWS_PROFILE="${AWS_PROFILE:-}"
AWS_REGION="${AWS_REGION:-}"
TOOLS_NEEDED="podman sed grep tar xargs realpath"

# useful vars
MIN_LIBKRUN_VER="1.18.0"
# Set once the script restarted itself through 'sg', prevents a restart loop.
GLAIPNIR_SG="${GLAIPNIR_SG:-}"
# Arguments of the current run, used to restart after a group change.
CMD_LINE=""

# ========
# Includes
# --------

. "${ROOT_D}/src/printer.sh"

# Source macOS-specific helpers (VPN enforcement, enforcer lifecycle).
# Provides: _macos_run_setup, _macos_run_teardown, _macos_remove_enforcer,
#           plus _ENFORCER_CONF and all _macos_* internals.
if [ "$(uname -s)" = "Darwin" ]; then
    . "${ROOT_D}/src/macos-sandbox.sh"
fi

# ==================
# Internal functions
# ------------------

# check if needed tools are available on the system
_check_tools_needed() {
    _ret="$SUCCESS"
    for dep in $TOOLS_NEEDED; do
        if ! command -v "$dep" > /dev/null 2>&1; then
            if [ ${missing_deps+x} ]; then
                missing_deps="$missing_deps $dep"
            else
                missing_deps="$dep"
            fi
        fi
    done
    if [ ${missing_deps+x} ]; then
        print_error "Some tools are missing on your system: $missing_deps"
        _ret="$FAILURE"
    fi
    return "$_ret"
}

# Get hooks according type of the argument, directory or single file.
# Id directory, it will return all scripts matching '[0-9][0-9]-*.sh'
_parse_hooks_f() {
    _hooks=""
    if [ -d "$1" ]; then
        for _h in "$1"/*.sh; do
            _h=$(echo "$_h" | sed -e 's|//|/|') # remove double slashes
            case "$(basename "$_h")" in
                [0-9][0-9]-*.sh) {
                    if [ -z "$_hooks" ]; then
                        _hooks="$_h"
                    else
                        _hooks="$_hooks $_h"
                    fi
                };;
            esac
        done
    elif [ -f "$1" ]; then
        _hooks="$1"
    fi
    echo "$_hooks"
}

# check if scripts exist and are valid (shellcheck if available).
_check_scripts() {
    _ret="$SUCCESS"
    _script="$1"
    if [ -n "$_script" ] && [ -f "$_script" ]; then
        if command -v shellcheck > /dev/null 2>&1; then
            if ! shellcheck -S warning "$_script" > /dev/null 2>&1; then
                print_error \
                    "Script '$_script' has shellcheck errors."
                _ret="$FAILURE"
            fi
        fi
    fi
    return "$_ret"
}

# print warning and prompt confirmation for untrusted agent
_check_untrusted_disclaimer() {
    print_warning "WARNING: The agent '$1' is considered UNTRUSTED"
    print_warning \
        "and does not comply with SUSE internal best practices."
    printf "Do you want to continue? [y/N]: "
    read -r _ans
    case "$_ans" in
        [Yy]* ) ;;
        * ) exit "$FAILURE";;
    esac
}

###
# Print the argument single-quoted, to give it safely to eval
# ARGUMENTS:
#   1 - str: string to quote
# OUTPUTS:
#   fd 1: quoted string
###
_safe_arg() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

###
# check if agent is valid
# ARGUMENTS:
#   1 - agent: agent name
# RETURNS:
#   SUCCESS, FAILURE if directory cannot be created or is not valid
###
_valid_agent() {
    _va_rc="$FAILURE"
    _agent="$1"
    for _agt_v in $TRUSTED_AGENTS; do
        if [ "${_agent}" = "$_agt_v" ]; then
            _va_rc="$SUCCESS"
            break
        fi
    done
    if [ "${_va_rc}" = "${FAILURE}" ]; then
        for _agt_v in $UNTRUSTED_AGENTS; do
            if [ "$_agent" = "$_agt_v" ]; then
                _va_rc="$SUCCESS"
                break
            fi
        done
    fi
    return "$_va_rc"
}

###
# Add an agent to the list of agents to run, after validating
# ARGUMENTS:
#   1 - agent: agent name
# RETURNS:
#   SUCCESS, FAILURE if not valid agent
###
_add_agent() {
    _aa_rc="${SUCCESS}"
    _agt="$1"
    if [ "$1" = "agy" ]; then
        _agt="antigravity"
    fi
    if ! _valid_agent "${_agt}"; then
        print_error "Unknown agent: '$1'. Valid agents:"
        print_error "  -Trusted: ${TRUSTED_AGENTS}"
        print_error "  -Untrusted: ${UNTRUSTED_AGENTS}"
        _aa_rc="${FAILURE}"
    else
        if [ "${AGENT}" = "" ]; then
            AGENT="$_agt"
        else
            AGENT="$_agt $AGENT"
            AGENT="$( printf "%s" "${AGENT}" | xargs -n1 |  sort -u | xargs)"
        fi
    fi
    return "${_aa_rc}"
}

###
# Add a command to the list PROXY_CMDS to run through the proxy
# ARGUMENTS:
#   1 - cmd: command to add
# GLOBALS:
#   PROXY_CMDS: updated with the new command
# RETURNS:
#   SUCCESS, FAILURE if not valid command
###
_add_proxy_cmd() {
    _apc_rc="${SUCCESS}"
    _cmd="$1"
    if [ -z "$_cmd" ]; then
        print_error "Proxy command cannot be empty."
        _apc_rc="${FAILURE}"
    else
        _cmd="$(printf "%s" "$_cmd" | tr ' ' '+')"
        if [ "${PROXY_CMDS}" = "" ]; then
            PROXY_CMDS="$_cmd"
        else
            PROXY_CMDS="$_cmd $PROXY_CMDS"
            PROXY_CMDS="$( printf "%s" "${PROXY_CMDS}" | xargs -n1 |  sort -u | xargs)"
        fi
    fi
    return "${_apc_rc}"
}

###
# Add an entry to RO_MOUNTS, the entries are separated by "|"
# ARGUMENTS:
#   1 - entry: <src>[:<dst>[:<options>]]
# GLOBALS:
#   RO_MOUNTS: updated with the new entry
# RETURNS:
#   SUCCESS, FAILURE if the entry is empty or has a "|"
###
_add_ro_mount() {
    case "$1" in
        "")
            print_error "A read-only mount cannot be empty."
            return "${FAILURE}"
            ;;
        *"|"*)
            print_error "'|' is not allowed in a read-only mount: '$1'."
            return "${FAILURE}"
            ;;
    esac
    RO_MOUNTS="${RO_MOUNTS:+${RO_MOUNTS}|}$1"
}

###
# Add one or more host TCP ports to forward into the container.
# ARGUMENTS:
#   1 - port: port number (1-65535) or list of ports
# GLOBALS:
#   FORWARD_PORTS: updated with the new port(s)
# RETURNS:
#   SUCCESS, FAILURE if port is invalid
###
_add_port() {
    _ap_rc="${SUCCESS}"
    _ports="$(printf '%s' "$1" | tr ',' ' ')"
    if [ -z "$_ports" ]; then
        print_error "Port cannot be empty."
        return "${FAILURE}"
    fi
    for _port in $_ports; do
        case "$_port" in
            *[!0-9]*)
                print_error "Invalid port: '$_port' is not a number."
                _ap_rc="${FAILURE}"
                ;;
            *)
                if [ "$_port" -lt 1 ] || [ "$_port" -gt 65535 ]; then
                    print_error "Port '$_port' out of range (1-65535)."
                    _ap_rc="${FAILURE}"
                else
                    case " $FORWARD_PORTS " in
                        *" $_port "*) ;;
                        *)
                            if [ -z "$FORWARD_PORTS" ]; then
                                FORWARD_PORTS="$_port"
                            else
                                FORWARD_PORTS="$FORWARD_PORTS $_port"
                            fi
                            ;;
                    esac
                fi
                ;;
        esac
    done
    return "${_ap_rc}"
}

###
# Print the canonical path given, the path itself if it cannot be resolved
# ARGUMENTS:
#   1 - path: path to resolve
# OUTPUTS:
#   fd 1: resolved path
###
_real_path() {
    realpath "$1" 2>/dev/null || printf "%s\n" "$1"
}

###
# Print the path given with a leading "~", "$HOME" or "${HOME}" replaced by the
# value of HOME, other occurrences are kept
# ARGUMENTS:
#   1 - path: path to expand
# OUTPUTS:
#   fd 1: expanded path
###
_expand_home() {
    _tilde="~"
    _home_var="\$HOME"
    _home_brace="\${HOME}"
    case "$1" in
        "${_tilde}"|"${_home_var}"|"${_home_brace}")
            printf "%s\n" "${HOME}" ;;
        "${_tilde}"/*)
            printf "%s\n" "${HOME}/${1#"${_tilde}"/}" ;;
        "${_home_var}"/*)
            printf "%s\n" "${HOME}/${1#"${_home_var}"/}" ;;
        "${_home_brace}"/*)
            printf "%s\n" "${HOME}/${1#"${_home_brace}"/}" ;;
        *)
            printf "%s\n" "$1" ;;
    esac
}

###
# Resolve a hook path from configuration (expanding ~ and relative paths).
# ARGUMENTS:
#   1 - path: raw path from configuration
# OUTPUTS:
#   fd 1: resolved path
###
_resolve_hook_path() {
    [ -n "$1" ] || return 0
    _rhp_val="$(_expand_home "$1")"
    case "$_rhp_val" in
        /*) _rhp_res="$_rhp_val" ;;
        *)
            _rhp_conf_d="$(dirname "$CONF_P")"
            if [ -e "${_rhp_conf_d}/${_rhp_val}" ]; then
                _rhp_res="${_rhp_conf_d}/${_rhp_val}"
            elif [ -e "$_rhp_val" ]; then
                _rhp_res="$_rhp_val"
            else
                _rhp_res="${_rhp_conf_d}/${_rhp_val}"
            fi
            ;;
    esac
    _real_path "$_rhp_res"
}

###
# parse configuration file if it exists
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if conf not valid
###
_parse_conf() {
    _pc_rc="${SUCCESS}"
    if [ "$(basename "${CONF_P}")" = "${PRJ_ID}.conf" ] &&\
       [ ! -f "${CONF_P}" ]; then
        _c_dir="$(dirname "${CONF_P}")"
        _old_conf="${_c_dir}/${SANDBOX_ID}.conf"
        if [ -f "${_old_conf}" ]; then
            print_warning "Using legacy config $(basename "${_old_conf}"),"
            print_warning "Rename it to $(basename "${CONF_P}")."
            CONF_P="${_old_conf}"
        fi
    fi
    if [ ! -f "$CONF_P" ] || [ ! -r "$CONF_P" ]; then
        if [ "$CONF_P" != "$CONF_P_DEFAULT" ]; then
            print_error "Configuration file not found or not readable: $CONF_P"
            _pc_rc="${FAILURE}"
        fi
    else
        _in_block=0
        _block_key=""
        while IFS= read -r _line || [ -n "$_line" ]; do
            # strip leading whitespace
            _line="${_line#"${_line%%[! ]*}"}"
            case "$_line" in
                "" | \#*) continue ;;
            esac
            if [ "$_in_block" -eq 1 ]; then
                case "$_line" in
                    *")"*) _in_block=0; _block_key="" ;;
                    *)
                        # strip quotes
                        _item=$(printf '%s' "$_line" \
                            | sed 's/^["'"'"']//;s/["'"'"']$//')
                        # Assigning to block keys
                        case "$_block_key" in
                            PACKAGES) PKGS="$PKGS $_item"   ;;
                            REPOS)    REPOS="$REPOS $_item" ;;
                            AGENTS)
                                if [ ${_CLI_AGENT_SET} -eq 0 ]; then
                                    _add_agent "$_item" || _pc_rc="${FAILURE}"
                                fi
                                ;;
                            RO_MOUNTS)
                                _add_ro_mount "$_item" || _pc_rc="${FAILURE}"
                                ;;
                            CMDS)
                                _add_proxy_cmd "$_item" || _pc_rc="${FAILURE}"
                                ;;
                            PORTS)
                                _add_port "$_item" || _pc_rc="${FAILURE}"
                                ;;
                            BUILD_HOOK|BUILD_HOOKS)
                                BUILD_HOOK_ARG="$(_resolve_hook_path "$_item")"
                                ;;
                            RUN_HOOK|RUN_HOOKS)
                                RUN_HOOK_ARG="$(_resolve_hook_path "$_item")"
                                ;;
                        esac
                        ;;
                esac
            else
                _key="$(printf '%s' "$_line" | cut -d '=' -f 1)"
                _value="$(printf '%s' "$_line" | cut -d '=' -f 2-)"
                # strip quotes
                _value=$(printf '%s' "$_value" \
                    | sed 's/^["'"'"']//;s/["'"'"']$//')
                case "$_value" in
                    *"("*) _in_block=1; _block_key="$_key" ;;
                    *)
                        # Assigning to keys
                        case "$_key" in
                            AGENT)
                                [ ${_CLI_AGENT_SET} -eq 0 ] && \
                                    {
                                        _add_agent "$_value" || \
                                            _pc_rc="${FAILURE}";
                                    }
                                ;;
                            USE_MICROVM)        USE_MICROVM="$_value" ;;
                            USE_GCLOUD)         USE_GCLOUD="$_value" ;;
                            GCLOUD_PROJECT)
                                GCLOUD_PROJECT="$_value"
                                USE_GCLOUD="1"
                                ;;
                            GCLOUD_REGION)      GCLOUD_REGION="$_value" ;;
                            USE_AWS)            USE_AWS="$_value" ;;
                            AWS_PROFILE)
                                AWS_PROFILE="$_value"
                                USE_AWS="1"
                                ;;
                            AWS_REGION)         AWS_REGION="$_value" ;;
                            VPN_PROTECTION)     VPN_PROTECTION="$_value" ;;
                            WORKSPACE)          SANDBOX_D="$_value" ;;
                            CACHE)              CACHE_D="$_value" ;;
                            DATA_DIR|DATA_D)    HOME_DATA_D="$_value" ;;
                            IMG_TAG)            IMG_TAG="$_value" ;;
                            DNS)                DNS_LIST="$_value $DNS_LIST" ;;
                            PORT|PORTS)
                                _add_port "$_value" || _pc_rc="${FAILURE}"
                                ;;
                            BUILD_HOOK|BUILD_HOOKS)
                                BUILD_HOOK_ARG="$(_resolve_hook_path "$_value")"
                                ;;
                            RUN_HOOK|RUN_HOOKS)
                                RUN_HOOK_ARG="$(_resolve_hook_path "$_value")"
                                ;;
                            CMD)                _add_proxy_cmd "$_value" ||\
                                                    _pc_rc="${FAILURE}" ;;
                        esac
                esac
            fi
        done < "$CONF_P"
    fi
    return "${_pc_rc}"
}

# Add the current user in the group given in argument, after confirmation.
# On success the script restarts itself through 'sg' to apply the group
# without a re-login, so it only returns on failure or refusal.
_add_user_in_group() {
    _grp="$1"
    _usr="$(id -un)"
    printf "Add user '%s' in the '%s' group? [Y/n]: " "${_usr}" "${_grp}"
    read -r _ans || _ans="n"
    case "${_ans}" in
        [Nn]*) return "$FAILURE" ;;
    esac
    if ! sudo usermod -aG "${_grp}" "${_usr}"; then
        print_error "Failed to add '${_usr}' in the '${_grp}' group."
        return "$FAILURE"
    fi
    # Restart only once, 'sg' would loop if it does not apply the group.
    if [ -z "${GLAIPNIR_SG}" ] && command -v sg > /dev/null 2>&1; then
        print_info "Restarting with the '${_grp}' group applied..."
        exec sg "${_grp}" -c "GLAIPNIR_SG=1 sh ${SCRIPT_P} ${CMD_LINE}"
    fi
    print_warning "Log out and log back in to apply the '${_grp}' group."
    return "$FAILURE"
}

_check_microvm() {
    _ret="$SUCCESS"
    if [ ! -x "/usr/bin/krun" ]; then
        print_warning "krun not found at /usr/bin/krun."
        print_warning "     -> Install it via your package manager."
        _ret="$FAILURE"
    fi

    # for microvm libkrun needs to be > 1.18.0, that includes this fix:
    # https://github.com/containers/libkrun/commit/757b080b4c5f5934f8e5320a38b401aaec116764
    _libname="$(readlink "$(find /usr/lib*/ -name "libkrun.so.1" 2>/dev/null)")"
    if [ -n "$_libname" ]; then
        _ver="$(printf "%s" "$_libname" | sed -E 's/.*\.so\.//')"
        print_debug "Found libkrun version: $_ver"
        if [ -n "$_ver" ] &&\
            printf '%s\n' "$_ver" |\
            awk -F . '{ printf("%d%03d%03d\n", $1,$2,$3); }' |\
            awk -v req="$(printf '%s\n' "${MIN_LIBKRUN_VER}" |\
            awk -F . '{ printf("%d%03d%03d\n", $1,$2,$3); }')" \
                '{ if ($1 < req) exit 0; else exit 1; }'; then
            print_warning "libkrun version is too old (found: $_ver, required: > ${MIN_LIBKRUN_VER})."
            print_warning "     -> Please update libkrun to a version > ${MIN_LIBKRUN_VER}."
            _ret="$FAILURE"
        fi
    else
        print_debug "libkrun version not found"
    fi

    if [ ! -c /dev/kvm ]; then
        print_warning "/dev/kvm not found — KVM is not available on this host."
        print_warning "     -> Enable it by loading the kvm_amd or kvm_intel"
        print_warning "        kernel module."
        _ret="$FAILURE"
    elif ! id -Gn | tr ' ' '\n' | grep -qx kvm; then
        # Refusing to be added just falls back to the container mode.
        print_warning "User \"$(id -un)\" is not in the kvm group."
        if ! _add_user_in_group "kvm"; then
            print_warning "     -> Run 'sudo usermod -aG kvm $(id -un)'"
            print_warning "        (then relogin)."
            _ret="$FAILURE"
        fi
    fi

    # Nested-virtualisation check — warn only, does not abort
    if [ -f /sys/module/kvm_intel/parameters/nested ]; then
        if [ "$(cat /sys/module/kvm_intel/parameters/nested)" != "Y" ]; then
            print_warning "Nested virtualization is not enabled on this host."
            print_warning "This may cause issues when running microVMs inside \
another VM."
        fi
    elif [ -f /sys/module/kvm_amd/parameters/nested ]; then
        if [ "$(cat /sys/module/kvm_amd/parameters/nested)" != "1" ]; then
            print_warning "Nested virtualization is not enabled on this host."
            print_warning "This may cause issues when running microVMs inside \
another VM."
        fi
    fi

    return "$_ret"
}

# Detect the default public-facing interface, excluding VPN/tunnel interfaces.
# Returns the first default-route interface not matching tun|wg|vpn|tap|ppp.
_detect_public_iface() {
    _ret="$SUCCESS"
    _iface=""
    _vpn_if="tun|wg|vpn|tap|ppp|openvpn|docker0|br-"

    if command -v ip > /dev/null 2>&1; then
        # The device follows "dev", a route without gateway has no "via"
        _iface="$(ip route show default \
            | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") {
                         print $(i + 1); next } }' \
            | grep -Ev "${_vpn_if}" \
            | head -1)"
    elif command -v route > /dev/null 2>&1; then
        _iface="$(route -n get default 2>/dev/null \
            | awk '/interface:/{print $2; exit}' \
            | grep -Ev "${_vpn_if}" \
            | head -1)"
    fi

    if [ -n "$_iface" ]; then
        printf "%s\n" "$_iface"
    else
        _ret="$FAILURE"
    fi

    return "$_ret"
}

###
# Execute podman, hide its output unless verbose mode is on
# ARGUMENTS:
#   @ - arguments given as they are to podman
# OUTPUTS:
#   fd 1, fd 2: podman output, only if VERBOSE is set
# RETURNS:
#   Return code of podman
###
_exec_podman() {
    if [ "${VERBOSE}" -eq 0 ]; then
        podman "$@" > /dev/null 2>&1
    else
        podman "$@"
    fi
}

###
# Check if podman image exists
# ARGUMENTS:
#   1 - img: Name or ID of the container to check
# RETURNS:
#   SUCCESS, FAILURE if image doesn't exists
###
_podman_img_exists() {
    _img="${1}"
    [ -n "${_img}" ] || return "${FAILURE}"
    podman image exists "${_img}"
}

# Get the repository of IMG_NAME
_podman_img_repo() {
    podman images "${IMG_NAME}" --format '{{.Repository}}'
}

###
# Get the unique IDs of the local image given in argument
# ARGUMENTS:
#   1 - img: Name of the image, without any tag
#   2 - tag: Tag to look for, all the tags when omitted
###
_podman_img_ids() {
    _img="${1}"
    _tag="${2:-*}"
    [ -n "${_img}" ] || return "${SUCCESS}"
    podman images \
        --format "{{.Repository}} {{.ID}}" \
        --filter "reference=${_img}:${_tag}" \
        --filter "dangling=false" |\
    while IFS=" " read -r _repo _id; do
        # Keep only the local repository, not a remote one sharing its name
        case "${_repo}" in
            "${_img}"|"localhost/${_img}") printf "%s\n" "${_id}" ;;
        esac
    done | sort -u
}

###
# Get the list of available images for the project
# ARGUMENTS:
#   1 - img: Image name prefix
###
_podman_list_img() {
    _pli_prefix="${1}"
    _list=""
    _list=$(
        podman images \
            --sort created \
            --format "{{.Repository}}:{{.Tag}}" \
            --filter "reference=${_pli_prefix}*"\
            --filter "dangling=false" |\
        while IFS= read -r line; do
            printf "%s" "$line "
        done
    )
    printf "%s" "$_list"
}

###
# Check if podman container exists
# ARGUMENTS:
#   1 - ctn: Name or ID of the container to check
# RETURNS:
#   SUCCESS, FAILURE if container doesn't exists
###
_podman_ctn_exists() {
    _ctn="${1}"
    [ -n "${_ctn}" ] || return "${FAILURE}"
    podman container exists "${_ctn}"
}

###
# Get the list of available containers
# ARGUMENTS:
#   1 - ctn: Name or ID of the container to check
###
_podman_list_ctn() {
    _plc_prefix="${1}"
    _list=""
    _list=$(
        podman ps -a \
            --format "{{.Names}}" \
            --filter "name=${_plc_prefix}*" |\
        while IFS= read -r line; do
            printf "%s" "$line "
        done
    )
    printf "%s" "$_list"
}

###
# Forced removing podman container
# ARGUMENTS:
#   1 - ctn: Name or ID of the container to remove
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if container removal fails
###
_podman_rm_ctn() {
    _ctn="$1"
    _ctn_rc="${SUCCESS}"
    [ -n "${_ctn}" ] || return "${FAILURE}"

    if _podman_ctn_exists "${_ctn}"; then
        if ! podman rm -f "${_ctn}" > /dev/null 2>&1; then
            print_error "Failed to remove ${_ctn}"
            _ctn_rc="${FAILURE}"
        fi
    fi

    return "${_ctn_rc}"
}

###
# Safely remove a container image by first stopping and removing any
# containers created from it.
# ARGUMENTS:
#   1 - img: Name or ID of the image to remove
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if container or image removal fails
###
_podman_rm_img() {
    _img="$1"
    _img_rc="${SUCCESS}"
    [ -n "${_img}" ] || return "${FAILURE}"

    _ctns=$(podman ps -a --filter "ancestor=${_img}" --format "{{.ID}}")
    if [ -n "$_ctns" ]; then
        for _ctn in $_ctns; do
            print_info "Removing container ${_ctn} using image ${_img}..."
            if ! _podman_rm_ctn "${_ctn}"; then _img_rc="$FAILURE"; fi
        done
    fi

    if [ "${_img_rc}" = "${SUCCESS}" ]; then
        print_info "Removing image ${_img}"
       if ! podman image rm "${_img}" > /dev/null 2>&1; then
            print_error "Failed to remove image ${_img}"
            _img_rc="${FAILURE}"
       fi
    fi

    return "${_img_rc}"
}

###
# Print a podman --volume option, quoted to be given to eval
# ARGUMENTS:
#   1 - src: host path
#   2 - dst: path in the container
#   3 - opts: mount options
# OUTPUTS:
#   fd 1: the option, with a leading space
###
_podman_volume_opt() {
    printf " --volume %s" "$(_safe_arg "$1:$2:$3")"
}

###
# Return the OCI architecture matching the running host ("amd64" or "arm64").
# OUTPUTS:
#   fd 1: normalized architecture name
###
_host_arch() {
    case "$(uname -m)" in
        arm64|aarch64) printf 'arm64' ;;
        x86_64|amd64)  printf 'amd64' ;;
        *)             uname -m ;;
    esac
}

###
# Print a path without duplicate nor trailing slashes.
# ARGUMENTS:
#   1 - path: path to normalize
# OUTPUTS:
#   fd 1: normalized path
# RETURNS:
#   SUCCESS, FAILURE if the path is relative, "/" or has a "." or ".." part
###
_normalize_path() {
    _np="$(printf '%s' "$1" | sed 's|//*|/|g;s|/$||')"
    case "${_np}/" in
        */./*|*/../*) return "${FAILURE}" ;;
    esac
    case "${_np}" in
        /*) printf "%s\n" "${_np}" ;;
        *)  return "${FAILURE}" ;;
    esac
}

###
# Verify that a path is set, not a file, and inside the allowed paths
# ARGUMENTS:
#   1 - path: Path to verify
#   2 - hidden: "1" to also refuse hidden directories of HOME (~/.ssh...)
# RETURNS:
#   SUCCESS, FAILURE if path is invalid or forbidden
###
_verify_allowed_path() {
    _vap_rc="${SUCCESS}"
    _vap_path="$(_real_path "$1")"

    if [ -z "$1" ]; then
        print_warning "Path is not set."
        _vap_rc="$FAILURE"
    else
        if [ -e "${_vap_path}" ] && [ ! -d "${_vap_path}" ]; then
            print_warning "Path '${_vap_path}' is not a directory."
            _vap_rc="${FAILURE}"
        else
            _vap_home="$(_real_path "${HOME}")"
            _allowed_paths="${_vap_home} /tmp /var/tmp /opt"
            _vap_rc="${FAILURE}"
            for _apath in ${_allowed_paths}; do
                _apath="$(_real_path "${_apath}")"
                case "${_vap_path}" in
                    "${_apath}"/*) _vap_rc="${SUCCESS}"; break ;;
                esac
            done
            if [ "${_vap_rc}" = "${FAILURE}" ]; then
                print_warning "Path '${_vap_path}' is not allowed."
            elif [ "${_vap_path}" = "${_vap_home}" ]; then
                print_warning "Path '${_vap_home}' is forbidden."
                _vap_rc="${FAILURE}"
            elif [ "${2:-0}" = "1" ]; then
                case "${_vap_path}" in
                    "${_vap_home}/."*|"${_vap_home}/"*"/."*)
                        print_warning "Path '${_vap_path}' is forbidden (hidden)."
                        _vap_rc="${FAILURE}" ;;
                esac
            fi
        fi
    fi
    return "${_vap_rc}"
}

###
# Verify that the directory exists and is a allowed paths to not share
# sensitives path
# ARGUMENTS:
#   1 - dir: Path to the dir to verify
#   2 - hidden: "1" to also refuse the hidden directories of HOME (~/.ssh...),
#       for the host directories shared with the container
# RETURNS:
#   SUCCESS, FAILURE if directory cannot be created or is not valid
###
_verify_mount_point_d() {
    _vmp_rc="$SUCCESS"
    _vmp_path="$(_real_path "$1")"

    if [ -z "$1" ]; then
        print_warning "Mount point is not set."
        _vmp_rc="${FAILURE}"
    elif ! _verify_allowed_path "$1" "${2:-0}"; then
        _vmp_rc="${FAILURE}"
    elif [ ! -e "${_vmp_path}" ]; then
        print_debug "Mount point '${_vmp_path}' not found. Creating it..."
        if ! mkdir -p "${_vmp_path}"; then
            print_warning "Failed to create it"
            _vmp_rc="$FAILURE"
        fi
    fi

    return "$_vmp_rc"
}

###
# Verify that workspace directory exists or can be created
# RETURNS:
#   SUCCESS, FAILURE if directory cannot be created or is not valid
###
_verify_workspace_d() {
    _ret="$SUCCESS"
    SANDBOX_D="$(_expand_home "${SANDBOX_D}")"
    SANDBOX_D="$(_real_path "${SANDBOX_D}")"
    _verify_mount_point_d "$SANDBOX_D" 1 || {
        _ret="$SUCCESS"
        # Default could be overriding.
        if [ "$SANDBOX_D_DEFAULT" = "$HOME" ]; then
            print_warning "Default sandbox workspace points to HOME. Consider"
            print_warning "the use of '--workspace' to choose the workspace"
            print_warning "volume to mount."
            SANDBOX_D="${CACHE_D}/workspace"
        else
            SANDBOX_D="$SANDBOX_D_DEFAULT"
        fi
        print_warning \
            "Falling back to default workspace: '$SANDBOX_D'."
        _verify_mount_point_d "${SANDBOX_D}" || _ret="${FAILURE}"
    }
    return "$_ret"
}

###
# Verify that cache directory exists or can be created
# RETURNS:
#   SUCCESS, FAILURE if directory cannot be created or is not valid
###
_verify_cache_d() {
    CACHE_D="$(_expand_home "${CACHE_D}")"
    CACHE_D="$(_real_path "${CACHE_D}")"
    _verify_mount_point_d "$CACHE_D" || {
        print_warning "Falling back to default cache: '$CACHE_D_DEFAULT'."
        CACHE_D="$CACHE_D_DEFAULT"
    }
}

###
# Verify that home data directory exists or can be created
# RETURNS:
#   SUCCESS, FAILURE if directory cannot be created or is not valid
###
_verify_home_data_dir() {
    HOME_DATA_D="$(_expand_home "${HOME_DATA_D}")"
    HOME_DATA_D="$(_real_path "${HOME_DATA_D}")"
    _verify_allowed_path "${HOME_DATA_D}" || {
        print_warning \
            "Falling back to default data dir: '${HOME_DATA_D_DEFAULT}'."
        HOME_DATA_D="${HOME_DATA_D_DEFAULT}"
    }
}

###
# Copy an agent's skel files from ${IMG_D}/agents/<agent> into a mount dir,
# preserving their parent directory layout.
# ARGUMENTS:
#   1 - agent: Name of the agent to copy
#   2 - dst: Destination directory to copy into.
# RETURNS:
#   SUCCESS, FAILURE if not copying
###
_copy_agent_files() {
    _src="${IMG_D}/agents/$1"
    _dst="$2"
    [ -d "$_src" ] || return "$SUCCESS"
    mkdir -p "$_dst"
    cp -RPn "$_src/." "$_dst/"
    return "$SUCCESS"
}

###
# Copy host files into a into a mount dir hold by glaipnir
# if the dst already exists but the src is newer, warn the user to reset the
# agent configuration in the debug log.
# ARGUMENTS:
#   1 - src: File or directory to copy from, in the host HOME
#   2 - dst: File or directory to copy to, in the glaipnir managed mount dir
# OUTPUTS:
#   fd 3: log messages
# RETURNS:
#   SUCCESS if copied, FAILURE otherwise
###
_copy_host_files() {
    _src="$1"
    _dst="$2"
    _chf_rc="${SUCCESS}"
    if [ ! -e "$_src" ]; then _chf_rc="$FAILURE"
    elif [ -e "${_dst}" ]; then
        _src_last_modified="$(stat -c %Y "${_src}" 2>/dev/null ||
            stat -f %m "${_src}" 2>/dev/null || :)"
        _dst_created="$(stat -c %W "${_dst}" 2>/dev/null ||
            stat -f %B "${_dst}" 2>/dev/null || :)"
        if [ -n "${_src_last_modified}" ] && [ -n "${_dst_created}" ] &&
           [ "${_dst_created}" != "0" ]; then
            if [ "${_src_last_modified}" -gt "${_dst_created}" ]; then
                print_debug "'${_src} is newer than '${_dst}', to update the"
                print_debug "sandbox configuration use '--reset-agent-config'"
                print_debug "option."
            fi
        fi
    else
        print_debug "Copying the host '$_src' into '$_dst'"
        if [ -d "$_src" ]; then
            mkdir -p "$_dst"
            cp -RPn "$_src/." "$_dst/" 2>/dev/null || _chf_rc="$FAILURE"
        else
            cp -n "$_src" "$_dst" 2>/dev/null || _chf_rc="$FAILURE"
        fi
        [ "$_chf_rc" = "$SUCCESS" ] ||
            print_warning "glaipnir did not copy some files of '$_src'."
    fi
    return "${_chf_rc}"
}

###
# Resolve the GCP project ID from environment variables or gcloud config.
# OUTPTUS:
#   fd 1: project ID if resolved
# RETURNS:
#   SUCCESS, FAILURE if no project ID could be resolved
###
_resolve_gcp_project() {
    _rgp_rc="${SUCCESS}"
    if [ -n "${CLI_GCLOUD_PROJECT:-}" ]; then
        printf '%s' "$CLI_GCLOUD_PROJECT"
    elif [ -n "${GCLOUD_PROJECT:-}" ]; then
        printf '%s' "$GCLOUD_PROJECT"
    elif [ -n "${GOOGLE_CLOUD_PROJECT:-}" ]; then
        printf '%s' "$GOOGLE_CLOUD_PROJECT"
    elif [ -n "${ANTHROPIC_VERTEX_PROJECT_ID:-}" ]; then
        printf '%s' "$ANTHROPIC_VERTEX_PROJECT_ID"
    else
        _rgp_rc="${FAILURE}"
        if command -v gcloud >/dev/null 2>&1; then
            _p="$(gcloud config get-value project 2>/dev/null)"
            if [ -n "$_p" ] && [ "$_p" != "(unset)" ]; then
                printf '%s' "$_p"
                _rgp_rc="${SUCCESS}"
            fi
        fi
    fi
    return "${_rgp_rc}"
}

###
# Resolve the GCP region from environment variables.
# OUTPTUS:
#   fd 1: region if resolved
# RETURNS:
#   SUCCESS, FAILURE if no region could be resolved
###
_resolve_gcp_region() {
    _rgr_rc="${SUCCESS}"
    if [ -n "${GCLOUD_REGION:-}" ]; then
        printf '%s' "$GCLOUD_REGION"
    elif [ -n "${VERTEX_LOCATION:-}" ]; then
        printf '%s' "$VERTEX_LOCATION"
    elif [ -n "${ANTHROPIC_VERTEX_LOCATION:-}" ]; then
        printf '%s' "$ANTHROPIC_VERTEX_LOCATION"
    elif [ -n "${GOOGLE_CLOUD_REGION:-}" ]; then
        printf '%s' "$GOOGLE_CLOUD_REGION"
    elif [ -n "${CLOUD_ML_REGION:-}" ]; then
        printf '%s' "${CLOUD_ML_REGION}"
    else
        _rgr_rc="${FAILURE}"
    fi
    return "${_rgr_rc}"
}

###
# Resolve the AWS profile from CLI, config, or environment variables.
# OUTPUTS:
#   fd 1: profile name (defaults to "default")
###
_resolve_aws_profile() {
    if [ -n "${CLI_AWS_PROFILE:-}" ]; then
        printf '%s' "$CLI_AWS_PROFILE"
    elif [ -n "${AWS_PROFILE:-}" ]; then
        printf '%s' "$AWS_PROFILE"
    else
        printf 'default'
    fi
}

###
# Resolve the AWS region from CLI, config, environment, or AWS config.
# OUTPUTS:
#   fd 1: region if resolved
# RETURNS:
#   SUCCESS, FAILURE if no region could be resolved
###
_resolve_aws_region() {
    _rar_rc="${SUCCESS}"
    if [ -n "${CLI_AWS_REGION:-}" ]; then
        printf '%s' "$CLI_AWS_REGION"
    elif [ -n "${AWS_REGION:-}" ]; then
        printf '%s' "$AWS_REGION"
    elif [ -n "${AWS_DEFAULT_REGION:-}" ]; then
        printf '%s' "$AWS_DEFAULT_REGION"
    else
        _rar_rc="${FAILURE}"
        _p="$(_resolve_aws_profile)"
        _cfg="${HOME}/.aws/config"
        if [ -f "$_cfg" ]; then
            _pat="^[[:space:]]*region[[:space:]]*=[[:space:]]*"
            _reg="$(sed -n \
                "/^[[:space:]]*\[profile ${_p}\]/,/^\[/ s/${_pat}//p" \
                "$_cfg" | head -n 1)"
            if [ -z "$_reg" ] && [ "$_p" = "default" ]; then
                _reg="$(sed -n \
                    "/^[[:space:]]*\[default\]/,/^\[/ s/${_pat}//p" \
                    "$_cfg" | head -n 1)"
            fi
            if [ -n "$_reg" ]; then
                printf '%s' "$_reg"
                _rar_rc="${SUCCESS}"
            fi
        fi
    fi
    return "${_rar_rc}"
}

###
# Warn if cloud env vars cannot be applied to an existing container.
# GLOBALS:
#   USE_GCLOUD, GCLOUD_*, USE_AWS, AWS_*
# OUTPUTS:
#   fd 3: Warning message
# RETURNS:
#   None
###
_warn_cloud_env_on_reuse() {
    if { [ "${USE_GCLOUD:-0}" = "1" ] ||
         [ -n "$GOOGLE_CLOUD_PROJECT$VERTEX_LOCATION" ]; }; then
        print_warning \
            "Vertex env vars are applied only when creating a new container."
        print_warning \
            "     -> Use 'clean ${AGENT}' then 'run ${AGENT}' to apply updates."
    fi

    if { [ "${USE_AWS:-0}" = "1" ] ||
         [ -n "$AWS_PROFILE$AWS_REGION" ]; }; then
        print_warning "AWS Bedrock env vars are applied only when creating a \
new container."
        print_warning \
            "     -> Use 'clean ${AGENT}' then 'run ${AGENT}' to apply updates."
    fi
}

###
# Remove the agents mount dir. The next bind fills it again from the host.
# RETURNS:
#   SUCCESS, FAILURE when glaipnir cannot remove the directory
###
_reset_agent_mounts() {
    [ -n "${CACHE_D}" ] || return "$FAILURE"
    _reset_d="${CACHE_D}/agents-mount"
    [ -d "$_reset_d" ] || return "$SUCCESS"
    print_info "Removing the agents configuration in '$_reset_d'..."
    rm -rf "$_reset_d" || {
        print_error "Failed to remove '$_reset_d'."
        return "$FAILURE"
    }
    return "$SUCCESS"
}

###
# Bind and fill agent mounts for the auth, config, skills..., if applicable
# OUTPUTS:
#   fd 3: log messages
# RETURNS:
#   SUCCESS if copied or already initialized, FAILURE otherwise
###
_bind_agent_mounts() {
    _mount_d="${CACHE_D}/agents-mount"
    _verify_mount_point_d "$_mount_d" || {
        print_error "${_mount_d} is not a valid mount point."
        return "${FAILURE}"
    }
    _home="/home/aiuser"
    _mounts=""
    _gemini_mounted=0
    _host_cfg_d="${XDG_CONFIG_HOME:-${HOME}/.config}"
    _host_data_d="${XDG_DATA_HOME:-${HOME}/.local/share}"

    # ~/.agents for all agents
    _copy_host_files "${HOME}/.agents" "${_mount_d}/.agents"
    mkdir -p "${_mount_d}/.agents" || return "$FAILURE"
    _mounts="$_mounts $(
        _podman_volume_opt "$_mount_d/.agents" "$_home/.agents" z
    )"

    # copilot
    case " $AGENT " in *" copilot "*)
        _copy_host_files "${_host_cfg_d}/gh" "${_mount_d}/.config/gh"
        mkdir -p "${_mount_d}/.config/gh" || return "${FAILURE}"
        _copy_host_files "${HOME}/.copilot" "${_mount_d}/.copilot"
        mkdir -p "${_mount_d}/.copilot" || return "${FAILURE}"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.config/gh" "$_home/.config/gh" z
        )"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.copilot" "$_home/.copilot" z
        )"
    ;; esac

    # gemini + antigravity share ~/.gemini/
    case " $AGENT " in *" gemini "*|*" antigravity "*)
        if [ "$_gemini_mounted" = "0" ]; then
            _copy_host_files "${HOME}/.gemini" "$_mount_d/.gemini"
            mkdir -p "$_mount_d/.gemini" || return "${FAILURE}"
            _mounts="$_mounts $(
                _podman_volume_opt "$_mount_d/.gemini" "$_home/.gemini" z
            )"
            _gemini_mounted=1
        fi
    ;; esac

    # claude
    case " $AGENT " in *" claude "*)
        _copy_host_files "${HOME}/.claude" "$_mount_d/.claude"
        mkdir -p "$_mount_d/.claude" || return "${FAILURE}"
        _copy_host_files "${HOME}/.claude.json" "$_mount_d/.claude.json"
        touch "$_mount_d/.claude.json" || return "${FAILURE}"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.claude" "$_home/.claude" z
        )"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.claude.json" "$_home/.claude.json" z
        )"
    ;; esac

    # opencode
    case " $AGENT " in *" opencode "*)
        _copy_host_files "${_host_cfg_d}/opencode" "$_mount_d/.config/opencode"
        mkdir -p "$_mount_d/.config/opencode" || return "${FAILURE}"
        _copy_host_files "$_host_data_d/opencode" \
            "$_mount_d/.local/share/opencode"
        mkdir -p "$_mount_d/.local/share/opencode" || return "${FAILURE}"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.config/opencode"\
                "$_home/.config/opencode" z
        )"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.local/share/opencode" \
                "$_home/.local/share/opencode" z
        )"
    ;; esac

    # pi
    case " $AGENT " in *" pi "*)
        _copy_host_files "${HOME}/.pi" "$_mount_d/.pi"
        mkdir -p "$_mount_d/.pi" || return "${FAILURE}"
        _mounts="$_mounts $(_podman_volume_opt "$_mount_d/.pi" "$_home/.pi" z)"
    ;; esac

    # hermes-agent
    case " $AGENT " in *" hermes-agent "*)
        _copy_host_files "${HOME}/.hermes" "$_mount_d/.hermes"
        mkdir -p "$_mount_d/.hermes" || return "${FAILURE}"
        _mounts="$_mounts $(
            _podman_volume_opt "$_mount_d/.hermes" "$_home/.hermes" z
        )"
    ;; esac

    # Seed each mounted config dir with the agent's skel files from the image.
    # Most agents map to ".<agent>", except antigravity (shares .gemini) and
    # hermes-agent (.hermes).
    for _agt in $AGENT; do
        case "$_agt" in
            antigravity)  _copy_agent_files "$_agt" "$_mount_d/.gemini" ;;
            hermes-agent) _copy_agent_files "$_agt" "$_mount_d/.hermes" ;;
            *)            _copy_agent_files "$_agt" "$_mount_d/.$_agt" ;;
        esac
    done

    # gcloud adc file
    if [ "${USE_GCLOUD:-0}" = "1" ]; then
        _host_adc="${_host_cfg_d}/gcloud/application_default_credentials.json"
        _home_adc="${_home}/.config/gcloud/application_default_credentials.json"
        [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] && \
            [ -f "$GOOGLE_APPLICATION_CREDENTIALS" ] && \
            _host_adc="$GOOGLE_APPLICATION_CREDENTIALS"

        if [ ! -f "$_host_adc" ]; then
            print_error "Google ADC file not found : $_host_adc"
            print_error "Run from your host :"
            print_error "  gcloud auth application-default login"
            return "$FAILURE"
        fi

        _mounts="${_mounts} $(
            _podman_volume_opt "${_host_adc}" "${_home_adc}" ro,z
        )"
    fi

    # AWS Bedrock authentication files
    if [ "${USE_AWS:-0}" = "1" ]; then
        _aws_mounted=0
        _host_aws_cfg="${HOME}/.aws/config"
        _home_aws_cfg="${_home}/.aws/config"
        _host_aws_cred="${HOME}/.aws/credentials"
        _home_aws_cred="${_home}/.aws/credentials"
        _host_aws_sso="${HOME}/.aws/sso/cache"
        _home_aws_sso="${_home}/.aws/sso/cache"

        if [ -f "$_host_aws_cfg" ]; then
            _mounts="${_mounts} $(
                _podman_volume_opt "${_host_aws_cfg}" "${_home_aws_cfg}" ro,z
            )"
            _aws_mounted=1
        fi
        if [ -f "$_host_aws_cred" ]; then
            _mounts="${_mounts} $(
                _podman_volume_opt "${_host_aws_cred}" "${_home_aws_cred}" ro,z
            )"
            _aws_mounted=1
        fi
        if [ -d "$_host_aws_sso" ]; then
            _mounts="${_mounts} $(
                _podman_volume_opt "${_host_aws_sso}" "${_home_aws_sso}" ro,z
            )"
            _aws_mounted=1
        fi

        if [ "$_aws_mounted" -eq 0 ]; then
            print_error "AWS configuration not found in ~/.aws"
            print_error "Run from your host :"
            print_error "  aws configure  OR  aws sso login"
            return "$FAILURE"
        fi
    fi

    printf '%s' "$_mounts"
}

###
# Bind read-only mounts requested through --ro-mount / RO_MOUNTS.
# Entries are 'src' or 'src:dst' defaults to
# /home/aiuser/<basename(src)>.;
# OUTPUTS:
#   fd 3: log messages
#   fd 1: list of --volume options to pass to podman, or empty if none
# RETURNS:
#   SUCCESS, FAILURE if a source is missing or destinations collide
###
_bind_ro_mounts() {
    [ -n "$RO_MOUNTS" ] || return "$SUCCESS"
    _brm_rc="$SUCCESS"
    _brm_mounts=""
    _brm_dsts="/home/${AI_USER_NAME} /tmp"
    _brm_list="${RO_MOUNTS}|"

    while [ -n "$_brm_list" ]; do
        _brm_entry="${_brm_list%%|*}"
        _brm_list="${_brm_list#*|}"
        _brm_src="$_brm_entry"
        _brm_dst=""
        if printf '%s' "$_brm_src" | grep -Eq ':(ro|rw|z|Z)(,(ro|rw|z|Z))*$'
        then
            _brm_src="${_brm_src%:*}"
        fi
        case "$_brm_src" in
            *:*)
                case "${_brm_src##*:}" in
                    /*)
                        _brm_dst="${_brm_src##*:}"
                        _brm_src="${_brm_src%:*}"
                        ;;
                esac
                ;;
        esac

        _brm_src="$(_real_path "$(_expand_home "$_brm_src")")"
        if [ -z "$_brm_dst" ]; then
            _brm_dst="/home/${AI_USER_NAME}/$(basename "$_brm_src")"
        elif _brm_norm="$(_normalize_path "$_brm_dst")"; then
            _brm_dst="$_brm_norm"
        else
            print_error "ro mount destination '$_brm_dst' is not valid."
            print_error "Use an absolute path without '.' nor '..' parts."
            _brm_rc="$FAILURE"
            continue
        fi

        case "${_brm_src}:${_brm_dst}" in
            *:*:*)
                print_error "ro mount '$_brm_entry' has a ':' in a path."
                print_error "A destination is an absolute path after the ':',"
                print_error "and ':' cannot be used in a path."
                _brm_rc="$FAILURE"
                continue
                ;;
        esac

        if [ ! -e "$_brm_src" ]; then
            print_warning "ro mount source '$_brm_src' does not exist."
            _brm_rc="$FAILURE"
            continue
        elif ! _verify_mount_point_d "$_brm_src" 1; then
            print_warning \
                "ro mount source '$_brm_src' is not a valid directory."
            _brm_rc="$FAILURE"
            continue
        fi
        case " $_brm_dsts " in
            *" $_brm_dst "*)
                print_error "ro mounts collide on destination '$_brm_dst'."
                print_error \
                    "Use 'src:dst' to give each mount a distinct destination."
                _brm_rc="$FAILURE"
                continue
                ;;
        esac
        _brm_dsts="$_brm_dsts $_brm_dst"
        _brm_mounts="$_brm_mounts $(
            _podman_volume_opt "$_brm_src" "$_brm_dst" ro,z
        )"
    done

    printf '%s' "$_brm_mounts"
    return "$_brm_rc"
}

###
# Stop the proxy listener if it is running, and clean up its temporary files.
# GLOBALS:
#   PROXY_PID: PID of the proxy listener process
#   PROXY_RUN_D: Temporary directory for the proxy listener
# OUTPUTS:
#   fd 3: log messages
###
_stop_proxy_listener() {
    if [ -n "$PROXY_PID" ] && kill -0 "$PROXY_PID" 2>/dev/null; then
        print_debug "Stopping host proxy listener (PID: $PROXY_PID)..."
        kill "$PROXY_PID" 2>/dev/null || true
        wait "$PROXY_PID" 2>/dev/null || true
        PROXY_PID=""
    fi
    [ -n "$PROXY_RUN_D" ] && rm -rf "$PROXY_RUN_D"
}

###
# Print the first destination used by two mounts of the podman arguments given
# ARGUMENTS:
#   @ - the arguments of podman, words of --volume and --tmpfs are checked
# OUTPUTS:
#   fd 1: the duplicated destination, nothing if there is none
###
_find_dup_mount() {
    _prev_arg=""
    for _arg in "$@"; do
        case "$_prev_arg" in
            --volume)
                _mnt_dst="${_arg%:*}"
                printf '%s\n' "${_mnt_dst##*:}"
                ;;
            --tmpfs)
                printf '%s\n' "${_arg%%:*}"
                ;;
        esac
        _prev_arg="$_arg"
    done | sed 's|//*|/|g;s|/$||' | sort | uniq -d | head -n 1
}

###
# Start proxy listener commands in the background, if any are defined.
# GLOBALS:
#   PROXY_CMDS: List of commands to run in the background
# OUTPUTS:
#   fd 3: log messages
# RETURNS:
#   SUCCESS, FAILURE if a command fails to start
###
_start_proxy_listener() {
    _spl_rc="${SUCCESS}"
    if ! command -v socat >/dev/null 2>&1; then
        print_warning "socat not found, proxy listener commands will not run."
        _spl_rc="${FAILURE}"
    elif [ -n "${PROXY_CMDS}" ]; then
        while true; do
            _rand=$(od -An -N2 -tu2 /dev/urandom | tr -d ' ')
            PROXY_PORT=$(( 1024 + _rand % 64512 ))
            case " $FORWARD_PORTS " in
                *" ${PROXY_PORT} "*) continue ;;
            esac
            if command -v ss >/dev/null 2>&1; then
                ss -lntu | grep -qw ":${PROXY_PORT}" || break
            elif command -v lsof >/dev/null 2>&1; then
                lsof -iTCP:"${PROXY_PORT}" -sTCP:LISTEN >/dev/null 2>&1 || break
            else
                break
            fi
        done
        print_debug "Selected random proxy port: ${PROXY_PORT}"

        if command -v openssl >/dev/null 2>&1; then
            PROXY_TOKEN="$(openssl rand -hex 16)"
        else
            PROXY_TOKEN="$(head -c 16 /dev/urandom | xxd -p)"
        fi

        PROXY_RUN_D="${CACHE_D}/run/${CTN_NAME}"
        [ -d "${PROXY_RUN_D}" ] && rm -rf "${PROXY_RUN_D}"
        mkdir -p "${PROXY_RUN_D}/bin"
        chmod 700 "${PROXY_RUN_D}"
        chmod 755 "${PROXY_RUN_D}/bin"

        _allow_list_f="${PROXY_RUN_D}/allowed_commands.list"
        touch "${_allow_list_f}"
        chmod 600 "${_allow_list_f}"
        {
            printf "git rev-parse\n"
            printf "git describe\n"
        } > "${_allow_list_f}"

        for _cmd in ${PROXY_CMDS}; do
            _cmd="$(printf "%s" "${_cmd}" | tr "+" " ")"
            printf "%s\n" "${_cmd}" >> "${_allow_list_f}"

            _bin="$(printf "%s" "${_cmd}" | cut -d ' ' -f 1)"
            _proxy_bin_f="${PROXY_RUN_D}/bin/${_bin}"
            if [ ! -f "${_proxy_bin_f}" ]; then
                cp "${PROXY_BIN_P}" "${_proxy_bin_f}"
                chmod 755 "${_proxy_bin_f}"
            fi
        done

        export GLAIPNIR_PROXY_TOKEN="${PROXY_TOKEN}"
        export GLAIPNIR_HOST_WORKSPACE="${SANDBOX_D}"
        export GLAIPNIR_PROXY_ALLOWLIST="${_allow_list_f}"

        print_info "Starting host proxy listener on 127.0.0.1:${PROXY_PORT}..."
        socat -d0 "TCP-LISTEN:${PROXY_PORT},bind=127.0.0.1,reuseaddr,fork" \
            "EXEC:${PROXY_WRAPPER_P}" 2>"${PROXY_RUN_D}/socat.log" &
        PROXY_PID=$!
        trap '_stop_proxy_listener' EXIT INT TERM HUP
    fi
    return "${_spl_rc}"
}

# ================
# Action functions
# ----------------

# Print usage information
usage() {
    _str="Usage: ${PRJ_ID} [-q|-v|-h] <actions> <agent> [options]
  -q, --quiet   Suppress all output except errors
  -v, --verbose Enable verbose output
  -vv           Enable verbose and debug podman outputs
  --version     Show version information and exit
  -h, --help    Show this help message and exit

Actions:
  run           Run the sandbox with the specified agent
  build         Build the container image for the specified agent
                By default it bases from the registry: ${DEFAULT_IMG_REPO}
  clean         Remove generated container for the specified agent
  clean-cache   Remove glaipnir cache
  clean-data    Remove glaipnir saved data directory
  save-data     Archive agent config cache to XDG_DATA_HOME
  restore-data  Restore last data archive from XDG_DATA_HOME to cache
  status        Show the current status, built images, running containers...

Agents:
  (trusted)     ${TRUSTED_AGENTS}
  (untrusted)   ${UNTRUSTED_AGENTS}
                if no agent is specified, all trusted agents will be built
                (only for build action)

Options:
  --no-microvm Run the sandbox without microVM isolation (not recommended)
  --cache      Defined path for caching agent's data
  --conf       Defined conf file path for building the image. See Notes.
  --build-hook Defined hook(s) path for building the image. See Notes.
  --run-hook   Defined hook(s) path for running the image. See Notes.
  --dns        Defined DNS to use when using microvm. Can be set multiple times,
               default are 1.1.1.1 and 8.8.8.8
  --workspace, -w <dir>
               For 'run' action, Specify a custom workspace directory
               (default: ${SANDBOX_D_DEFAULT}) to mount in the sandbox at
               /home/aiuser/workspace.
  --ro-mount <src>[:<dst>]
               For 'run' action, bind-mount a host path read-only into the
               sandbox. Can be set multiple times. Defaults 'dst' to
               /home/aiuser/<basename(src)> when omitted. 'dst' is an absolute
               path, and '|' cannot be used in a path.
  --port <port>
               For 'run' action, forward a host TCP port to localhost inside
               the sandbox (e.g. for a local MCP server). Can be set multiple
               times.
  --no-vpn-protection
               For 'run' action, disable the microVM protection against VPN
               leaks. This is not recommended.
  --full       Build fully the container image instead of refering to the one
               from registry ${DEFAULT_IMG_REPO}
  --all, -a    For 'clean' and 'status' actions, apply to all containers and
               images
  --image      For 'clean' action, Remove built images of an agent
  --reset-agent-config
               For 'run' action, remove the agents configuration cached in
               ${CACHE_D_DEFAULT}/agents-mount before the start. glaipnir
               fills it again from the configuration of your host HOME.
  --data-dir <dir>
               Specify custom directory for saved data archives
               (default: ${HOME_DATA_D_DEFAULT})
  --force      Force overwriting existing cache data on restore
  --gcloud     Use gcloud authentication for Vertex AI. If not set, glaipnir
               will try to resolve it from the environment or gcloud config.
  --no-gcloud  Bypass gcloud authentication, even if set in the configuration
               file (forces USE_GCLOUD=0).
  --gcloud-project <project_id>
               Specify the GCP project ID to use for Vertex AI. If not set,
               glaipnir will try to resolve it from the environment or gcloud
               config.
  --aws        Use AWS Bedrock authentication. If not set, glaipnir
               will try to resolve it from the environment or AWS config.
  --no-aws     Bypass AWS authentication, even if set in the configuration
               file (forces USE_AWS=0).
  --aws-profile <profile>
               Specify the AWS profile to use for Bedrock (default: default).
  --aws-region <region>
               Specify the AWS region to use for Bedrock.

Notes:
  - The sandbox is designed to run in a secure, isolated environment.
  - On each 'run', glaipnir copies the agents configuration of your host HOME
    (~/.claude, ~/.gemini, ~/.config/gh...) into the sandbox one. A user
    already authenticated keeps the credentials and the history. glaipnir only
    reads your host, and it never overwrites a file of the sandbox.
  - Untrusted agents may not comply with best practices and could pose security
    risks.
  - To enable microVM isolation, ensure that KVM is available and the user is in
    the kvm group.
  - To configure the sandbox, you can
    1. create a configuration file at ${CONF_P} with the following format:
    AGENT=<agent_name>
    USE_MICROVM=1
    WORKSPACE=<workspace_directory>
    IMG_TAG=<image_tag>
    PACKAGES=(
        <package1>
        <package2>
        ...
    )
    READONLY_MOUNTS=(
        <src1>
        <src2>:<dst2>
        ...
    )
    2. Create hooks to customize the image build. Gives the path to a script or
       to a folder containing '[0-9][0-9]-xxx.sh' scripts. Will be run as root.
    3. Create hooks to customize the container. Gives the path to a script or
       to a folder containing '[0-9][0-9]-xxx.sh' scripts. Will be run as
       userai.
"
    printf "%s\n" "$_str"
}

# Print version information
print_version() {
    printf "%s\n" "$IMG_TAG"
}

# callback for build action
build() {
    _b_rc="$SUCCESS"

    # Check scripts before continuing
    # TODO: Get the hooks from vendordir `/usr/etc/${PRJ_ID}/*`
    # TODO: Get the hooks from admin config `/etc/${PRJ_ID}/*`
    if [ -n "${BUILD_HOOK_ARG}" ]; then
        if [ ! -e "${BUILD_HOOK_ARG}" ]; then
            print_error "Build hook not found: ${BUILD_HOOK_ARG}"
            return "$FAILURE"
        fi
        _build_hook="$(_parse_hooks_f "${BUILD_HOOK_ARG}")"
    fi
    for _h in $_build_hook; do
        if ! _check_scripts "$_h"; then
            print_warning "malformated hook script: $_h"
            _b_rc="$FAILURE"
        fi
    done
    [ "${_b_rc}" = "$FAILURE" ] && return "${_b_rc}"

    # Populate the build dir
    _build_d="${CACHE_D}/build"
    [ -d "${_build_d}" ] && rm -rf "${_build_d}"
    mkdir -p "${_build_d}"
    cp -R "${IMG_D}/." "${_build_d}/"

    # Copy user hooks into the build context
    [ -n "$_build_hook" ] && {
        print_debug "Copying build hook(s): $_build_hook"
        for _h in $_build_hook; do
            cp "$_h" "${_build_d}/hooks/build/"
        done
    }

    _container_f="${_build_d}/Containerfile"
    _arch="$(_host_arch)"
    if [ $BUILD_FULL -eq 1 ] || [ "$_arch" != "amd64" ]; then
        _target_stage="from-scratch"
    else
        _agent_count="$(printf "%s\n" "${AGENT}" | wc -w)"
        if [ "$_agent_count" -eq 1 ]; then
            _target_stage="${DEFAULT_IMG_REPO}/${SANDBOX_ID}-${AGENT}:latest"
        else
            _target_stage="${DEFAULT_IMG_REPO}/${SANDBOX_ID}-base:latest"
        fi
    fi
    print_info "Building container image ${IMG_NAME}:${IMG_TAG} ..."
    # Store every image previously built, whatever its version tag
    _prev_img_ids="$(_podman_img_ids "${IMG_NAME}")"
    set --
    [ ${DEBUG} -eq 1 ] && set -- --log-level=debug
    set -- "$@" build --no-cache --rm \
        --pull=always \
        --platform "linux/${_arch}" \
        --build-arg "TARGET_STAGE=${_target_stage}" \
        --build-arg "BUILD_AGENTS=${AGENT}" \
        --build-arg "IMG_TAG=${IMG_TAG}" \
        --build-arg "PKGS=${PKGS}" \
        --build-arg "REPOS=${REPOS}" \
        --tag "${IMG_NAME}:${IMG_TAG}" \
        --tag "${IMG_NAME}:latest" \
        --file "${_container_f}" \
        "${_build_d}"
    print_debug "podman $*"
    if ! _exec_podman "$@"; then
        print_error "Image build failed."
        _b_rc="$FAILURE"
    else
        print_info "Image built successfully."
        _new_img_id="$(_podman_img_ids "${IMG_NAME}" "${IMG_TAG}")"
        for _prev_img_id in ${_prev_img_ids}; do
            [ "${_prev_img_id}" = "${_new_img_id}" ] && continue
            _podman_rm_img "${_prev_img_id}" || true
        done
    fi

    # clean up temporary hook files from build context
    [ -d "${_build_d}" ] && rm -rf "${_build_d}"
    return "$_b_rc"
}

# callback for run action
run() {
    _r_rc="$SUCCESS"

    _podman_cmd="podman"
    [ ${DEBUG} -eq 1 ] && _podman_cmd="podman --log-level=debug"

    [ "$(uname -s)" = "Darwin" ] && _macos_adjust_microvm
    if [ "$USE_MICROVM" -eq 1 ]; then
        if ! _check_microvm; then
            print_warning "MicroVM isolation is not available."
            print_warning "    -> Running without it for agent '${AGENT}' \
(not recommended)..."
            USE_MICROVM=0
        else
            print_info "Running sandbox with microVM isolation for agent \
'${AGENT}'..."
        fi
    else
        print_warning "Running sandbox without microVM isolation for agent \
'${AGENT}' (not recommended)..."
    fi

    if [ "$USE_MICROVM" = "1" ]; then
        TOOLS_NEEDED="$TOOLS_NEEDED krun"
        CTN_NAME="${CTN_NAME}-microvm"
    else
        # passt/pasta and ip run inside the Podman Machine's Linux VM on
        # macOS, not on the host, so only check for them on Linux.
        if [ "$(uname -s)" != "Darwin" ]; then
            TOOLS_NEEDED="$TOOLS_NEEDED passt ip"
        fi
    fi

    if ! _check_tools_needed; then
        print_error "Required tools for the selected isolation are missing."
        print_error "Please install them and try again."
        return "$FAILURE"
    fi

    _ctn_state=""
    if _podman_ctn_exists "$CTN_NAME"; then
        _ctn_state=$(podman inspect "$CTN_NAME" --format '{{.State.Status}}')
    fi
    if [ "${RESET_AGENT_CONF}" -eq 1 ]; then
        if [ "$_ctn_state" = "running" ]; then
            print_warning "Container '$CTN_NAME' runs, glaipnir cannot reset"
            print_warning "    -> its agents configuration. Exit it, then"
            print_warning "    -> try again."
        else
            _reset_agent_mounts || return "$FAILURE"
        fi
    fi

    # Resume a stopped container or attach to a running one
    if [ -n "$_ctn_state" ]; then
        case "$_ctn_state" in
            running|stopping) {
                _runtime=$(
                    podman inspect "$CTN_NAME" --format '{{.OCIRuntime}}'
                )
                if [ -n "$_runtime" ] && [ "$_runtime" = "krun" ]; then
                    _base_name="$CTN_NAME"
                    _nbr="$(podman ps -a --format '{{.Names}}' |\
                            grep -c "^${_base_name}")"
                    CTN_NAME="${_base_name}-${_nbr}"
                    while _podman_ctn_exists "$CTN_NAME"; do
                        _nbr=$(( _nbr + 1 ))
                        CTN_NAME="${_base_name}-${_nbr}"
                    done
                    print_info "A container already exists in '$_ctn_state' \
state with '$_runtime'."
                    print_info "Creating a new one with suffix $CTN_NAME."
                elif [ "$_ctn_state" = "running" ]; then
                    _warn_cloud_env_on_reuse
                    print_info "Attaching to running container..."
                    if ! ${_podman_cmd} exec -it "$CTN_NAME" bash; then
                        _r_rc="$FAILURE"
                    fi
                    [ "$(uname -s)" = "Darwin" ] \
                        && [ "${VPN_PROTECTION}" = "1" ] \
                        && _macos_run_teardown
                    return "$_r_rc"
                else
                    print_error \
                        "Container '$CTN_NAME' is in state '${_ctn_state}'"
                    print_error "    -> Cannot attach or resume."
                    print_error "    -> Please use 'clean' before 'run'."
                    return "$FAILURE"
                fi
            };;
            initialized|created|configured|exited) {
                _warn_cloud_env_on_reuse
                print_info "Starting container from '${_ctn_state}'..."
                if ! ${_podman_cmd} start -ai "$CTN_NAME"; then
                    _r_rc="$FAILURE"
                fi
                [ "$(uname -s)" = "Darwin" ] \
                    && [ "${VPN_PROTECTION}" = 1 ] \
                    && _macos_run_teardown
                return "$_r_rc"
            };;
            *)       {
                print_error \
                    "Container '$CTN_NAME' is in state '${_ctn_state}'"
                print_error "    -> Cannot attach or resume."
                print_error "    -> Please use 'clean' before 'run'."
                return "$FAILURE"
            };;
        esac
    fi

    _agent_mounts="$(_bind_agent_mounts)" || return "$FAILURE"
    _ro_mounts="$(_bind_ro_mounts)" || return "$FAILURE"

    if [ -n "${PROXY_CMDS}" ]; then
        print_debug "Starting proxy listener for commands: ${PROXY_CMDS}"
        _start_proxy_listener || return "$FAILURE"
    fi

    _pasta_opts=""
    if [ "${VPN_PROTECTION}" = "0" ]; then
        print_warning "VPN leak protection is disabled."
        print_warning "    -> The sandbox will have unrestricted egress."
    elif [ "$(uname -s)" = "Darwin" ]; then
        # On macOS, pasta:outbound_addr cannot bind at the host
        # level because containers run inside Podman Machine (Linux
        # VM) and all traffic is proxied through gvproxy on the macOS
        # host. VM-layer nftables enforcement is handled by
        # macos-vpn-enforcer.sh (started above via launchctl).
        if ! _macos_run_setup; then
            return "$FAILURE"
        fi
    else
        _iface="$(_detect_public_iface)" || true
        if [ -z "$_iface" ]; then
            print_error "Could not detect a non-VPN interface."
            print_error "    -> Aborting to avoid unrestricted egress."
            return "$FAILURE"
        else
            print_info "Binding outbound to interface: ${_iface}"
            _pasta_opts="--outbound-if4,${_iface}"

        fi
    fi

    if [ -n "${PROXY_PORT}" ]; then
        _pasta_opts="${_pasta_opts:+${_pasta_opts},}-T,${PROXY_PORT}"
    fi

    if [ -n "${FORWARD_PORTS}" ]; then
        print_info "Forwarding host TCP port(s): ${FORWARD_PORTS}"
        for _port in ${FORWARD_PORTS}; do
            _pasta_opts="${_pasta_opts:+${_pasta_opts},}-T,${_port}"
        done
    fi

    _network_arg=""
    if [ -n "${_pasta_opts}" ]; then
        _network_arg="--network $(_safe_arg "pasta:${_pasta_opts}")"
    else
        _network_arg="--network pasta"
    fi

    _dns_args=""
    [ "$DNS_LIST" = "" ] && DNS_LIST="1.1.1.1 8.8.8.8"
    for _dns in $DNS_LIST; do
        _dns_args="$_dns_args --dns $(_safe_arg "$_dns")"
    done

    _verify_workspace_d || return "$FAILURE"

    # Check if image is built locally
    _default_repo="${DEFAULT_IMG_REPO}/${IMG_NAME}"
    if ! _podman_img_exists "${IMG_NAME}" ||\
       [ "$(_podman_img_repo)" = "${_default_repo}" ]; then
        if [ "$(_host_arch)" != "amd64" ]; then
            print_info "Prebuilt registry image is amd64-only; building \
native $(_host_arch) image..."
            if ! build; then
                print_error "Failed to build image ${IMG_NAME}"
                return "${FAILURE}"
            fi
        else
            print_info "Pulling image: ${_default_repo}..."
            if ! podman pull -q "${_default_repo}" > /dev/null 2>&1; then
                print_warning "No Image built and cannot pull ${_default_repo}"
                if ! build; then
                    print_error "Failed to build image ${IMG_NAME}"
                    return "${FAILURE}"
                fi
            fi
        fi
    fi

    # Setup run hooks
    # TODO: Get the hooks from vendordir `/usr/etc/${PRJ_ID}/*`
    # TODO: Get the hooks from admin config `/etc/${PRJ_ID}/*`
    _hooks_mount_d="${CACHE_D}/run-hooks"
    [ -d "${_hooks_mount_d}" ] && rm -r "${_hooks_mount_d}"
    mkdir -p "${_hooks_mount_d}"
    if [ -n "${RUN_HOOK_ARG}" ]; then
        if [ ! -e "${RUN_HOOK_ARG}" ]; then
            print_error "Run hook not found: ${RUN_HOOK_ARG}"
            return "$FAILURE"
        fi
        _run_hook="$(_parse_hooks_f "${RUN_HOOK_ARG}")"
    fi
    for _h in $_run_hook; do
        if ! _check_scripts "$_h"; then
            print_warning "malformated hook script: $_h"
            _r_rc="$FAILURE"
        fi
    done
    [ "${_r_rc}" = "$FAILURE" ] && return "$_r_rc"
    [ -n "$_run_hook" ] && {
        print_debug "Copying run hook(s): $_run_hook"
        for _h in $_run_hook; do
            cp "$_h" "${_hooks_mount_d}/"
        done
    }

    # Determine the destination workspace path in sandbox
    _home_d="$(_real_path "${HOME}")"
    case "${SANDBOX_D}" in
        "${_home_d}"/*)
            _ai_workspace_d="${SANDBOX_D#"${_home_d}"/}"
            AI_USER_WORKSPACE="/home/${AI_USER_NAME}/${_ai_workspace_d}"
            ;;
    esac

    set --
    [ "$USE_MICROVM" = "1" ] && set -- --runtime krun --rm
    set -- "$@" \
        --name "$CTN_NAME" \
        --volume "${_hooks_mount_d}:/usr/local/bin/${SANDBOX_ID}-run-hooks/:z" \
        --volume "${SANDBOX_D}:${AI_USER_WORKSPACE}:z" \
        --tmpfs "/tmp:rw,nosuid,nodev,noexec,size=1g" \
        --cap-drop ALL \
        --security-opt no-new-privileges \
        --userns "keep-id:uid=${AI_USER_UID},gid=${AI_USER_GID}" \
        --hostname ai-sandbox \
        --pids-limit 1024 \
        --env "AI_USER=${AI_USER_NAME}" \
        --env "AI_UID=${AI_USER_UID}" \
        --env "AI_GID=${AI_USER_GID}" \
        --env "AI_WORKSPACE=${AI_USER_WORKSPACE}" \
        --env "AI_SANDBOX_VERSION=${IMG_TAG}"

    # opencode unpacks its OpenTUI native library into the Bun temporary
    # directory and loads it with dlopen(), which needs an executable
    # mapping: /tmp stays noexec, so point Bun at a dedicated tmpfs.
    # Upstream: https://github.com/sst/opencode/issues/5175
    case " $AGENT " in *" opencode "*)
        set -- "$@" \
            --tmpfs "/run/agent-tmp:rw,nosuid,nodev,mode=1777,size=512m" \
            --env "BUN_TMPDIR=/run/agent-tmp"
    ;; esac

    # Forward cloud/relay settings needed by Vertex-backed sessions.
    if [ "${USE_GCLOUD:-0}" = "1" ]; then
        _detected_project="$(_resolve_gcp_project)" || {
            printf "Google Cloud Project ID needed for Vertex AI: " >&2
            read -r _detected_project || true
        }
        if [ -z "${_detected_project}" ]; then
            print_error "No Google Cloud Project ID for Vertex AI."
            return "$FAILURE"
        fi
        _detected_region="$(_resolve_gcp_region)" || {
            printf "Google Cloud Region needed for Vertex AI: " >&2
            read -r _detected_region || true
        }
        if [ -z "${_detected_region}" ]; then
            print_error "No Google Cloud Region for Vertex AI."
            return "$FAILURE"
        fi

        set -- "$@" \
            --env "GOOGLE_CLOUD_PROJECT=${_detected_project}" \
            --env "ANTHROPIC_VERTEX_PROJECT_ID=${_detected_project}" \
            --env "CLOUDSDK_CORE_PROJECT=${_detected_project}" \
            --env "CLAUDE_CODE_USE_VERTEX=1" \
            --env "CLOUD_ML_REGION=${_detected_region}" \
            --env "VERTEX_LOCATION=${_detected_region}"
    fi

    # Forward cloud/relay settings needed by Bedrock-backed sessions.
    if [ "${USE_AWS:-0}" = "1" ]; then
        _detected_profile="$(_resolve_aws_profile)"
        _detected_region="$(_resolve_aws_region)" || {
            printf "AWS Region needed for Bedrock: " >&2
            read -r _detected_region || true
        }
        if [ -z "${_detected_region}" ]; then
            print_error "No AWS Region for Bedrock."
            return "$FAILURE"
        fi

        set -- "$@" \
            --env "AWS_PROFILE=${_detected_profile}" \
            --env "AWS_REGION=${_detected_region}" \
            --env "AWS_DEFAULT_REGION=${_detected_region}"

        case " $AGENT " in *" claude "*)
            set -- "$@" --env "CLAUDE_CODE_USE_BEDROCK=1"
        ;; esac
    fi

    if [ "$USE_MICROVM" = "1" ]; then
        # Available on crun > 1.27, below /.krun_config.json in the image is
        # required
        set -- "$@" --annotation krun.ram_mib=8192 --annotation krun.cpus=4
    fi

    if [ -n "${PROXY_CMDS}" ]; then
        for _bin_p in "${PROXY_RUN_D}"/bin/*; do
            _bin="$(basename "$_bin_p")"
            set -- "$@" --volume "${_bin_p}:/usr/local/bin/${_bin}:ro,z"
        done
         set -- "$@" \
            --env "GLAIPNIR_PROXY_PORT=${PROXY_PORT}" \
            --env "GLAIPNIR_PROXY_TOKEN=${PROXY_TOKEN}" \
            --env "GLAIPNIR_PROXY_HOST=127.0.0.1"
    fi

    # Every argument is quoted, so that eval keeps the paths and the values with
    # spaces or special characters as they are.
    _args=""
    for _arg in "$@"; do
        _args="$_args $(_safe_arg "$_arg")"
    done

    # podman refuses two mounts on the same destination, tell it before. The
    # arguments of the mounts are given back to eval to be read as words.
    eval "set -- ${_agent_mounts} ${_ro_mounts} ${_args}"
    _mnt_dup="$(_find_dup_mount "$@")"
    if [ -n "$_mnt_dup" ]; then
        print_error "Two mounts use the destination '${_mnt_dup}'."
        print_error "    -> Use another destination for one of them."
        return "$FAILURE"
    fi

    print_info "Starting isolated container..."
    _cmd="${_podman_cmd} run -it ${_agent_mounts} ${_ro_mounts}"
    _cmd="${_cmd} ${_network_arg} ${_dns_args}${_args} ${IMG_NAME}:latest"
    print_debug "$_cmd"
    if ! eval "$_cmd"; then
        print_error "Failed to start container ${CTN_NAME}."
        _r_rc="$FAILURE"
    fi
    [ "$(uname -s)" = "Darwin" ] \
        && [ "${VPN_PROTECTION}" -eq 1 ] \
        && _macos_run_teardown

    [ -n "${PROXY_CMDS}" ] && _stop_proxy_listener

    return "$_r_rc"
}

# callback for clean action
clean() {
    _ret="$SUCCESS"
    if [ "$(uname -s)" != "Darwin" ] && [ "$USE_MICROVM" = 1 ]; then
        CTN_NAME="${CTN_NAME}-microvm"
    fi

    # Clean staging build cache
    [ -d "${CACHE_D}/build" ] && rm -rf "${CACHE_D}/build"

    # Clean container(s)
    if [ $ALL -eq 1 ]; then
        _containers=$(_podman_list_ctn "${SANDBOX_ID}")
        for _ctn in ${_containers}; do
            if _podman_rm_ctn "$_ctn"; then
                print_info "Container ${_ctn} removed."
            else
                print_error "Failed to remove container '$_ctn'."
                _ret="$FAILURE"
            fi
        done
    else
        _ctns="$(podman ps -a --format '{{.Names}}' |\
            grep -E "^${CTN_NAME}(-[0-9]+)?$")"
        if [ -n "$_ctns" ]; then
            for _ctn in $_ctns; do
                print_info "Stopping and removing container '$_ctn'..."
                if _podman_rm_ctn "$_ctn"; then
                    print_info "Container removed."
                else
                    print_error "Failed to remove container '$_ctn'."
                    _ret="$FAILURE"
                fi
            done
        fi
    fi

    if [ $ALL -eq 1 ]; then
        # Keep care of old volumes
        # ---
        _volumes=$(
            podman volume ls --format "{{.Name}}" --filter "name=${SANDBOX_ID}*"
        )
        for _vol in ${_volumes}; do
            if ! podman volume rm -f "${_vol}" > /dev/null 2>&1; then
                print_error "Failed to remove volume '${_vol}'."
                _ret="$FAILURE"
            fi
        done
        # ---
        if [ "$(uname -s)" = "Darwin" ]; then
            print_info "Removing macOS VPN enforcer artifacts..."
            if ! _macos_remove_enforcer; then
                print_error "Failed to remove VPN enforcer artifacts."
                _ret="$FAILURE"
            fi
        fi
    fi

    # Clean images, if all has been given all images will be removed. If an
    # agent has been specified, the listing will show only related agent image.
    if [ ${CLEAN_IMG} -eq 1 ] || [ ${ALL} -eq 1 ]; then
        _images=$(_podman_list_img "${SANDBOX_ID}")
        # Protect from "all" not given, IMG_NAME whould list all.
        if [ ${ALL} -eq 0 ]; then
            _images=$(echo "${_images}" | tr ' ' '\n' | grep "${IMG_NAME}:")
        fi
        for _img in ${_images}; do
            _podman_rm_img "${_img}" || _ret="${FAILURE}"
        done
        if [ "${_ret}" = "${SUCCESS}" ]; then
            if [ ${ALL} -eq 1 ]; then
                print_info "All images related to ${SANDBOX_ID} have been removed."
            else
                print_info "All images related to ${IMG_NAME} have been removed."
            fi
        fi
    fi
    return "${_ret}"
}

###
# clean_cache action callback - Removes the cache directory
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if container doesn't exists
###
clean_cache() {
    _cc_rc="${SUCCESS}"
    print_info "Removing cache dir ${CACHE_D}..."
    rm -rf "${CACHE_D}" || {
        print_error "Failed to clean cache dir."
        _cc_rc="${FAILURE}"
    }

    [ "${_cc_rc}" != "${SUCCESS}" ] || {
        print_info "podman volumes and Cache has been cleaned."
    }
    return "${_cc_rc}"
}

###
# clean_data action callback - Removes the data directory
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if removing data dir fails
###
clean_data() {
    _cd_rc="${SUCCESS}"
    _verify_home_data_dir
    print_info "Removing data dir ${HOME_DATA_D}..."
    rm -rf "${HOME_DATA_D}" || {
        print_error "Failed to clean data dir."
        _cd_rc="${FAILURE}"
    }

    [ "${_cd_rc}" != "${SUCCESS}" ] || {
        print_info "Data directory has been cleaned."
    }
    return "${_cd_rc}"
}

###
# save_data action callback - Archives agents-mount cache to data dir
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if saving fails
###
save_data() {
    _sd_rc="${SUCCESS}"
    _src_d="${CACHE_D}/agents-mount"
    if [ ! -d "${_src_d}" ]; then
        print_error "No agents configuration found in '${_src_d}' to save."
        return "${FAILURE}"
    fi

    _verify_home_data_dir
    if [ ! -d "${HOME_DATA_D}" ]; then
        mkdir -p "${HOME_DATA_D}" || {
            print_error "Failed to create data directory '${HOME_DATA_D}'."
            return "${FAILURE}"
        }
    fi

    _archive_name="${PRJ_ID}-data-$(date +%Y%m%d_%H%M%S).tar.gz"
    _archive_path="${HOME_DATA_D}/${_archive_name}"

    if [ -f "${_archive_path}" ]; then
        print_warning "Archive '${_archive_path}' already exists."
        return "${FAILURE}"
    fi

    print_info "Saving data from '${_src_d}' to '${_archive_path}'..."
    if tar -czf "${_archive_path}" -C "${CACHE_D}" "agents-mount"; then
        print_info "Data archive successfully saved: ${_archive_path}"
    else
        print_error "Failed to create archive '${_archive_path}'."
        _sd_rc="${FAILURE}"
    fi
    return "${_sd_rc}"
}

###
# restore_data action callback - Restores latest archive to cache
# OUTPUTS:
#   fd 3: Log messages
# RETURNS:
#   SUCCESS, FAILURE if restore fails
###
restore_data() {
    _rd_rc="${SUCCESS}"
    _verify_home_data_dir
    if [ ! -d "${HOME_DATA_D}" ]; then
        print_error "Data directory '${HOME_DATA_D}' does not exist."
        return "${FAILURE}"
    fi

    _last_archive=""
    for _f in "${HOME_DATA_D}/${PRJ_ID}-data-"*.tar.gz; do
        [ -f "${_f}" ] || continue
        _last_archive="${_f}"
    done

    if [ -z "${_last_archive}" ]; then
        print_error "No saved data archive found in '${HOME_DATA_D}'."
        return "${FAILURE}"
    fi

    _target_d="${CACHE_D}/agents-mount"
    if [ -e "${_target_d}" ]; then
        if [ "${FORCE}" -eq 0 ]; then
            print_warning "Cache data already exists in '${_target_d}'."
            print_warning "Avoided restoring. Use '--force' to override."
            return "${SUCCESS}"
        fi
        print_info "Force flag set: removing existing '${_target_d}'..."
        rm -rf "${_target_d}" || {
            print_error "Failed to remove '${_target_d}'."
            return "${FAILURE}"
        }
    fi

    [ -d "${CACHE_D}" ] || mkdir -p "${CACHE_D}" || {
        print_error "Failed to create cache directory '${CACHE_D}'."
        return "${FAILURE}"
    }

    print_info "Restoring data from '${_last_archive}' to '${CACHE_D}'..."
    if tar -xzf "${_last_archive}" -C "${CACHE_D}"; then
        print_info "Data successfully restored to '${CACHE_D}'."
    else
        print_error "Failed to restore data from '${_last_archive}'."
        _rd_rc="${FAILURE}"
    fi
    return "${_rd_rc}"
}

# callback for status action
status() {
    printf "Images :\n"
    _images=$(_podman_list_img "${SANDBOX_ID}")
    if [ "${_images}" = "" ]; then
        printf "  None\n"
    else
        for _img in ${_images}; do
            printf "  - %s\n" "${_img}"
        done
    fi
    printf "Containers :\n"
    _containers=$(_podman_list_ctn "${SANDBOX_ID}")
    if [ "${_containers}" = "" ]; then
        printf "  None\n"
    else
        for _ctn in ${_containers}; do
            _status="$(podman inspect "${_ctn}" --format "{{.State.Status}}")"
            _ctn_img="$(podman inspect "${_ctn}" --format "{{.ImageName}}")"
            printf "  - %s [%s]\n" "${_ctn}" "${_status}"
            printf "      with %s\n" "${_ctn_img}"
        done
    fi
    exit "${SUCCESS}"
}

# ===========
# Entry point
# -----------

# Keep the arguments to be able to restart after a group change.
CMD_LINE="$*"

# Get arguments
if [ $# -lt 1 ]; then
    print_error "Missing command"
    usage; exit 1
fi

_custom_conf=""
_has_conf=0
_skip_next=0
for _arg in "$@"; do
    if [ "$_skip_next" -eq 1 ]; then
        _custom_conf="$_arg"
        _skip_next=0
        continue
    fi
    if [ "$_arg" = "--conf" ]; then
        _has_conf=1
        _skip_next=1
    fi
done

if [ "$_has_conf" -eq 1 ]; then
    if [ -z "$_custom_conf" ]; then
        print_error "Error: --conf requires an argument."
        exit 1
    fi
    CONF_P="$_custom_conf"
fi

if ! _parse_conf; then
    print_error "Failed to parse configuration file: $CONF_P"
    exit "${FAILURE}"
fi

while [ $# -gt 0 ]; do
    case "$1" in
        help|--help|-h)          usage;                     exit 0  ;;
        verbose|--verbose|-v)    VERBOSE=1;                 shift 1 ;;
        -vv)                     VERBOSE=1; DEBUG=1;        shift 1 ;;
        quiet|--quiet|-q)        QUIET=1;                   shift 1 ;;
        version|--version)       print_version;             exit 0  ;;
        run|build|clean|status)  ACTION="$1";               shift 1 ;;
        clean-cache)             ACTION="clean_cache";      shift 1 ;;
        clean-data)              ACTION="clean_data";       shift 1 ;;
        save-data)               ACTION="save_data";        shift 1 ;;
        restore-data)            ACTION="restore_data";     shift 1 ;;
        --no-microvm|no-microvm) USE_MICROVM=0;             shift 1 ;;
        --no-vpn-protection|no-vpn-protection)
                                 VPN_PROTECTION=0;          shift 1 ;;
        --conf)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            shift 2
            ;;
        --cache)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            CACHE_D="$2"
            shift 2
            ;;
        --build-hook)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            BUILD_HOOK_ARG="$2"
            shift 2
            ;;
        --run-hook)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            RUN_HOOK_ARG="$2"
            shift 2
            ;;
        --dns)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            DNS_LIST="$2 $DNS_LIST"
            shift 2
            ;;
        full|--full)             BUILD_FULL=1;              shift 1 ;;
        --reset-agent-config)    RESET_AGENT_CONF=1;        shift 1 ;;
        all|--all|-a)            ALL=1;                     shift 1 ;;
        --image)
            if [ "$ACTION" =  "clean" ]; then
                CLEAN_IMG=1;
            fi
            shift 1
            ;;
        --workspace|-w)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            SANDBOX_D="$2"
            shift 2
            ;;
        --ro-mount)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            _add_ro_mount "$2" || exit 1
            shift 2
            ;;
        --port)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            _add_port "$2" || exit 1
            shift 2
            ;;
        --data-dir)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            HOME_DATA_D="$2"
            shift 2
            ;;
        --cmd)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            else
                _add_proxy_cmd "$2" || exit 1
            fi
            shift 2
            ;;
        --force)                 FORCE=1;                   shift 1 ;;
        --gcloud)                USE_GCLOUD=1;              shift 1 ;;
        --no-gcloud)             NO_GCLOUD=1;               shift 1 ;;
        --gcloud-project)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            USE_GCLOUD=1
            CLI_GCLOUD_PROJECT="$2"
            shift 2
            ;;
        --aws)                   USE_AWS=1;                 shift 1 ;;
        --no-aws)                NO_AWS=1;                  shift 1 ;;
        --aws-profile)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            USE_AWS=1
            CLI_AWS_PROFILE="$2"
            shift 2
            ;;
        --aws-region)
            if [ -z "$2" ]; then
                print_error "Error: $1 requires an argument."
                exit 1
            fi
            USE_AWS=1
            CLI_AWS_REGION="$2"
            shift 2
            ;;
        -*)
            print_error "Unknown option: $1"
            usage
            exit 1
            ;;
        *)
            if [ ${_CLI_AGENT_SET} -eq 0 ]; then
                AGENT=""
                _CLI_AGENT_SET=1
            fi
            _add_agent "$1" || exit 1
            shift 1
            ;;
    esac
done

if [ -n "${PROXY_CMDS}" ]; then
    TOOLS_NEEDED="${TOOLS_NEEDED} socat"
    for _cmd in $PROXY_CMDS; do
        _bin="$(printf "%s" "$_cmd" | tr '+' ' ' | cut -d ' ' -f 1)"
        TOOLS_NEEDED="${TOOLS_NEEDED} ${_bin}"
    done
fi
_check_tools_needed || {
    print_error "Please install the missing tools and try again. Aborting."
    exit "${FAILURE}"
}

if [ "$CACHE_D" != "${CACHE_D_DEFAULT}" ]; then
    _verify_cache_d
    SANDBOX_D_DEFAULT="${CACHE_D}/workspace"
else
    # Previous CACHE DIR was with "ai-agents-sandbox" name
    _old_conf_d="${HOME}/.cache/${SANDBOX_ID}"
    if [ -d "${_old_conf_d}" ] && [ ! -d "${CACHE_D_DEFAULT}" ]; then
        mv "${_old_conf_d}" "${CACHE_D_DEFAULT}"
    fi
fi

# Per-workspace configuration file.
if [ "${SANDBOX_D}" != "${SANDBOX_D_DEFAULT}" ] &&\
   [ "${CONF_P}" = "${CONF_P_DEFAULT}" ]; then
    _conf_p="${SANDBOX_D}/.${PRJ_ID}.conf"
    if [ -f "${_conf_p}" ]; then
        print_info "Using workspace configuration file: ${_conf_p}"
        CONF_P="${_conf_p}"
        if ! _parse_conf; then
            print_error "Failed to parse configuration file: $CONF_P"
            exit "${FAILURE}"
        fi
    fi
fi

# --no-gcloud has priority over any configuration file.
if [ "${NO_GCLOUD}" = "1" ]; then
    USE_GCLOUD=0
fi

# --no-aws has priority over any configuration file.
if [ "${NO_AWS}" = "1" ]; then
    USE_AWS=0
fi

if [ "$AGENT" != "" ]; then
    _agents="$(printf "%s" "${AGENT}" | tr ' ' '-')"
    IMG_NAME="${IMG_NAME}-${_agents}"
    CTN_NAME="${CTN_NAME}-${_agents}"
else
    AGENT="$TRUSTED_AGENTS"
fi

for _agt_v in $AGENT; do
    for _uagt_v in $UNTRUSTED_AGENTS; do
        if [ "$_agt_v" = "$_uagt_v" ]; then
            for _act_v in $UNTRUSTED_AGENTS_SENSITIVE_ACTIONS; do
                if [ "$ACTION" = "$_act_v" ]; then
                    _check_untrusted_disclaimer "$_agt_v"
                    break
                fi
            done
            break
        fi
    done
done

if [ -z "${ACTION}" ]; then
    print_warning "No action specified. Nothing to do."
    usage
elif ! eval "$ACTION"; then
    print_error "[✗] Action '$ACTION' failed."
    exit "${FAILURE}"
else
    print_info "[✓] Done."
fi
