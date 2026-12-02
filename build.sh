#!/bin/sh
# builder for the glaipnir tool.
# Copyright (C) 2026  val4oss <val4oss@pm.me>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

MACOS_BUILD=${MACOS_BUILD:-0}
[ "${MACOS_BUILD}" = "0" ] && [ "$(uname -s)" = "Darwin" ] && MACOS_BUILD=1

# ================
# Global variables
# ----------------

# Return codes
SUCCESS=0
FAILURE=1

PRJ_ID="${PRJ_ID:-glaipnir}"
GIT_VERSION="$(git describe --tags 2> /dev/null)"
GIT_VERSION="${GIT_VERSION:-1.3.0}"
VERSION="${VERSION:-${GIT_VERSION}}"

ROOT_D="$(cd "$(dirname "$0")" && pwd)"
SRC_D="${ROOT_D}/src"
SRC_FILES="
${SRC_D}/glaipnir.sh
${SRC_D}/printer.sh
${SRC_D}/macos-sandbox.sh
${SRC_D}/macos-network-policy.sh
${ROOT_D}/proxy/proxy-bin.sh
${ROOT_D}/proxy/proxy-wrapper.sh
"

BUILD_D="${ROOT_D}/build"

PREFIX="${PREFIX:-/usr/local}"
case "$PREFIX" in
    /*) ;;
    ~*) PREFIX="${HOME}${PREFIX#\~}" ;;
    *)  PREFIX="/$PREFIX" ;;
esac

BINDIR="${PREFIX}/bin"
DATADIR="${PREFIX}/share"
PKGDATADIR="${DATADIR}/${PRJ_ID}"
DESTDIR="${DESTDIR:-}"

# test variables
BUILD_TEST_JOBS=${BUILD_TEST_JOBS:-2}

# ==============
# Main functions
# --------------

###
# Remove the build directory
# GLOBALS:
#   read: BUILD_D
###
build_clean() {
    _rc="${SUCCESS}"
    [ -d "${BUILD_D}" ] && {
        echo "Removing ${BUILD_D} ..."
        rm -r "${BUILD_D}" || _rc="${FAILURE}"
    }
    return "${_rc}"
}

###
# Verify each sources file using shellcheck binary
# GLOBALS:
#   read: SRC_FILES
# OUTPUTS:
#   errors
# RETURNS:
#   SUCCESS, FAILURE
###
build_check() {
    _rc=${SUCCESS}
    if ! command -v shellcheck > /dev/null 2>&1; then
        _rc=${FAILURE}
        echo "Missing shellcheck binary"
    else
        for _src_f in ${SRC_FILES}; do
            if ! shellcheck -x "${_src_f}"; then
                echo "Shellcheck return somes errors/warning for ${_src_f}"
                _rc=${FAILURE}
            else
                echo "Shellcheck passed for ${_src_f}"
            fi
        done
    fi
    return "${_rc}"
}

###
# Print the usage helper
# OUTPUTS:
#   usage
###
build_usage() {
    _usage_str="USAGE: $0 [options]
options:
    check:      Use ShellCheck to verify all sources
    install     Install the artefacts built
    uninstall   Uninstall the project
    clean:      Clean build env
    test [name...]
                Build then run the testsuite on the built script, or only the
                test files given (name of test/<name>.bats, e.g. build-real)
                (BIN_TEST=<script> to test another one, without building)
    help:       Print this helper
info:
    Build the glaipnir project
    "

    printf "%s\n" "${_usage_str}"
}

###
# Main build function
# OUTPUTS:
#   progress of the build
# RETURNS:
#   SUCCESS, FAILURE if build fails
###
build_main() {
    _rc="${SUCCESS}"
    while true; do

        build_clean || {
            echo "build: Failed to clean"
            _rc="${FAILURE}"; break
        }
        build_check || {
            echo "build: Failed to check"
            _rc="${FAILURE}"; break
        }
        [ -d "${BUILD_D}" ] || mkdir -p "${BUILD_D}" || {
            echo "build: Failed to create ${BUILD_D} dir"
            _rc="${FAILURE}"; break
        }

        mkdir -p "${BUILD_D}${BINDIR}" "${BUILD_D}${PKGDATADIR}" || {
            echo "build: Failed to create staged dirs"
            _rc="${FAILURE}"; break
        }

        # rpm forbids '-' in Version and sorts '~' below the release; OCI tags
        # forbid '~'. Hence two spellings of the same version.
        IMGVERSION="$(echo "${VERSION}" | tr '~' '-')"

        _build_bin_p="${BUILD_D}${BINDIR}/${PRJ_ID}"
        echo "Building ${_build_bin_p} ..."
        cp src/glaipnir.sh "${_build_bin_p}" || {
            echo "Failed to copy src/glaipnir.sh to ${_build_bin_p}"
            _rc="${FAILURE}"; break
        }
        # Replacing include 
        while true; do
            _match="$(grep -n "^[[:blank:]]*\. " "${_build_bin_p}" | head -n 1)"
            [ -z "${_match}" ] && break

            _lineno="$(printf "%s" "${_match}" | cut -d: -f1)"
            _inc="$(printf "%s" "${_match}" | cut -d: -f2-)"

            _inc_p="$(printf "%s" "${_inc}" | sed -e "s/^[[:blank:]]*\. //" \
                                                -e "s/\"//g" \
                                                -e "s/^\${ROOT_D}//" \
                                                -e "s/^\$ROOT_D//" \
                                                -e "s/^\///")"
            if [ ! -f "${_inc_p}" ]; then
                echo "Missing include file ${_inc_p}"
                _rc="${FAILURE}"; break 2
            elif [ "${MACOS_BUILD}" = "0" ]; then
                _inc_n="$(basename "${_inc_p}")"
                case "${_inc_n}" in
                    macos-*)
                        echo "Warning: ${_inc_n} is MacOS specific, skipping include"
                        sed -e "${_lineno}s|.*|:# Skipping include ${_inc_n}|"\
                            "${_build_bin_p}" > "${_build_bin_p}.tmp" || {
                            echo "Failed to skip include ${_inc_n}"
                            _rc="${FAILURE}"; break 2
                        }
                        mv "${_build_bin_p}.tmp" "${_build_bin_p}"
                        continue
                        ;;
                esac
            fi
            echo "Include ${_inc_p}..."
            sed -e "${_lineno} {
                r ${_inc_p}
                d
            }" "${_build_bin_p}" > "${_build_bin_p}.tmp" || {
                echo "Failed to include ${_inc_p}"
                _rc="${FAILURE}"; break 2
            }
            mv "${_build_bin_p}.tmp" "${_build_bin_p}"
        done
        # Adapting variabes 
        sed \
            -e "s|^DATA_D=.*|DATA_D=\"${BUILD_D}${PKGDATADIR}\"|"   \
            -e "/^ROOT_D=.*/d"                                      \
            -e "s|^IMG_TAG=.*|IMG_TAG=\"${IMGVERSION}\"|"           \
            "${_build_bin_p}" > "${_build_bin_p}.tmp" || {
                echo "Failed to update variables from ${_build_bin_p}"
                _rc="${FAILURE}"; break
            }
        mv "${_build_bin_p}.tmp" "${_build_bin_p}"
        chmod 755 "${_build_bin_p}" || {
            echo "chmod failed"
            _rc="${FAILURE}"; break
        }

        echo "Building data ${BUILD_D}${PKGDATADIR}/ ..."
        cp -r image "${BUILD_D}${PKGDATADIR}/image"
        cp -r proxy "${BUILD_D}${PKGDATADIR}/proxy"
        if [ "${MACOS_BUILD}" = "1" ]; then
            mkdir -p "${BUILD_D}${PKGDATADIR}/src/launchd" || {
                echo "build: Failed to create macOS enforcer asset dirs"
                _rc="${FAILURE}"; break
            }
            # TODO: Include macos-network-policy in the enforcer to install one
            # file only. Need to create a gloabl function _include_deps $1
            cp src/macos-vpn-enforcer.sh src/macos-network-policy.sh \
                "${BUILD_D}${PKGDATADIR}/src/"
            cp src/launchd/*.template "${BUILD_D}${PKGDATADIR}/src/launchd/"
        fi
        break
    done

    return "${_rc}"
}

###
# Install the project
# GLOBALS:
#   read: BUILD_D DESTDIR BINDIR PKGDATADIR PRJ_ID
# OUTPUTS:
#   status installation output
# RETURNS:
#   SUCCESS, FAILURE if installation fails
###
build_install() {
    _rc=${SUCCESS}

    while true; do

        [ -f "${BUILD_D}${BINDIR}/${PRJ_ID}" ] || {
            [ -d "${BUILD_D}" ] && {
                build_clean || {
                    echo "Failed to clean previous build"
                    _rc="$FAILURE"; break
                }
            }
            build_main || {
                echo "Failed to build for install"
                _rc="$FAILURE"; break
            }
        }

        for _dir in "${DESTDIR}${BINDIR}" "${DESTDIR}${PKGDATADIR}"; do
            if [ -e "${_dir}" ]; then
                if [ ! -d "${_dir}" ]; then
                    echo "Failed to install: ${_dir} exists and not a directory"
                    _rc="${FAILURE}"; break 2
                fi
            else
                if ! mkdir -p "${_dir}"; then
                    echo "Failed to create ${_dir}"
                    _rc="${FAILURE}"; break 2
                fi
            fi
        done

        sed \
            -e "s|^DATA_D=.*|DATA_D=${PKGDATADIR}|" \
            "${BUILD_D}${BINDIR}/${PRJ_ID}" \
            > "${BUILD_D}${BINDIR}/${PRJ_ID}.install" || {
                echo "Failed to update ${BINDIR}/${PRJ_ID}.install"
                _rc="${FAILURE}"; break
            }

        echo "Installing ${DESTDIR}${BINDIR}/${PRJ_ID} ..."
        install "${BUILD_D}${BINDIR}/${PRJ_ID}.install" \
            "${DESTDIR}${BINDIR}/${PRJ_ID}" || {
                echo "Failed to install binary"
                _rc="${FAILURE}"; break
            }
        rm "${BUILD_D}${BINDIR}/${PRJ_ID}.install"
        echo "Installing ${DESTDIR}${PKGDATADIR} ..."
        (
            cd "${BUILD_D}${PKGDATADIR}" || {
                echo "Built data dir not found"
                exit 1
            }
            find . -type f -exec sh -c '
                _dest_f="$2/$1"
                mkdir -p "$(dirname "$_dest_f")" || exit 1
                if [ -x "$1" ]; then
                    install -m 755 "$1" "$_dest_f"
                else
                    install -m 644 "$1" "$_dest_f"
                fi
            ' _ {} "${DESTDIR}${PKGDATADIR}" \;
        ) || {
            echo "Failed to install data dir"
            _rc="${FAILURE}"; break

        }
        break
    done

    return "${_rc}"
}

###
# Uninstall the project
# GLOBALS:
#   read: BUILD_D DESTDIR BINDIR PKGDATADIR PRJ_ID
# OUTPUTS:
#   status uninstallation
# RETURNS:
#   SUCCESS, FAILURE if uninstallation fails
###
build_uninstall() {
    _rc=${SUCCESS}
    _bin_f="${DESTDIR}${BINDIR}/${PRJ_ID}"
    _data_d="${DESTDIR}${PKGDATADIR}"

    while true; do
        if [ -f "${_bin_f}" ]; then
            echo "Uninstalling ${_bin_f} ..."
            rm "${_bin_f}" || {
                echo "Failed to uninstall ${_bin_f}"
                _rc="${FAILURE}"; break
            }
        fi
        if [ -d "${_data_d}" ]; then
            echo "Uninstalling ${_data_d}/ ..."
            rm -r "${_data_d}" || {
                echo "Failed to uninstall ${_data_d}"
                _rc="${FAILURE}"; break
            }
        fi
        break
    done
    return "$_rc"
}

###
# Run the tests of the project against the built script. A BIN_TEST given in
# the environment overrides it (e.g. BIN_TEST=src/glaipnir.sh to test the
# sources), the project is then not built.
# GLOBALS:
#   read: ROOT_D BUILD_D BINDIR PRJ_ID VERSION
# ARGUMENTS:
#   @ - names of the test files to run, with or without the .bats extension
#       (test/<name>.bats). All the test files if omitted.
# OUTPUTS:
#   status of the tests
# RETURNS:
#   SUCCESS, FAILURE if tests fails or a test file doesn't exist
###
build_test() {
    _rc=${SUCCESS}
    _bats_p="${ROOT_D}/test/bats/bin/bats"
    _test_version="$(echo "${VERSION}" | tr '~' '-')"
    # Test files to run, given to bats by the positional parameters
    _test_names="$*"
    set --
    while true; do
        if [ -z "${_test_names}" ]; then
            set -- "${ROOT_D}"/test/*.bats
        else
            for _test_name in ${_test_names}; do
                _test_f="${ROOT_D}/test/${_test_name%.bats}.bats"
                if [ ! -f "${_test_f}" ]; then
                    echo "Unknown test file: ${_test_name}"
                    _rc=${FAILURE}; break 2
                fi
                set -- "$@" "${_test_f}"
            done
        fi

        if [ ! -x "${_bats_p}" ]; then
            echo "Missing ${_bats_p}"
            echo "Run: git submodule update --init --recursive"
            _rc=${FAILURE}; break
        fi

        if [ -z "${BIN_TEST:-}" ]; then
            build_main || {
                echo "test: Failed to build"
                _rc=${FAILURE}; break
            }
            BIN_TEST="${BUILD_D}${BINDIR}/${PRJ_ID}"
        fi
        if [ ! -x "${BIN_TEST}" ]; then
            echo "Missing script to test: ${BIN_TEST}"
            _rc=${FAILURE}; break
        fi

        # Run the tests in a subshell to avoid polluting the environment of the
        # build script with the test variables.
        (
            BIN_TEST="$(realpath "${BIN_TEST}")"
            export BIN_TEST
            export VERSION="${_test_version}"
            printf "Running tests on %s ...\n" "${BIN_TEST}"
            _bats_args="--pretty"
            if command -v parallel > /dev/null 2>&1; then
                _bats_args="${_bats_args} --jobs ${BUILD_TEST_JOBS}"
                _bats_args="${_bats_args} --no-parallelize-across-files"
            fi
            # shellcheck disable=SC2086
            "${_bats_p}" ${_bats_args} "$@" || exit 1
        ) || {
            echo "Tests failed"
            _rc=${FAILURE}; break
        }
        break
    done

    return "${_rc}"
}

# ===========
# Entry point
# -----------

_action_rc="${SUCCESS}"
if [ "$1" != "" ]; then
    _action="$1"
    shift
    case "${_action}" in
        help)       build_usage         || _action_rc="${FAILURE}" ;;
        check)      build_check         || _action_rc="${FAILURE}" ;;
        install)    build_install       || _action_rc="${FAILURE}" ;;
        uninstall)  build_uninstall     || _action_rc="${FAILURE}" ;;
        clean)      build_clean         || _action_rc="${FAILURE}" ;;
        test)       build_test "$@"     || _action_rc="${FAILURE}" ;;
    esac

    if [ "${_action_rc}" -ne "${SUCCESS}" ]; then
        echo "Action ${_action} Failed."
    fi
else
    build_main || _action_rc="${FAILURE}"
fi
exit "${_action_rc}"
