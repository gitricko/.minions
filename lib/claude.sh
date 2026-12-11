#!/usr/bin/env sh
# lib/claude.sh - Claude Code CLI installation
#
# Install @anthropic-ai/claude-code via npm (mirrors lib/pi.sh) and merge its
# settings.json at the local model gateway (mirrors lib/pi-settings.sh).
#
# Usage: install_claude <version> <install_dir>
install_claude() {
    version=$1
    install_dir=$2

    echo "Installing Claude Code ${version} via npm..."

    # Use npm with custom prefix (like Pi/OmniRoute/9Router)
    npm_prefix="${install_dir}/npm"
    mkdir -p "${npm_prefix}/lib/node_modules"

    npm install "@anthropic-ai/claude-code@${version}" \
        --prefix "${npm_prefix}" \
        --no-audit \
        --no-fund \
        --loglevel error \
        --no-save || {
        # Fallback: retry from inside the prefix dir
        (cd "${npm_prefix}" && npm install "@anthropic-ai/claude-code@${version}" --no-audit --no-fund --loglevel error) || {
            echo "ERROR: Claude Code npm install failed" >&2
            return 1
        }
    }

    # Binary discovery: npm .bin/claude shim -> platform native binary
    # (the package ships bin/claude.exe, a bun-compiled ELF/Mach-O binary)
    claude_binary=""
    for candidate in \
        "${npm_prefix}/node_modules/.bin/claude" \
        "${npm_prefix}/bin/claude" \
        "${npm_prefix}/node_modules/@anthropic-ai/claude-code/bin/claude.exe"; do
        if [ -e "${candidate}" ]; then
            claude_binary="${candidate}"
            break
        fi
    done

    if [ -z "${claude_binary}" ]; then
        echo "ERROR: Claude Code binary not found in ${npm_prefix}" >&2
        find "${npm_prefix}" -name "claude*" 2>/dev/null | head -20 >&2
        return 1
    fi

    echo "Found Claude Code binary at: ${claude_binary}"

    # Fix macOS quarantine (shim dir + the package bin dir holding the real binary)
    fix_macos_quarantine "${npm_prefix}/lib/node_modules/.bin"
    fix_macos_quarantine "${npm_prefix}/node_modules/@anthropic-ai/claude-code/bin"

    # Wrapper script - hardcode MINIONS_HOME at install time (like lib/pi.sh),
    # so it works regardless of whether MINIONS_HOME is exported at runtime.
    cat > "${install_dir}/claude" << EOF
#!/usr/bin/env sh
export PATH="${npm_prefix}/node_modules/.bin:${MINIONS_HOME}/lib/node/bin:\${PATH}"
cd "\${CLAUDE_CWD:-\$PWD}"
exec "${claude_binary}" "\$@"
EOF
    make_executable "${install_dir}/claude"

    # Verify the binary works (bounded timeout)
    if timeout 30 "${install_dir}/claude" --version >/dev/null 2>&1; then
        echo "Claude Code ${version} installed (npm) and linked to ${install_dir}/claude"
    else
        echo "WARNING: Claude Code installed but binary verification (--version) failed or timed out" >&2
    fi
}

# Ensure Claude Code is available
ensure_claude() {
    if [ -x "${MINIONS_HOME}/lib/claude/claude" ]; then
        echo "Claude Code found at ${MINIONS_HOME}/lib/claude/claude"
        # Re-assert the bin symlink (self-heal: a prior partial install can
        # leave the binary without its symlink)
        mkdir -p "${MINIONS_HOME}/bin"
        ln -sf "${MINIONS_HOME}/lib/claude/claude" "${MINIONS_HOME}/bin/claude"
        return 0
    fi

    echo "Claude Code not found, installing via npm..."
    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/etc/versions.env"
    mkdir -p "${MINIONS_HOME}/lib/claude"
    install_claude "${CLAUDECODE_VERSION}" "${MINIONS_HOME}/lib/claude"

    # Create symlink in bin
    mkdir -p "${MINIONS_HOME}/bin"
    ln -sf "${MINIONS_HOME}/lib/claude/claude" "${MINIONS_HOME}/bin/claude"
}

# wire_claude_settings SETTINGS_FILE BASE_URL MODEL API_KEY
#   Merge the local model gateway into Claude Code's settings.json "env" block
#   (ANTHROPIC_BASE_URL/ANTHROPIC_MODEL/ANTHROPIC_API_KEY). Every other key —
#   hooks, permissions, theme, user env entries — is preserved. python3 JSON
#   merge + atomic write, same contract as lib/pi-settings.sh. Idempotent,
#   safe to call on every install and boot.
wire_claude_settings() {
    _CL_SETTINGS_FILE="$1"
    _CL_BASE_URL="$2"
    _CL_MODEL="$3"
    _CL_API_KEY="$4"

    command -v python3 >/dev/null 2>&1 || { log_warn "wire_claude_settings: python3 not found — skipping"; return 1; }
    mkdir -p "$(dirname "${_CL_SETTINGS_FILE}")"

    if ! python3 - "${_CL_SETTINGS_FILE}" "${_CL_BASE_URL}" "${_CL_MODEL}" "${_CL_API_KEY}" <<'PYEOF'
import json
import os
import sys
import tempfile

settings_file, base_url, model, api_key = sys.argv[1:5]

try:
    with open(settings_file, "r", encoding="utf-8") as f:
        data = json.load(f)
except (FileNotFoundError, json.JSONDecodeError, IsADirectoryError, OSError):
    data = {}

env = data.get("env")
if not isinstance(env, dict):
    env = {}
env["ANTHROPIC_BASE_URL"] = base_url
env["ANTHROPIC_MODEL"] = model
env["ANTHROPIC_API_KEY"] = api_key
data["env"] = env

# Atomic write: mkstemp + replace so a kill/disk-full cannot leave a half-written file.
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(settings_file) or ".")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, settings_file)
except BaseException:
    try:
        os.unlink(tmp)
    except Exception:
        pass
    raise
PYEOF
    then
        log_warn "wire_claude_settings: failed to update ${_CL_SETTINGS_FILE}"
        return 1
    fi

    log_info "Wired Claude Code gateway: ${_CL_BASE_URL} (model ${_CL_MODEL}) -> ${_CL_SETTINGS_FILE}"
}
