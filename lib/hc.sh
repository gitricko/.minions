#!/usr/bin/env sh
# lib/hc.sh - hc (herd-core) installation (pinned release tarball, default-on)
# Pinned via etc/deps.yaml -> etc/versions.env (HC_VERSION, HC_SHA256_*).
# Tarballs live on releases.herdr.dev (no GitHub releases). The binary is
# herdr-core, symlinked as both bin/herdr-core and bin/hc. Installs into
# ${MINIONS_HOME}/lib/hc so uninstall --verify and status stay honest.

# Source versions.env for single source of truth (set by install.sh)
# MINIONS_HOME must already be set; versions.env provides HC_VERSION
# shellcheck disable=SC1091,SC2153
if [ -f "${MINIONS_HOME}/etc/versions.env" ]; then
    . "${MINIONS_HOME}/etc/versions.env"
fi

# Install the herdr-core binary (if not present)
# Usage: install_hc <install_dir>
install_hc() {
    install_dir=$1

    if ! command -v download_file >/dev/null 2>&1 || ! command -v extract_tarball >/dev/null 2>&1; then
        echo "download/extract helpers missing (source lib/download.sh)" >&2
        return 1
    fi

    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/lib/detect.sh"
    if ! detect_platform; then
        return 1
    fi

    hc_version="${HC_VERSION:-0.1.23}"
    url=$(get_download_url hc "${hc_version}") || return 1
    sha256=$(get_sha256 hc "${hc_version}")

    tarball="${MINIONS_HOME}/var/cache/hc-${hc_version}-${PLATFORM}.tar.gz"
    echo "Downloading hc (herdr-core) ${hc_version} (${PLATFORM}) from ${url}..."
    if ! download_file "${url}" "${tarball}" "${sha256}"; then
        echo "Failed to download hc from ${url}" >&2
        return 1
    fi

    tmp_dir=$(mktemp -d)
    if ! extract_tarball "${tarball}" "${tmp_dir}"; then
        echo "Failed to extract ${tarball}" >&2
        rm -rf "${tmp_dir}" "${tarball}"
        return 1
    fi
    rm -f "${tarball}"

    hc_binary=$(find "${tmp_dir}" -type f -name "herdr-core" | head -1)
    if [ -z "${hc_binary}" ]; then
        echo "herdr-core binary not found in archive" >&2
        rm -rf "${tmp_dir}"
        return 1
    fi

    mkdir -p "${install_dir}"
    cp -f "${hc_binary}" "${install_dir}/herdr-core"
    chmod +x "${install_dir}/herdr-core"
    fix_macos_quarantine "${install_dir}/herdr-core" 2>/dev/null || true
    rm -rf "${tmp_dir}"

    echo "hc ${hc_version} installed to ${install_dir}"
    return 0
}

# Symlink herdr-core + hc alias into bin/
# Usage: _hc_link <minions_home>
_hc_link() {
    mkdir -p "$1/bin"
    ln -sf "$1/lib/hc/herdr-core" "$1/bin/herdr-core"
    ln -sf "$1/lib/hc/herdr-core" "$1/bin/hc"
}

# Ensure hc is available (default, non-fatal on failure like Tailscale)
# Usage: ensure_hc <minions_home>
ensure_hc() {
    minions_home=$1

    if [ -x "${minions_home}/lib/hc/herdr-core" ]; then
        echo "hc found at ${minions_home}/lib/hc/herdr-core"
        _hc_link "${minions_home}"
        return 0
    fi

    echo "hc (herdr-core) not found, installing..."
    mkdir -p "${minions_home}/lib/hc"
    if ! install_hc "${minions_home}/lib/hc"; then
        echo "WARNING: hc install failed (default, non-fatal)" >&2
        return 1
    fi

    _hc_link "${minions_home}"
    return 0
}
