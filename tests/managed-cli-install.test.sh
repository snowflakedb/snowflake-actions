#!/usr/bin/env bash
#
# Tests for the Snowflake-managed CLI install path: source selection, install.sh
# pinning flags, version verification, auto-upgrade handling, and the PyPI
# fallback. No network: curl, uv, and install.sh are fakes.
# Usage: bash tests/managed-cli-install.test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

fail() { echo "FAIL: $1"; exit 1; }

TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

export PATH="${TEST_ROOT}/bin:/usr/bin:/bin"
mkdir -p "$TEST_ROOT/bin"
export HOME="$TEST_ROOT/home"
mkdir -p "$HOME"
unset SNOWFLAKE_CLI_AIR_GAPPED SF_CICD_CLI_SOURCE SNOWFLAKE_CLI_AUTO_UPGRADE \
    SNOWFLAKE_CLI_MANAGED_REPO SNOWFLAKE_CLI_MANAGED_HOME \
    SNOWFLAKE_CLI_MANAGED_MANIFEST_PUBKEY_FILE SNOWFLAKE_CLI_VERSION CURL_HOME || true

REPO_URL="https://sfc-repo.snowflakecomputing.com/snowflake-cli"
MANAGED_HOME="$HOME/.local/share/snowflake-cli"
STABLE_VERSION="3.35.0"

# Fake curl: serves stable_version.txt and a fake install.sh, and logs the URL.
cat > "$TEST_ROOT/bin/curl" << 'EOF_CURL'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "$url" >> "$CURL_LOG"
case "$url" in
    "$EXPECTED_REPO"/stable_version.txt) printf '%s\n' "$FAKE_STABLE" ;;
    "$EXPECTED_REPO"/install.sh) cp "$FAKE_INSTALLER" "$out" ;;
    *) echo "unexpected curl URL: $url" >&2; exit 22 ;;
esac
EOF_CURL
chmod +x "$TEST_ROOT/bin/curl"

# Fake install.sh that honors --version, like the published installer from 3.34.0.
cat > "$TEST_ROOT/installer-honors-version.sh" << 'EOF_INST'
#!/bin/sh
version="$FAKE_STABLE"
no_auto=0
while [ $# -gt 0 ]; do
    case "$1" in
        --version) version="$2"; shift 2 ;;
        --no-auto-upgrade) no_auto=1; shift ;;
        *) shift ;;
    esac
done
printf 'ARGS version=%s no_auto_upgrade=%s non_interactive=%s skip_path=%s home=%s\n' \
    "$version" "$no_auto" "$NON_INTERACTIVE" "$SKIP_PATH_PROMPT" "$SNOWFLAKE_CLI_MANAGED_HOME" >> "$INSTALLER_LOG"
mkdir -p "$SNOWFLAKE_CLI_MANAGED_HOME/$version" "$SNOWFLAKE_CLI_MANAGED_HOME/bin"
printf '#!/bin/sh\necho "snow %s"\n' "$version" > "$SNOWFLAKE_CLI_MANAGED_HOME/$version/snow"
chmod +x "$SNOWFLAKE_CLI_MANAGED_HOME/$version/snow"
ln -sfn "$SNOWFLAKE_CLI_MANAGED_HOME/$version/snow" "$SNOWFLAKE_CLI_MANAGED_HOME/bin/snow"
printf '%s\n' "$version" > "$SNOWFLAKE_CLI_MANAGED_HOME/.current"
EOF_INST

# Fake install.sh from before 3.34.0: ignores --version and installs stable.
cat > "$TEST_ROOT/installer-ignores-version.sh" << 'EOF_INST'
#!/bin/sh
exec sh "$HONORING_INSTALLER"
EOF_INST

export EXPECTED_REPO="$REPO_URL" FAKE_STABLE="$STABLE_VERSION"
export FAKE_INSTALLER="$TEST_ROOT/installer-honors-version.sh"
export HONORING_INSTALLER="$TEST_ROOT/installer-honors-version.sh"
export CURL_LOG="$TEST_ROOT/curl.log" INSTALLER_LOG="$TEST_ROOT/installer.log"

# Fake uv: records its arguments and drops a snow into ~/.local/bin.
cat > "$TEST_ROOT/bin/uv" << 'EOF_UV'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_UV_LOG"
env | grep -E '^(UV|PIP)_' | sed 's/^/ENV /' >> "$FAKE_UV_ENV_LOG" || true
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\necho "snow from-uv"\n' > "$HOME/.local/bin/snow"
chmod +x "$HOME/.local/bin/snow"
EOF_UV
chmod +x "$TEST_ROOT/bin/uv"
export FAKE_UV_LOG="$TEST_ROOT/uv.log" FAKE_UV_ENV_LOG="$TEST_ROOT/uv-env.log"

reset_state() {
    rm -rf "$HOME/.local"
    : > "$CURL_LOG"; : > "$INSTALLER_LOG"; : > "$FAKE_UV_LOG"; : > "$FAKE_UV_ENV_LOG"
    : > "$TEST_ROOT/gh.env"; : > "$TEST_ROOT/gh.path"; : > "$TEST_ROOT/gh.out"
    export FAKE_INSTALLER="$TEST_ROOT/installer-honors-version.sh"
}

run_plan() {
    GITHUB_ENV="$TEST_ROOT/gh.env" GITHUB_PATH="$TEST_ROOT/gh.path" GITHUB_OUTPUT="$TEST_ROOT/gh.out" \
        bash "$REPO_ROOT/scripts/plan-snowflake-cli-install.sh" >/dev/null
}

run_install() {
    GITHUB_ENV="$TEST_ROOT/gh.env" GITHUB_PATH="$TEST_ROOT/gh.path" GITHUB_OUTPUT="$TEST_ROOT/gh.out" \
        bash "$REPO_ROOT/scripts/install-snowflake-cli.sh"
}

# --- source selection through the plan step ---
check_plan() {
    local version="$1" source="$2" skip_uv="$3"
    reset_state
    CLI_VERSION="$version" run_plan || fail "plan: cli-version='${version}' should succeed"
    grep -qx "install_source=${source}" "$TEST_ROOT/gh.out" \
        || fail "plan: cli-version='${version}' expected install_source=${source}, got $(grep install_source "$TEST_ROOT/gh.out")"
    grep -qx "skip_uv_setup=${skip_uv}" "$TEST_ROOT/gh.out" \
        || fail "plan: cli-version='${version}' expected skip_uv_setup=${skip_uv}"
    grep -qx 'skip_install=false' "$TEST_ROOT/gh.out" || fail "plan: cli-version='${version}' should install"
}

check_plan ""           managed true
check_plan "3.29.0"     managed true
check_plan "3.34.0"     managed true
check_plan "4.0.0"      managed true
check_plan "3.35.0-rc1" managed true
check_plan "3.28.0"     pypi    false
check_plan "3.20.0"     pypi    false
check_plan "3.16"       pypi    false
check_plan "3.16.*"     pypi    false
check_plan "latest"     managed true
echo "PASS: plan picks the managed installer for empty and 3.29.0+ pins, PyPI for everything else"

# Windows has no install.sh: everything goes through uv.
mkdir -p "$TEST_ROOT/winbin"
printf '#!/bin/sh\necho MINGW64_NT-10.0\n' > "$TEST_ROOT/winbin/uname"
chmod +x "$TEST_ROOT/winbin/uname"
for version in "" "3.34.0"; do
    reset_state
    PATH="$TEST_ROOT/winbin:$PATH" CLI_VERSION="$version" run_plan
    grep -qx 'install_source=pypi' "$TEST_ROOT/gh.out" || fail "plan: Windows cli-version='${version}' should use PyPI"
    grep -qx 'skip_uv_setup=false' "$TEST_ROOT/gh.out" || fail "plan: Windows cli-version='${version}' needs uv"
done
echo "PASS: Windows installs use PyPI"

reset_state
CUSTOM_GITHUB_REF=main run_plan
grep -qx 'install_source=github' "$TEST_ROOT/gh.out" || fail "plan: custom-github-ref should be github"
grep -qx 'skip_uv_setup=false' "$TEST_ROOT/gh.out" || fail "plan: custom-github-ref needs uv"
echo "PASS: custom-github-ref keeps using uv"

# --- install: pinned managed version ---
reset_state
CLI_VERSION=3.29.0 \
SNOWFLAKE_CLI_MANAGED_REPO="https://invalid.example" \
SNOWFLAKE_CLI_MANAGED_MANIFEST_PUBKEY_FILE=/nonexistent/pubkey.pem \
SNOWFLAKE_CLI_VERSION=3.99.0 \
SNOWFLAKE_CLI_MANAGED_HOME=/nonexistent/managed-home \
CURL_HOME=/nonexistent/curl \
    run_install >/dev/null || fail "install: pinned managed install should succeed"
grep -qx "ARGS version=3.29.0 no_auto_upgrade=1 non_interactive=1 skip_path=1 home=${MANAGED_HOME}" "$INSTALLER_LOG" \
    || fail "install: installer was not run with the pinned flags in the managed home ($(cat "$INSTALLER_LOG"))"
grep -q 'invalid.example' "$CURL_LOG" && fail "install: override variable redirected curl"
grep -qx "${REPO_URL}/install.sh" "$CURL_LOG" || fail "install: install.sh was not fetched from sfc-repo"
grep -q 'stable_version' "$CURL_LOG" && fail "install: a pin must not read stable_version.txt"
[ ! -s "$FAKE_UV_LOG" ] || fail "install: managed path called uv"
grep -qx 'SNOWFLAKE_CLI_AUTO_UPGRADE=false' "$TEST_ROOT/gh.env" || fail "install: pinned install did not disable auto-upgrade"
grep -qx 'SF_CICD_CLI_SOURCE=network' "$TEST_ROOT/gh.env" || fail "install: managed install not recorded as network"
grep -qx "${MANAGED_HOME}/bin" "$TEST_ROOT/gh.path" || fail "install: managed bin dir not published to GITHUB_PATH"
echo "PASS: a pinned managed install runs install.sh --version --no-auto-upgrade and ignores override variables"

# A pin keeps auto-upgrade off even when the job asked for it.
reset_state
SNOWFLAKE_CLI_AUTO_UPGRADE=true CLI_VERSION=3.29.0 run_install >/dev/null
grep -qx 'SNOWFLAKE_CLI_AUTO_UPGRADE=false' "$TEST_ROOT/gh.env" || fail "install: pinned install respected SNOWFLAKE_CLI_AUTO_UPGRADE=true"
echo "PASS: a pinned install always turns auto-upgrade off"

# --- install: unpinned managed install resolves stable ---
reset_state
run_install >/dev/null || fail "install: unpinned managed install should succeed"
grep -qx "${REPO_URL}/stable_version.txt" "$CURL_LOG" || fail "install: stable_version.txt was not read"
grep -q "ARGS version=${STABLE_VERSION} no_auto_upgrade=1" "$INSTALLER_LOG" || fail "install: stable version was not pinned on install.sh"
grep -qx 'SNOWFLAKE_CLI_AUTO_UPGRADE=false' "$TEST_ROOT/gh.env" || fail "install: unpinned install did not default auto-upgrade off"
echo "PASS: an empty cli-version installs the current stable release with auto-upgrade off"

reset_state
SNOWFLAKE_CLI_AUTO_UPGRADE=true run_install >/dev/null
grep -q 'SNOWFLAKE_CLI_AUTO_UPGRADE' "$TEST_ROOT/gh.env" && fail "install: unpinned install overrode an explicit SNOWFLAKE_CLI_AUTO_UPGRADE"
echo "PASS: an unpinned install respects an explicit SNOWFLAKE_CLI_AUTO_UPGRADE"

# --- install: an installer that ignores --version is detected ---
reset_state
export FAKE_INSTALLER="$TEST_ROOT/installer-ignores-version.sh"
set +e
CLI_VERSION=3.29.0 run_install >"$TEST_ROOT/mismatch.out" 2>&1
mismatch_rc=$?
set -e
[ "$mismatch_rc" -ne 0 ] || fail "install: an installer that ignores --version should fail the job"
grep -q "Expected Snowflake CLI 3.29.0 but install.sh installed '${STABLE_VERSION}'" "$TEST_ROOT/mismatch.out" \
    || fail "install: mismatch error did not name both versions ($(cat "$TEST_ROOT/mismatch.out"))"
echo "PASS: install fails when install.sh installs a different version than requested"

# --- install: persistent runner reuses the existing version ---
reset_state
CLI_VERSION=3.29.0 run_install >/dev/null
: > "$INSTALLER_LOG"; : > "$CURL_LOG"
CLI_VERSION=3.29.0 run_install >/dev/null || fail "install: reusing an installed pin should succeed"
[ ! -s "$INSTALLER_LOG" ] || fail "install: reinstalled a version that bin/snow already points to"
grep -q 'install.sh' "$CURL_LOG" && fail "install: downloaded install.sh for an installed pin"
echo "PASS: an already-installed managed version is reused"

# --- install: PyPI fallback ---
reset_state
CLI_VERSION=3.28.0 run_install >/dev/null || fail "install: PyPI fallback should succeed"
grep -q 'tool install --no-cache --no-config --default-index https://pypi.org/simple --no-build --python 3.11 snowflake-cli==3.28.0' "$FAKE_UV_LOG" \
    || fail "install: 3.28.0 did not use uv against pypi.org only ($(cat "$FAKE_UV_LOG"))"
[ ! -s "$CURL_LOG" ] || fail "install: PyPI fallback called curl"
[ ! -s "$INSTALLER_LOG" ] || fail "install: PyPI fallback ran install.sh"
grep -q 'SNOWFLAKE_CLI_AUTO_UPGRADE' "$TEST_ROOT/gh.env" && fail "install: PyPI fallback changed SNOWFLAKE_CLI_AUTO_UPGRADE"
echo "PASS: a pin below 3.29.0 installs from PyPI exactly as before"

reset_state
CLI_VERSION='3.16.*' run_install >/dev/null
grep -qF 'snowflake-cli==3.16.*' "$FAKE_UV_LOG" || fail "install: PyPI specifier did not use uv"
echo "PASS: a PyPI specifier installs from PyPI"

# --- output version finds a managed install that is not on PATH ---
reset_state
CLI_VERSION=3.29.0 run_install >/dev/null
: > "$TEST_ROOT/gh.out"
GITHUB_OUTPUT="$TEST_ROOT/gh.out" bash "$REPO_ROOT/scripts/output-snowflake-cli-version.sh" >/dev/null
grep -qx 'version=snow 3.29.0' "$TEST_ROOT/gh.out" || fail "output: did not report the managed version ($(cat "$TEST_ROOT/gh.out"))"
echo "PASS: the version output finds a Snowflake-managed install"

# --- ensure reuses a managed install, and otherwise installs stable ---
reset_state
CLI_VERSION=3.29.0 run_install >/dev/null
: > "$INSTALLER_LOG"
bash "$REPO_ROOT/scripts/ensure-snowflake-cli.sh" >/dev/null
[ ! -s "$INSTALLER_LOG" ] || fail "ensure: reinstalled although a managed snow exists"
reset_state
GITHUB_ENV="$TEST_ROOT/gh.env" GITHUB_PATH="$TEST_ROOT/gh.path" GITHUB_OUTPUT="$TEST_ROOT/gh.out" \
    bash "$REPO_ROOT/scripts/ensure-snowflake-cli.sh" >/dev/null
grep -q "ARGS version=${STABLE_VERSION}" "$INSTALLER_LOG" || fail "ensure: did not install the stable managed release"
[ ! -s "$FAKE_UV_LOG" ] || fail "ensure: managed install called uv"
echo "PASS: ensure-snowflake-cli reuses a managed install or installs the stable managed release"

# --- cli-version validation ---
for bad in '3.16.0; echo pwned' '$(id)' 'v3.16.0' '3..0' '3.16.0 ' '--index-url=x' '3' \
    $'3.16.*\nmalicious' $'3.29.0\nmalicious' $'malicious\n3.29.0' $'3.29.0\n' $'3.16.*\r'; do
    reset_state
    set +e
    CLI_VERSION="$bad" run_plan >"$TEST_ROOT/bad.out" 2>&1
    plan_rc=$?
    CLI_VERSION="$bad" run_install >>"$TEST_ROOT/bad.out" 2>&1
    install_rc=$?
    set -e
    [ "$plan_rc" -ne 0 ] || fail "validate: plan accepted cli-version='${bad}'"
    [ "$install_rc" -ne 0 ] || fail "validate: install accepted cli-version='${bad}'"
    grep -q 'Invalid cli-version' "$TEST_ROOT/bad.out" || fail "validate: no clear error for cli-version='${bad}'"
    # A multi-line value must not be able to start a second workflow command.
    [ "$(grep -c '' "$TEST_ROOT/bad.out")" -le 2 ] || fail "validate: error output for '${bad}' spans extra lines"
    [ ! -s "$CURL_LOG" ] && [ ! -s "$FAKE_UV_LOG" ] || fail "validate: cli-version='${bad}' reached an installer"
done
for good in '' latest 3.34.0 3.34.0rc1 3.34.0-rc1 3.34.0-rc.1 3.34.0.post1 3.34.0a1.dev2 3.34.0.1 3.16 '3.16.*'; do
    reset_state
    CLI_VERSION="$good" run_plan || fail "validate: plan rejected cli-version='${good}'"
done
echo "PASS: cli-version is validated before it reaches an installer"

# Malformed input must not backtrack exponentially.
reset_state
started="$(date +%s)"
for letters in 26 40 5000; do
    CLI_VERSION="3.34.0$(head -c "$letters" /dev/zero | tr '\0' a)!" run_plan >/dev/null 2>&1 && fail "validate: long malformed input accepted"
done
[ "$(( $(date +%s) - started ))" -lt 5 ] || fail "validate: malformed input validation is not linear time"
echo "PASS: malformed cli-version is rejected quickly"

# --- stable_version.txt must be an exact version ---
for raw in '<html>Not Found</html>' '3.35.*' '3.35' 'latest' '3.35.0 3.36.0' \
    $'3.35.0\n-rc1' '3.35. 0' $'3.35.0\nmalicious' $'3.35.0\n::error::injected'; do
    reset_state
    set +e
    FAKE_STABLE="$raw" run_install >"$TEST_ROOT/stable.out" 2>&1
    stable_rc=$?
    set -e
    [ "$stable_rc" -ne 0 ] || fail "stable: accepted stable_version.txt='${raw}'"
    grep -q 'did not return a valid Snowflake CLI version' "$TEST_ROOT/stable.out" \
        || fail "stable: no clear error for '${raw}' ($(cat "$TEST_ROOT/stable.out"))"
    [ ! -s "$INSTALLER_LOG" ] || fail "stable: ran install.sh for stable_version.txt='${raw}'"
    [ "$(grep -c '^::error::' "$TEST_ROOT/stable.out")" -eq 1 ] || fail "stable: output for '${raw}' injected extra workflow commands"
done
echo "PASS: a malformed stable_version.txt fails before install.sh runs"

# --- whitespace-only SNOWFLAKE_CLI_AUTO_UPGRADE counts as unset ---
for blank in '' '   '; do
    reset_state
    SNOWFLAKE_CLI_AUTO_UPGRADE="$blank" run_install >/dev/null
    grep -qx 'SNOWFLAKE_CLI_AUTO_UPGRADE=false' "$TEST_ROOT/gh.env" \
        || fail "auto-upgrade: blank override '${blank}' was not treated as unset"
done
echo "PASS: an empty or whitespace-only SNOWFLAKE_CLI_AUTO_UPGRADE is treated as unset"

# --- latest is the current stable managed release ---
reset_state
CLI_VERSION=latest run_install >/dev/null || fail "latest: install should succeed"
grep -qx "${REPO_URL}/stable_version.txt" "$CURL_LOG" || fail "latest: stable_version.txt was not read"
grep -q "ARGS version=${STABLE_VERSION} no_auto_upgrade=1" "$INSTALLER_LOG" || fail "latest: stable version was not installed with install.sh"
[ ! -s "$FAKE_UV_LOG" ] || fail "latest: managed path called uv"
grep -qx 'SNOWFLAKE_CLI_AUTO_UPGRADE=false' "$TEST_ROOT/gh.env" || fail "latest: auto-upgrade not defaulted off"
echo "PASS: latest installs the current stable managed release"

# Unlike an empty cli-version, latest installs even when snow is already on PATH.
reset_state
mkdir -p "$TEST_ROOT/preinstalled"
printf '#!/bin/sh\necho "snow preinstalled"\n' > "$TEST_ROOT/preinstalled/snow"
chmod +x "$TEST_ROOT/preinstalled/snow"
CLI_VERSION=latest PATH="$TEST_ROOT/preinstalled:$PATH" run_plan
grep -qx 'skip_install=false' "$TEST_ROOT/gh.out" || fail "latest: plan skipped the install because snow is on PATH"
reset_state
CLI_VERSION=latest run_plan
CLI_VERSION=latest PATH="$TEST_ROOT/preinstalled:$PATH" run_install >/dev/null
grep -q "ARGS version=${STABLE_VERSION}" "$INSTALLER_LOG" || fail "latest: did not install over a preinstalled snow"
echo "PASS: latest installs even when snow is already on PATH"

# latest keeps an explicit SNOWFLAKE_CLI_AUTO_UPGRADE, like an empty cli-version.
reset_state
SNOWFLAKE_CLI_AUTO_UPGRADE=true CLI_VERSION=latest run_install >/dev/null
grep -q 'SNOWFLAKE_CLI_AUTO_UPGRADE' "$TEST_ROOT/gh.env" && fail "latest: overrode an explicit SNOWFLAKE_CLI_AUTO_UPGRADE"
echo "PASS: latest respects an explicit SNOWFLAKE_CLI_AUTO_UPGRADE"

# latest on Windows has no managed build and uses PyPI.
reset_state
PATH="$TEST_ROOT/winbin:$PATH" CLI_VERSION=latest run_install >/dev/null
grep -q 'snowflake-cli$' "$FAKE_UV_LOG" || fail "latest: Windows did not install from PyPI ($(cat "$FAKE_UV_LOG"))"
[ ! -s "$CURL_LOG" ] || fail "latest: Windows called the managed installer"
echo "PASS: latest on Windows installs from PyPI"

# --- PyPI installs ignore uv/pip settings ---
reset_state
UV_DEFAULT_INDEX=https://invalid.example/simple UV_INDEX_URL=https://invalid.example/simple \
UV_EXTRA_INDEX_URL=https://invalid.example/simple UV_INSECURE_HOST=pypi.org \
UV_PYTHON=/nonexistent/python PIP_INDEX_URL=https://invalid.example/simple \
    CLI_VERSION=3.28.0 run_install >/dev/null
[ ! -s "$FAKE_UV_ENV_LOG" ] || fail "pypi: uv/pip variables reached uv ($(cat "$FAKE_UV_ENV_LOG"))"
grep -q -- '--no-config' "$FAKE_UV_LOG" || fail "pypi: uv config was not disabled"
reset_state
PATH="$TEST_ROOT/winbin:$PATH" \
UV_INDEX_URL=https://invalid.example/simple PIP_INDEX_URL=https://invalid.example/simple \
    run_install >/dev/null
grep -q 'snowflake-cli$' "$FAKE_UV_LOG" || fail "pypi: Windows unpinned install did not call uv"
[ ! -s "$FAKE_UV_ENV_LOG" ] || fail "pypi: uv/pip variables reached uv on Windows latest"
echo "PASS: PyPI installs ignore UV_* and PIP_* settings"

# git-ref and artifact installs are not rewritten.
reset_state
UV_INDEX_URL=https://mirror.example/simple CUSTOM_GITHUB_REF=main run_install >/dev/null
grep -q 'UV_INDEX_URL=https://mirror.example/simple' "$FAKE_UV_ENV_LOG" || fail "git ref: uv settings were stripped"
echo "PASS: custom-github-ref installs keep the caller's uv settings"
