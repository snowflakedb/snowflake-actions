#!/usr/bin/env bash

# Decide where an install of the Snowflake CLI comes from.
#
# Sourced by plan-snowflake-cli-install.sh and install-snowflake-cli.sh so both
# agree on the answer.
#
#   managed  Snowflake's managed standalone installer (install.sh). No Python
#            or uv needed. Builds exist from Snowflake CLI 3.29.0, on Linux and
#            macOS only.
#   pypi     `uv tool install` from PyPI. Used for pins
#            below 3.29.0, for PyPI specifiers such as 3.16 or 3.16.*, and on
#            every platform install.sh does not support (Windows).
#
# An empty cli-version and cli-version=latest are both the current stable
# managed release. They differ only in that an empty value reuses a snow that is
# already on PATH, while latest always installs.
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

    if [ -z "$version" ] || [ "$version" = latest ]; then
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

# validate_cli_version <cli-version>
#
# Accepts empty, "latest", an exact version (3.34.0, 3.34.0rc1, 3.34.0-rc1), or
# a PyPI wildcard (3.16.*). Anything else is rejected before it reaches an
# installer. The suffix is an optional leading identifier followed by strictly
# delimited segments, so the pattern cannot backtrack exponentially.
validate_cli_version() {
    local version="${1:-}"
    if [ -z "$version" ] || [ "$version" = latest ]; then
        return 0
    fi
    if printf '%s' "$version" | grep -qxE '[0-9]+(\.[0-9]+)*\.\*|[0-9]+(\.[0-9]+)+([A-Za-z][A-Za-z0-9]*)?([.-][A-Za-z0-9]+)*'; then
        return 0
    fi
    echo "::error::Invalid cli-version '${version}'. Use an exact version such as 3.34.0, a PyPI wildcard such as 3.16.*, or 'latest'."
    return 1
}

# is_exact_cli_version <value>  -> succeeds for 3.35.0 or 3.35.0-rc1.
# Used to check what stable_version.txt returned.
is_exact_cli_version() {
    printf '%s' "${1:-}" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+)?'
}
