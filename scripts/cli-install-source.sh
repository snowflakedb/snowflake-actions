#!/usr/bin/env bash

# Decide where an install of the Snowflake CLI comes from.
#
# Sourced by plan-snowflake-cli-install.sh and install-snowflake-cli.sh so both
# agree on the answer.
#
#   managed  Snowflake's managed standalone installer (install.sh). No Python
#            or uv needed. Builds exist from Snowflake CLI 3.29.0, on Linux and
#            macOS only.
#   pypi     `uv tool install` from PyPI. Used for cli-version=latest, for pins
#            below 3.29.0, for PyPI specifiers such as 3.16 or 3.16.*, and on
#            every platform install.sh does not support (Windows).
#
# An empty cli-version is the current stable managed release.
# custom-github-ref and cli-artifact never use this helper.

SNOWFLAKE_CLI_MANAGED_REPO_URL="https://sfc-repo.snowflakecomputing.com/snowflake-cli"
SNOWFLAKE_CLI_MANAGED_HOME_DIR="${HOME}/.local/share/snowflake-cli"
SNOWFLAKE_CLI_MANAGED_BIN_DIR="${SNOWFLAKE_CLI_MANAGED_HOME_DIR}/bin"

# resolve_cli_install_source <cli-version>  -> prints "managed" or "pypi"
resolve_cli_install_source() {
    local version="${1:-}"
    local major minor

    case "$(uname -s)" in
        Linux | Darwin) ;;
        *)
            echo pypi
            return 0
            ;;
    esac

    if [ -z "$version" ]; then
        echo managed
        return 0
    fi

    if printf '%s' "$version" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+)?$'; then
        major="$(printf '%s' "$version" | cut -d. -f1)"
        minor="$(printf '%s' "$version" | cut -d. -f2)"
        if [ "$major" -gt 3 ] || { [ "$major" -eq 3 ] && [ "$minor" -ge 29 ]; }; then
            echo managed
            return 0
        fi
    fi

    echo pypi
}
