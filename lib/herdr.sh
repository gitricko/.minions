#!/usr/bin/env sh
# lib/herdr.sh - herdr CLI installation (pinned GitHub release asset, default-on)
# Pinned via etc/deps.yaml -> etc/versions.env (HERDR_VERSION, HERDR_SHA256_*).
# Raw per-platform binary (no archive): installs into ${MINIONS_HOME}/lib/herdr
# and symlinks bin/herdr so uninstall --verify and status stay honest.

# Source versions.env for single source of truth (set by install.sh)
# MINIONS_HOME must already be set; versions.env provides HERDR_VERSION
# shellcheck disable=SC1091,SC2153
if [ -f "${MINIONS_HOME}/etc/versions.env" ]; then
    . "${MINIONS_HOME}/etc/versions.env"
fi

# Install the herdr binary (if not present)
# Usage: install_herdr <install_dir>
install_herdr() {
    install_dir=$1

    if ! command -v download_file >/dev/null 2>&1; then
        echo "download_file helper missing (source lib/download.sh)" >&2
        return 1
    fi

    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/lib/detect.sh"
    if ! detect_platform; then
        return 1
    fi

    herdr_version="${HERDR_VERSION:-0.9.5}"
    url=$(get_download_url herdr "${herdr_version}") || return 1
    sha256=$(get_sha256 herdr "${herdr_version}")

    mkdir -p "${install_dir}"
    echo "Installing herdr ${herdr_version} (${PLATFORM}) from ${url}..."
    if ! download_file "${url}" "${install_dir}/herdr" "${sha256}"; then
        echo "Failed to download herdr from ${url}" >&2
        return 1
    fi
    chmod +x "${install_dir}/herdr"
    fix_macos_quarantine "${install_dir}/herdr" 2>/dev/null || true

    echo "herdr ${herdr_version} installed to ${install_dir}"
    return 0
}

# Ensure herdr is available (default, non-fatal on failure like Tailscale)
# Usage: ensure_herdr <minions_home>
ensure_herdr() {
    minions_home=$1

    if [ -x "${minions_home}/lib/herdr/herdr" ]; then
        echo "herdr found at ${minions_home}/lib/herdr/herdr"
        mkdir -p "${minions_home}/bin"
        ln -sf "${minions_home}/lib/herdr/herdr" "${minions_home}/bin/herdr"
        return 0
    fi

    echo "herdr not found, installing..."
    mkdir -p "${minions_home}/lib/herdr"
    if ! install_herdr "${minions_home}/lib/herdr"; then
        echo "WARNING: herdr install failed (default, non-fatal)" >&2
        return 1
    fi

    mkdir -p "${minions_home}/bin"
    if [ -x "${minions_home}/lib/herdr/herdr" ]; then
        ln -sf "${minions_home}/lib/herdr/herdr" "${minions_home}/bin/herdr"
    fi
    return 0
}
