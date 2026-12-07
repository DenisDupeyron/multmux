#!/usr/bin/env bats
# Unit tests for the update-notice caching logic: show_update_notice_if_cached
# and read_update_settings. Pure filesystem/state logic, no tmux/network.

setup() {
    load '../helpers/common'
    mm_set_fake_home
    mm_source
    ensure_cache_dir
}

# --- show_update_notice_if_cached ---

@test "show_update_notice_if_cached: silent when there's nothing cached at all" {
    run show_update_notice_if_cached
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "show_update_notice_if_cached: reports and clears a pending 'just auto-updated' marker" {
    touch "${CACHE_DIR}/just_auto_updated"
    run show_update_notice_if_cached
    [[ "${output}" == *"automatically updated"* ]]
    [ ! -f "${CACHE_DIR}/just_auto_updated" ]
}

@test "show_update_notice_if_cached: the auto-updated marker takes priority over a cached latest_version" {
    touch "${CACHE_DIR}/just_auto_updated"
    echo "9.9.9" > "${CACHE_DIR}/latest_version"
    run show_update_notice_if_cached
    [[ "${output}" == *"automatically updated"* ]]
    [[ "${output}" != *"9.9.9"* ]]
}

@test "show_update_notice_if_cached: reports a cached newer version" {
    echo "9.9.9" > "${CACHE_DIR}/latest_version"
    run show_update_notice_if_cached
    [[ "${output}" == *"9.9.9"* ]]
}

@test "show_update_notice_if_cached: an empty latest_version file produces no notice" {
    : > "${CACHE_DIR}/latest_version"
    run show_update_notice_if_cached
    [ -z "${output}" ]
}

# --- read_update_settings ---

@test "read_update_settings: defaults to AUTO_UPDATE=true, 7 days when no layer exists" {
    run read_update_settings
    [ "${status}" -eq 0 ]
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: reads real values from a user drop-in" {
    mm_write_user_conf "multmux.conf.d/10-update.conf" $'AUTO_UPDATE=false\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=1'
    read_update_settings
    [ "${AUTO_UPDATE}" = "false" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "1" ]
}

@test "read_update_settings: a broken layer falls back silently to defaults" {
    mm_write_user_conf "multmux.conf.d/10-broken.conf" 'false'
    local stdout_file="${BATS_TEST_TMPDIR}/stdout" stderr_file="${BATS_TEST_TMPDIR}/stderr"
    read_update_settings >"${stdout_file}" 2>"${stderr_file}"
    local result=$?
    [ "${result}" -eq 0 ]
    [ "$(wc -c <"${stdout_file}" | tr -d ' ')" -eq 0 ]
    [ "$(wc -c <"${stderr_file}" | tr -d ' ')" -eq 0 ]
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: reads AUTO_UPDATE=false from a system drop-in" {
    mm_write_system_conf "multmux.conf.d/10-update.conf" 'AUTO_UPDATE=false'
    read_update_settings
    [ "${AUTO_UPDATE}" = "false" ]
}

@test "read_update_settings: a user drop-in overrides the system drop-in" {
    mm_write_system_conf "multmux.conf.d/10-update.conf" $'AUTO_UPDATE=false\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=1'
    mm_write_user_conf "multmux.conf.d/10-update.conf" $'AUTO_UPDATE=true\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=3'
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "3" ]
}

@test "read_update_settings: leaves unrelated caller settings unchanged" {
    mm_write_user_conf "multmux.conf.d/10-update.conf" $'AUTO_UPDATE=false\nINNER_SESSIONS=99\nBASE_CONF=unexpected'
    INNER_SESSIONS=4
    unset BASE_CONF
    read_update_settings
    [ "${AUTO_UPDATE}" = "false" ]
    [ "${INNER_SESSIONS}" = "4" ]
    [ -z "${BASE_CONF+x}" ]
}

@test "read_update_settings: discards NUL output from a layer" {
    mm_write_user_conf "multmux.conf.d/10-output.conf" $'printf "\\0"\nprintf "\\0" >&2'
    local stdout_file="${BATS_TEST_TMPDIR}/stdout" stderr_file="${BATS_TEST_TMPDIR}/stderr"
    read_update_settings >"${stdout_file}" 2>"${stderr_file}"
    [ "$(wc -c <"${stdout_file}" | tr -d ' ')" -eq 0 ]
    [ "$(wc -c <"${stderr_file}" | tr -d ' ')" -eq 0 ]
}

@test "read_update_settings: leaves caller loader state unchanged after failure" {
    mm_write_user_conf "multmux.conf.d/10-broken.conf" 'false'
    CONFIG_FILES=(x)
    CONFIG_ERROR=y
    read_update_settings
    local result=$?
    [ "${result}" -eq 0 ]
    [ "${CONFIG_FILES[*]}" = "x" ]
    [ "${CONFIG_ERROR}" = "y" ]
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}
