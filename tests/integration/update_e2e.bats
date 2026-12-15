#!/usr/bin/env bats
# End-to-end tests for the self-update pipeline against a local fake HTTP
# server. Updates install a fresh executable and overwrite the user defaults
# while preserving user drop-ins and system configuration.

BATS_TEST_TIMEOUT=30

setup() {
    load '../helpers/common'
    mm_full_isolation_setup
    mm_start_fake_repo_server
    MM_INSTALLED="$(mm_install_self)"
}

teardown() {
    mm_stop_fake_repo_server
    mm_kill_fake_sockets
}

@test "update --dry-run: reports up to date when the fake repo serves the same version" {
    run "${MM_INSTALLED}" update --dry-run
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"up to date"* ]]
}

@test "update --dry-run: reports a newer version without installing anything" {
    mm_fake_repo_set_version "9.9.9"
    run "${MM_INSTALLED}" update --dry-run
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"newer multmux is available"* ]]
    [[ "${output}" == *"9.9.9"* ]]
    run "${MM_INSTALLED}" --version
    [[ "${output}" != *"9.9.9"* ]]
}

@test "update --dry-run: fails clearly when the repo server is unreachable" {
    mm_stop_fake_repo_server
    export MULTMUX_REPO_URL="http://127.0.0.1:1"
    run "${MM_INSTALLED}" update --dry-run
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Could not check for updates"* ]]
}

@test "update --dry-run: rejects an unknown option" {
    run "${MM_INSTALLED}" update --bogus
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Unknown option"* ]]
}

@test "update: installs the fake repo's version into ~/.local/bin/multmux" {
    mm_fake_repo_set_version "9.9.9"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    run "${MM_INSTALLED}" --version
    [[ "${output}" == *"9.9.9"* ]]
}

# Every path under HOME with the checksum of every file, to prove a refused install changed nothing.
home_manifest() {
    (cd "${HOME}" && find . | LC_ALL=C sort && find . -type f -exec shasum {} + | LC_ALL=C sort)
}

@test "install.sh: refuses tmux 3.4 and changes nothing under HOME" {
    printf '#!/bin/sh\n# sentinel multmux\n' > "${HOME}/.local/bin/multmux"
    chmod +x "${HOME}/.local/bin/multmux"
    printf '# sentinel conf\n' > "${HOME}/.config/multmux.conf"
    mkdir -p "${HOME}/.local/share/bash-completion/completions" "${HOME}/.local/share/zsh/site-functions"
    printf '# sentinel bash\n' > "${HOME}/.local/share/bash-completion/completions/multmux"
    printf '# sentinel zsh\n' > "${HOME}/.local/share/zsh/site-functions/_multmux"
    local before after
    before="$(home_manifest)"
    mm_fake_tmux_version 3.4

    run bash "${MULTMUX_REPO_ROOT}/install.sh"

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"3.5"* ]]
    [[ "${output}" == *"3.4"* ]]
    after="$(home_manifest)"
    [ "${before}" = "${after}" ]
}

@test "install.sh: installs on tmux 3.5a" {
    mm_fake_tmux_version 3.5a
    run bash "${MULTMUX_REPO_ROOT}/install.sh"
    [ "${status}" -eq 0 ]
    cmp "${HOME}/.local/bin/multmux" "${MM_FAKE_REPO_DIR}/multmux"
}

@test "update: installs when seq is not on PATH" {
    local bin="${BATS_TEST_TMPDIR}/without-seq" name
    local -a tools=(awk bash chmod cp curl cut env find grep head mkdir mktemp mv readlink rm sort tmux)
    for name in wget zsh; do
        if type -P "${name}" > /dev/null; then tools+=("${name}"); fi
    done
    mkdir "${bin}"
    for name in "${tools[@]}"; do
        ln -s "$(type -P "${name}")" "${bin}/${name}"
    done
    [ -z "$(PATH="${bin}" command -v seq || true)" ]
    mm_fake_repo_set_version "9.9.9"

    run env PATH="${bin}" "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    run "${MM_INSTALLED}" --version
    [[ "${output}" == *"9.9.9"* ]]
}

@test "update: creates default configuration and an empty drop-in directory in an empty HOME" {
    mv "${MM_INSTALLED}" "${BATS_TEST_TMPDIR}/multmux"
    export HOME="${BATS_TEST_TMPDIR}/empty-home"
    export MULTMUX_ETC_DIR="${HOME}/etc"
    mkdir "${HOME}"

    run "${BATS_TEST_TMPDIR}/multmux" update

    [ "${status}" -eq 0 ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${HOME}/.config/multmux.conf"
    [ -d "${HOME}/.config/multmux.conf.d" ]
    [ -z "$(ls -A "${HOME}/.config/multmux.conf.d")" ]
    [ ! -e "${HOME}/.local/bin/defaults" ]
}

@test "update: overwrites a modified multmux.conf with the served defaults" {
    printf 'OVERFLOW_PANES=1\n' > "${HOME}/.config/multmux.conf"

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${HOME}/.config/multmux.conf"
}

@test "update: dies clearly when neither curl nor wget is available" {
    mm_install_default_config
    mm_hermetic_path_without curl wget
    ! command -v curl &>/dev/null
    ! command -v wget &>/dev/null
    run "${MM_INSTALLED}" update
    [ "${status}" -ne 0 ]
}

@test "update: fails when the repo server is unreachable (real network failure mode)" {
    mm_install_default_config
    mm_stop_fake_repo_server
    export MULTMUX_REPO_URL="http://127.0.0.1:1"
    run "${MM_INSTALLED}" update
    [ "${status}" -ne 0 ]
}

# Check only requests logged during this update, excluding server readiness.
assert_update_requests() {
    local since="$1" expected actual
    shift
    expected="$(printf '%s\n' "$@")"
    actual="$(awk -F '"' -v since="${since}" '
        NR > since && $2 ~ /^[A-Z]+ .* HTTP\/[0-9.]+$/ {
            split($2, request, " ")
            split($3, response, " ")
            print request[1], request[2], response[1]
        }
    ' "${MM_FAKE_REPO_DIR}/server.log")"
    if [[ "${actual}" != "${expected}" ]]; then
        printf 'Expected update requests:\n%s\nObserved update requests:\n%s\n' "${expected}" "${actual}" >&2
        return 1
    fi
}

run_guarded_refusal() {
    local destination="$1" request_offset
    request_offset="$(wc -l < "${MM_FAKE_REPO_DIR}/server.log")"

    PATH="${2:-${PATH}}" run "${MM_INSTALLED}" update

    assert_update_requests "${request_offset}" 'GET /install.sh 200'
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${destination}"* ]]
}

@test "update: download failure leaves the current executable and config unchanged" {
    local request_offset
    printf 'OVERFLOW_PANES=1\n' > "${HOME}/.config/multmux.conf"
    cp "${MM_INSTALLED}" "${BATS_TEST_TMPDIR}/prior-executable"
    cp "${HOME}/.config/multmux.conf" "${BATS_TEST_TMPDIR}/prior-config"
    mm_fake_repo_set_version "9.9.9"
    rm "${MM_FAKE_REPO_DIR}/completions/multmux.zsh"

    request_offset="$(wc -l < "${MM_FAKE_REPO_DIR}/server.log")"

    run "${MM_INSTALLED}" update

    assert_update_requests "${request_offset}" \
        'GET /install.sh 200' 'GET /multmux 200' 'GET /defaults/multmux.conf 200' \
        'GET /completions/multmux.bash 200' 'GET /completions/multmux.zsh 404'
    [ "${status}" -ne 0 ]
    cmp "${BATS_TEST_TMPDIR}/prior-executable" "${MM_INSTALLED}"
    cmp "${BATS_TEST_TMPDIR}/prior-config" "${HOME}/.config/multmux.conf"
}

@test "update: preserves an existing user drop-in byte for byte" {
    mm_write_user_conf multmux.conf.d/10-me.conf 'OVERFLOW_PANES=1'
    local drop_in="${HOME}/.config/multmux.conf.d/10-me.conf"
    cp "${drop_in}" "${BATS_TEST_TMPDIR}/prior-drop-in"

    printf 'OVERFLOW_PANES=1\n' > "${HOME}/.config/multmux.conf"

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${HOME}/.config/multmux.conf"
    cmp "${BATS_TEST_TMPDIR}/prior-drop-in" "${drop_in}"
}

@test "update: preserves both existing system config layers byte for byte" {
    mm_write_system_conf multmux.conf 'OVERFLOW_PANES=1'
    mm_write_system_conf multmux.conf.d/10-sys.conf 'MAIN_PANE_WIDTH=70'
    cp -R "${MULTMUX_ETC_DIR}" "${BATS_TEST_TMPDIR}/prior-etc"

    printf 'OVERFLOW_PANES=1\n' > "${HOME}/.config/multmux.conf"

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${HOME}/.config/multmux.conf"
    diff -r "${BATS_TEST_TMPDIR}/prior-etc" "${MULTMUX_ETC_DIR}"
}

@test "update: does not create a missing system config directory" {
    printf 'OVERFLOW_PANES=1\n' > "${HOME}/.config/multmux.conf"

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${HOME}/.config/multmux.conf"
    [ ! -e "${MULTMUX_ETC_DIR}" ]
}

followed_update_row() {
    local row="$1" conf target
    conf="${HOME}/.config/multmux.conf"
    target="${HOME}/${row}.conf"
    rm "${conf}"
    printf 'OVERFLOW_PANES=1\n' > "${target}"
    case "${row}" in
        absolute) ln -s "${target}" "${conf}" ;;
        relative-chain)
            ln -s ../relay "${conf}"
            ln -s relative-chain.conf "${HOME}/relay"
            ;;
    esac

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    [ -L "${conf}" ]
    if [[ "${row}" == relative-chain ]]; then [ -L "${HOME}/relay" ]; fi
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${target}"
}

@test "update: follows external regular-file links: absolute" {
    followed_update_row absolute
}

@test "update: follows external regular-file links: relative-chain" {
    followed_update_row relative-chain
}

# Include names, kinds, link targets and regular file bytes without following links.
update_tree_digest() (
    set -o pipefail
    find "$1" -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' entry; do
        printf '%s\0' "${entry}"
        if [[ -L "${entry}" ]]; then
            printf 'link\0'
            readlink -n "${entry}" || return
            printf '\0'
        elif [[ -f "${entry}" ]]; then
            printf 'file\0'
            shasum -a 256 < "${entry}" || return
        elif [[ -d "${entry}" ]]; then
            printf 'dir\0'
        elif [[ -p "${entry}" ]]; then
            printf 'fifo\0'
        fi
    done | shasum -a 256
)

# The directory walk exits in subshells. Only an exit at depth zero ends the installer.
assert_hard_link_trace() {
    local trace="$1" target="$2" line command attempted='' quoted
    quoted="'${target//\'/\'\\\'\'}'"
    while IFS= read -r line; do
        command="${line#"${line%%[!+]*}"}"
        case "${command}" in
            "1:check_install_destinations: find ${target} -prune -links +1 -print"|\
            "1:check_install_destinations: find ${quoted} -prune -links +1 -print")
                attempted="${line}"
                ;;
            0:*': exit'|0:*': exit '*)
                if [[ -n "${attempted}" && "${command}" == *': exit 1' ]]; then
                    printf '%s\n' "${attempted}" "${line}"
                    return 0
                fi
                printf 'Installer exited before the expected hard-link refusal: %s\n' "${line}" >&2
                return 1
                ;;
        esac
    done < "${trace}"
    printf 'Expected a hard-link lookup followed by an installer exit for %s\n' "${target}" >&2
    return 1
}

refused_update_with_and_without_find() {
    local conf="$1" bin="${BATS_TEST_TMPDIR}/without-find" name source_path resolved find_path
    local -x MM_INSTALLER_TRACE="${BATS_TEST_TMPDIR}/installer.trace" MM_REAL_BASH
    local -a tools=(awk bash chmod cp curl cut env grep head mkdir mktemp mv readlink rm seq sort tmux)
    # The fallback downloader and zsh warning path are optional in install.sh.
    for name in wget zsh; do
        if type -P "${name}" > /dev/null; then tools+=("${name}"); fi
    done
    find_path="$(type -P find)"
    MM_REAL_BASH="$(type -P bash)"
    mkdir "${bin}"
    cat > "${bin}/trace-env" <<'TRACE_ENV'
PS4='+${BASH_SUBSHELL}:${FUNCNAME[0]:-main}: '
TRACE_ENV
    cat > "${bin}/bash" <<'WRAPPER'
#!/bin/sh
# The updater passes its script path. The installer is read from stdin.
if [ "$#" -ne 0 ]; then
    exec "${MM_REAL_BASH}" "$@"
fi
exec 9>"${MM_INSTALLER_TRACE}" || exit 1
BASH_ENV="${0%/*}/trace-env" BASH_XTRACEFD=9 exec "${MM_REAL_BASH}" -x "$@"
WRAPPER
    chmod +x "${bin}/bash"
    for name in "${tools[@]}"; do
        if [[ "${name}" != bash ]]; then
            source_path="$(type -P "${name}")"
            ln -s "${source_path}" "${bin}/${name}"
        fi
        resolved="$(PATH="${bin}" command -v "${name}")"
        [ "${resolved}" = "${bin}/${name}" ]
        [ -x "${resolved}" ]
    done
    [ -z "$(PATH="${bin}" command -v find || true)" ]

    run_guarded_refusal "${conf}" "${bin}"
    assert_hard_link_trace "${MM_INSTALLER_TRACE}" "${conf}"

    ln -s "${find_path}" "${bin}/find"
    resolved="$(PATH="${bin}" command -v find)"
    [ "${resolved}" = "${bin}/find" ]
    [ "$("${resolved}" "${conf}" -prune -links +1 -print)" = "${conf}" ]

    run_guarded_refusal "${conf}" "${bin}"
    assert_hard_link_trace "${MM_INSTALLER_TRACE}" "${conf}"
}

refused_update_row() {
    local row="$1" root="${BATS_TEST_TMPDIR}/$1" etc conf executable before_executable
    export HOME="${root}/home" MULTMUX_ETC_DIR="${root}/etc"
    if [[ "${row}" == newline-etc ]]; then export MULTMUX_ETC_DIR="${MULTMUX_ETC_DIR}"$'\n'; fi
    etc="${MULTMUX_ETC_DIR}"
    conf="${HOME}/.config/multmux.conf"
    executable="${HOME}/.local/bin/multmux"
    mkdir -p "${HOME}/.config" "${HOME}/.local/bin" "${etc}/multmux.conf.d/sub"
    cp "${MM_INSTALLED}" "${executable}"
    printf 'OVERFLOW_PANES=1\n' > "${etc}/multmux.conf"
    printf 'MAIN_PANE_WIDTH=70\n' > "${etc}/multmux.conf.d/10-sys.conf"
    printf 'INNER_SESSIONS=2\n' > "${etc}/multmux.conf.d/sub/20-sys.conf"
    printf 'OVERFLOW_PANES=2\n' > "${root}/own.conf"
    cd "${root}"
    case "${row}" in
        system-file|newline-etc) ln -s "${etc}/multmux.conf" "${conf}" ;;
        relative-system-link) ln -s ../../etc/multmux.conf "${conf}" ;;
        system-drop-in) ln -s "${etc}/multmux.conf.d/10-sys.conf" "${conf}" ;;
        system-subdir-file) ln -s "${etc}/multmux.conf.d/sub/20-sys.conf" "${conf}" ;;
        link-then-parent)
            ln -s "${etc}/multmux.conf.d/sub" "${root}/bridge"
            ln -s "${root}/bridge/../10-sys.conf" "${conf}"
            ;;
        newline-link)
            ln -s "${etc}/multmux.conf" "${root}/relay"$'\n'
            ln -s "${root}/relay"$'\n' "${conf}"
            ;;
        system-hard-link|missing-find) ln "${etc}/multmux.conf" "${conf}" || skip "Hard links are unavailable in this fixture" ;;
        subdir-hard-link) ln "${etc}/multmux.conf.d/sub/20-sys.conf" "${conf}" || skip "Hard links are unavailable in this fixture" ;;
        user-hard-link) ln "${root}/own.conf" "${conf}" || skip "Hard links are unavailable in this fixture" ;;
        symlink-to-dir) ln -s "${HOME}" "${conf}" ;;
        directory) mkdir "${conf}" ;;
        fifo) mkfifo "${conf}" ;;
        dangling-link) ln -s missing.conf "${conf}" ;;
        dangling-chain)
            ln -s missing.conf "${root}/relay"
            ln -s "${root}/relay" "${conf}"
            ;;
        loop) ln -s multmux.conf "${conf}" ;;
        case-spelling)
            [[ "${root}/ETC" -ef "${etc}" ]] || skip "The fixture filesystem is case-sensitive"
            ln -s "${root}/ETC/multmux.conf" "${conf}"
            ;;
        config-directory|config-drop-ins|config-subdir)
            rmdir "${HOME}/.config"
            case "${row}" in
                config-directory)
                    rm "${etc}/multmux.conf"
                    ln -s "${etc}" "${HOME}/.config"
                    ;;
                config-drop-ins) ln -s "${etc}/multmux.conf.d" "${HOME}/.config" ;;
                config-subdir)
                    ln -s "${root}/own.conf" "${etc}/multmux.conf.d/sub/multmux.conf"
                    ln -s "${etc}/multmux.conf.d/sub" "${HOME}/.config"
                    ;;
            esac
            ;;
        drop-in-directory) ln -s "${etc}/multmux.conf.d" "${HOME}/.config/multmux.conf.d" ;;
        completion-directory)
            mkdir -p "${HOME}/.local/share/bash-completion"
            ln -s "${etc}" "${HOME}/.local/share/bash-completion/completions"
            ;;
        linked-home|relative-home)
            mv "${HOME}" "${root}/original-home"
            ln -s "${etc}" "${HOME}"
            if [[ "${row}" == relative-home ]]; then
                mkdir -p "${root}/decoy/home"
                export HOME=home CDPATH="${root}/decoy"
            fi
            ;;
        missing-before-parent)
            export HOME="${HOME}/missing/../../etc/newhome"
            executable="${HOME}/.local/bin/multmux"
            ;;
        relative-etc)
            export MULTMUX_ETC_DIR=etc
            ln -s "${etc}/multmux.conf" "${conf}"
            ;;
        executable-directory)
            rm "${executable}"
            mkdir "${executable}"
            ;;
    esac
    local before_etc before_root after_etc after_root destination="${conf}"
    before_etc="$(update_tree_digest "${etc}")"
    before_root="$(update_tree_digest "${root}")"
    before_executable="${BATS_TEST_TMPDIR}/${row}.executable"
    if [[ -f "${executable}" ]]; then cp "${executable}" "${before_executable}"; fi

    case "${row}" in
        config-directory|config-drop-ins|config-subdir|drop-in-directory)
            destination="${HOME}/.config/multmux.conf.d"
            ;;
        completion-directory) destination="${HOME}/.local/share/bash-completion/completions" ;;
        linked-home|relative-home) destination="${root}/home/.local/bin" ;;
        missing-before-parent) destination="${HOME}/.local/bin" ;;
        executable-directory) destination="${executable}" ;;
    esac
    if [[ "${row}" == missing-find ]]; then
        [ "${conf}" -ef "${etc}/multmux.conf" ]
        refused_update_with_and_without_find "${conf}"
    else
        run_guarded_refusal "${destination}"
    fi

    after_etc="$(update_tree_digest "${etc}")"
    after_root="$(update_tree_digest "${root}")"
    [ "${before_etc}" = "${after_etc}" ]
    [ "${before_root}" = "${after_root}" ]
    if [[ -f "${before_executable}" ]]; then
        cmp "${before_executable}" "${executable}"
    elif [[ "${row}" != executable-directory ]]; then
        [ ! -e "${executable}" ]
        [ ! -L "${executable}" ]
    fi
    if [[ "${row}" == fifo ]]; then [ -p "${conf}" ]; fi
}

@test "update: refuses unsafe destinations: system-file" {
    refused_update_row system-file
}

@test "update: refuses unsafe destinations: relative-system-link" {
    refused_update_row relative-system-link
}

@test "update: refuses unsafe destinations: system-drop-in" {
    refused_update_row system-drop-in
}

@test "update: refuses unsafe destinations: system-subdir-file" {
    refused_update_row system-subdir-file
}

@test "update: refuses unsafe destinations: link-then-parent" {
    refused_update_row link-then-parent
}

@test "update: refuses unsafe destinations: newline-link" {
    refused_update_row newline-link
}

@test "update: refuses unsafe destinations: system-hard-link" {
    refused_update_row system-hard-link
}

@test "update: refuses unsafe destinations: subdir-hard-link" {
    refused_update_row subdir-hard-link
}

@test "update: refuses unsafe destinations: user-hard-link" {
    refused_update_row user-hard-link
}

@test "update: refuses unsafe destinations: symlink-to-dir" {
    refused_update_row symlink-to-dir
}

@test "update: refuses unsafe destinations: directory" {
    refused_update_row directory
}

@test "update: refuses unsafe destinations: fifo" {
    refused_update_row fifo
}

@test "update: refuses unsafe destinations: dangling-link" {
    refused_update_row dangling-link
}

@test "update: refuses unsafe destinations: dangling-chain" {
    refused_update_row dangling-chain
}

@test "update: refuses unsafe destinations: loop" {
    refused_update_row loop
}

@test "update: refuses unsafe destinations: case-spelling" {
    refused_update_row case-spelling
}

@test "update: refuses unsafe destinations: config-directory" {
    refused_update_row config-directory
}

@test "update: refuses unsafe destinations: config-drop-ins" {
    refused_update_row config-drop-ins
}

@test "update: refuses unsafe destinations: config-subdir" {
    refused_update_row config-subdir
}

@test "update: refuses unsafe destinations: drop-in-directory" {
    refused_update_row drop-in-directory
}

@test "update: refuses unsafe destinations: completion-directory" {
    refused_update_row completion-directory
}

@test "update: refuses unsafe destinations: linked-home" {
    refused_update_row linked-home
}

@test "update: refuses unsafe destinations: missing-before-parent" {
    refused_update_row missing-before-parent
}

@test "update: refuses unsafe destinations: relative-etc" {
    refused_update_row relative-etc
}

@test "update: refuses unsafe destinations: executable-directory" {
    refused_update_row executable-directory
}

@test "update: refuses unsafe destinations: newline-etc" {
    refused_update_row newline-etc
}

@test "update: refuses unsafe destinations: missing-find" {
    refused_update_row missing-find
}

@test "update: refuses unsafe destinations: relative-home" {
    refused_update_row relative-home
}

allowed_update_row() {
    local row="$1" root etc target completion conf before_etc
    root="${BATS_TEST_TMPDIR}/${row}"
    export HOME="${root}/home" MULTMUX_ETC_DIR="${root}/etc"
    etc="${MULTMUX_ETC_DIR}"
    conf="${HOME}/.config/multmux.conf"
    completion="${HOME}/.local/share/bash-completion/completions/multmux"
    mkdir -p "${HOME}/.config" "${etc}"
    printf 'OVERFLOW_PANES=1\n' > "${etc}/multmux.conf"
    cd "${root}"
    target="${conf}"
    case "${row}" in
        newline-sibling)
            mkdir "${etc}"$'\n'
            target="${etc}"$'\n/multmux.conf'
            ln -s "${target}" "${conf}"
            ;;
        completion-link)
            mkdir -p "${completion%/*}"
            ln -s "${etc}/multmux.conf" "${completion}"
            ;;
        relative-etc) export MULTMUX_ETC_DIR=etc ;;
    esac
    printf 'OVERFLOW_PANES=2\n' > "${target}"
    before_etc="$(update_tree_digest "${etc}")"

    run "${MM_INSTALLED}" update

    [ "${status}" -eq 0 ]
    [ "$(update_tree_digest "${etc}")" = "${before_etc}" ]
    cmp "${MM_FAKE_REPO_DIR}/defaults/multmux.conf" "${target}"
    if [[ "${row}" == newline-sibling ]]; then [ -L "${conf}" ]; fi
    if [[ "${row}" == completion-link ]]; then
        [ ! -L "${completion}" ]
        cmp "${MM_FAKE_REPO_DIR}/completions/multmux.bash" "${completion}"
    fi
}

@test "update: writes allowed destinations: newline-sibling" {
    allowed_update_row newline-sibling
}

@test "update: writes allowed destinations: completion-link" {
    allowed_update_row completion-link
}

@test "update: writes allowed destinations: relative-etc" {
    allowed_update_row relative-etc
}

@test "update: installs bash completion into the standard bash-completion v2 path" {
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [ -f "${HOME}/.local/share/bash-completion/completions/multmux" ]
    grep -q "_multmux" "${HOME}/.local/share/bash-completion/completions/multmux"
}

@test "update: installs zsh completion into site-functions" {
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [ -f "${HOME}/.local/share/zsh/site-functions/_multmux" ]
    grep -q "#compdef multmux" "${HOME}/.local/share/zsh/site-functions/_multmux"
}

@test "update: warns when bash-completion's dynamic loader isn't active" {
    export SHELL=/bin/bash
    rm -f "${HOME}/.bashrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"bash-completion's dynamic loader isn't active"* ]]
}

@test "update: stops warning about bash-completion once the user's .bashrc defines the loader" {
    export SHELL=/bin/bash
    printf '_completion_loader() { :; }\n' > "${HOME}/.bashrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"bash-completion's dynamic loader isn't active"* ]]
}

@test "update: never warns about bash-completion when the user's shell isn't bash (regression)" {
    # SHELL=zsh, no .bashrc at all: the bash-completion check must not run
    # just because the bash binary happens to be installed too.
    export SHELL=/bin/zsh
    rm -f "${HOME}/.bashrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"bash-completion"* ]]
}

@test "update: warns when zsh has no completion setup at all" {
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    rm -f "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"doesn't have tab-completion wired up"* ]]
}

@test "update: still warns if \$fpath is set but compinit is never called (regression: fpath alone isn't enough)" {
    # A fpath-membership-only check would have wrongly suppressed this
    # warning: the directory is on fpath, but nothing ever wires
    # 'multmux' to a completion function without a real compinit call.
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    printf 'fpath=("%s/.local/share/zsh/site-functions" $fpath)\n' "${HOME}" > "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"doesn't have tab-completion wired up"* ]]
}

@test "update: stops warning once the user's .zshrc sets fpath and runs compinit" {
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    {
        printf 'fpath=("%s/.local/share/zsh/site-functions" $fpath)\n' "${HOME}"
        printf 'autoload -Uz compinit\n'
        printf 'compinit -u\n'
    } > "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"doesn't have tab-completion wired up"* ]]
}

@test "update: does not warn when fpath/compinit live in .zprofile instead of .zshrc (real terminal is a login shell)" {
    # A real Terminal/iTerm window runs a LOGIN shell, sourcing
    # ~/.zprofile as well as ~/.zshrc (Homebrew's shellenv and similar
    # setup often live in .zprofile). A non-login check would miss this
    # and warn even though completion genuinely works for the user.
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    {
        printf 'fpath=("%s/.local/share/zsh/site-functions" $fpath)\n' "${HOME}"
        printf 'autoload -Uz compinit\n'
        printf 'compinit -u\n'
    } > "${HOME}/.zprofile"
    rm -f "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"doesn't have tab-completion wired up"* ]]
}

@test "update: warns specifically about Oh My Zsh ordering when fpath comes after 'source \$ZSH/oh-my-zsh.sh' (regression)" {
    # The real-world bug: the execution-based _comps check alone can give
    # a false "it's fine" for this exact ordering mistake ('zsh -li -c'
    # does not faithfully reproduce Oh My Zsh's compinit timing, verified
    # directly against a real Oh My Zsh setup), so the textual ordering
    # check must catch it independently of that check's result.
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    {
        echo 'export ZSH="$HOME/.oh-my-zsh"'
        echo 'plugins=()'
        echo 'source $ZSH/oh-my-zsh.sh'
        printf 'fpath=(%s/.local/share/zsh/site-functions $fpath)\n' "${HOME}"
    } > "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"doesn't have tab-completion wired up"* ]]
    [[ "${output}" == *"oh-my-zsh.sh"* ]]
}

@test "update: does not fire the Oh My Zsh ordering message when fpath comes before 'source \$ZSH/oh-my-zsh.sh'" {
    command -v zsh &>/dev/null || skip "zsh not installed"
    export SHELL=/bin/zsh
    {
        echo 'export ZSH="$HOME/.oh-my-zsh"'
        echo 'plugins=()'
        printf 'fpath=(%s/.local/share/zsh/site-functions $fpath)\n' "${HOME}"
        echo 'source $ZSH/oh-my-zsh.sh'
    } > "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"AFTER 'source"* ]]
}

@test "update: never warns about zsh \$fpath when the user's shell isn't zsh (regression)" {
    export SHELL=/bin/bash
    printf '_completion_loader() { :; }\n' > "${HOME}/.bashrc"
    rm -f "${HOME}/.zshrc"
    run "${MM_INSTALLED}" update
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"zsh"* ]]
}

# --- start-triggered background check ---
# mm_full_isolation_setup pre-seeds last_update_check so bare starts never
# reach the network; these tests clear it so the check fires against the
# fake repo server.

@test "start: reports a newer version on the next start without installing when AUTO_UPDATE=false" {
    mm_fake_repo_set_version "9.9.9"
    mm_write_user_conf multmux.conf.d/10-report-only.conf 'AUTO_UPDATE=false'
    rm -f "${HOME}/.cache/multmux/last_update_check"

    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 0 ]

    # The background check caches the version it found; the report-only
    # path never installs, so the installed script is untouched.
    mm_wait_for "[ -s '${HOME}/.cache/multmux/latest_version' ]" 10
    [[ "$(cat "${HOME}/.cache/multmux/latest_version")" == "9.9.9" ]]
    cmp "${MULTMUX_REPO_ROOT}/multmux" "${MM_INSTALLED}"
    [ ! -f "${HOME}/.cache/multmux/just_auto_updated" ]

    run "${MULTMUX_SCRIPT}" start --no-attach
    [[ "${output}" == *"A newer multmux is available: v9.9.9"* ]]
}

@test "start: auto-updates in the background when AUTO_UPDATE=true" {
    mm_fake_repo_set_version "9.9.9"
    rm -f "${HOME}/.cache/multmux/last_update_check"

    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 0 ]

    # install.sh mv's the new script into place (atomic rename, so the
    # still-running first start is unaffected); the marker is the last
    # write of the background success path, so waiting for it proves the
    # whole install finished.
    mm_wait_for "[ -f '${HOME}/.cache/multmux/just_auto_updated' ]" 15
    run "${MM_INSTALLED}" --version
    [[ "${output}" == *"9.9.9"* ]]

    # The freshly installed script consumes the marker on its next run.
    run "${MM_INSTALLED}" start --no-attach
    [[ "${output}" == *"multmux was automatically updated to v9.9.9."* ]]
    [ ! -f "${HOME}/.cache/multmux/just_auto_updated" ]
}

@test "start: does not fetch again inside the check interval" {
    mm_fake_repo_set_version "9.9.9"
    # last_update_check is pre-seeded to "now" by mm_full_isolation_setup.
    local request_offset
    request_offset="$(wc -l < "${MM_FAKE_REPO_DIR}/server.log")"

    run "${MULTMUX_SCRIPT}" start --no-attach
    [ "${status}" -eq 0 ]

    # Settle time so a wrongly spawned fetch could reach the server before
    # the log is read; the interval short-circuit itself is synchronous.
    sleep 1
    # No expected patterns: zero new request lines.
    assert_update_requests "${request_offset}"
}
