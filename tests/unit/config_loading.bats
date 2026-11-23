#!/usr/bin/env bats
# Unit tests for configuration loading and validation. Every setting has a
# built-in default; /etc/multmux.conf and ~/.config/multmux.conf only
# override it. Runtime commands never write to either file.

setup() {
    load '../helpers/common'
    mm_set_fake_home
    mm_source
}

# --- built-in defaults ---

@test "load_config: with no configuration file at all, uses the built-in defaults" {
    [ ! -f "${CONF_FILE}" ]
    [ ! -f "${MULTMUX_SYSTEM_CONF}" ]
    load_config
    [ "${START_DIR}" = "${HOME}" ]
    [ "${MAIN_PANE_WIDTH}" = "60%" ]
    [ "${OVERFLOW_PANES}" = "3" ]
    [ "${INNER_SESSIONS}" = "10" ]
    [ "${SESSION_NAME_COMPONENT_MAX}" = "20" ]
    [ "${SESSION_NAME_TOTAL_MAX}" = "60" ]
    [ -n "${BASE_CONF}" ]
    [ -n "${OUTER_CONF}" ]
    [ -n "${INNER_CONF}" ]
}

@test "load_config: the shipped template is entirely commented out and changes nothing" {
    cp "${MULTMUX_REPO_ROOT}/defaults/multmux.conf" "${CONF_FILE}"
    ! grep -qE '^[A-Za-z_]' "${CONF_FILE}"
    load_config
    [ "${INNER_SESSIONS}" = "10" ]
    [ "${OVERFLOW_PANES}" = "3" ]
}

@test "load_config: a file setting one variable leaves every other default intact" {
    printf 'MAIN_PANE_WIDTH="50%%"\n' >"${CONF_FILE}"
    load_config
    [ "${MAIN_PANE_WIDTH}" = "50%" ]
    [ "${INNER_SESSIONS}" = "10" ]
    [ "${OVERFLOW_PANES}" = "3" ]
}

# --- layered system + user files ---

@test "load_config: system file only, values come from it" {
    mm_write_system_config $'INNER_SESSIONS=4'
    [ ! -f "${CONF_FILE}" ]
    load_config
    [ "${INNER_SESSIONS}" = "4" ]
    [ "${OVERFLOW_PANES}" = "3" ]
}

@test "load_config: user file only" {
    printf 'INNER_SESSIONS=7\n' >"${CONF_FILE}"
    [ ! -f "${MULTMUX_SYSTEM_CONF}" ]
    load_config
    [ "${INNER_SESSIONS}" = "7" ]
}

@test "load_config: user value overrides system, system-only variable stays visible" {
    mm_write_system_config $'INNER_SESSIONS=4\nOVERFLOW_PANES=5'
    printf 'INNER_SESSIONS=7\n' >"${CONF_FILE}"
    load_config
    [ "${INNER_SESSIONS}" = "7" ]
    [ "${OVERFLOW_PANES}" = "5" ]
}

@test "load_config: a sparse user file inherits system values instead of resetting them (regression)" {
    mm_write_system_config $'INNER_SESSIONS=4\nOVERFLOW_PANES=5'
    printf 'MAIN_PANE_WIDTH="50%%"\n' >"${CONF_FILE}"
    load_config
    [ "${MAIN_PANE_WIDTH}" = "50%" ]
    [ "${INNER_SESSIONS}" = "4" ]
    [ "${OVERFLOW_PANES}" = "5" ]
}

@test "load_config: never modifies either configuration file" {
    mm_write_system_config $'INNER_SESSIONS=4'
    printf 'MAIN_PANE_WIDTH="50%%"\n' >"${CONF_FILE}"
    local sys_before user_before
    sys_before="$(cat "${MULTMUX_SYSTEM_CONF}")"
    user_before="$(cat "${CONF_FILE}")"
    load_config
    [ "$(cat "${MULTMUX_SYSTEM_CONF}")" = "${sys_before}" ]
    [ "$(cat "${CONF_FILE}")" = "${user_before}" ]
}

# --- tmux blocks: replace vs *_EXTRA ---

@test "load_config: assigning BASE_CONF replaces the built-in block entirely" {
    printf 'BASE_CONF="set -g mouse off"\n' >"${CONF_FILE}"
    load_config
    [ "${BASE_CONF}" = "set -g mouse off" ]
}

@test "load_config: user overriding BASE_CONF replaces the system value entirely" {
    mm_write_system_config $'BASE_CONF="set -g mouse on"'
    printf 'BASE_CONF="set -g mouse off"\n' >"${CONF_FILE}"
    load_config
    [ "${BASE_CONF}" = "set -g mouse off" ]
}

@test "load_config: the *_EXTRA variables default to empty" {
    load_config
    [ -z "${BASE_CONF_EXTRA}" ]
    [ -z "${OUTER_CONF_EXTRA}" ]
    [ -z "${INNER_CONF_EXTRA}" ]
}

@test "write_temp_configs: *_EXTRA text is appended after the built-in block it extends" {
    ensure_cache_dir
    printf 'BASE_CONF_EXTRA="set -g @base-extra 1"\nOUTER_CONF_EXTRA="set -g @outer-extra 1"\nINNER_CONF_EXTRA="set -g @inner-extra 1"\n' >"${CONF_FILE}"
    load_config
    write_temp_configs

    # The built-in blocks are kept, and each extra comes after its own block.
    grep -q 'history-limit' "${CACHE_DIR}/outer.conf"
    grep -q 'history-limit' "${CACHE_DIR}/inner.conf"
    local base_line extra_line
    base_line="$(grep -n 'history-limit' "${CACHE_DIR}/outer.conf" | cut -d: -f1)"
    extra_line="$(grep -n '@base-extra' "${CACHE_DIR}/outer.conf" | cut -d: -f1)"
    ((extra_line > base_line))
    base_line="$(grep -n 'status off' "${CACHE_DIR}/outer.conf" | cut -d: -f1)"
    extra_line="$(grep -n '@outer-extra' "${CACHE_DIR}/outer.conf" | cut -d: -f1)"
    ((extra_line > base_line))
    base_line="$(grep -n 'automatic-rename-format' "${CACHE_DIR}/inner.conf" | cut -d: -f1)"
    extra_line="$(grep -n '@inner-extra' "${CACHE_DIR}/inner.conf" | cut -d: -f1)"
    ((extra_line > base_line))
}

@test "write_temp_configs: OUTER_CONF_EXTRA only reaches the outer server, INNER_CONF_EXTRA only the inner" {
    ensure_cache_dir
    printf 'OUTER_CONF_EXTRA="set -g @outer-only 1"\nINNER_CONF_EXTRA="set -g @inner-only 1"\n' >"${CONF_FILE}"
    load_config
    write_temp_configs
    grep -q '@outer-only' "${CACHE_DIR}/outer.conf"
    ! grep -q '@inner-only' "${CACHE_DIR}/outer.conf"
    grep -q '@inner-only' "${CACHE_DIR}/inner.conf"
    ! grep -q '@outer-only' "${CACHE_DIR}/inner.conf"
}

@test "write_temp_configs: BASE_CONF_EXTRA reaches both servers" {
    ensure_cache_dir
    printf 'BASE_CONF_EXTRA="set -g @both 1"\n' >"${CONF_FILE}"
    load_config
    write_temp_configs
    grep -q '@both' "${CACHE_DIR}/outer.conf"
    grep -q '@both' "${CACHE_DIR}/inner.conf"
}

@test "write_temp_configs: a replaced BASE_CONF still gets its *_EXTRA appended" {
    ensure_cache_dir
    printf 'BASE_CONF="set -g @replaced 1"\nBASE_CONF_EXTRA="set -g @extra 1"\n' >"${CONF_FILE}"
    load_config
    write_temp_configs
    ! grep -q 'history-limit' "${CACHE_DIR}/inner.conf"
    grep -q '@replaced' "${CACHE_DIR}/inner.conf"
    grep -q '@extra' "${CACHE_DIR}/inner.conf"
}

# --- load failures ---

@test "load_config: syntax error in the system file fails and names the file" {
    mm_write_system_config 'this is not valid bash((( '
    run load_config
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Could not load configuration"* ]]
    [[ "${output}" == *"${MULTMUX_SYSTEM_CONF}"* ]]
}

@test "load_config: syntax error in the user file fails and names the file" {
    printf 'this is not valid bash((( \n' >"${CONF_FILE}"
    run load_config
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Could not load configuration"* ]]
    [[ "${output}" == *"${CONF_FILE}"* ]]
}

@test "load_config: a failing command before a succeeding assignment is not ignored (set -e regression)" {
    # A '|| return' style guard turns set -e off inside the sourced file, so
    # 'false' followed by a good assignment used to load as if nothing failed.
    printf 'false\nINNER_SESSIONS=4\n' >"${CONF_FILE}"
    run load_config
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Could not load configuration"* ]]
}

# --- validation ---

@test "load_config: rejects INNER_SESSIONS=0" {
    printf 'INNER_SESSIONS=0\n' >"${CONF_FILE}"
    run load_config
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"INNER_SESSIONS"* ]]
}

@test "load_config: dies if SESSION_NAME_TOTAL_MAX is less than SESSION_NAME_COMPONENT_MAX + 2" {
    printf 'SESSION_NAME_COMPONENT_MAX=20\nSESSION_NAME_TOTAL_MAX=21\n' >"${CONF_FILE}"
    run load_config
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"must be at least"* ]]
}

@test "load_config: accepts SESSION_NAME_TOTAL_MAX exactly at the minimum allowed (COMPONENT_MAX + 2)" {
    printf 'SESSION_NAME_COMPONENT_MAX=20\nSESSION_NAME_TOTAL_MAX=22\n' >"${CONF_FILE}"
    run load_config
    [ "${status}" -eq 0 ]
}

@test "cmd_help: shows both configuration locations" {
    run cmd_help
    [[ "${output}" == *"${MULTMUX_SYSTEM_CONF}"* ]]
    [[ "${output}" == *"${CONF_FILE}"* ]]
}
