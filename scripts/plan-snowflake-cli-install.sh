#!/usr/bin/env bash

# Decide whether this job must download uv or the Snowflake CLI.
#
# Writes skip_uv_setup, skip_install, and install_source to $GITHUB_OUTPUT.
#
# skip_install   snow is already on PATH and the caller did not set
#                cli-version, custom-github-ref, or cli-artifact.
# skip_uv_setup  do not run astral-sh/setup-uv (that action downloads uv
#                from GitHub Releases). Set when the install is skipped, when
#                the CLI comes from Snowflake's managed installer (no uv
#                needed), and when cli-artifact is set: an offline wheel
#                install must not fetch uv either. uv and python3 have to
#                already be on PATH.
# install_source managed (Snowflake's managed installer), pypi, github
#                (custom-github-ref), artifact (cli-artifact), or none (the
#                install is skipped). See cli-install-source.sh.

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

skip_install=false
skip_uv_setup=false
install_source=none

if [ -n "$CLI_ARTIFACT" ]; then
    # Local wheel/sdist. Never download uv; install-snowflake-cli.sh fails
    # loudly if uv or python3 is missing.
    skip_uv_setup=true
    install_source=artifact
elif [ -z "$CLI_VERSION" ] && [ -z "$CUSTOM_GITHUB_REF" ] && command -v snow >/dev/null 2>&1; then
    skip_install=true
    skip_uv_setup=true
    echo "snow already on PATH ($(command -v snow)); skipping uv and Snowflake CLI downloads."
    # The install step is skipped, so publish snow's directory for later steps.
    # The plan step's PATH export does not survive the step boundary.
    if [ -n "${GITHUB_PATH:-}" ]; then
        dirname "$(command -v snow)" >> "$GITHUB_PATH"
    fi
elif [ -n "$CUSTOM_GITHUB_REF" ]; then
    install_source=github
else
    install_source="$(resolve_cli_install_source "$CLI_VERSION")"
    if [ "$install_source" = managed ]; then
        # install.sh needs no uv, and uv is not installed on this path.
        skip_uv_setup=true
    fi
fi

# Offline for this job: a local artifact, or a binary the runner already had.
# A snow installed from PyPI earlier in the job is SF_CICD_CLI_SOURCE=network
# and is not treated as air-gapped.
if [ -n "$CLI_ARTIFACT" ] || [ "$skip_install" = true ]; then
    publish_air_gapped_cli_env
fi

{
    echo "skip_install=${skip_install}"
    echo "skip_uv_setup=${skip_uv_setup}"
    echo "install_source=${install_source}"
} >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
