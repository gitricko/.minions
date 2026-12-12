#!/usr/bin/env bash
# self-check.sh -- .minions boot-time health diagnostics
# Ported from hermes-codespace, adapted for .minions.
#
# Probes all components of the .minions stack and produces a
# human-readable health report + machine-parseable JSON summary.
#
# Flags:
#   --ci  -- skip service port probes (no services in CI), only validate
#            file/symlink/config existence.
#
# Exit codes:
#   0  -- all checks passed (or only warnings)
#   1  -- one or more warnings (disk, cron, missing optional)
#   2  -- one or more critical failures (missing required files, broken symlinks)

set -euo pipefail

# ── Config ──────────────────────────────────────────────────────────────────
CI_MODE=false
[ "${1:-}" = "--ci" ] && CI_MODE=true

SKIP_CHECKS="${MINIONS_SKIP_CHECKS:-}"
DISK_WARN_PCT="${MINIONS_DISK_WARN_PCT:-85}"

HERMES_CONFIG="${HERMES_CONFIG:-$HOME/.hermes/config.yaml}"
REPORT_FILE="${CI_LOGS_DIR:-/tmp}/health-report.json"
MINIONS_HOME="${MINIONS_HOME:-$HOME/.minions}"

# Colours (disabled if stderr is not a terminal, e.g. CI)
if [ -t 2 ]; then
  GREEN='\033[0;32m'
  YELLOW='\033[1;33m'
  RED='\033[0;31m'
  BOLD='\033[1m'
  NC='\033[0m'
else
  GREEN=''; YELLOW=''; RED=''; BOLD=''; NC=''
fi

# ── State ────────────────────────────────────────────────────────────────────
CRITICAL=0
WARNINGS=0
JSON_RESULTS='[]'
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# ── Helpers ──────────────────────────────────────────────────────────────────
_ok()   { local label="$1" msg="$2"; printf "  ${GREEN}✅${NC} %-18s %s\n" "$label" "$msg"; }
_warn() { local label="$1" msg="$2"; printf "  ${YELLOW}⚠️ ${NC}%-18s %s\n" "$label" "$msg"; ((WARNINGS++)) || true; }
_fail() { local label="$1" msg="$2"; printf "  ${RED}❌${NC} %-18s %s\n" "$label" "$msg"; ((CRITICAL++)) || true; }

json_add() {
  local name="$1" status="$2" message="$3" detail="${4:-null}"
  # Write detail JSON to temp file using printf to avoid shell expansion of true/false/null
  local detail_file=$(mktemp)
  printf '%s\n' "$detail" > "$detail_file"
  
  JSON_RESULTS=$(python3 -c "
import json, sys
results = json.loads(sys.argv[1])
with open(sys.argv[4], 'r') as f:
    detail_content = f.read().strip()
detail_obj = json.loads(detail_content) if detail_content != 'null' else None
results.append({
    'name': sys.argv[2],
    'status': sys.argv[3],
    'message': sys.argv[5].replace('\\\\', '\\\\\\\\').replace('\"', '\\\\\"'),
    'detail': detail_obj
})
print(json.dumps(results))
" "$JSON_RESULTS" "$name" "$status" "$detail_file" "$message")
  
  rm -f "$detail_file"
}

should_skip() {
  local name="$1"
  [ -z "$SKIP_CHECKS" ] && return 1
  for s in $(echo "$SKIP_CHECKS" | tr ',' ' '); do
    [ "$s" = "$name" ] && return 0
  done
  return 1
}

section() {
  echo ""
  echo " ${BOLD}$1${NC}"
  echo " ───────────────────────────────────────────────"
}

# ── Banner ───────────────────────────────────────────────────────────────────
echo ""
echo " ════════════════════════════════════════════════════════════"
echo "  ${BOLD}.MINIONS HEALTH REPORT${NC}"
echo "  $(date -u)"
[ "$CI_MODE" = "true" ] && echo "  ${YELLOW}CI MODE -- service ports skipped${NC}"
echo " ════════════════════════════════════════════════════════════"

# ── 1. Services ──────────────────────────────────────────────────────────────
section "Services"

if ! should_skip "services" && [ "$CI_MODE" = "false" ]; then
  for pair in "7352:9Router" "20128:OmniRoute"; do
    PORT="${pair%%:*}"
    NAME="${pair##*:}"
    RESPONDED=false

    for _attempt in 1 2 3 4 5 6; do
      HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "http://localhost:${PORT}" 2>/dev/null || HTTP_CODE="000")
      HTTP_CODE=$(echo "$HTTP_CODE" | tr -d '[:space:]')
      if [ -n "$HTTP_CODE" ] && [ "$HTTP_CODE" != "000" ]; then
        RESPONDED=true
        break
      fi
      sleep 5
    done

    if [ "$RESPONDED" = "true" ]; then
      _ok "$NAME" ":$PORT -- HTTP ${HTTP_CODE}"
      json_add "service:${NAME}" "ok" "HTTP ${HTTP_CODE}" "{\"port\":${PORT},\"http_code\":${HTTP_CODE}}"
    else
      _fail "$NAME" ":$PORT -- no response"
      json_add "service:${NAME}" "fail" "no response" "{\"port\":${PORT}}"
    fi
  done
elif [ "$CI_MODE" = "true" ]; then
  echo "   (skipped -- CI mode)"
else
  echo "   (skipped)"
fi

# ── 2. Models ────────────────────────────────────────────────────────────────
section "Models"

if ! should_skip "models" && [ "$CI_MODE" = "false" ]; then
  models_json=$(curl -s --max-time 5 "http://localhost:20128/v1/models" 2>/dev/null || echo '{}')
  model_count=$(echo "$models_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d.get('data',[])))" 2>/dev/null || echo "0")

  if [ "$model_count" -gt 0 ] 2>/dev/null; then
    _ok "OmniRoute" "${model_count} models available"
    json_add "models" "ok" "${model_count} models" "{\"count\":${model_count}}"
  else
    _warn "OmniRoute" "no models from /v1/models"
    json_add "models" "warn" "no models" "{\"count\":0}"
  fi
elif [ "$CI_MODE" = "true" ]; then
  echo "   (skipped -- CI mode)"
else
  echo "   (skipped)"
fi

# 9Router model count
models_json=$(curl -s --max-time 5 "http://localhost:7352/v1/models" 2>/dev/null || echo '{}')
model_count=$(echo "$models_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d.get('data',[])))" 2>/dev/null || echo "0")

if [ "$model_count" -gt 0 ] 2>/dev/null; then
    _ok "9Router" "${model_count} models available"
    json_add "models" "ok" "${model_count} models" "{\"count\":${model_count}}"
else
    _warn "9Router" "no models returned from /v1/models (may still be starting)"
    json_add "models" "warn" "no models returned (may still be booting)" "{\"count\":0}"
fi

# ── 3. Mnemon ────────────────────────────────────────────────────────────────
section "Mnemon"

if ! should_skip "mnemon"; then
  mnemon_version=$(mnemon --version 2>/dev/null || echo "not-found")

  if [ "$mnemon_version" != "not-found" ]; then
    _ok "Binary" "${mnemon_version}"
    json_add "mnemon:binary" "ok" "mnemon ${mnemon_version}" "{\"version\":\"${mnemon_version}\"}"
  else
    _warn "Binary" "mnemon not found in PATH"
    json_add "mnemon:binary" "warn" "mnemon not found" "{}"
  fi

  mnemon_db=$(find "$HOME" -maxdepth 3 -name ".mnemon" -type d 2>/dev/null | head -1) || true
  if [ -n "$mnemon_db" ]; then
    _ok "Database" "found at ${mnemon_db}"
    json_add "mnemon:db" "ok" "db at ${mnemon_db}" "{\"path\":\"${mnemon_db}\"}"
  else
    _warn "Database" "no .mnemon dir (created on first use)"
    json_add "mnemon:db" "warn" "no .mnemon dir" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── 3b. Tailscale (default, skip if not installed -- not a warning) ─────────
section "Tailscale"

if ! should_skip "tailscale"; then
  _ts_bin=""
  if [ -x "${MINIONS_HOME}/bin/tailscale" ]; then _ts_bin="${MINIONS_HOME}/bin/tailscale"
  elif command -v tailscale >/dev/null 2>&1; then _ts_bin="$(command -v tailscale)"
  fi
  _tsd_bin=""
  if [ -x "${MINIONS_HOME}/bin/tailscaled" ]; then _tsd_bin="${MINIONS_HOME}/bin/tailscaled"
  elif command -v tailscaled >/dev/null 2>&1; then _tsd_bin="$(command -v tailscaled)"
  fi
  if [ -z "${_ts_bin}" ] && [ -z "${_tsd_bin}" ]; then
    echo "   (not installed -- skip, install with: ~/.minions/install.sh  [default]  or  ~/.minions/install.sh --no-tailscale to skip)"
    json_add "tailscale:installed" "ok" "not installed -- skip" "{}"
  else
    # Managed socket probe (guarded, no set -e abort) -- use --socket (TAILSCALE_SOCKET env not honoured by v1.104.1)
    _ts_socket="${MINIONS_HOME}/var/run/tailscaled.sock"
    _ts_cli="${_ts_bin:-tailscale}"
    _ts_mode="userspace"
    _ts_sock_uid=$(stat -c %u "${_ts_socket}" 2>/dev/null || stat -f %u "${_ts_socket}" 2>/dev/null || true)
    if [ -S "${_ts_socket}" ] && [ -n "${_ts_sock_uid:-}" ] && [ "${_ts_sock_uid}" != "$(id -u)" ]; then _ts_mode="kernel"; elif [ -f "${MINIONS_HOME}/etc/tailscale.env" ]; then _ts_mode="userspace"; fi
    unset _ts_sock_uid
    set +e
    if [ -n "${_ts_socket}" ] && [ -S "${_ts_socket}" ]; then
      _ts_sock_uid2=$(stat -c %u "${_ts_socket}" 2>/dev/null || stat -f %u "${_ts_socket}" 2>/dev/null || true)
      if [ -n "${_ts_sock_uid2:-}" ] && [ "${_ts_sock_uid2}" != "$(id -u)" ] && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        _ts_out="$(sudo -n "${_ts_cli}" --socket="${_ts_socket}" status 2>&1 || true)"
        _ts_rc=$?; case "${_ts_out}" in *"Logged out."*) _ts_rc=0 ;; esac
      else
        "${_ts_cli}" --socket="${_ts_socket}" status >/dev/null 2>&1
        _ts_rc=$?
      fi
    else
      "${_ts_cli}" status >/dev/null 2>&1
      _ts_rc=$?
    fi
    set -e
    if [ "${_ts_rc:-1}" -eq 0 ]; then
      if [ "${_ts_mode}" = "kernel" ]; then _ok "Tailscale" "installed, status ok (kernel)"; json_add "tailscale:status" "ok" "status ok (kernel)" "{}"
      else
        if [ -f "${MINIONS_HOME}/etc/tailscale.env" ]; then _ok "Tailscale" "installed, status ok (userspace -- proxy :1056)"; json_add "tailscale:status" "ok" "status ok (userspace -- proxy :1056)" "{}"
        else _ok "Tailscale" "installed, status ok"; json_add "tailscale:status" "ok" "status ok" "{}"; fi
      fi
    elif pgrep -f "[t]ailscaled" >/dev/null 2>&1; then
      if [ "${_ts_mode}" = "kernel" ]; then _ok "Tailscale" "installed, daemon running (kernel, not yet logged in)"; json_add "tailscale:status" "ok" "daemon running (kernel)" "{}"
      else _ok "Tailscale" "installed, daemon running (not yet logged in)"; json_add "tailscale:status" "ok" "daemon running" "{}"; fi
    else
      _warn "Tailscale" "installed but not running -- run: ts up"
      json_add "tailscale:status" "warn" "not running" "{}"
    fi
    unset _ts_bin _tsd_bin _ts_socket _ts_cli _ts_rc _ts_out _ts_mode
    unset _ts_sock_uid _ts_sock_uid2
  fi
else
  echo "   (skipped)"
fi

# ── 3c. Herdr (herdr CLI + hc, skip if not installed -- not a warning) ─────
section "Herdr"

if ! should_skip "herdr"; then
  _hd_bin=""
  if [ -x "${MINIONS_HOME}/bin/herdr" ]; then _hd_bin="${MINIONS_HOME}/bin/herdr"
  elif command -v herdr >/dev/null 2>&1; then _hd_bin="$(command -v herdr)"
  fi
  _hc_bin=""
  if [ -x "${MINIONS_HOME}/bin/hc" ]; then _hc_bin="${MINIONS_HOME}/bin/hc"
  elif command -v hc >/dev/null 2>&1; then _hc_bin="$(command -v hc)"
  fi
  if [ -z "${_hd_bin}" ] && [ -z "${_hc_bin}" ]; then
    echo "   (not installed -- skip, install with: ~/.minions/install.sh  [default]  or  ~/.minions/install.sh --no-herdr / --no-hc to skip)"
    json_add "herdr:installed" "ok" "not installed -- skip" "{}"
  else
    set +e
    _hd_ver=""
    if [ -n "${_hd_bin}" ]; then _hd_ver=$("${_hd_bin}" --version 2>&1 | head -1); fi
    _hc_ver=""
    if [ -n "${_hc_bin}" ]; then _hc_ver=$("${_hc_bin}" --version 2>&1 | head -1); fi
    set -e
    # Gate each row on its own binary: --no-herdr / --no-hc leaves one half absent,
    # and the absent half must report not-installed, never "installed".
    if [ -n "${_hd_bin}" ]; then
      if [ -n "${_hd_ver}" ]; then _ok "herdr" "${_hd_ver}"; json_add "herdr:cli" "ok" "${_hd_ver}" "{}"
      else _ok "herdr" "installed"; json_add "herdr:cli" "ok" "installed" "{}"; fi
    else
      echo "   (herdr not installed -- skip)"
      json_add "herdr:cli" "ok" "not installed -- skip" "{}"
    fi
    if [ -n "${_hc_bin}" ]; then
      if [ -n "${_hc_ver}" ]; then _ok "hc" "${_hc_ver}"; json_add "hc:cli" "ok" "${_hc_ver}" "{}"
      else _ok "hc" "installed"; json_add "hc:cli" "ok" "installed" "{}"; fi
    else
      echo "   (hc not installed -- skip)"
      json_add "hc:cli" "ok" "not installed -- skip" "{}"
    fi
  fi
  unset _hd_bin _hc_bin _hd_ver _hc_ver
else
  echo "   (skipped)"
fi

# ── 4. Ollama (mnemon embeddings) ────────────────────────────────────────
section "Ollama"

if ! should_skip "ollama"; then
  # 1. Binary
  if command -v ollama >/dev/null 2>&1; then
    _ok "Binary" "$(ollama --version 2>/dev/null || echo 'installed')"
    json_add "ollama:binary" "ok" "$(ollama --version 2>/dev/null || echo 'installed')" "{}"
  else
    _fail "Binary" "ollama not in PATH"
    json_add "ollama:binary" "fail" "ollama not in PATH" "{}"
  fi

  # 2. API responds
  OLLAMA_API=$(curl -s --max-time 5 http://localhost:11434/api/tags 2>/dev/null || echo "")
  if [ -n "$OLLAMA_API" ]; then
    _ok "API" "responding on :11434"
    json_add "ollama:api" "ok" "responding on :11434" "{}"
  else
    _fail "API" "no response from :11434"
    json_add "ollama:api" "fail" "no response from :11434" "{}"
  fi

  # 3. Model listed -- retry up to 15s (server may still be scanning models)
  MODEL_LISTED=0
  for _attempt in 1 2 3 4 5; do
    MODEL_LISTED=$(ollama list 2>/dev/null | grep -c "nomic-embed-text" || true)
    [ -z "$MODEL_LISTED" ] && MODEL_LISTED=0
    [ "$MODEL_LISTED" -gt 0 ] && break
    sleep 3
  done
  if [ "$MODEL_LISTED" -gt 0 ]; then
    _ok "Model" "nomic-embed-text available"
    json_add "ollama:model" "ok" "nomic-embed-text available" "{}"
  else
    # Filesystem fallback: check if model files exist on disk (server may be slow to load)
    MODEL_MANIFEST="$HOME/.ollama/models/manifests/registry.ollama.ai/library/nomic-embed-text/latest"
    if [ -f "$MODEL_MANIFEST" ]; then
      _warn "Model" "nomic-embed-text on disk but not listed by server (loading slow)"
      json_add "ollama:model" "warn" "nomic-embed-text on disk but not listed" "{}"
    else
      _warn "Model" "nomic-embed-text not found on disk"
      json_add "ollama:model" "warn" "nomic-embed-text not found" "{}"
    fi
  fi

  # 4. Embedding generation -- retry after model check (model may have loaded during retries above)
  EMBED_RESULT=""
  for _attempt in 1 2 3; do
    EMBED_RESULT=$(curl -s --max-time 30 -X POST http://localhost:11434/api/embed \
      -d '{"model":"nomic-embed-text","input":"hello world"}' 2>/dev/null || echo "")
    if echo "$EMBED_RESULT" | grep -q '"embeddings"'; then
      break
    fi
    sleep 3
  done
  if echo "$EMBED_RESULT" | grep -q '"embeddings"'; then
    EMBED_DIM=$(echo "$EMBED_RESULT" | python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d['embeddings'][0]))" 2>/dev/null || echo "?")
    _ok "Embedding" "generated (dim=${EMBED_DIM})"
    json_add "ollama:embedding" "ok" "generated (dim=${EMBED_DIM})" "{}"
  else
    _warn "Embedding" "failed to generate embedding (non-critical)"
    json_add "ollama:embedding" "warn" "failed to generate embedding" "{}"
  fi

  # 5. Mnemon embedding integration
  if command -v mnemon >/dev/null 2>&1; then
    MNEMON_EMBED_STATUS=$(mnemon embed --status 2>/dev/null || echo "")
    if [ -n "$MNEMON_EMBED_STATUS" ] && echo "$MNEMON_EMBED_STATUS" | grep -q '"embedding_available": true'; then
      EMBED_COV=$(echo "$MNEMON_EMBED_STATUS" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('coverage','?'))" 2>/dev/null || echo "?")
      EMBED_CNT=$(echo "$MNEMON_EMBED_STATUS" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('embedded',0))" 2>/dev/null || echo "0")
      _ok "Mnemon Embed" "available (coverage=${EMBED_COV}, embedded=${EMBED_CNT})"
      json_add "mnemon:embedding" "ok" "available (coverage=${EMBED_COV}, embedded=${EMBED_CNT})" "$MNEMON_EMBED_STATUS"
    elif echo "$MNEMON_EMBED_STATUS" | grep -q '"embedding_available": false'; then
      _warn "Mnemon Embed" "not available (Ollama not configured for mnemon)"
      json_add "mnemon:embedding" "warn" "not available (Ollama not configured for mnemon)" "$MNEMON_EMBED_STATUS"
    else
      _warn "Mnemon Embed" "status check failed or unknown output"
      json_add "mnemon:embedding" "warn" "status check failed" "$MNEMON_EMBED_STATUS"
    fi
  else
    _warn "Mnemon Embed" "mnemon binary not found, skipping embed status"
    json_add "mnemon:embedding" "warn" "mnemon binary not found" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── 5. Hermes config ─────────────────────────────────────────────────────────
section "Hermes"

if ! should_skip "hermes"; then
  if [ -f "$HERMES_CONFIG" ]; then
    cfg_model=$(grep -A2 '^model:' "$HERMES_CONFIG" 2>/dev/null | grep 'default' | head -1 | sed 's/.*default: *//' || echo "")
    cfg_provider=$(grep -A2 '^model:' "$HERMES_CONFIG" 2>/dev/null | grep 'provider' | head -1 | sed 's/.*provider: *//' || echo "")

    if [ -n "$cfg_model" ]; then
      _ok "Config" "model=${cfg_model}, provider=${cfg_provider:-unset}"
      json_add "hermes:config" "ok" "model=$cfg_model, provider=$cfg_provider" "{\"model\":\"${cfg_model}\",\"provider\":\"${cfg_provider}\"}"
    else
      _warn "Config" "model not set (fresh install?)"
      json_add "hermes:config" "warn" "model not configured" "{}"
    fi
  else
    _fail "Config" "no config at ${HERMES_CONFIG}"
    json_add "hermes:config" "fail" "config not found" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── 5b. Claude Code (CLI version + gateway config) ───────────────────────
section "Claude Code"

if ! should_skip "claude"; then
  _cl_bin=""
  if [ -x "${MINIONS_HOME}/bin/claude" ]; then _cl_bin="${MINIONS_HOME}/bin/claude"
  elif command -v claude >/dev/null 2>&1; then _cl_bin="$(command -v claude)"
  fi
  if [ -z "${_cl_bin}" ]; then
    echo "   (not installed -- skip, install with: ~/.minions/install.sh  [default]  or  ~/.minions/install.sh --no-claude to skip)"
    json_add "claude:installed" "ok" "not installed -- skip" "{}"
  else
    set +e
    _cl_ver=$("${_cl_bin}" --version 2>&1 | head -1)
    set -e
    if [ -n "${_cl_ver}" ]; then _ok "claude" "${_cl_ver}"; json_add "claude:cli" "ok" "${_cl_ver}" "{}"
    else _ok "claude" "installed"; json_add "claude:cli" "ok" "installed" "{}"; fi
    # Gateway config probe -- non-fatal (warn, never critical), like Pi/Hermes
    # sibling checks for optional components.
    if [ -f "${HOME}/.claude/settings.json" ]; then
      _cl_base=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('env',{}).get('ANTHROPIC_BASE_URL',''))" "${HOME}/.claude/settings.json" 2>/dev/null || echo "")
      if [ -n "${_cl_base}" ]; then
        _ok "Config" "base_url=${_cl_base}"
        json_add "claude:config" "ok" "base_url=${_cl_base}" "{\"base_url\":\"${_cl_base}\"}"
      else
        _warn "Config" "ANTHROPIC_BASE_URL not set in ~/.claude/settings.json (re-run boot.sh)"
        json_add "claude:config" "warn" "gateway not configured" "{}"
      fi
    else
      _warn "Config" "no config at ${HOME}/.claude/settings.json (re-run install.sh)"
      json_add "claude:config" "warn" "config not found" "{}"
    fi
  fi
  unset _cl_bin _cl_ver _cl_base
else
  echo "   (skipped)"
fi

# ── 5. Disk ──────────────────────────────────────────────────────────────────
section "Disk"

if ! should_skip "disk"; then
  disk_raw=$(df "$HOME" 2>/dev/null | tail -1 || true)
  if [ -n "$disk_raw" ]; then
    disk_pct=$(echo "$disk_raw" | awk '{print $5}' | tr -d '%')
    disk_avail=$(echo "$disk_raw" | awk '{print $4}')

    if [ -n "$disk_avail" ] && [[ "$disk_avail" =~ ^[0-9]+$ ]]; then
      disk_avail_gb=$(( disk_avail / 1024 / 1024 ))
    else
      disk_avail_gb="$disk_avail"
    fi

    if [ "$disk_pct" -ge 95 ] 2>/dev/null; then
      _fail "Usage" "${disk_pct}% used (${disk_avail_gb}G free) -- CRITICAL"
      json_add "disk" "fail" "${disk_pct}% used" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb}}"
    elif [ "$disk_pct" -ge "$DISK_WARN_PCT" ] 2>/dev/null; then
      _warn "Usage" "${disk_pct}% used (${disk_avail_gb}G free) -- threshold: ${DISK_WARN_PCT}%"
      json_add "disk" "warn" "${disk_pct}% used" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb}}"
    else
      _ok "Usage" "${disk_pct}% used (${disk_avail_gb}G free)"
      json_add "disk" "ok" "${disk_pct}% used" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb}}"
    fi
  else
    _warn "Usage" "could not read disk stats"
    json_add "disk" "warn" "df failed" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── 6. Memory ────────────────────────────────────────────────────────────────
section "Memory"

if ! should_skip "memory"; then
  mem_raw=$(free -m 2>/dev/null | grep "^Mem:" || true)
  if [ -n "$mem_raw" ]; then
    mem_total=$(echo "$mem_raw" | awk '{print $2}')
    mem_used=$(echo "$mem_raw" | awk '{print $3}')
    mem_pct=$(( mem_used * 100 / mem_total ))

    if [ "$mem_pct" -ge 90 ] 2>/dev/null; then
      _warn "Usage" "${mem_pct}% used (${mem_used}M / ${mem_total}M)"
      json_add "memory" "warn" "${mem_pct}% used" "{\"used_pct\":${mem_pct}}"
    else
      _ok "Usage" "${mem_pct}% used (${mem_used}M / ${mem_total}M)"
      json_add "memory" "ok" "${mem_pct}% used" "{\"used_pct\":${mem_pct}}"
    fi
  else
    _warn "Usage" "could not read memory stats"
    json_add "memory" "warn" "free -m failed" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── 7. Persistence (symlinks) ───────────────────────────────────────────────
section "Persistence"

if ! should_skip "persistence"; then

  # 7a. Skills: ~/.minions/skills -> MINIONS_REPO_ROOT/skills (symlink in dev, copied in standalone)
  if [ -d "${MINIONS_HOME}/skills" ] || [ -L "${MINIONS_HOME}/skills" ]; then
    if [ -L "${MINIONS_HOME}/skills" ]; then
      if [ ! -e "${MINIONS_HOME}/skills" ]; then
        _fail "Skills" "broken symlink at ${MINIONS_HOME}/skills -> $(readlink "${MINIONS_HOME}/skills")"
        json_add "skills_symlink" "fail" "broken symlink" "{}"
      else
        _ok "Skills" "symlink -> $(readlink "${MINIONS_HOME}/skills")"
        json_add "skills_symlink" "ok" "symlink correct" "{\"target\":\"$(readlink "${MINIONS_HOME}/skills")\"}"
      fi
    else
      _ok "Skills" "${MINIONS_HOME}/skills exists (copied in standalone mode)"
      json_add "skills_symlink" "ok" "skills dir exists (copied)" "{}"
    fi
  else
    _warn "Skills" "knowledge not installed (${MINIONS_HOME}/skills missing)"
    json_add "skills_symlink" "warn" "knowledge not installed" "{}"
  fi

  # 7b. Wiki: ~/.minions/wiki -> MINIONS_REPO_ROOT/wiki (symlink in dev, copied in standalone)
  if [ -d "${MINIONS_HOME}/wiki" ] || [ -L "${MINIONS_HOME}/wiki" ]; then
    if [ -L "${MINIONS_HOME}/wiki" ]; then
      if [ ! -e "${MINIONS_HOME}/wiki" ]; then
        _fail "Wiki" "broken symlink at ${MINIONS_HOME}/wiki -> $(readlink "${MINIONS_HOME}/wiki")"
        json_add "wiki_symlink" "fail" "broken symlink" "{}"
      else
        _ok "Wiki" "symlink -> $(readlink "${MINIONS_HOME}/wiki")"
        json_add "wiki_symlink" "ok" "symlink correct" "{\"target\":\"$(readlink "${MINIONS_HOME}/wiki")\"}"
      fi
    else
      _ok "Wiki" "${MINIONS_HOME}/wiki exists (copied in standalone mode)"
      json_add "wiki_symlink" "ok" "wiki dir exists (copied)" "{}"
    fi
  else
    _warn "Wiki" "knowledge not installed (${MINIONS_HOME}/wiki missing)"
    json_add "wiki_symlink" "warn" "knowledge not installed" "{}"
  fi

  # 7c. Mnemon: ~/.minions/mnemon -> MINIONS_REPO_ROOT/mnemon (symlink in dev, copied in standalone)
  if [ -d "${MINIONS_HOME}/mnemon" ] || [ -L "${MINIONS_HOME}/mnemon" ]; then
    if [ -L "${MINIONS_HOME}/mnemon" ]; then
      if [ ! -e "${MINIONS_HOME}/mnemon" ]; then
        _fail "Mnemon" "broken symlink at ${MINIONS_HOME}/mnemon -> $(readlink "${MINIONS_HOME}/mnemon")"
        json_add "mnemon_symlink" "fail" "broken symlink" "{}"
      else
        _ok "Mnemon" "symlink -> $(readlink "${MINIONS_HOME}/mnemon")"
        json_add "mnemon_symlink" "ok" "symlink correct" "{\"target\":\"$(readlink "${MINIONS_HOME}/mnemon")\"}"
      fi
    else
      _ok "Mnemon" "${MINIONS_HOME}/mnemon exists (copied in standalone mode)"
      json_add "mnemon_symlink" "ok" "mnemon dir exists (copied)" "{}"
    fi
  else
    _warn "Mnemon" "knowledge not installed (${MINIONS_HOME}/mnemon missing)"
    json_add "mnemon_symlink" "warn" "knowledge not installed" "{}"
  fi

  # 7d. Memories: ~/.minions/memories -> MINIONS_REPO_ROOT/memories (symlink in dev, copied in standalone)
  if [ -d "${MINIONS_HOME}/memories" ] || [ -L "${MINIONS_HOME}/memories" ]; then
    if [ -L "${MINIONS_HOME}/memories" ]; then
      if [ ! -e "${MINIONS_HOME}/memories" ]; then
        _fail "Memories" "broken symlink at ${MINIONS_HOME}/memories -> $(readlink "${MINIONS_HOME}/memories")"
        json_add "memories_symlink" "fail" "broken symlink" "{}"
      else
        _ok "Memories" "symlink -> $(readlink "${MINIONS_HOME}/memories")"
        json_add "memories_symlink" "ok" "symlink correct" "{\"target\":\"$(readlink "${MINIONS_HOME}/memories")\"}"
      fi
    else
      _ok "Memories" "${MINIONS_HOME}/memories exists (copied in standalone mode)"
      json_add "memories_symlink" "ok" "memories dir exists (copied)" "{}"
    fi
  else
    _warn "Memories" "knowledge not installed (${MINIONS_HOME}/memories missing)"
    json_add "memories_symlink" "warn" "knowledge not installed" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── Summary ──────────────────────────────────────────────────────────────────
section "Summary"
echo ""
if [ "$CRITICAL" -gt 0 ]; then
  echo "  ${RED}${BOLD}FAILED${NC} -- ${CRITICAL} critical, ${WARNINGS} warning(s)"
  EXIT_CODE=2
elif [ "$WARNINGS" -gt 0 ]; then
  echo "  ${YELLOW}${BOLD}WARNINGS${NC} -- ${WARNINGS} warning(s), 0 critical"
  EXIT_CODE=1
else
  echo "  ${GREEN}${BOLD}PASSED${NC} -- all checks ok"
  EXIT_CODE=0
fi
echo ""

# ── Write JSON report ────────────────────────────────────────────────────────
rm -f "$REPORT_FILE" 2>/dev/null || true
cat > "$REPORT_FILE" <<EOF || true
{
  "timestamp": "$TIMESTAMP",
  "exit_code": $EXIT_CODE,
  "critical": $CRITICAL,
  "warnings": $WARNINGS,
  "checks": $JSON_RESULTS
}
EOF

echo "  Report saved to: $REPORT_FILE"
exit "$EXIT_CODE"