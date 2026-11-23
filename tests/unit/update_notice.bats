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

@test "read_update_settings: defaults to AUTO_UPDATE=true, 7 days when CONF_FILE is missing" {
    rm -f "${CONF_FILE}"
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: reads real values from the user config" {
    printf 'AUTO_UPDATE=false\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=1\n' >"${CONF_FILE}"
    read_update_settings
    [ "${AUTO_UPDATE}" = "false" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "1" ]
}

@test "read_update_settings: a broken/unparseable config falls back to defaults instead of dying" {
    printf 'this is not valid bash((( \n' > "${CONF_FILE}"
    run read_update_settings
    [ "${status}" -eq 0 ]
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: AUTO_UPDATE=false in the system file is honored" {
    mm_write_system_config $'AUTO_UPDATE=false\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=2'
    [ ! -f "${CONF_FILE}" ]
    read_update_settings
    [ "${AUTO_UPDATE}" = "false" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "2" ]
}

@test "read_update_settings: user file overrides the system file" {
    mm_write_system_config $'AUTO_UPDATE=false\nAUTO_UPDATE_CHECK_INTERVAL_DAYS=2'
    printf 'AUTO_UPDATE=true\n' >"${CONF_FILE}"
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "2" ]
}

@test "read_update_settings: a variable unset by the files keeps its default" {
    mm_write_system_config 'START_DIR=/tmp'
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: a broken system file falls back to defaults without dying" {
    mm_write_system_config 'this is not valid bash((( '
    run read_update_settings
    [ "${status}" -eq 0 ]
    read_update_settings
    [ "${AUTO_UPDATE}" = "true" ]
    [ "${AUTO_UPDATE_CHECK_INTERVAL_DAYS}" = "7" ]
}

@test "read_update_settings: never used to break 'multmux start' even with a totally missing config" {
    # Sanity/documentation test: read_update_settings itself never dies,
    # unlike load_config. cmd_start relies on this ordering (check_for_update
    # runs before load_config) to still show update notices even when the
    # config is broken in a way load_config itself would reject.
    rm -f "${CONF_FILE}"
    run read_update_settings
    [ "${status}" -eq 0 ]
}

# --- self-managed vs package-managed installs ---

@test "is_self_managed_install: true for the copy install.sh manages" {
    mkdir -p "${INSTALL_DIR}"
    cp "${MULTMUX_SCRIPT}" "${INSTALL_DIR}/multmux"
    SELF_PATH="$(realpath "${INSTALL_DIR}/multmux")"
    is_self_managed_install
}

@test "is_self_managed_install: false for a copy outside ~/.local/bin (package, checkout)" {
    SELF_PATH="/usr/bin/multmux"
    ! is_self_managed_install
}

@test "perform_update: refuses on a package-managed install and points at the package manager" {
    SELF_PATH="/usr/bin/multmux"
    run perform_update
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"package manager"* ]]
}

@test "show_update_notice_if_cached: tells a package-managed install not to run 'multmux update'" {
    SELF_PATH="/usr/bin/multmux"
    echo "9.9.9" > "${CACHE_DIR}/latest_version"
    run show_update_notice_if_cached
    [[ "${output}" == *"9.9.9"* ]]
    [[ "${output}" != *"Run 'multmux update'"* ]]
    [[ "${output}" == *"tool that installed it"* ]]
}
