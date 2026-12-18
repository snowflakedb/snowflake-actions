#!/usr/bin/env bash

# Print the installed Snowflake CLI version and expose it as a step output.
#
# Shared by the root action and the snowflake-cli leaf action so the version-string
# parsing and install-location assumption live in one place.

set -euo pipefail

# Earlier steps publish the install directory through GITHUB_PATH. Fall back to
# the known install locations (uv tool bin, Snowflake-managed bin) only when
# snow is not already resolvable, so a managed install is not shadowed.
if ! command -v snow >/dev/null 2>&1; then
    export PATH="${HOME}/.local/bin:${HOME}/.local/share/snowflake-cli/bin:$PATH"
fi
VERSION=$(SNOWFLAKE_CLI_IGNORE_NEW_VERSION_WARNING=true snow --version 2>&1 | head -1)
echo "version=${VERSION}" >> "$GITHUB_OUTPUT"
echo "Snowflake CLI: ${VERSION}"
