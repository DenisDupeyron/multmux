#!/usr/bin/env bash

# Copyright (C) 2026 Denis Dupeyron
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

set -euo pipefail

# multmux installer
# Usage: curl -fsSL https://raw.githubusercontent.com/DenisDupeyron/multmux/main/install.sh | bash
#
# For installs that are not managed by a system package manager: it installs
# into ~/.local/bin. Distro packages should ship their own files instead
# (including /etc/multmux.conf if they want system-wide defaults).
#
# Configuration is never created or modified here. multmux has built-in
# defaults for every setting, and ~/.config/multmux.conf only holds the
# user's overrides (see defaults/multmux.conf for a commented template).

# Overridable for tests (see tests/), same pattern used by multmux itself.
REPO_URL="${MULTMUX_REPO_URL:-https://raw.githubusercontent.com/DenisDupeyron/multmux/main}"
INSTALL_DIR="${HOME}/.local/bin"

tmp_multmux=""
tmp_bash_completion=""
tmp_zsh_completion=""

cleanup() {
    rm -f "${tmp_multmux}" "${tmp_bash_completion}" "${tmp_zsh_completion}"
}
trap cleanup EXIT

info() { echo "[multmux] $*"; }
die() {
    echo "[multmux] ERROR: $*" >&2
    exit 1
}

# --- Dependency checks ---

info "Checking dependencies..."

# Bash version
bash_major="${BASH_VERSINFO[0]}"
if [[ "${bash_major}" -lt 4 ]]; then
    die "bash >= 4 required (found ${BASH_VERSION})."
fi

# tmux
if ! command -v tmux &>/dev/null; then
    die "tmux is not installed."
fi

tmux_version=$(tmux -V | grep -oE '[0-9]+\.[0-9]+')
required_version="3.2"
if [[ "$(printf '%s\n' "${required_version}" "${tmux_version}" | sort -V | head -1)" != "${required_version}" ]]; then
    die "tmux >= ${required_version} required (found ${tmux_version})"
fi

# seq (should be available everywhere, but check)
if ! command -v seq &>/dev/null; then
    die "seq is not installed."
fi

info "Dependencies OK (bash ${BASH_VERSION}, tmux ${tmux_version})"

# --- Install ---

info "Preparing multmux for ${INSTALL_DIR}/multmux..."
mkdir -p "${INSTALL_DIR}"

# Stage every downloaded artifact before changing the installed executable.
# A failed update then leaves the prior runtime and user configuration usable.
tmp_multmux=$(mktemp)
if command -v curl &>/dev/null; then
    curl -fsSL "${REPO_URL}/multmux" -o "${tmp_multmux}"
elif command -v wget &>/dev/null; then
    wget -q "${REPO_URL}/multmux" -O "${tmp_multmux}"
else
    die "Neither curl nor wget found."
fi
chmod +x "${tmp_multmux}"

info "Preparing shell completions..."
tmp_bash_completion=$(mktemp)
if command -v curl &>/dev/null; then
    curl -fsSL "${REPO_URL}/completions/multmux.bash" -o "${tmp_bash_completion}"
elif command -v wget &>/dev/null; then
    wget -q "${REPO_URL}/completions/multmux.bash" -O "${tmp_bash_completion}"
else
    die "Neither curl nor wget found."
fi

tmp_zsh_completion=$(mktemp)
if command -v curl &>/dev/null; then
    curl -fsSL "${REPO_URL}/completions/multmux.zsh" -o "${tmp_zsh_completion}"
elif command -v wget &>/dev/null; then
    wget -q "${REPO_URL}/completions/multmux.zsh" -O "${tmp_zsh_completion}"
else
    die "Neither curl nor wget found."
fi

info "Installing multmux..."
mv "${tmp_multmux}" "${INSTALL_DIR}/multmux"
tmp_multmux=""

mkdir -p "${HOME}/.local/share/bash-completion/completions"
mkdir -p "${HOME}/.local/share/zsh/site-functions"
mv "${tmp_bash_completion}" "${HOME}/.local/share/bash-completion/completions/multmux"
tmp_bash_completion=""
mv "${tmp_zsh_completion}" "${HOME}/.local/share/zsh/site-functions/_multmux"
tmp_zsh_completion=""

# --- Version ---

installed_version=$("${INSTALL_DIR}/multmux" --version 2>/dev/null | awk '{print $2}')
if [[ -n "${installed_version}" ]]; then
    info "Installed multmux version ${installed_version}."
fi

# --- PATH check ---

if [[ ":${PATH}:" != *":${INSTALL_DIR}:"* ]]; then
    echo ""
    info "WARNING: ${INSTALL_DIR} is not in your PATH."
    info "Add this to your shell profile (~/.bashrc, ~/.zshrc, etc.):"
    echo ""
    echo "  export PATH=\"\${HOME}/.local/bin:\${PATH}\""
    echo ""
fi

# --- Shell completion activation check ---
#
# Best-effort: the files installed above are inert until the user's own
# shell actually loads them. Checked against a real interactive shell (rc
# files and any distro-level wiring included), not just this installer's,
# and only for the shell the user actually uses (their $SHELL), so a
# zsh-only user is never warned about bash-completion just because bash
# happens to also be installed, or vice versa.
# Runs on every install/update until the user fixes it on their end.

if [[ "${SHELL:-}" == */bash ]] && command -v bash &>/dev/null; then
    if ! bash -li -c 'declare -F _completion_loader' </dev/null &>/dev/null; then
        echo ""
        info "WARNING: bash-completion's dynamic loader isn't active in your bash."
        info "multmux tab-completion won't work until you install/enable bash-completion,"
        info "or add this to your ~/.bashrc:"
        echo ""
        echo "  source ~/.local/share/bash-completion/completions/multmux"
        echo ""
    fi
fi

if [[ "${SHELL:-}" == */zsh ]] && command -v zsh &>/dev/null; then
    # -li, not just -i: a real Terminal/iTerm window is a LOGIN shell, so
    # it also sources ~/.zprofile (Homebrew's shellenv and similar often
    # live there, not ~/.zshrc). Checks the real outcome (does zsh
    # actually wire 'multmux' to a completion function after running the
    # user's own startup files, whatever they do), not just whether the
    # directory is on $fpath: a stale cached compinit dump (common with
    # Oh My Zsh/Prezto/'speed up zsh startup' setups that skip rescanning
    # fpath) leaves completion broken even once fpath is correctly set.
    #
    # This execution-based check alone is not reliable: 'zsh -li -c' does
    # not faithfully reproduce Oh My Zsh's compinit timing, and can
    # report success even when a genuinely fresh interactive shell does
    # not (confirmed directly against a real Oh My Zsh setup). So also
    # check textually whether ~/.zshrc adds this fpath entry after
    # sourcing Oh My Zsh, which hides its own compinit call and is the
    # single most common cause of this exact false-positive.
    zshrc="${HOME}/.zshrc"
    omz_before_fpath=false
    if [[ -f "${zshrc}" ]]; then
        omz_line=$(grep -n 'source.*oh-my-zsh\.sh' "${zshrc}" 2>/dev/null | head -1 | cut -d: -f1)
        fpath_line=$(grep -n 'site-functions' "${zshrc}" 2>/dev/null | head -1 | cut -d: -f1)
        if [[ -n "${omz_line}" && -n "${fpath_line}" ]] && ((fpath_line > omz_line)); then
            omz_before_fpath=true
        fi
    fi

    if [[ "${omz_before_fpath}" == true ]] || [[ "$(zsh -li -c 'print -r -- ${_comps[multmux]:-}' </dev/null 2>/dev/null)" != "_multmux" ]]; then
        echo ""
        info "WARNING: zsh doesn't have tab-completion wired up for multmux yet."
        if [[ "${omz_before_fpath}" == true ]]; then
            info "Your ~/.zshrc adds this fpath entry AFTER 'source \$ZSH/oh-my-zsh.sh',"
            info "which is where Oh My Zsh calls compinit. Move this line ABOVE that"
            info "'source' line instead:"
        else
            info "Make sure this runs before any 'compinit' call in your ~/.zshrc"
            info "(for Oh My Zsh, that means before 'source \$ZSH/oh-my-zsh.sh'):"
        fi
        echo ""
        echo "  fpath=(~/.local/share/zsh/site-functions \$fpath)"
        echo ""
        info "Already there and still not working? zsh cached an older completion"
        info "list. Force a rebuild:"
        echo ""
        echo "  rm -f ~/.zcompdump* && exec zsh"
        echo ""
    fi
fi

info "Done! Run 'multmux start' to begin."
