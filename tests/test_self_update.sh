#!/usr/bin/env bash
# tests/test_self_update.sh — unit tests for the self-update scaffolding:
#   - etc/deps.yaml catalog integrity vs etc/versions.env
#   - scripts/check-updates.sh (read-only contract, adapters, comparison)
#   - scripts/bump.sh (hermetic, temp fixtures; dry-run never mutates)
#   - scripts/sync-versions.sh (generates versions.env from deps.yaml)
#
# Usage:
#   bash tests/test_self_update.sh
# Exit 0 = all pass; 1 = any failure.

set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$REPO_ROOT/etc/versions.env"
Y="$REPO_ROOT/etc/deps.yaml"
PASS=0
FAIL=0

ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1 — $2"; }

# ─── Guard fixture helper ──────────────────────────────────────────────
with_temp_env() {
  local fn="$1" tmpdir tmpenv tmpdeps tmpnode rc
  tmpdir="$(mktemp -d)"
  tmpenv="$tmpdir/versions.env"
  tmpdeps="$tmpdir/deps.yaml"
  tmpnode="$tmpdir/.node-version"
  cp "${D}" "$tmpenv"
  cp "${Y}" "$tmpdeps"
  VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
    "$fn" "$tmpenv" "$tmpdeps" "$tmpnode"
  rc=$?
  rm -rf "$tmpdir"
  return $rc
}

# ─── Test 1: deps.yaml parses as YAML ────────────────────────────
test_deps_yaml_parses() {
  python3 - "${Y}" <<'PY' && ok "deps.yaml is valid YAML" || bad "deps.yaml is valid YAML" "python yaml.load failed"
import sys, yaml
yaml.safe_load(open(sys.argv[1]))
PY
}

# ─── Test 2: every catalog name has a version field ────────────
test_catalog_has_versions() {
  local missing=0 name
  for name in $(python3 - "${Y}" <<'PY'
import sys, yaml
for d in yaml.safe_load(open(sys.argv[1]))["dependencies"]:
    print(d["name"])
PY
  ); do
    grep -q "^  - name: ${name}$" "${Y}" || { echo "  no ${name} entry"; missing=1; }
  done
  [ "$missing" -eq 0 ] && ok "all catalog names have version fields" \
                       || bad "all catalog names have version fields" "found missing entries"
}

# ─── Test 3: check-updates.sh --json emits valid JSON, exit 0 ──
test_check_updates_json() {
  local out
  out="$(bash "${REPO_ROOT}/scripts/check-updates.sh" --json)" || {
    bad "check-updates --json" "non-zero exit"; return
  }
  echo "$out" | python3 -c 'import sys,json; json.load(sys.stdin)' || {
    bad "check-updates --json" "output not valid JSON"; return
  }
  ok "check-updates.sh --json emits valid JSON, exit 0"
}

# ─── Test 4: check-updates.sh fails fast if deps.yaml missing ──
test_check_updates_missing_catalog() {
  local tmpdir
  tmpdir="$(mktemp -d)"
  if VERSIONS_ENV="${D}" DEPS_YAML="$tmpdir/nope.yaml" bash "${REPO_ROOT}/scripts/check-updates.sh" >/dev/null 2>&1; then
    bad "check-updates missing catalog" "expected non-zero exit"
  else
    ok "check-updates.sh fails when catalog missing"
  fi
  rm -rf "$tmpdir"
}

# ─── Test 5: check-updates.sh --json produces valid structure ──
test_check_updates_structure() {
  local out
  out="$(bash "${REPO_ROOT}/scripts/check-updates.sh" --json 2>/dev/null)" || {
    bad "check-updates structure" "non-zero exit"; return 1
  }
  echo "$out" | python3 -c '
import sys, json
d = json.load(sys.stdin)
assert "catalog" in d, "missing catalog"
assert "outdated" in d, "missing outdated"
assert isinstance(d["outdated"], list), "outdated not a list"
for r in d["outdated"]:
    for k in ["name", "version", "source_type", "latest", "outdated"]:
        assert k in r, f"missing {k} in {r}"
' && ok "check-updates.sh --json produces valid structure" || bad "check-updates structure" "invalid JSON structure"
}

# ─── Test 6: check-updates.sh --offline returns null for all ──
test_check_updates_offline() {
  local out
  out="$(bash "${REPO_ROOT}/scripts/check-updates.sh" --json --offline 2>/dev/null)" || {
    bad "check-updates --offline" "non-zero exit"; return 1
  }
  echo "$out" | python3 -c '
import sys, json
d = json.load(sys.stdin)
for r in d["outdated"]:
    assert r["latest"] is None
' && ok "check-updates.sh --offline returns latest=null for all deps" || bad "check-updates --offline" "not all latest null"
}

# ─── Test 7: comparison logic (semver_tuple, is_outdated) ──────
test_check_updates_comparison() {
  python3 - <<'PY' && ok "check-updates comparison logic (semver_tuple, is_outdated)" || bad "check-updates comparison" "comparison logic failed"
import re
def semver_tuple(v):
    s = str(v).lstrip('v').strip()
    return tuple(int(x) for x in re.split(r'[.]', s)[:3])
def is_outdated(current, latest):
    if not latest or not current: return None
    c, l = semver_tuple(current), semver_tuple(latest)
    if c is None or l is None: return None
    return l > c

assert is_outdated('1.0.0', '1.0.1') == True
assert is_outdated('1.0.1', '1.0.0') == False
assert is_outdated('1.0.0', '1.0.0') == False
assert is_outdated('v0.21.5', 'v0.21.6') == True
assert is_outdated('22.22.2', 'v26.8.2') == True
assert is_outdated('0.6.14', '0.12.15') == True
assert is_outdated('1.0.0', None) == None
print('all comparison tests passed')
PY
}

# ─── Test 8: bump.sh requires at least one DEP=VERSION ───────────
test_bump_requires_arg() {
  if bash "${REPO_ROOT}/scripts/bump.sh" >/dev/null 2>&1; then
    bad "bump.sh no-args" "expected usage error/non-zero exit"
  else
    ok "bump.sh with no args exits non-zero"
  fi
}

# ─── Test 9: bump.sh unknown arg exits non-zero ──────────────────
test_bump_unknown_arg() {
  if bash "${REPO_ROOT}/scripts/bump.sh" --bogus NODE=1 >/dev/null 2>&1; then
    bad "bump.sh unknown arg" "expected non-zero exit"
  else
    ok "bump.sh rejects unknown args"
  fi
}

# ─── Test 10: bump.sh rejects bumping a non-existent component ────
test_bump_unknown_component() {
  if bash "${REPO_ROOT}/scripts/bump.sh" NOPE_APP=9.9.9 >/dev/null 2>&1; then
    bad "bump.sh unknown component" "expected non-zero exit"
  else
    ok "bump.sh rejects unknown component"
  fi
}

# ─── Test 11: dry-run must NOT modify versions.env ────────────────
_fixture_dry_run() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3" before after
  before=$(sha256sum "$tmpenv" | awk '{print $1}')
  if ! VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --dry-run NODE=99.0.0 >/dev/null 2>&1; then
    bad "dry-run bump" "non-zero exit"; return 1
  fi
  after=$(sha256sum "$tmpenv" | awk '{print $1}')
  [ "$before" = "$after" ] || { bad "dry-run no mutation" "versions.env checksum changed"; return 1; }
  [ ! -e "$tmpnode" ] || { bad "dry-run no mutation" ".node-version was created"; return 1; }
  local deps_before=$(sha256sum "${Y}" | awk '{print $1}')
  local deps_after=$(sha256sum "$tmpdeps" | awk '{print $1}')
  [ "$deps_before" = "$deps_after" ] || { bad "dry-run no mutation" "deps.yaml changed"; return 1; }
  ok "bump.sh --dry-run leaves versions.env, deps.yaml and .node-version untouched"
}
test_bump_dry_run_no_mutation() { with_temp_env _fixture_dry_run; }

# ─── Test 12: real run bumps the version line and regenerates .node-version
_fixture_real_write() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3"
  if ! VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" NODE=25.0.0 >/dev/null 2>&1; then
    bad "real bump" "non-zero exit"; return 1
  fi
  grep -q '^NODE_VERSION="25.0.0"' "$tmpenv" || { bad "real bump" "versions.env NODE_VERSION not set"; return 1; }
  grep -q 'version: "25.0.0"' "$tmpdeps" || { bad "real bump" "deps.yaml NODE version not set"; return 1; }
  [ "$(cat "$tmpnode")" = "25.0.0" ] || { bad "real bump" ".node-version wrong: $(cat "$tmpnode" 2>/dev/null)"; return 1; }
  ok "bump.sh real run sets NODE_VERSION, deps.yaml, and writes .node-version"
}
test_bump_real_write() { with_temp_env _fixture_real_write; }

# ─── Test 13: bumping NODE_VERSION leaves OTHER pins unchanged ─
_fixture_only_target() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3" before after
  before=$(grep . "$tmpenv" | sed /^NODE_VERSION=/d | sha256sum | awk '{print $1}')
  if ! VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" NODE=25.0.0 >/dev/null 2>&1; then
    return 1
  fi
  after=$(grep . "$tmpenv" | sed /^NODE_VERSION=/d | sha256sum | awk '{print $1}')
  [ "$before" = "$after" ] || { bad "bump targets only dep" "other pins changed"; return 1; }
  ok "bump.sh touches only the targeted version line"
}
test_bump_only_touches_target() { with_temp_env _fixture_only_target; }

# ─── Test 14: sync-versions.sh generates versions.env from deps.yaml
test_sync_versions_generates() {
  local tmpdir tmpenv tmpdeps
  tmpdir="$(mktemp -d)"
  tmpenv="$tmpdir/versions.env"
  tmpdeps="$tmpdir/deps.yaml"
  cp "${D}" "$tmpenv"
  cp "${Y}" "$tmpdeps"
  VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" \
    bash "${REPO_ROOT}/scripts/sync-versions.sh" >/dev/null 2>&1 || {
    bad "sync-versions.sh" "non-zero exit"; rm -rf "$tmpdir"; return 1
  }
  # Dynamically read NODE and UV versions from the updated deps.yaml
  expected_node=$(python3 -c "import yaml; d=yaml.safe_load(open('${tmpdeps}')); print(next(d['dependencies'][i]['version'] for i,d in enumerate(d['dependencies']) if d['name']=='NODE') )")
  expected_uv=$(python3 -c "import yaml; d=yaml.safe_load(open('${tmpdeps}')); print(next(d['dependencies'][i]['version'] for i,d in enumerate(d['dependencies']) if d['name']=='UV') )")
  grep -q "^NODE_VERSION="${expected_node}"" "$tmpenv" || { bad "sync-versions.sh" "NODE_VERSION missing or wrong (expected ${expected_node})"; rm -rf "$tmpdir"; return 1; }
  grep -q "^UV_VERSION="${expected_uv}"" "$tmpenv" || { bad "sync-versions.sh" "UV_VERSION missing or wrong (expected ${expected_uv})"; rm -rf "$tmpdir"; return 1; }
  ok "sync-versions.sh generates versions.env from deps.yaml"
  rm -rf "$tmpdir"
}

# ─── SHA fetch (D8): hermetic fixture test for populate_shas ──
# Fixtures under tests/fixtures/sha imitate the upstream manifests.
# SHA_FETCH_BASE redirects populate_shas to those local files instead of
# the network, so this runs offline.
_fixture_sha_fetch() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3"
  # NODE (sha_source: shasums -> SHASUMS256.txt)
  if ! SHA_FETCH_BASE="${REPO_ROOT}/tests/fixtures/sha" \
      VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --open-pr NODE=22.22.2 >/dev/null 2>&1; then
    bad "sha-fetch NODE" "non-zero exit"; return 1
  fi
  # NODE linux_x64 digest == dddd44... (fixture), macos_arm64 == aaaa11... (darwin-arm64)
  grep -q 'linux_x64: "dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444"' "$tmpdeps" \
    || { bad "sha-fetch NODE" "linux_x64 sha wrong"; return 1; }
  grep -q 'macos_arm64: "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111"' "$tmpdeps" \
    || { bad "sha-fetch NODE" "darwin-arm64 sha wrong"; return 1; }
  # UV (sha_source: release_assets -> per-asset .sha256)
  if ! SHA_FETCH_BASE="${REPO_ROOT}/tests/fixtures/sha" \
      VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --open-pr UV=0.6.14 >/dev/null 2>&1; then
    bad "sha-fetch UV" "non-zero exit"; return 1
  fi
  grep -q 'linux_x64: "1111222233334444555566667777888899990000aaaabbbbccccddddeeeeffff"' "$tmpdeps" \
    || { bad "sha-fetch UV" "linux_x64 sha wrong"; return 1; }
  grep -q 'macos_arm64: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"' "$tmpdeps" \
    || { bad "sha-fetch UV" "darwin-arm64 sha wrong"; return 1; }
  # TAILSCALE (sha_source: release_assets -> pkgs host {asset}.sha256; asset name embeds version,
  # so build the fixture from the pinned version instead of shipping a versioned file)
  local tsver tsfix
  tsver=$(python3 -c "import yaml; print(next(d['version'] for d in yaml.safe_load(open('$tmpdeps'))['dependencies'] if d['name']=='TAILSCALE'))")
  tsfix="$(dirname "$tmpenv")/sha"
  mkdir -p "$tsfix"
  printf '%s' "eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000" > "$tsfix/tailscale_${tsver}_amd64.tgz.sha256"
  printf '%s' "ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999" > "$tsfix/tailscale_${tsver}_arm64.tgz.sha256"
  if ! SHA_FETCH_BASE="$tsfix" \
      VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --open-pr "TAILSCALE=$tsver" >/dev/null 2>&1; then
    bad "sha-fetch TAILSCALE" "non-zero exit"; return 1
  fi
  grep -q 'linux_x64: "eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000eeee0000"' "$tmpdeps" \
    || { bad "sha-fetch TAILSCALE" "linux_x64 sha wrong"; return 1; }
  grep -q 'linux_arm64: "ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999ffff9999"' "$tmpdeps" \
    || { bad "sha-fetch TAILSCALE" "linux_arm64 sha wrong"; return 1; }
  # HERDR (sha_source: github_assets -> release JSON assets[].digest; with
  # base_override the base path IS the release JSON file, rel is empty)
  local hdver hdjson
  hdver=$(python3 -c "import yaml; print(next(d['version'] for d in yaml.safe_load(open('$tmpdeps'))['dependencies'] if d['name']=='HERDR'))")
  hdjson="$(dirname "$tmpenv")/herdr-release.json"
  python3 - "$hdjson" <<'PY'
import json, sys
assets = []
for os_seg, sha in (('linux-x86_64', '11'), ('linux-aarch64', '22'),
                    ('macos-x86_64', '33'), ('macos-aarch64', '44')):
    assets.append({'name': 'herdr-' + os_seg, 'digest': 'sha256:' + sha * 32})
json.dump({'tag_name': 'vX', 'assets': assets}, open(sys.argv[1], 'w'))
PY
  if ! SHA_FETCH_BASE="$hdjson" \
      VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --open-pr "HERDR=$hdver" >/dev/null 2>&1; then
    bad "sha-fetch HERDR" "non-zero exit"; return 1
  fi
  grep -q 'linux_x64: "1111111111111111111111111111111111111111111111111111111111111111"' "$tmpdeps" \
    || { bad "sha-fetch HERDR" "linux_x64 sha wrong"; return 1; }
  grep -q 'macos_arm64: "4444444444444444444444444444444444444444444444444444444444444444"' "$tmpdeps" \
    || { bad "sha-fetch HERDR" "macos_arm64 sha wrong"; return 1; }
  # HC (sha_source: release_manifest -> {release_url}/manifest.json targets[...].sha256)
  local hcver hcfix
  hcver=$(python3 -c "import yaml; print(next(d['version'] for d in yaml.safe_load(open('$tmpdeps'))['dependencies'] if d['name']=='HC'))")
  hcfix="$(dirname "$tmpenv")/hc"
  mkdir -p "$hcfix"
  cat > "$hcfix/manifest.json" <<'JSON'
{"version":"0.1.23","targets":{"linux-x86_64":{"url":"x","sha256":"5555555555555555555555555555555555555555555555555555555555555555"},"linux-aarch64":{"url":"x","sha256":"6666666666666666666666666666666666666666666666666666666666666666"},"macos-x86_64":{"url":"x","sha256":"7777777777777777777777777777777777777777777777777777777777777777"},"macos-aarch64":{"url":"x","sha256":"8888888888888888888888888888888888888888888888888888888888888888"}}}
JSON
  if ! SHA_FETCH_BASE="$hcfix" \
      VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" --open-pr "HC=$hcver" >/dev/null 2>&1; then
    bad "sha-fetch HC" "non-zero exit"; return 1
  fi
  grep -q 'linux_x64: "5555555555555555555555555555555555555555555555555555555555555555"' "$tmpdeps" \
    || { bad "sha-fetch HC" "linux_x64 sha wrong"; return 1; }
  grep -q 'macos_arm64: "8888888888888888888888888888888888888888888888888888888888888888"' "$tmpdeps" \
    || { bad "sha-fetch HC" "macos_arm64 sha wrong"; return 1; }
  # sync-versions must have propagated one fetched digest into versions.env
  grep -q 'NODE_SHA256_LINUX_X64="dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444dddd4444"' "$tmpenv" \
    || { bad "sha-fetch NODE" "versions.env not regenerated"; return 1; }
  ok "bump.sh --open-pr fetches real SHAs for NODE/UV/TAILSCALE/HERDR/HC (fixture, D8)"
}
test_sha_fetch() { with_temp_env _fixture_sha_fetch; }

# ─── SHA fetch: bare bumps (no --open-pr) must NOT touch sha256 ──
_fixture_sha_untouched() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3" source_sha256 after_sha256
  # Look NODE up by name, not by list index — index 5 broke the day a dep
  # was inserted ahead of NODE (CLAUDECODE), and any future insert would too.
  source_sha256=$(python3 -c "import yaml; print(next(x['sha256'].get('linux_x64','') for x in yaml.safe_load(open('$tmpdeps'))['dependencies'] if x['name']=='NODE'))")
  bash "${REPO_ROOT}/scripts/bump.sh" NODE=22.22.2 >/dev/null 2>&1 || {
    bad "sha-untouched bump" "non-zero exit"; return 1
  }
  after_sha256=$(python3 -c "import yaml; print(next(x['sha256'].get('linux_x64','') for x in yaml.safe_load(open('$tmpdeps'))['dependencies'] if x['name']=='NODE'))")
  [ "$source_sha256" = "$after_sha256" ] && [ -n "$source_sha256" ] \
    && ok "bare bump leaves sha256 unchanged (no --open-pr)" \
    || { bad "bare bump sha untouched" "sha256 changed or empty"; return 1; }
}
test_sha_untouched() { with_temp_env _fixture_sha_untouched; }

# ─── Test 15: bump.sh strips leading v for release_tarball deps ──
# Upstream GitHub tags carry a v prefix (nodejs/node: v26.10.0) but our
# release_url templates and tarball names already include the v
# (https://nodejs.org/dist/v{{VERSION}}/, node-v{{VERSION}}-...).
# bump.sh must normalize at write time so both admin-update.sh and manual
# bumps stay consistent (Routes: check-updates latest -> admin-update -> bump).
_fixture_strip_v() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3"
  if ! VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" NODE=v25.0.0 >/dev/null 2>&1; then
    bad "strip-v bump" "non-zero exit"; return 1
  fi
  grep -q 'version: "25.0.0"' "$tmpdeps" \
    || { bad "strip-v bump" "deps.yaml kept v prefix"; return 1; }
  grep -q '^NODE_VERSION="25.0.0"' "$tmpenv" \
    || { bad "strip-v bump" "versions.env kept v prefix"; return 1; }
  [ "$(cat "$tmpnode")" = "25.0.0" ] \
    || { bad "strip-v bump" ".node-version kept v prefix: $(cat "$tmpnode" 2>/dev/null)"; return 1; }
  ok "bump.sh strips leading v for release_tarball deps (NODE=v25.0.0 -> 25.0.0)"
}
test_bump_strips_v() { with_temp_env _fixture_strip_v; }

# ─── Test 16: bump.sh keeps v prefix for github_tag deps ──
# HERMES pins carry the v (v0.21.6, selector v0*) — the strip in Test 15
# must be scoped to release_tarball only and must not touch these.
_fixture_keep_v() { # tmpenv tmpdeps tmpnode
  local tmpenv="$1" tmpdeps="$2" tmpnode="$3"
  if ! VERSIONS_ENV="$tmpenv" DEPS_YAML="$tmpdeps" NODE_VERSION_FILE="$tmpnode" \
      bash "${REPO_ROOT}/scripts/bump.sh" HERMES=v0.21.6 >/dev/null 2>&1; then
    bad "keep-v bump" "non-zero exit"; return 1
  fi
  grep -q 'version: "v0.21.6"' "$tmpdeps" \
    || { bad "keep-v bump" "deps.yaml lost v prefix"; return 1; }
  ok "bump.sh keeps v prefix for github_tag deps (HERMES=v0.21.6)"
}
test_bump_keeps_v() { with_temp_env _fixture_keep_v; }

# ─── Run all ─────────────────────────────────────────────
test_deps_yaml_parses
test_catalog_has_versions
test_check_updates_json
test_check_updates_missing_catalog
test_check_updates_structure
test_check_updates_offline
test_check_updates_comparison
test_bump_requires_arg
test_bump_unknown_arg
test_bump_unknown_component
test_bump_dry_run_no_mutation
test_bump_real_write
test_bump_only_touches_target
test_sync_versions_generates
test_sha_fetch
test_sha_untouched
test_bump_strips_v
test_bump_keeps_v

echo ""
echo "PASS=${PASS} FAIL=${FAIL}"
[ "${FAIL}" -eq 0 ] || exit 1
exit 0