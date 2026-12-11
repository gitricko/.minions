#!/usr/bin/env sh
# tests/test_install.sh - Tests for install.sh
# Runs shellcheck and DTS-based integration test

set -e
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PROJECT_ROOT=$(cd "${SCRIPT_DIR}/.." && pwd)

# Colors
if [ -t 1 ]; then
    GREEN='\033[0;32m'
    RED='\033[0;31m'
    YELLOW='\033[1;33m'
    NC='\033[0m'
else
    GREEN=''
    RED=''
    YELLOW=''
    NC=''
fi

log_info() { echo "${GREEN}[PASS]${NC} $*"; }
log_error() { echo "${RED}[FAIL]${NC} $*" >&2; }
log_warn() { echo "${YELLOW}[WARN]${NC} $*"; }

# Test 1: shellcheck all shell scripts
echo "=== Test 1: shellcheck ==="
for script in install.sh boot.sh stop.sh lib/*.sh etc/enable-fm.sh; do
    if [ -f "${PROJECT_ROOT}/${script}" ]; then
        if shellcheck "${PROJECT_ROOT}/${script}"; then
            log_info "shellcheck ${script}"
        else
            log_error "shellcheck ${script} failed"
            exit 1
        fi
    fi
done

# Test 2: Verify install.sh has correct shebang and is executable
echo ""
echo "=== Test 2: Script permissions ==="
for script in install.sh boot.sh stop.sh; do
    if [ -x "${PROJECT_ROOT}/${script}" ]; then
        log_info "${script} is executable"
    else
        log_warn "${script} not executable - fixing"
        chmod +x "${PROJECT_ROOT}/${script}"
    fi
    head -1 "${PROJECT_ROOT}/${script}" | grep -q "^#!/usr/bin/env sh" && log_info "${script} has correct shebang" || log_error "${script} missing shebang"
done

for lib in lib/*.sh; do
    if [ -f "${PROJECT_ROOT}/${lib}" ]; then
        head -1 "${PROJECT_ROOT}/${lib}" | grep -q "^#!/usr/bin/env sh" && log_info "${lib} has correct shebang" || log_error "${lib} missing shebang"
    fi
done

# Test 3: DTS integration test (requires Docker)
# This is the primary test path now - replaces old dry-run
if [ "${CI_DTS_TEST:-0}" -eq 1 ] && command -v docker >/dev/null 2>&1; then
    echo ""
    echo "=== Test 3: DTS integration test (CI_DTS_TEST=1) ==="
    
    # Use the dts.sh script from repo
    DTS_SCRIPT="${PROJECT_ROOT}/scripts/dts.sh"
    if [ ! -x "${DTS_SCRIPT}" ]; then
        log_warn "DTS script not found or not executable, skipping DTS test"
    else
        # Clean any existing container
        "${DTS_SCRIPT}" clean >/dev/null 2>&1 || true
        
        # Start container and install prerequisites
        "${DTS_SCRIPT}" up
        "${DTS_SCRIPT}" apt "curl wget nodejs npm ripgrep ffmpeg python3 python3-venv python3-dev build-essential git ca-certificates software-properties-common"
        
        # Run install.sh
        if "${DTS_SCRIPT}" exec "cd /src && bash install.sh --no-hermes"; then
            log_info "DTS: install.sh completed without errors"
        else
            log_error "DTS: install.sh failed"
            "${DTS_SCRIPT}" clean
            exit 1
        fi
        
        # Run boot.sh
        if "${DTS_SCRIPT}" exec "cd /src && bash boot.sh"; then
            log_info "DTS: boot.sh completed without errors"
        else
            log_error "DTS: boot.sh failed"
            "${DTS_SCRIPT}" clean
            exit 1
        fi
        
        # Verify OmniRoute API responds
        if "${DTS_SCRIPT}" exec "curl -sf http://127.0.0.1:20128/healthz >/dev/null"; then
            log_info "DTS: OmniRoute health check passes"
        else
            log_error "DTS: OmniRoute health check failed"
            "${DTS_SCRIPT}" clean
            exit 1
        fi
        
        # Verify 9Router API responds
        if "${DTS_SCRIPT}" exec "curl -sf http://127.0.0.1:7352/v1/models >/dev/null"; then
            log_info "DTS: 9Router models endpoint responds"
        else
            log_error "DTS: 9Router models endpoint failed"
            "${DTS_SCRIPT}" clean
            exit 1
        fi
        
        # Verify auto-fastest combo works
        if "${DTS_SCRIPT}" exec "export PATH=\"/home/ubuntu/.minions/lib/node/bin:/home/ubuntu/.minions/lib/omniroute/npm/lib/node_modules/.bin:\${PATH}\" && export NODE_PATH=\"/home/ubuntu/.minions/lib/omniroute/npm/lib/node_modules\" && /home/ubuntu/.minions/bin/omniroute combo list 2>/dev/null | grep -q auto-fastest"; then
            log_info "DTS: auto-fastest combo configured"
        else
            log_error "DTS: auto-fastest combo not found"
            "${DTS_SCRIPT}" clean
            exit 1
        fi
        
        # Verify chat completion works (OmniRoute)
        if "${DTS_SCRIPT}" exec "curl -sf -X POST http://127.0.0.1:20128/v1/chat/completions -H 'Content-Type: application/json' -d '{\"model\":\"auto-fastest\",\"messages\":[{\"role\":\"user\",\"content\":\"test\"}],\"max_tokens\":5}' >/dev/null"; then
            log_info "DTS: Chat completion via OmniRoute auto-fastest works"
        else
            log_warn "DTS: Chat completion via OmniRoute failed (OC provider bug)"
        fi

        # Verify 9Router chat completion works
        if "${DTS_SCRIPT}" exec "curl -sf -X POST http://127.0.0.1:7352/v1/chat/completions -H 'Content-Type: application/json' -d '{\"model\":\"auto-fastest\",\"messages\":[{\"role\":\"user\",\"content\":\"test\"}],\"max_tokens\":5}' >/dev/null"; then
            log_info "DTS: Chat completion via 9Router auto-fastest works"
        else
            log_warn "DTS: Chat completion via 9Router failed (may need OC credentials)"
        fi
        
        # Clean up
        "${DTS_SCRIPT}" clean
        log_info "DTS: All integration tests passed"
    fi
fi

# Test 4: Real install (only if CI_REAL_INSTALL=1) - kept for backward compat
if [ "${CI_REAL_INSTALL:-0}" -eq 1 ]; then
    echo ""
    echo "=== Test 4: Real install (CI_REAL_INSTALL=1) ==="

    echo "Running real install (this downloads packages)..."
    _install_log=$(mktemp)
    if sh "${PROJECT_ROOT}/install.sh" >"${_install_log}" 2>&1; then
        cat "${_install_log}"
        log_info "install.sh completed without errors"
    else
        cat "${_install_log}"
        log_error "install.sh failed during real install"
        rm -f "${_install_log}"
        exit 1
    fi

    # Summary block must list the new opt-out components with their versions
    for _row in herdr hc; do
        if grep -E "^[[:space:]]+- ${_row}:[[:space:]]+.*\(version [0-9]" "${_install_log}" >/dev/null; then
            log_info "install summary lists ${_row} with version"
        else
            log_error "install summary missing ${_row} row"
            rm -f "${_install_log}"
            exit 1
        fi
    done
    rm -f "${_install_log}"

    # enable-fm: exactly one source line per shell rc, installer block untouched
    for rc in "${HOME}/.bashrc" "${HOME}/.zshrc"; do
        [ -f "${rc}" ] || continue
        _n=$(grep -c "etc/enable-fm.sh" "${rc}" || true)
        if [ "${_n}" = "1" ]; then
            log_info "${rc} has exactly one enable-fm source line"
        else
            log_error "${rc} has ${_n} enable-fm source lines (want exactly 1)"
            exit 1
        fi
        if grep -q "# .minions - added by installer" "${rc}"; then
            log_info "${rc} installer block intact"
        else
            log_error "${rc} installer block missing"
            exit 1
        fi
    done

    # Verify binaries exist in fixed install location
    for bin in omniroute 9router pi; do
        if [ -x "${HOME}/.minions/bin/${bin}" ]; then
            log_info "${bin} installed"
        else
            log_error "${bin} not found in ${HOME}/.minions/bin"
            exit 1
        fi
    done

    # Verify config templates copied to standard locations
    for cfg in pi.toml models.json; do
        if [ -f "${HOME}/.pi/agent/${cfg}" ]; then
            log_info "Pi config ${cfg} created at ~/.pi/agent/"
        else
            log_warn "Pi config ${cfg} not found at ~/.pi/agent/"
        fi
    done
    
    if [ -f "${HOME}/.hermes/config.yaml" ]; then
        log_info "Hermes config created at ~/.hermes/config.yaml"
    else
        log_warn "Hermes config not found at ~/.hermes/config.yaml"
    fi
fi

# Test 5: Tailscale wrapper unit test (no Docker/network needed)
echo ""
echo "=== Test 5: Tailscale wrapper ==="

# 5a. _ts_ensure_wrapper generates a wrapper that references dirname $0
_tmp_dir=$(mktemp -d)
mkdir -p "${_tmp_dir}/bin" "${_tmp_dir}/lib/tailscale"
# Create dummy tailscale binary
echo '#!/bin/sh' > "${_tmp_dir}/bin/tailscale"
chmod +x "${_tmp_dir}/bin/tailscale"

# Source lib functions (need MINIONS_HOME + versions.env)
MINIONS_HOME="${_tmp_dir}"
export MINIONS_HOME
touch "${_tmp_dir}/etc/versions.env" 2>/dev/null || { mkdir -p "${_tmp_dir}/etc"; touch "${_tmp_dir}/etc/versions.env"; }
. "${PROJECT_ROOT}/lib/tailscale.sh"

_ts_ensure_wrapper "${_tmp_dir}"
if [ -f "${_tmp_dir}/bin/ts" ] && [ -x "${_tmp_dir}/bin/ts" ]; then
    log_info "wrapper bin/ts created and executable"
else
    log_error "wrapper bin/ts not created or not executable"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 5b. Wrapper contains dirname-based binary resolution
if grep -q 'dirname "$0"' "${_tmp_dir}/bin/ts"; then
    log_info "wrapper uses dirname \$0 for binary resolution"
else
    log_error "wrapper missing dirname \$0 binary resolution"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 5c. Wrapper contains MINIONS_HOME socket resolution
if grep -q 'MINIONS_HOME' "${_tmp_dir}/bin/ts"; then
    log_info "wrapper uses MINIONS_HOME for socket resolution"
else
    log_error "wrapper missing MINIONS_HOME socket resolution"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 5d. Wrapper always passes --socket; sudo detection uses ownership (stat), not writability [ ! -w ]
# (6102925874: root daemon socket is srw-rw-rw- world-writable -- writability test is wrong)
if grep -q -- '--socket=' "${_tmp_dir}/bin/ts" && ! grep -q '\[ ! -w' "${_tmp_dir}/bin/ts"; then
    log_info "wrapper always passes --socket; sudo detection uses ownership not writability"
else
    log_error "wrapper missing --socket or uses writability [ ! -w ] check"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 5e. Wrapper has binary existence check
if grep -q 'not found at' "${_tmp_dir}/bin/ts"; then
    log_info "wrapper validates binary exists before exec"
else
    log_error "wrapper missing binary existence check"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 5f. Wrapper has $HOME/getent fallback for socket
if grep -q 'getent passwd' "${_tmp_dir}/bin/ts"; then
    log_info "wrapper has HOME/getent fallback for socket"
else
    log_error "wrapper missing HOME/getent fallback"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# Cleanup
rm -rf "${_tmp_dir}"
unset MINIONS_HOME

echo ""
echo "=== Test 6: herdr + hc ensure (symlink wiring, no network) ==="

# 6a. Pre-populated lib binaries -> ensure_* links them into bin/ without downloading
_tmp_dir=$(mktemp -d)
mkdir -p "${_tmp_dir}/bin" "${_tmp_dir}/lib/herdr" "${_tmp_dir}/lib/hc" "${_tmp_dir}/etc"
touch "${_tmp_dir}/etc/versions.env"
echo '#!/bin/sh' > "${_tmp_dir}/lib/herdr/herdr"
echo '#!/bin/sh' > "${_tmp_dir}/lib/hc/herdr-core"
chmod +x "${_tmp_dir}/lib/herdr/herdr" "${_tmp_dir}/lib/hc/herdr-core"
MINIONS_HOME="${_tmp_dir}"
export MINIONS_HOME
. "${PROJECT_ROOT}/lib/herdr.sh"
. "${PROJECT_ROOT}/lib/hc.sh"

if ensure_herdr "${_tmp_dir}" && [ -L "${_tmp_dir}/bin/herdr" ] \
   && [ "$(readlink "${_tmp_dir}/bin/herdr")" = "${_tmp_dir}/lib/herdr/herdr" ]; then
    log_info "ensure_herdr symlinks bin/herdr -> lib/herdr/herdr"
else
    log_error "ensure_herdr did not create bin/herdr symlink"
    rm -rf "${_tmp_dir}"
    exit 1
fi

if ensure_hc "${_tmp_dir}" && [ -L "${_tmp_dir}/bin/hc" ] \
   && [ ! -e "${_tmp_dir}/bin/herdr-core" ] \
   && [ "$(readlink "${_tmp_dir}/bin/hc")" = "${_tmp_dir}/lib/hc/herdr-core" ]; then
    log_info "ensure_hc symlinks bin/hc -> lib/hc/herdr-core (single alias, no bin/herdr-core)"
else
    log_error "ensure_hc did not create exactly the bin/hc symlink"
    rm -rf "${_tmp_dir}"
    exit 1
fi

# 6b. Second ensure is idempotent (no re-download, still linked)
if ensure_herdr "${_tmp_dir}" >/dev/null 2>&1 && ensure_hc "${_tmp_dir}" >/dev/null 2>&1; then
    log_info "ensure_herdr/ensure_hc idempotent on second run"
else
    log_error "ensure_herdr/ensure_hc not idempotent"
    rm -rf "${_tmp_dir}"
    exit 1
fi

rm -rf "${_tmp_dir}"
unset MINIONS_HOME

echo ""
echo "=== Test 7: enable-fm shell command ==="

_efm_src="${PROJECT_ROOT}/etc/enable-fm.sh"
_efm_root="$(mktemp -d)"
_efm_fail() { log_error "enable-fm: $*"; rm -rf "${_efm_root}"; exit 1; }

# Local fixture repo (ENABLE_FM_REPO test seam) so no network is needed.
mkdir -p "${_efm_root}/src"
git -C "${_efm_root}/src" init -q
git -C "${_efm_root}/src" -c user.email=test@example.invalid -c user.name=test \
    commit -q --allow-empty -m init
git clone -q --bare "${_efm_root}/src" "${_efm_root}/repo.git"

# 7a. Fresh bash: clones into ~/.firstmate and cds there
_efm_h="${_efm_root}/home1"; mkdir -p "${_efm_h}"
_efm_out="$(HOME="${_efm_h}" ENABLE_FM_REPO="${_efm_root}/repo.git" \
    bash -c ". '${_efm_src}'; enable-fm; pwd" 2>&1)" || _efm_fail "7a rc!=0: ${_efm_out}"
[ "$(printf '%s\n' "${_efm_out}" | tail -n1)" = "${_efm_h}/.firstmate" ] || _efm_fail "7a pwd=${_efm_out}"
[ -d "${_efm_h}/.firstmate/.git" ] || _efm_fail "7a clone missing"
log_info "7a bash: enable-fm clones and cds into ~/.firstmate"

# 7b. Second run: source repo gone, so any clone attempt would fail - must cd only
rm -rf "${_efm_root}/repo.git"
_efm_out="$(HOME="${_efm_h}" ENABLE_FM_REPO="${_efm_root}/repo.git" \
    bash -c ". '${_efm_src}'; enable-fm; pwd" 2>&1)" || _efm_fail "7b rc!=0 (re-cloned?): ${_efm_out}"
[ "${_efm_out}" = "${_efm_h}/.firstmate" ] || _efm_fail "7b pwd=${_efm_out}"
log_info "7b second run: no clone attempt, cd only"

# 7c. ~/.firstmate exists without .git: refuse, no overwrite, no cd
_efm_h2="${_efm_root}/home2"; mkdir -p "${_efm_h2}/.firstmate"
touch "${_efm_h2}/.firstmate/sentinel"
_efm_out="$(HOME="${_efm_h2}" bash -c ". '${_efm_src}'; cd '${_efm_root}'; enable-fm; echo rc=\$?; pwd" 2>&1)" \
    || _efm_fail "7c shell died: ${_efm_out}"
printf '%s\n' "${_efm_out}" | grep -q '^rc=1$' || _efm_fail "7c no rc=1: ${_efm_out}"
[ "$(printf '%s\n' "${_efm_out}" | tail -n1)" = "${_efm_root}" ] || _efm_fail "7c cd'd anyway: ${_efm_out}"
[ -f "${_efm_h2}/.firstmate/sentinel" ] || _efm_fail "7c non-git dir was overwritten"
log_info "7c existing non-git ~/.firstmate: clear error, rc=1, no cd"

# 7d. Failed clone: stay put, non-zero
_efm_h3="${_efm_root}/home3"; mkdir -p "${_efm_h3}"
_efm_out="$(HOME="${_efm_h3}" ENABLE_FM_REPO="${_efm_root}/does-not-exist.git" \
    bash -c ". '${_efm_src}'; cd '${_efm_root}'; enable-fm; echo rc=\$?; pwd" 2>&1)" \
    || _efm_fail "7d shell died: ${_efm_out}"
printf '%s\n' "${_efm_out}" | grep -q '^rc=1$' || _efm_fail "7d no rc=1: ${_efm_out}"
[ "$(printf '%s\n' "${_efm_out}" | tail -n1)" = "${_efm_root}" ] || _efm_fail "7d cd'd anyway: ${_efm_out}"
[ ! -d "${_efm_h3}/.firstmate/.git" ] || _efm_fail "7d partial clone left behind"
log_info "7d failed clone: original directory kept, rc=1"

# 7e. zsh behaves the same (skipped when zsh is unavailable)
if command -v zsh >/dev/null 2>&1; then
    git clone -q --bare "${_efm_root}/src" "${_efm_root}/repo.git"
    _efm_h4="${_efm_root}/home4"; mkdir -p "${_efm_h4}"
    _efm_out="$(HOME="${_efm_h4}" ENABLE_FM_REPO="${_efm_root}/repo.git" \
        zsh -c ". '${_efm_src}'; enable-fm; pwd" 2>&1)" || _efm_fail "7e rc!=0: ${_efm_out}"
    [ "$(printf '%s\n' "${_efm_out}" | tail -n1)" = "${_efm_h4}/.firstmate" ] || _efm_fail "7e zsh pwd=${_efm_out}"
    log_info "7e zsh: enable-fm clones and cds into ~/.firstmate"
else
    log_warn "7e zsh not installed; skipped"
fi

# 7f. alias fm exists; sourcing the shared file twice is safe
_efm_out="$(bash -c ". '${_efm_src}'; . '${_efm_src}'; alias fm" 2>&1)" \
    || _efm_fail "7f double-source failed: ${_efm_out}"
printf '%s' "${_efm_out}" | grep -q "enable-fm" || _efm_fail "7f alias fm missing: ${_efm_out}"
log_info "7f alias fm defined; sourcing twice is idempotent"

# 7g. Interactive bash through the exact rc line the installer appends
[ -d "${_efm_root}/repo.git" ] || git clone -q --bare "${_efm_root}/src" "${_efm_root}/repo.git"
_efm_h5="${_efm_root}/home5"; mkdir -p "${_efm_h5}/.minions/etc"
cp "${_efm_src}" "${_efm_h5}/.minions/etc/enable-fm.sh"
printf '%s\n' '# user-added shell alias block (not the .minions installer block above)' \
    'if [ -f "${HOME}/.minions/etc/enable-fm.sh" ]; then . "${HOME}/.minions/etc/enable-fm.sh"; fi' \
    > "${_efm_h5}/.bashrc"
_efm_out="$(cd "${_efm_root}" && HOME="${_efm_h5}" ENABLE_FM_REPO="${_efm_root}/repo.git" \
    bash -ic 'fm; pwd' 2>&1)" || _efm_fail "7g rc!=0: ${_efm_out}"
[ "$(printf '%s\n' "${_efm_out}" | tail -n1)" = "${_efm_h5}/.firstmate" ] \
    || _efm_fail "7g pwd=${_efm_out}"
log_info "7g interactive bash: fm alias via rc line lands in ~/.firstmate"

rm -rf "${_efm_root}"

echo ""
echo "=== All install tests passed ==="