#!/usr/bin/env bats

BATS_TEST_TIMEOUT=10

setup() {
    load '../helpers/common'
    mm_set_fake_home
    mm_source
}

teardown() {
    # Sourced multmux leaves nounset on, and after a failed test bats expands its unset BATS_killer_pid after this runs.
    set +u
    local pid
    if [[ -s "${BATS_TEST_TMPDIR}/job.pid" ]]; then
        read -r pid < "${BATS_TEST_TMPDIR}/job.pid"
        if kill -0 "${pid}" 2>/dev/null; then
            kill "${pid}"
        fi
    fi
}

system_defaults() {
    mkdir -p "${MULTMUX_ETC_DIR}"
    cp "${MULTMUX_REPO_ROOT}/defaults/multmux.conf" "${SYSTEM_CONF_FILE}"
}

drop_in() {
    mm_write_user_conf multmux.conf.d/20-test.conf "$1"
}

assert_failed_at() {
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"$1"* ]]
}

without_overflow() {
    sed '/^OVERFLOW_PANES=/d' "${MULTMUX_REPO_ROOT}/defaults/multmux.conf" > "${CONF_FILE}"
}

@test "load_config: reports all four paths when no layer exists" {
    run load_config
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${SYSTEM_CONF_FILE}"*"${SYSTEM_CONF_D}/*.conf"*"${CONF_FILE}"*"${CONF_D}/*.conf"* ]]
}

@test "load_config: resolves relative system paths before a layer changes directory" {
    system_defaults
    printf '\ncd "${HOME}/elsewhere"\n' >> "${SYSTEM_CONF_FILE}"
    mkdir "${HOME}/elsewhere"
    mm_write_system_conf multmux.conf.d/20-test.conf 'INNER_SESSIONS=17'

    cd "${HOME}"
    export MULTMUX_ETC_DIR=etc
    mm_source
    load_config

    [ "${INNER_SESSIONS}" -eq 17 ]
}

@test "load_config: resolves relative HOME before a layer changes directory" {
    cd "${BATS_TEST_TMPDIR}"
    export HOME=home
    local mm_install_path="${PWD}/home/.config"
    mkdir -p "${mm_install_path}"
    mm_install_default_config
    printf '\nINNER_SESSIONS=17\n' >> "${mm_install_path}/multmux.conf"
    mkdir -p elsewhere/home/.config
    printf 'INNER_SESSIONS=22\n' > elsewhere/home/.config/multmux.conf
    printf -v change_dir 'cd %q' "${PWD}/elsewhere"
    mm_write_system_conf multmux.conf.d/20-cd.conf "${change_dir}"

    mm_source
    load_config

    [ "${INNER_SESSIONS}" -eq 17 ]
}

@test "load_config: reads shipped defaults from the user file alone" {
    mm_install_default_config

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: reads shipped defaults from the system file alone" {
    system_defaults

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: system drop-in overrides the system file" {
    system_defaults
    printf '\nINNER_SESSIONS=11\n' >> "${SYSTEM_CONF_FILE}"
    mm_write_system_conf multmux.conf.d/20-test.conf 'INNER_SESSIONS=13'

    load_config

    [ "${INNER_SESSIONS}" -eq 13 ]
}

@test "load_config: user file overrides the system drop-in" {
    system_defaults
    mm_write_system_conf multmux.conf.d/20-test.conf 'INNER_SESSIONS=13'
    mm_write_user_conf multmux.conf 'INNER_SESSIONS=17'

    load_config

    [ "${INNER_SESSIONS}" -eq 17 ]
}

@test "load_config: user drop-in overrides the user file" {
    mm_install_default_config
    printf '\nINNER_SESSIONS=17\n' >> "${CONF_FILE}"
    drop_in 'INNER_SESSIONS=19'

    load_config

    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "load_config: preserves a setting present only in an earlier layer" {
    system_defaults
    printf '\nMAIN_PANE_WIDTH=71%%\n' >> "${SYSTEM_CONF_FILE}"
    mm_write_system_conf multmux.conf.d/20-test.conf 'INNER_SESSIONS=13'
    mm_write_user_conf multmux.conf 'INNER_SESSIONS=17'
    drop_in 'INNER_SESSIONS=19'

    load_config

    [ "${MAIN_PANE_WIDTH}" = '71%' ]
}

@test "load_config: sorts drop-ins by name rather than by number" {
    mm_install_default_config
    mm_write_user_conf multmux.conf.d/9-a.conf 'INNER_SESSIONS=19'
    mm_write_user_conf multmux.conf.d/10-a.conf 'INNER_SESSIONS=17'

    load_config

    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "load_config: uses byte order even under a different locale" {
    mm_install_default_config
    mm_write_user_conf multmux.conf.d/B.conf 'INNER_SESSIONS=17'
    mm_write_user_conf multmux.conf.d/a.conf 'INNER_SESSIONS=19'
    run env LC_ALL=en_US.UTF-8 bash -c 'cd "$1" && printf "%s\n" *.conf' bash "${CONF_D}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == $'a.conf\nB.conf' ]] || skip 'Locale does not sort the fixture in reverse byte order'

    export LC_ALL=en_US.UTF-8
    load_config

    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "load_config: uses ascending byte order despite inherited GLOBSORT" {
    mm_install_default_config
    mm_write_user_conf multmux.conf.d/20-x.conf 'INNER_SESSIONS=17'
    mm_write_user_conf multmux.conf.d/21-x.conf 'INNER_SESSIONS=19'
    printf 'GLOBSORT=-name\n' > "${HOME}/bash-env"
    export BASH_ENV="${HOME}/bash-env"
    run bash -c 'cd "$1" && printf "%s\n" *.conf' bash "${CONF_D}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == $'21-x.conf\n20-x.conf' ]] || skip 'Bash does not sort this fixture using GLOBSORT'

    run bash -c 'source "$1"; load_config; printf "%s\n" "${INNER_SESSIONS}"' bash "${MULTMUX_SCRIPT}"

    [ "${status}" -eq 0 ]
    [ "${output}" = 19 ]
}

@test "load_config: restores nocaseglob and failglob after strict matching" {
    mm_install_default_config
    mkdir -p "${SYSTEM_CONF_D}"
    mm_write_user_conf multmux.conf.d/X.CONF 'INNER_SESSIONS=17'

    run env BASHOPTS=nocaseglob:failglob bash -c '
        source "$1"
        load_config
        shopt -q nocaseglob failglob
        printf "%s\n" "${INNER_SESSIONS}"
    ' bash "${MULTMUX_SCRIPT}"

    [ "${status}" -eq 0 ]
    [ "${output}" = 10 ]
}

@test "load_config: reads drop-ins with noglob and restores noglob" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=19'
    set -f

    load_config

    [[ "$-" == *f* ]]
    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "load_config: reads drop-ins despite GLOBIGNORE and restores it" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=19'
    GLOBIGNORE="${CONF_D}/20-test.conf"

    load_config

    [ "${GLOBIGNORE}" = "${CONF_D}/20-test.conf" ]
    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "config_files: restores dotglob and GLOBIGNORE independently" {
    GLOBIGNORE=nomatch
    shopt -u dotglob

    config_files

    if shopt -q dotglob; then return 1; fi
    [ "${GLOBIGNORE}" = nomatch ]
}

@test "load_config: reads settings with a changed caller IFS" {
    mm_install_default_config
    IFS=:

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: separates missing names by spaces despite caller IFS" {
    mm_write_user_conf multmux.conf ':'
    IFS=:

    run load_config

    [ "${status}" -eq 1 ]
    [[ "${output}" == *'START_DIR MAIN_PANE_WIDTH OVERFLOW_PANES INNER_SESSIONS BASE_CONF OUTER_CONF INNER_CONF SESSION_NAME_COMPONENT_MAX SESSION_NAME_TOTAL_MAX'* ]]
}

@test "load_config: does not run BASH_ENV in its child" {
    mm_install_default_config
    printf '%s\n' 'echo visit >> "${HOME}/visits"' > "${HOME}/bash-env"
    export BASH_ENV="${HOME}/bash-env"

    bash -c 'source "$1"; load_config' bash "${MULTMUX_SCRIPT}"

    [ "$(wc -l < "${HOME}/visits")" -eq 1 ]
}

@test "load_config: skips backups, dotfiles, directories and other names" {
    mm_install_default_config
    mm_write_user_conf multmux.conf.d/x.conf.bak 'INNER_SESSIONS=17'
    mm_write_user_conf multmux.conf.d/README 'INNER_SESSIONS=19'
    mm_write_user_conf multmux.conf.d/.hidden.conf 'INNER_SESSIONS=23'
    mkdir "${CONF_D}/x.conf"

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: loads a drop-in with a newline in its name" {
    mm_install_default_config
    mm_write_user_conf $'multmux.conf.d/line\nbreak.conf' 'INNER_SESSIONS=19'

    load_config

    [ "${INNER_SESSIONS}" -eq 19 ]
}

@test "load_config: lets later layers compute values from earlier layers" {
    system_defaults
    printf '\nOVERFLOW_PANES=1\n' >> "${SYSTEM_CONF_FILE}"
    drop_in 'OVERFLOW_PANES=$((OVERFLOW_PANES + 1))'

    load_config

    [ "${OVERFLOW_PANES}" -eq 2 ]
}

@test "write_temp_configs: retains the defaults when a drop-in appends to BASE_CONF" {
    mm_install_default_config
    drop_in "BASE_CONF+=\$'\nset -g @extra 1'"

    load_config
    write_temp_configs

    grep -q 'history-limit' "${CACHE_DIR}/outer.conf"
    grep -Fxq 'set -g @extra 1' "${CACHE_DIR}/outer.conf"
}

@test "load_config: preserves shell metacharacters and newlines verbatim" {
    mm_install_default_config
    local expected=$'first\n\'" $(x) ` ; * ?\n' assignment
    printf -v assignment 'OUTER_CONF=%q' "${expected}"
    drop_in "${assignment}"

    load_config

    [ "${OUTER_CONF}" = "${expected}" ]
}

@test "load_config: transfers 200000 additional bytes without writing to TMPDIR" {
    mm_install_default_config
    local original_bytes scratch="${BATS_TEST_TMPDIR}/readonly"
    original_bytes="$(bash -c 'source "$1"; printf "%s" "${BASE_CONF}"' bash "${CONF_FILE}" | wc -c)"
    mkdir -m 500 "${scratch}"
    export TMPDIR="${scratch}"
    drop_in 'printf -v extra "%0200000d" 0
    BASE_CONF+="${extra}"'

    load_config

    [ "$(printf '%s' "${BASE_CONF}" | wc -c)" -eq "$((original_bytes + 200000))" ]
    [ -z "$(find "${scratch}" -mindepth 1 -print)" ]
}

@test "load_config: runs a drop-in side effect once" {
    mm_install_default_config
    drop_in 'echo visit >> "${HOME}/visits"'

    load_config

    [ "$(wc -l < "${HOME}/visits")" -eq 1 ]
}

@test "load_config: sends config stdout to stderr without changing settings" {
    mm_install_default_config
    drop_in 'echo INNER_SESSIONS=42'

    load_config > "${HOME}/stdout" 2> "${HOME}/stderr"

    [ ! -s "${HOME}/stdout" ]
    [ "$(< "${HOME}/stderr")" = 'INNER_SESSIONS=42' ]
    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: retains settings when a drop-in changes IFS" {
    mm_install_default_config
    drop_in 'IFS=:
    INNER_SESSIONS=17'

    load_config

    [ "${INNER_SESSIONS}" -eq 17 ]
    [ "${OVERFLOW_PANES}" -eq 3 ]
}

@test "load_config: keeps the setting when an EXIT trap prints an assignment" {
    mm_install_default_config
    drop_in "trap 'echo INNER_SESSIONS=37' EXIT"

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: preserves stderr NUL bytes and trailing newlines" {
    mm_install_default_config
    drop_in 'printf "a\0b\n\n\n" >&2'
    printf 'a\0b\n\n\n' > "${HOME}/expected"

    load_config 2> "${HOME}/stderr"

    cmp "${HOME}/expected" "${HOME}/stderr"
}

@test "load_config: returns while a background job waits on a FIFO" {
    mm_install_default_config
    export fifo="${BATS_TEST_TMPDIR}/wait.fifo" pid_file="${BATS_TEST_TMPDIR}/job.pid"
    mkfifo "${fifo}"
    drop_in '(read -r _ <"${fifo}") &
    printf "%s\n" "$!" > "${pid_file}"'

    # Close fd 3 only in the subshell so Bats can still report failures.
    (load_config > "${HOME}/stdout" 2> "${HOME}/stderr" 3>&-)

    kill -0 "$(< "${pid_file}")"
    printf 'done\n' > "${fifo}"
}

@test "load_config: stops after an unhandled false and identifies the drop-in" {
    mm_install_default_config
    drop_in 'false
    touch "${HOME}/after"'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [ ! -e "${HOME}/after" ]
}

@test "load_config: rejects an early exit with status zero" {
    mm_install_default_config
    drop_in 'exit 0'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "run_config_loader: discards a partial merge after break before the last layer" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=13
    break'
    mm_write_user_conf multmux.conf.d/30-next.conf 'INNER_SESSIONS=19'
    local CONFIG_ERROR='' rc=0
    local -a CONFIG_FILES=()
    config_files
    INNER_SESSIONS=5

    run_config_loader INNER_SESSIONS || rc=$?

    [ "${rc}" -eq 1 ]
    [[ "${CONFIG_ERROR}" == *"${CONF_D}/20-test.conf"* ]]
    [ "${INNER_SESSIONS}" -eq 5 ]
}

@test "load_config: identifies a drop-in with break before the last layer" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=13
    break'
    mm_write_user_conf multmux.conf.d/30-next.conf 'INNER_SESSIONS=19'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "run_config_loader: discards a partial merge after break in the last layer" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=13
    break'
    local CONFIG_ERROR='' rc=0
    local -a CONFIG_FILES=()
    config_files
    INNER_SESSIONS=5

    run_config_loader INNER_SESSIONS || rc=$?

    [ "${rc}" -eq 1 ]
    [[ "${CONFIG_ERROR}" == *"${CONF_D}/20-test.conf"* ]]
    [ "${INNER_SESSIONS}" -eq 5 ]
}

@test "load_config: identifies a drop-in with break in the last layer" {
    mm_install_default_config
    drop_in 'INNER_SESSIONS=13
    break'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: does not accept an EXIT trap as a completion record" {
    mm_install_default_config
    drop_in "trap 'printf \"__mm_loaded\\0\\0\"; echo __mm_loaded' EXIT
    exit 0"

    local rc=0
    (load_config) > "${HOME}/stdout" 2> "${HOME}/stderr" || rc=$?
    status=${rc}
    output="$(tr -d '\000' < "${HOME}/stderr")"

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: identifies a drop-in that kills its shell" {
    mm_install_default_config
    drop_in 'kill -9 $$'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [[ "${output}" =~ (^|[^[:alnum:]_])137([^[:alnum:]_]|$) ]]
}

@test "load_config: identifies a syntax error on the second line" {
    mm_install_default_config
    drop_in $':\nif then fi'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [[ "${output}" == *"${CONF_D}/20-test.conf"*'line 2'*$'\n'*"${CONF_D}/20-test.conf"* ]]
}

@test "load_config: identifies an unset variable and its drop-in" {
    mm_install_default_config
    drop_in 'START_DIR=$NOPE'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [[ "${output}" == *'NOPE'*$'\n'*"${CONF_D}/20-test.conf"* ]]
}

@test "load_config: stops on a failed substitution in an assignment" {
    mm_install_default_config
    drop_in 'START_DIR="$(false; printf x)"'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: rejects a syntax error inside a substitution" {
    mm_install_default_config
    drop_in ': "$(if then fi)"'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: continues a substitution in an if condition" {
    mm_install_default_config
    drop_in 'if X="$(false; printf y)"; then INNER_SESSIONS=13; fi'

    load_config

    [ "${INNER_SESSIONS}" -eq 13 ]
}

@test "load_config: forwards a failing command diagnostic before identifying its drop-in" {
    mm_install_default_config
    drop_in 'EXTRA="$(cat "${BATS_TEST_TMPDIR}/missing")"'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [[ "${output}" == *'cat:'*"${BATS_TEST_TMPDIR}/missing"*$'\n'*"${CONF_D}/20-test.conf"* ]]
}

@test "load_config: retains earlier stderr and identifies the later failure" {
    mm_install_default_config
    drop_in 'echo fixture-output >&2'
    mm_write_user_conf multmux.conf.d/30-fail.conf 'false'

    run load_config

    assert_failed_at "${CONF_D}/30-fail.conf"
    [[ "${output}" == fixture-output$'\n'*"${CONF_D}/30-fail.conf"* ]]
}

@test "load_config: identifies an unreadable drop-in" {
    ((EUID != 0)) || skip 'Root can read mode 000 files'
    mm_install_default_config
    drop_in 'INNER_SESSIONS=17'
    chmod 000 "${CONF_D}/20-test.conf"

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
    [[ "${output}" == *"${CONF_D}/20-test.conf"*$'\n'*"${CONF_D}/20-test.conf"* ]]
}

@test "load_config: identifies a drop-in that reads at end of input" {
    mm_install_default_config
    drop_in 'read -r answer'

    run load_config < /dev/null

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: permits Bash errexit exemptions before a successful final command" {
    mm_install_default_config
    drop_in 'if false; then INNER_SESSIONS=2; fi
    false && true
    ! false
    export E="$(false)"
    INNER_SESSIONS=7'

    load_config

    [ "${INNER_SESSIONS}" -eq 7 ]
}

@test "load_config: rejects a failed final command in an AND list" {
    mm_install_default_config
    drop_in 'true && false'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: rejects a pipeline failure before its last command" {
    mm_install_default_config
    drop_in 'false | true'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: rejects a nonzero source status from a handled final command" {
    mm_install_default_config
    drop_in '[[ -d "${BATS_TEST_TMPDIR}/missing" ]] && INNER_SESSIONS=2'

    run load_config

    assert_failed_at "${CONF_D}/20-test.conf"
}

@test "load_config: accepts a false condition in a final if statement" {
    mm_install_default_config
    drop_in 'if [[ -d "${BATS_TEST_TMPDIR}/missing" ]]; then INNER_SESSIONS=2; fi'

    load_config

    [ "${INNER_SESSIONS}" -eq 10 ]
}

@test "load_config: rejects a missing setting without changing the file" {
    without_overflow
    cp "${CONF_FILE}" "${HOME}/original"

    run load_config

    assert_failed_at OVERFLOW_PANES
    cmp "${HOME}/original" "${CONF_FILE}"
}

@test "load_config: does not substitute an exported value for a missing setting" {
    without_overflow
    export OVERFLOW_PANES=2

    run load_config

    assert_failed_at OVERFLOW_PANES
}

@test "load_config: rejects SESSION_NAME_TOTAL_MAX below the minimum" {
    mm_install_default_config
    drop_in 'SESSION_NAME_COMPONENT_MAX=20
    SESSION_NAME_TOTAL_MAX=21'

    run load_config

    assert_failed_at SESSION_NAME_TOTAL_MAX
}

@test "load_config: accepts SESSION_NAME_TOTAL_MAX at the minimum" {
    mm_install_default_config
    drop_in 'SESSION_NAME_COMPONENT_MAX=20
    SESSION_NAME_TOTAL_MAX=22'

    load_config

    [ "${SESSION_NAME_TOTAL_MAX}" -eq 22 ]
}

@test "load_config: accepts OVERFLOW_PANES=0" {
    system_defaults
    drop_in 'OVERFLOW_PANES=0'

    load_config

    [ "${OVERFLOW_PANES}" = 0 ]
}

@test "load_config: accepts OVERFLOW_PANES=7" {
    system_defaults
    drop_in 'OVERFLOW_PANES=7'

    load_config

    [ "${OVERFLOW_PANES}" = 7 ]
}

@test "load_config: rejects OVERFLOW_PANES=8" {
    system_defaults
    drop_in 'OVERFLOW_PANES=8'

    run load_config

    assert_failed_at "OVERFLOW_PANES"
}

@test "load_config: rejects OVERFLOW_PANES=-1" {
    system_defaults
    drop_in 'OVERFLOW_PANES=-1'

    run load_config

    assert_failed_at "OVERFLOW_PANES"
}

@test "load_config: rejects OVERFLOW_PANES=abc" {
    system_defaults
    drop_in 'OVERFLOW_PANES=abc'

    run load_config

    assert_failed_at "OVERFLOW_PANES"
}

@test "load_config: rejects OVERFLOW_PANES=08" {
    system_defaults
    drop_in 'OVERFLOW_PANES=08'

    run load_config

    assert_failed_at "OVERFLOW_PANES"
}

@test "load_config: rejects an empty OVERFLOW_PANES" {
    system_defaults
    drop_in 'OVERFLOW_PANES='

    run load_config

    assert_failed_at "OVERFLOW_PANES"
}

@test "cmd_help: lists the four config locations in load order" {
    run cmd_help

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"${SYSTEM_CONF_FILE}"$'\n'*"${SYSTEM_CONF_D}/*.conf"$'\n'*"${CONF_FILE}"$'\n'*"${CONF_D}/*.conf" ]]
}
