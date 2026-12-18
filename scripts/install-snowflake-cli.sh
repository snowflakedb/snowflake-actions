#!/usr/bin/env bash

# Install the Snowflake CLI.
#
# Linux and macOS installs of an empty CLI_VERSION, or of a pin from 3.29.0, use
# Snowflake's managed standalone installer (install.sh), which verifies the
# signed release manifest and the package checksum and needs no Python or uv.
# CLI auto-upgrade is turned off for the job (install.sh --no-auto-upgrade and
# SNOWFLAKE_CLI_AUTO_UPGRADE=false), and the install fails if the installed
# version is not the one requested. Everything else installs from PyPI (or a
# git ref, or a local artifact) into an isolated `uv` tool environment, as
# before; see cli-install-source.sh for the exact split.
#
# For the uv paths, Python is pinned per-install via
# `uv tool install --python 3.11` rather than UV_PYTHON, so the consumer's job environment is never touched (a leaked
# UV_PYTHON would break later `uv` steps that require a different interpreter).
# The local-artifact path is the exception: it uses the python3 already on
# PATH and `--offline`, so uv does not download an interpreter or wheels.
#
# Offline / air-gapped runners:
#   - If `snow` is already on PATH and the caller did not set CLI_VERSION,
#     CUSTOM_GITHUB_REF, or CLI_ARTIFACT, this script does nothing.
#   - CLI_VERSION=latest still installs the current stable release (managed
#     on Linux and macOS, PyPI on Windows), even when snow is present.
#     A version that is already installed by the managed installer is reused.
#   - CLI_ARTIFACT installs that wheel, sdist, or directory of wheels with
#     `uv tool install --offline`. Dependency wheels must sit next to the
#     artifact (or inside the directory) so `--find-links` can resolve them.
#
# Requires `uv` on PATH for any uv install that actually runs. The action runs
# astral-sh/setup-uv first unless the plan step skips it. The managed path
# needs only curl, openssl, and tar.
#
# PyPI installs pass --no-build (wheels only). A git ref is a source
# checkout, so that path does not.
#
# PyPI installs also ignore uv/pip settings: UV_* and PIP_* variables are
# removed from uv's environment, and uv runs with --no-config --no-cache and an
# explicit pypi.org index. A variable or config file in the job cannot redirect
# resolution of the snowflake-cli package. The git-ref and cli-artifact installs
# are not affected.
#
# Env:
#   CLI_VERSION         Snowflake CLI version (e.g. "3.34.0"), "latest", or empty.
#                       Empty and "latest" are the current stable release.
#   CUSTOM_GITHUB_REF   Branch/tag/commit to install from source instead of PyPI.
#   CLI_ARTIFACT        Local wheel, sdist, or directory of wheels. Offline.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=cli-airgap-env.sh
source "${SCRIPT_DIR}/cli-airgap-env.sh"
# shellcheck source=cli-install-source.sh
source "${SCRIPT_DIR}/cli-install-source.sh"

CLI_VERSION="${CLI_VERSION:-}"
CUSTOM_GITHUB_REF="${CUSTOM_GITHUB_REF:-}"
CLI_ARTIFACT="${CLI_ARTIFACT:-}"

validate_cli_version "$CLI_VERSION" || exit 1
if [ -n "$CLI_VERSION" ] && [ -n "$CUSTOM_GITHUB_REF" ]; then
    echo "::error::You cannot set BOTH cli-version and custom-github-ref"
    exit 1
fi
if [ -n "$CLI_ARTIFACT" ] && { [ -n "$CLI_VERSION" ] || [ -n "$CUSTOM_GITHUB_REF" ]; }; then
    echo "::error::cli-artifact cannot be combined with cli-version or custom-github-ref"
    exit 1
fi

export PATH="${HOME}/.local/bin:${SNOWFLAKE_CLI_MANAGED_BIN_DIR}:${PATH}"

publish_path() {
    if [ -z "${GITHUB_PATH:-}" ]; then
        return 0
    fi
    if [ "${INSTALL_SOURCE:-}" = managed ]; then
        # Not first on PATH by chance: a snow elsewhere must not shadow the
        # version this job just verified.
        echo "${SNOWFLAKE_CLI_MANAGED_BIN_DIR}" >> "$GITHUB_PATH"
        return 0
    fi
    echo "${HOME}/.local/bin" >> "$GITHUB_PATH"
    if command -v snow >/dev/null 2>&1; then
        dirname "$(command -v snow)" >> "$GITHUB_PATH"
    fi
}

PYPI_INDEX="https://pypi.org/simple"

# uv tool install for a PyPI package, resolved only from pypi.org: UV_*/PIP_*
# variables are removed and user/project uv config is ignored.
uv_tool_install_from_pypi() {
    local name
    local -a unset_args=()
    for name in $(compgen -v); do
        case "$name" in
            UV_* | PIP_*) unset_args+=(-u "$name") ;;
        esac
    done
    env ${unset_args[@]+"${unset_args[@]}"} \
        uv tool install --no-cache --no-config --default-index "$PYPI_INDEX" \
        --no-build --python 3.11 "$@"
}

# Install the Snowflake-managed standalone CLI with Snowflake's install.sh.
install_managed_cli() {
    local repo="$SNOWFLAKE_CLI_MANAGED_REPO_URL"
    local home_dir="$SNOWFLAKE_CLI_MANAGED_HOME_DIR"
    local requested="$CLI_VERSION"
    # latest is the current stable release, the same as an unpinned install.
    if [ "$requested" = latest ]; then
        requested=""
    fi
    local version tmp installed tool

    for tool in curl openssl tar; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "::error::The Snowflake-managed installer needs ${tool} on PATH."
            exit 1
        fi
    done

    # Installer and resolver override variables must not redirect the install
    # (a different repo or signing key would bypass the signature check). This
    # clears them for the rest of this step only, which covers install.sh and the
    # final `snow --version`. It cannot remove job-level `env:` values from later
    # workflow steps.
    unset SNOWFLAKE_CLI_MANAGED_REPO \
        SNOWFLAKE_CLI_MANAGED_MANIFEST_PUBKEY_FILE \
        SNOWFLAKE_CLI_VERSION \
        SNOWFLAKE_CLI_MANAGED_HOME \
        CURL_HOME

    if [ -z "$requested" ]; then
        version="$(curl -q -fsSL "${repo}/stable_version.txt")"
        # Trim only leading and trailing whitespace. Stripping it everywhere
        # would turn a corrupted body such as "3.35. 0" into a valid version.
        version="${version#"${version%%[![:space:]]*}"}"
        version="${version%"${version##*[![:space:]]}"}"
        if ! is_exact_cli_version "$version"; then
            echo "::error::${repo}/stable_version.txt did not return a valid Snowflake CLI version: '$(printf '%s' "${version:0:80}" | tr '\r\n' '  ')'"
            exit 1
        fi
    else
        version="$requested"
    fi

    # install.sh refuses to reinstall the version bin/snow already points to,
    # which happens on persistent runners.
    if [ "$(readlink "${home_dir}/bin/snow" 2>/dev/null || true)" = "${home_dir}/${version}/snow" ] \
        && [ -x "${home_dir}/${version}/snow" ]; then
        echo "Snowflake CLI ${version} is already installed in ${home_dir}/${version}."
    else
        echo "Installing Snowflake CLI ${version} with the Snowflake-managed installer"
        tmp="$(mktemp -d)"
        (
            trap 'rm -rf "$tmp"' EXIT
            curl -q -fsSL "${repo}/install.sh" -o "${tmp}/install-snowflake-cli.sh"
            SNOWFLAKE_CLI_MANAGED_HOME="$home_dir" NON_INTERACTIVE=1 SKIP_PATH_PROMPT=1 \
                sh "${tmp}/install-snowflake-cli.sh" --version "$version" --no-auto-upgrade
        )
    fi

    # Installers published before Snowflake CLI 3.34.0 ignored --version and
    # installed the current stable release. Fail rather than run a version
    # nobody asked for.
    installed="$(tr -d '[:space:]' < "${home_dir}/.current" 2>/dev/null || true)"
    if [ "$installed" != "$version" ]; then
        echo "::error::Expected Snowflake CLI ${version} but install.sh installed '${installed}'."
        exit 1
    fi

    # The config.toml deployed later can replace the one install.sh wrote with
    # --no-auto-upgrade, and the env var overrides config either way. A pin
    # keeps auto-upgrade off unconditionally. An unpinned install defaults to
    # off and respects an explicit SNOWFLAKE_CLI_AUTO_UPGRADE.
    if [ -n "${GITHUB_ENV:-}" ]; then
        if [ -n "$requested" ]; then
            echo "SNOWFLAKE_CLI_AUTO_UPGRADE=false" >> "$GITHUB_ENV"
        elif [ -z "$(printf '%s' "${SNOWFLAKE_CLI_AUTO_UPGRADE:-}" | tr -d '[:space:]')" ]; then
            # Unset, empty, or whitespace-only: the CLI would fall back to
            # config.toml, which could leave auto-upgrade enabled.
            echo "SNOWFLAKE_CLI_AUTO_UPGRADE=false" >> "$GITHUB_ENV"
        fi
    fi
}

INSTALL_SOURCE=pypi
if [ -z "$CLI_ARTIFACT" ] && [ -z "$CUSTOM_GITHUB_REF" ]; then
    INSTALL_SOURCE="$(resolve_cli_install_source "$CLI_VERSION")"
fi

if [ -z "$CLI_VERSION" ] && [ -z "$CUSTOM_GITHUB_REF" ] && [ -z "$CLI_ARTIFACT" ] \
    && command -v snow >/dev/null 2>&1; then
    echo "Snowflake CLI already on PATH ($(command -v snow)); skipping download."
    snow --version
    INSTALL_SOURCE=reused
    publish_path
    publish_air_gapped_cli_env
    exit 0
fi

if [ "$INSTALL_SOURCE" = managed ]; then
    install_managed_cli
elif [ -n "$CLI_ARTIFACT" ]; then
    if [ ! -e "$CLI_ARTIFACT" ]; then
        echo "::error::cli-artifact path does not exist: ${CLI_ARTIFACT}"
        exit 1
    fi
    if ! command -v uv >/dev/null 2>&1; then
        echo "::error::cli-artifact is set but uv is not on PATH. Preinstall uv; this path does not download it."
        exit 1
    fi
    python="$(command -v python3 || true)"
    if [ -z "$python" ]; then
        echo "::error::cli-artifact is set but python3 is not on PATH. Preinstall Python; this path does not download an interpreter."
        exit 1
    fi
    echo "Installing Snowflake CLI from local artifact ${CLI_ARTIFACT} (offline)"
    if [ -d "$CLI_ARTIFACT" ]; then
        uv tool install --offline --python "$python" --find-links "$CLI_ARTIFACT" snowflake-cli
    else
        links="$(cd "$(dirname "$CLI_ARTIFACT")" && pwd)"
        uv tool install --offline --python "$python" --find-links "$links" "$CLI_ARTIFACT"
    fi
    publish_air_gapped_cli_env
elif [ -n "$CUSTOM_GITHUB_REF" ]; then
    echo "Installing Snowflake CLI from snowflakedb/snowflake-cli@${CUSTOM_GITHUB_REF}"
    uv tool install --python 3.11 "git+https://github.com/snowflakedb/snowflake-cli.git@${CUSTOM_GITHUB_REF}"
elif [ -n "$CLI_VERSION" ] && [ "$CLI_VERSION" != "latest" ]; then
    echo "Installing Snowflake CLI ${CLI_VERSION}"
    uv_tool_install_from_pypi "snowflake-cli==${CLI_VERSION}"
else
    echo "Installing latest Snowflake CLI release"
    uv_tool_install_from_pypi snowflake-cli
fi

if [ -z "$CLI_ARTIFACT" ]; then
    publish_network_cli_source
fi

publish_path
if [ "$INSTALL_SOURCE" = managed ]; then
    export PATH="${SNOWFLAKE_CLI_MANAGED_BIN_DIR}:${PATH}"
else
    export PATH="${HOME}/.local/bin:${PATH}"
fi
snow --version
