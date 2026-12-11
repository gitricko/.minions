#!/usr/bin/env bash
# (sourced by bash AND zsh; shebang only sets shellcheck's dialect)
# etc/enable-fm.sh - single source of truth for the `enable-fm` command
# (alias `fm`). Sourced from ~/.bashrc and ~/.zshrc by a guarded line the
# installer appends; safe to source twice (redefines function + alias).
#
# enable-fm: clone https://github.com/gitricko/firstmate-codespace into
# ~/.firstmate if needed, then cd there. Second run only cds.
# Returns non-zero without cd-ing on clone failure or when ~/.firstmate
# exists without .git (never clones over it).
#
# ENABLE_FM_REPO is a test seam for hermetic fixtures (same pattern as
# bump.sh's SHA_FETCH_BASE); unset in normal use.

enable-fm() {
    local _efm_target="${HOME}/.firstmate"

    if [ -d "${_efm_target}/.git" ]; then
        cd "${_efm_target}" || return 1
        return 0
    fi

    if [ -e "${_efm_target}" ]; then
        echo "enable-fm: ${_efm_target} exists but is not a git clone; refusing to overwrite it" >&2
        return 1
    fi

    # --depth 1: tip of the default branch only, no history (fast clone)
    git clone --depth 1 "${ENABLE_FM_REPO:-https://github.com/gitricko/firstmate-codespace}" "${_efm_target}" || return 1
    cd "${_efm_target}" || return 1
}

alias fm='enable-fm'
