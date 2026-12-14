#!/usr/bin/env bats
# Integration tests for the core lifecycle commands, against real (but
# fully isolated) tmux servers on throwaway sockets: start, stop, the
# "already running" fast path, orphan cleanup, and the nested-tmux guard.

BATS_TEST_TIMEOUT=30

setup() {
    load '../helpers/common'
    mm_full_isolation_setup
}

teardown() {
    mm_kill_fake_sockets
}

@test "CLI: dies clearly if tmux is not installed" {
    mm_hermetic_path_without tmux
    run "${MULTMUX_SCRIPT}" help
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"tmux is not installed"* ]]
}

# After a refused start, no tmux server may exist on either test socket.
assert_no_servers() {
    run "${MM_REAL_TMUX}" -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
    run "${MM_REAL_TMUX}" -L "${MULTMUX_INNER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

@test "CLI: start refuses tmux 3.4 and starts no server" {
    mm_fake_tmux_version 3.4
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.4"* ]]
    assert_no_servers
}

@test "CLI: start refuses tmux 3.3a and names 3.3" {
    mm_fake_tmux_version 3.3a
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.3"* ]]
    assert_no_servers
}

@test "CLI: start refuses tmux 3.2a and names 3.2" {
    mm_fake_tmux_version 3.2a
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.2"* ]]
    assert_no_servers
}

@test "CLI: status refuses tmux 3.4" {
    mm_fake_tmux_version 3.4
    run "${MULTMUX_SCRIPT}" status
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.4"* ]]
}

@test "CLI: help refuses tmux 3.4" {
    mm_fake_tmux_version 3.4
    run "${MULTMUX_SCRIPT}" help
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.4"* ]]
}

@test "CLI: version refuses tmux 3.4" {
    mm_fake_tmux_version 3.4
    run "${MULTMUX_SCRIPT}" version
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.4"* ]]
}

@test "CLI: version accepts tmux 3.5a" {
    mm_fake_tmux_version 3.5a
    run "${MULTMUX_SCRIPT}" version
    [ "${status}" -eq 0 ]
}

@test "CLI: version accepts tmux 3.6a" {
    mm_fake_tmux_version 3.6a
    run "${MULTMUX_SCRIPT}" version
    [ "${status}" -eq 0 ]
}

@test "CLI: version accepts tmux next-3.6" {
    mm_fake_tmux_version next-3.6
    run "${MULTMUX_SCRIPT}" version
    [ "${status}" -eq 0 ]
}

@test "CLI: uninstall is not refused on tmux 3.4" {
    local installed
    installed="$(mm_install_self)"
    mm_fake_tmux_version 3.4
    run "${installed}" uninstall </dev/null
    [ "${status}" -eq 0 ]
    [ -e "${HOME}/.local/bin/multmux" ]
    [ -e "${HOME}/.config/multmux.conf" ]
}

@test "start: creates the outer session and the configured number of inner sessions" {
    mm_start
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -eq 0 ]
    run bash -c "tmux -L '${MULTMUX_INNER_SOCKET}' list-sessions | wc -l | tr -d ' '"
    [ "${output}" -eq 10 ]
}

@test "start: the first inner session is named after START_DIR and is attached" {
    mm_start
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions -F '#{session_name} #{session_attached}'
    [[ "${output}" == *"~/ 1"* ]]
}

@test "start: attaches correctly even when START_DIR contains a single quote" {
    dir="${HOME}/o'brien"
    mkdir -p "${dir}"
    printf '\nSTART_DIR="%s"\n' "${dir}" >>"${HOME}/.config/multmux.conf"
    mm_start
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions -F '#{session_attached}'
    [[ "${output}" == *"1"* ]]
}

@test "start: attaches when the pane shell has no tmux on PATH" {
    mm_write_user_conf multmux.conf.d/90-no-tmux-path.conf $'OUTER_CONF+=$\'\\nset -g default-command "env PATH=/nonexistent /bin/sh"\''

    mm_start

    mm_wait_for "tmux -L '${MULTMUX_INNER_SOCKET}' list-clients -F '#{session_name}' | grep -qx '~/'" 10
}

@test "start: works when the tmux path contains a space" {
    local bin="${BATS_TEST_TMPDIR}/tmux bin"
    mkdir -p "${bin}"
    ln -s "$(type -P tmux)" "${bin}/tmux"
    export PATH="${bin}:${PATH}"

    mm_start

    mm_wait_for "tmux -L '${MULTMUX_INNER_SOCKET}' list-clients -F '#{session_name}' | grep -qx '~/'" 10
    run "${MULTMUX_SCRIPT}" status
    [[ "${output}" == *"${MULTMUX_OUTER_SOCKET}"* ]]
    [[ "${output}" == *"${MULTMUX_INNER_SOCKET}"* ]]
}

@test "start: numbers collide-by-default inner sessions -1 through -9" {
    mm_start
    for n in 1 2 3 4 5 6 7 8 9; do
        run tmux -L "${MULTMUX_INNER_SOCKET}" has-session -t "~/-${n}"
        [ "${status}" -eq 0 ]
    done
}

@test "start: is idempotent, 'already running' fast path does not recreate sessions" {
    mm_start
    before="$(tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions -F '#{session_created}' | sort)"
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Already running"* ]]
    after="$(tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions -F '#{session_created}' | sort)"
    [ "${before}" = "${after}" ]
}

@test "start: rejects an invalid inner session count before creating servers" {
    printf '\nINNER_SESSIONS=0\n' >>"${HOME}/.config/multmux.conf"

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"INNER_SESSIONS must be an integer from 1 to 99"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

@test "start: rejects a non-integer OVERFLOW_PANES before creating servers" {
    printf '\nOVERFLOW_PANES=abc\n' >>"${HOME}/.config/multmux.conf"

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"OVERFLOW_PANES"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

outer_pane_count() {
    tmux -L "${MULTMUX_OUTER_SOCKET}" display -p '#{window_panes}'
}

@test "start: creates 5 overflow panes" {
    printf '\nOVERFLOW_PANES=5\n' >>"${HOME}/.config/multmux.conf"

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [ "$(outer_pane_count)" -eq 6 ]
}

@test "start: creates the documented maximum of 7 overflow panes" {
    printf '\nOVERFLOW_PANES=7\n' >>"${HOME}/.config/multmux.conf"

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [ "$(outer_pane_count)" -eq 8 ]
}

@test "start: creates no overflow pane when OVERFLOW_PANES is 0" {
    printf '\nOVERFLOW_PANES=0\n' >>"${HOME}/.config/multmux.conf"

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [ "$(outer_pane_count)" -eq 1 ]
}

@test "start: keeps the default layout with 3 overflow panes" {
    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [ "$(outer_pane_count)" -eq 4 ]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" show-hooks -g window-resized
    [[ "${output}" == *"select-layout main-vertical"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" display -p '#{pane_index}'
    [ "${output}" -eq 0 ]
}

@test "start: kills both servers when the overflow panes do not fit" {
    mm_write_user_conf multmux.conf.d/90-small.conf $'OVERFLOW_PANES=7\nOUTER_CONF+=$\'\\nset -g default-size 80x12\''

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"OVERFLOW_PANES"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

@test "start: succeeds after a start whose overflow panes did not fit" {
    mm_write_user_conf multmux.conf.d/90-small.conf $'OVERFLOW_PANES=7\nOUTER_CONF+=$\'\\nset -g default-size 80x12\''
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 1 ]

    rm "${HOME}/.config/multmux.conf.d/90-small.conf"
    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Already running"* ]]
    [ "$(outer_pane_count)" -eq 4 ]
}

@test "start: refuses to run from inside a tmux session (nested)" {
    export TMUX="fake:pretend-nested"
    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Cannot start from inside a tmux session"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

@test "start: rejects an unknown option" {
    run "${MULTMUX_SCRIPT}" start --bogus-flag
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Unknown option"* ]]
}

@test "start: cleans up orphaned inner sessions left by a previous crashed run" {
    # Simulate a crash: inner sessions exist but the outer one never
    # started (or already died), which a real crash between the two
    # 'new-session' calls in cmd_start could leave behind.
    mm_skip_update_check
    tmux -L "${MULTMUX_INNER_SOCKET}" new-session -d -s orphan-leftover
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ] # outer genuinely not running yet

    mm_start
    run tmux -L "${MULTMUX_INNER_SOCKET}" has-session -t orphan-leftover
    [ "${status}" -ne 0 ] # the orphan is gone, replaced by a clean start
    run bash -c "tmux -L '${MULTMUX_INNER_SOCKET}' list-sessions | wc -l | tr -d ' '"
    [ "${output}" -eq 10 ]
}

@test "start: recreates both servers when only the outer server survives" {
    mm_start
    tmux -L "${MULTMUX_INNER_SOCKET}" kill-server

    run "${MULTMUX_SCRIPT}" start --no-attach

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Restarting"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -eq 0 ]
    run bash -c "tmux -L '${MULTMUX_INNER_SOCKET}' list-sessions | wc -l | tr -d ' '"
    [ "${output}" -eq 10 ]
}

@test "stop: reports 'Not running' and does nothing when nothing is running" {
    run "${MULTMUX_SCRIPT}" stop
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Not running"* ]]
}

@test "stop: declining the confirmation prompt leaves sessions running" {
    mm_start
    run bash -c "printf 'n\n' | '${MULTMUX_SCRIPT}' stop"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Aborted"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -eq 0 ]
}

@test "stop: any answer other than y/Y aborts (e.g. an empty line)" {
    mm_start
    run bash -c "printf '\n' | '${MULTMUX_SCRIPT}' stop"
    [[ "${output}" == *"Aborted"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -eq 0 ]
}

@test "stop: closed stdin (EOF) aborts cleanly instead of crashing silently" {
    mm_start
    run bash -c "'${MULTMUX_SCRIPT}' stop < /dev/null"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Aborted"* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -eq 0 ]
}

@test "stop: confirming with 'y' kills both outer and inner servers" {
    mm_start
    run bash -c "printf 'y\n' | '${MULTMUX_SCRIPT}' stop"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Stopped."* ]]
    run tmux -L "${MULTMUX_OUTER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
    run tmux -L "${MULTMUX_INNER_SOCKET}" list-sessions
    [ "${status}" -ne 0 ]
}

@test "stop: confirming with uppercase 'Y' also works" {
    mm_start
    run bash -c "printf 'Y\n' | '${MULTMUX_SCRIPT}' stop"
    [[ "${output}" == *"Stopped."* ]]
}

@test "reset-layout: fails clearly when multmux is not running" {
    run "${MULTMUX_SCRIPT}" reset-layout
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"not running"* ]]
}

@test "reset-layout: succeeds when running" {
    mm_start
    run "${MULTMUX_SCRIPT}" reset-layout
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Done."* ]]
}

@test "attach: fails clearly when multmux is not running" {
    run "${MULTMUX_SCRIPT}" attach
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"not running"* ]]
}

@test "detach: reports 'Not attached' when there is no real client" {
    mm_start
    run "${MULTMUX_SCRIPT}" detach
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Not attached"* ]]
}

stage_uninstall() {
    installed="$(mm_install_self)"
    mkdir -p "${HOME}/.cache/multmux" \
        "${HOME}/.local/share/bash-completion/completions" \
        "${HOME}/.local/share/zsh/site-functions"
    touch "${HOME}/.cache/multmux/last_update_check" \
        "${HOME}/.local/share/bash-completion/completions/multmux" \
        "${HOME}/.local/share/zsh/site-functions/_multmux"
    uninstall_entries=("${installed}" "${HOME}/.cache/multmux"
        "${HOME}/.local/share/bash-completion/completions/multmux"
        "${HOME}/.local/share/zsh/site-functions/_multmux"
        "${HOME}/.config/multmux.conf")
}

uninstall_inventory() {
    (
        set -o pipefail
        { find "$1" -print && find "$1" -type f -exec shasum {} +; } | LC_ALL=C sort
    )
}

@test "uninstall: declining confirmation preserves installed files" {
    stage_uninstall
    before="$(uninstall_inventory "${HOME}")"

    run "${installed}" uninstall <<< n

    [ "${status}" -eq 0 ]
    [ "$(uninstall_inventory "${HOME}")" = "${before}" ]
}

@test "uninstall: confirmed removal clears installed files and preserves other configuration" {
    stage_uninstall
    mkdir -p "${HOME}/.local/bin/defaults"
    touch "${HOME}/.local/bin/defaults/unrelated.conf"
    mm_write_user_conf multmux.conf.d/10-me.conf 'INNER_SESSIONS=2'
    mm_write_system_conf multmux.conf 'OVERFLOW_PANES=3'
    mm_write_system_conf multmux.conf.d/10-sys.conf 'MAIN_PANE_WIDTH=80'
    kept=("${HOME}/.config/multmux.conf.d/10-me.conf"
        "${MULTMUX_ETC_DIR}/multmux.conf" "${MULTMUX_ETC_DIR}/multmux.conf.d/10-sys.conf")
    for file in "${kept[@]}"; do
        cp "${file}" "${BATS_TEST_TMPDIR}/${file##*/}"
    done

    run "${installed}" uninstall <<< y

    [ "${status}" -eq 0 ]
    for entry in "${uninstall_entries[@]}"; do
        [ ! -e "${entry}" ]
        [ ! -L "${entry}" ]
    done
    [ -f "${HOME}/.local/bin/defaults/unrelated.conf" ]
    for file in "${kept[@]}"; do
        cmp "${file}" "${BATS_TEST_TMPDIR}/${file##*/}"
    done
}

@test "uninstall: removes a configuration symlink without changing its target" {
    stage_uninstall
    conf="${HOME}/.config/multmux.conf"
    target="${HOME}/custom.conf"
    mv "${conf}" "${target}"
    cp "${target}" "${BATS_TEST_TMPDIR}/before.conf"
    ln -s "${target}" "${conf}"

    run "${installed}" uninstall <<< y

    [ "${status}" -eq 0 ]
    [ ! -L "${conf}" ]
    [ ! -e "${conf}" ]
    cmp "${target}" "${BATS_TEST_TMPDIR}/before.conf"
}

assert_uninstall_refused() {
    local scenario="$1" etc="${MULTMUX_ETC_DIR}"
    local run_home="${HOME}" run_etc cdpath='' config_target='' before
    stage_uninstall
    if [[ "${scenario}" == newline-system ]]; then
        etc+=$'\n'
        export MULTMUX_ETC_DIR="${etc}"
    fi
    mm_write_system_conf multmux.conf 'OVERFLOW_PANES=2'
    mm_write_system_conf multmux.conf.d/10-sys.conf 'INNER_SESSIONS=3'
    mm_write_system_conf multmux.conf.d/multmux.conf 'INNER_SESSIONS=4'
    mm_write_system_conf SubDir/multmux.conf 'MAIN_PANE_WIDTH=80'

    run_etc="${etc}"
    case "${scenario}" in
    config-root) config_target="${etc}" ;;
    config-drop-in) config_target="${etc}/multmux.conf.d" ;;
    config-subdir|newline-system|relative-system) config_target="${etc}/SubDir" ;;
    case-spelling)
        config_target="${etc}/subdir"
        [[ "${config_target}" -ef "${etc}/SubDir" ]] || skip "case-sensitive file system"
        ;;
    dangling-config) config_target="${HOME}/missing" ;;
    esac
    if [[ -n "${config_target}" ]]; then
        rm "${HOME}/.config/multmux.conf"
        rmdir "${HOME}/.config"
        ln -s "${config_target}" "${HOME}/.config"
    fi
    case "${scenario}" in
    cache)
        mv "${HOME}/.cache" "${etc}/SubDir/cache"
        ln -s "${etc}/SubDir/cache" "${HOME}/.cache"
        ;;
    physical-parent|relative-home)
        mv "${HOME}/.local" "${HOME}/.cache" "${HOME}/.config" "${etc}/"
        installed="${etc}/.local/bin/multmux"
        if [[ "${scenario}" == physical-parent ]]; then
            ln -s "${etc}/multmux.conf.d" "${HOME}/home"
            run_home="${HOME}/home/.."
        else
            ln -s "${etc}" "${HOME}/home"
            mkdir -p "${HOME}/decoy/home"
            run_home=home
            cdpath="${HOME}/decoy"
        fi
        ;;
    relative-system) run_etc=etc ;;
    esac
    before="$(uninstall_inventory "${MM_FAKE_HOME}")"

    run bash -c 'cd -- "$1" && HOME="$2" MULTMUX_ETC_DIR="$3" CDPATH="$4" "$5" uninstall' \
        _ "${MM_FAKE_HOME}" "${run_home}" "${run_etc}" "${cdpath}" "${installed}" <<< y

    [ "${status}" -ne 0 ]
    [ "$(uninstall_inventory "${MM_FAKE_HOME}")" = "${before}" ]
}

@test "uninstall: refuses unsafe paths when .config links to the system root" {
    assert_uninstall_refused config-root
}

@test "uninstall: refuses unsafe paths when .config links to system drop-ins" {
    assert_uninstall_refused config-drop-in
}

@test "uninstall: refuses unsafe paths when .config links to a system subdirectory" {
    assert_uninstall_refused config-subdir
}

@test "uninstall: refuses unsafe paths when .cache links into the system tree" {
    assert_uninstall_refused cache
}

@test "uninstall: refuses unsafe paths when HOME uses a symlink followed by dot-dot" {
    assert_uninstall_refused physical-parent
}

@test "uninstall: refuses unsafe paths when .config links into the system tree with different case" {
    assert_uninstall_refused case-spelling
}

@test "uninstall: refuses unsafe paths when the system directory ends in a newline" {
    assert_uninstall_refused newline-system
}

@test "uninstall: refuses unsafe paths when .config is a dangling symlink" {
    assert_uninstall_refused dangling-config
}

@test "uninstall: refuses unsafe paths when the system directory override is relative" {
    assert_uninstall_refused relative-system
}

@test "uninstall: refuses unsafe paths when relative HOME links into the system tree despite CDPATH" {
    assert_uninstall_refused relative-home
}

@test "uninstall: accepts a configuration directory in the newline-suffixed system sibling" {
    stage_uninstall
    mm_write_system_conf multmux.conf 'OVERFLOW_PANES=2'
    mm_write_system_conf multmux.conf.d/10-sys.conf 'INNER_SESSIONS=3'
    sibling="${MULTMUX_ETC_DIR}"$'\n'
    mv "${HOME}/.config" "${sibling}"
    ln -s "${sibling}" "${HOME}/.config"
    before="$(uninstall_inventory "${MULTMUX_ETC_DIR}")"

    run "${installed}" uninstall <<< y

    [ "${status}" -eq 0 ]
    for entry in "${uninstall_entries[@]}"; do
        [ ! -e "${entry}" ]
    done
    [ "$(uninstall_inventory "${MULTMUX_ETC_DIR}")" = "${before}" ]
}

@test "uninstall: removes a configuration hard link without changing the system file" {
    stage_uninstall
    conf="${HOME}/.config/multmux.conf"
    mm_write_system_conf multmux.conf 'OVERFLOW_PANES=2'
    target="${MULTMUX_ETC_DIR}/multmux.conf"
    cp "${target}" "${BATS_TEST_TMPDIR}/before.conf"
    rm "${conf}"
    ln "${target}" "${conf}"

    run "${installed}" uninstall <<< y

    [ "${status}" -eq 0 ]
    [ ! -e "${conf}" ]
    cmp "${target}" "${BATS_TEST_TMPDIR}/before.conf"
}

@test "uninstall: rejects --config without removing anything" {
    stage_uninstall
    before="$(uninstall_inventory "${HOME}")"

    run "${installed}" uninstall --config <<< y

    [ "${status}" -ne 0 ]
    [ "$(uninstall_inventory "${HOME}")" = "${before}" ]
}
