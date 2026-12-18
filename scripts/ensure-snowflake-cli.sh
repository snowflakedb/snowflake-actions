#!/usr/bin/env bash

# Ensure the Snowflake CLI (snow) is available, installing it only if absent.
#
# This is the seam for self-contained capability actions (e.g. a future dcm
# action) that need `snow` but must NOT require the consumer to run
# snowflakedb/snowflake-actions first. If `snow` is already on PATH (a prior
# step or the root action installed it), this is a no-op and the existing
# install — including any pinned version — is left untouched. Otherwise it
# installs the current stable release via the shared installer.
#
# NOTE: on Linux and macOS the install path uses Snowflake's managed installer
# (see install-snowflake-cli.sh), which needs no uv. On other platforms it runs
# `uv tool install`, so a caller that may hit that path must run
# astral-sh/setup-uv beforehand. When `snow` is already present, neither is
# needed.

set -euo pipefail

# Match the install locations used by install-snowflake-cli.sh (uv drops `snow`
# into ~/.local/bin, the managed installer into ~/.local/share/snowflake-cli/bin)
# so detection finds an existing install even on runners that don't already
# have it on PATH — otherwise the no-op below would miss it and reinstall on
# every run. Keep this in sync with output-snowflake-cli-version.sh.
export PATH="${HOME}/.local/bin:${HOME}/.local/share/snowflake-cli/bin:$PATH"

if command -v snow &>/dev/null; then
    echo "Snowflake CLI already available: $(snow --version 2>/dev/null | head -1). Reusing it."
    exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "Snowflake CLI not found; installing the current stable release."
bash "${SCRIPT_DIR}/install-snowflake-cli.sh"
