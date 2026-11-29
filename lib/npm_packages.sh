#!/usr/bin/env sh
# lib/npm_packages.sh - npm package installation (OmniRoute, 9Router)

# Install npm package globally into our vendored location
# Usage: install_npm_package <package_name> <version> <install_dir> <bin_name> [bin_path_in_package]
install_npm_package() {
    pkg_name=$1
    pkg_version=$2
    pkg_install_dir=$3
    bin_name=$4
    bin_path_in_package=${5:-"bin/${bin_name}"}

    # Capture system npm FULL PATH BEFORE ensure_node_v22 prepends vendored node to PATH
    # Use absolute path to avoid any PATH resolution issues
    if [ -x "/home/codespace/nvm/current/bin/npm" ]; then
        system_npm="/home/codespace/nvm/current/bin/npm"
    elif [ -x "/usr/bin/npm" ]; then
        system_npm="/usr/bin/npm"
    else
        system_npm="npm"
    fi

    # Suppress interactive prompts from postinstall scripts (playwright, etc.)
    export CI=true
    export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    export PUPPETEER_SKIP_DOWNLOAD=1

    # Use vendored node for runtime
    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/lib/node.sh"
    ensure_node_v22

    # Use npm with custom prefix (NO -g flag - causes EACCES in newer npm)
    npm_prefix="${pkg_install_dir}/npm"
    mkdir -p "${npm_prefix}/lib/node_modules"

    echo "Installing ${pkg_name}@${pkg_version}..."
    NODE_OPTIONS="--max-old-space-size=2048" \
    "${system_npm}" install "${pkg_name}@${pkg_version}" \
        --prefix "${npm_prefix}" \
        --no-audit \
        --no-fund \
        --loglevel error \
        --no-save \
        --legacy-peer-deps \
        --prefer-offline \
        --no-optional

    # Fix macOS quarantine
    fix_macos_quarantine "${npm_prefix}/lib/node_modules/.bin"

    # Find the actual binary path (npm 9+ hoists to prefix root)
    actual_binary=""
    for candidate in \
        "${npm_prefix}/${bin_path_in_package}" \
        "${npm_prefix}/node_modules/${pkg_name}/${bin_path_in_package}" \
        "${npm_prefix}/lib/node_modules/${pkg_name}/${bin_path_in_package}"; do
        if [ -f "${candidate}" ]; then
            actual_binary="${candidate}"
            break
        fi
    done

    if [ -z "${actual_binary}" ]; then
        echo "ERROR: Could not find binary at ${bin_path_in_package} for ${pkg_name}" >&2
        return 1
    fi

    echo "Found ${pkg_name} binary at: ${actual_binary}"

    # Create wrapper that calls the actual binary with vendored Node.
    # The old omniroute special case (bypassing the CLI to exec dist/server.js,
    # translating --host/--port into HOSTNAME/PORT env) is DEAD since 3.8.x:
    # dist/server.js no longer exists and the Commander-based CLI works on Node 22.
    # Every package now uses the same generic "exec the real binary" wrapper.
    cat > "${pkg_install_dir}/${bin_name}" << EOF
#!/usr/bin/env sh
export PATH="${MINIONS_HOME}/lib/node/bin:${npm_prefix}/lib/node_modules/.bin:\${PATH}"
export NODE_PATH="${npm_prefix}/lib/node_modules"
exec "${actual_binary}" "\$@"
EOF
    make_executable "${pkg_install_dir}/${bin_name}"

    # Verify the binary works (bounded timeout — some bins hang on --version)
    if timeout 30 "${pkg_install_dir}/${bin_name}" --version >/dev/null 2>&1; then
        echo "${pkg_name}@${pkg_version} installed and verified at ${pkg_install_dir}"
    else
        echo "WARNING: ${pkg_name} installed but binary verification (--version) failed or timed out" >&2
    fi
}

# Ensure OmniRoute is available
ensure_omniroute() {
    if [ -x "${MINIONS_HOME}/lib/omniroute/omniroute" ]; then
        echo "OmniRoute found at ${MINIONS_HOME}/lib/omniroute/omniroute"
        return 0
    fi

    echo "OmniRoute not found, installing..."
    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/etc/versions.env"
    mkdir -p "${MINIONS_HOME}/lib/omniroute"
    install_npm_package "omniroute" "${OMNIROUTE_VERSION}" "${MINIONS_HOME}/lib/omniroute" "omniroute" "bin/omniroute.mjs"

    # sharp and better-sqlite3 are OPTIONAL deps → dropped by --no-optional in
    # install_npm_package. sharp loads in the Next.js instrumentation hook:
    # a missing platform binary (@img/sharp-linux-x64 + libvips) aborts the
    # hook and EVERY route answers HTTP 500 while the CLI banner still says
    # "running". better-sqlite3 is the preferred DB sync driver (falls back to
    # node:sqlite). Install explicitly WITHOUT --no-optional — npm resolves the
    # platform binary for the current os/arch itself. Same fix as 9router's
    # wreq-js/playwright-core (#5245).
    "${system_npm}" install "sharp@^0.35.5" "better-sqlite3@^13.0.3" \
        --prefix "${MINIONS_HOME}/lib/omniroute/npm" \
        --no-audit \
        --no-fund \
        --loglevel error \
        --no-save \
        --legacy-peer-deps \
        --prefer-offline || echo "WARNING: omniroute native deps (sharp/better-sqlite3) install failed" >&2

    # Create symlink in bin
    ln -sf "${MINIONS_HOME}/lib/omniroute/omniroute" "${MINIONS_HOME}/bin/omniroute"
}

# Ensure 9Router is available
ensure_9router() {
    if [ -x "${MINIONS_HOME}/lib/9router/9router" ]; then
        echo "9Router found at ${MINIONS_HOME}/lib/9router/9router"
        return 0
    fi

    echo "9Router not found, installing..."
    # shellcheck disable=SC1091
    . "${MINIONS_HOME}/etc/versions.env"
    mkdir -p "${MINIONS_HOME}/lib/9router"
    install_npm_package "9router" "${NINEROUTER_VERSION}" "${MINIONS_HOME}/lib/9router" "9router" "cli.js"

    # 9router lazy-loads wreq-js (OpenCode free tier) and playwright-core
    # (Grok/ChatGPT browser) at runtime via createRequire. They are not in
    # 9router's package.json deps, so npm install --no-optional (used above)
    # does not pull them. Install here WITHOUT --no-optional so the
    # platform-specific native bindings (e.g. @wreq-js/binding-linux-x64-gnu)
    # are fetched. See https://github.com/decolua/9router/issues/5245
    export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    "${system_npm}" install "wreq-js@^3.2.0" "playwright-core@^1.62.1" \
        --prefix "${MINIONS_HOME}/lib/9router" \
        --no-audit \
        --no-fund \
        --loglevel error \
        --no-save \
        --legacy-peer-deps \
        --prefer-offline

    # Create symlink in bin
    ln -sf "${MINIONS_HOME}/lib/9router/9router" "${MINIONS_HOME}/bin/9router"
}