# `multmux` development

## Architecture

```
Terminal
└── tmux (socket: multmux-outer)
    ├── Pane 0 (main, left 60%)
    │   └── tmux attach (socket: multmux-inner)
    │       ├── ~/ (named after its cwd, see Session naming)
    │       ├── ~/-1
    │       ├── ...
    │       └── ~/-9
    ├── Pane 1 (overflow)
    ├── Pane 2 (overflow)
    └── Pane 3 (overflow)
```
Inner sessions are named after their current directory, see [Session naming](../README.md#session-naming).

Two sockets ensure:
1. No infinite nesting: outer and inner are completely isolated
2. No conflict with the user's own `tmux` sessions (default socket untouched)
3. Commands like `multmux stop` can safely kill one server without affecting the other or the user's sessions

## Development

The socket names (`multmux-outer`/`multmux-inner`) can be overridden with environment variables, useful for testing without touching a real, running multmux session:

```bash
MULTMUX_OUTER_SOCKET=multmux-outer-test MULTMUX_INNER_SOCKET=multmux-inner-test ./multmux
```

The test suite uses [bats-core](https://github.com/bats-core/bats-core):

```bash
bats tests/unit          # pure-logic tests, no tmux, fast
bats tests/integration   # real tmux against throwaway sockets/config, slower
bats tests/unit tests/integration   # everything
```

See [`tests/README.md`](../tests/README.md) for what each suite covers and the specific failure modes tested.

## Configuration layering

`multmux` reads configuration from four locations in this order, where later files override earlier ones per variable:
1. `/etc/multmux.conf`
2. `/etc/multmux.conf.d/*.conf`
3. `~/.config/multmux.conf`
4. `~/.config/multmux.conf.d/*.conf`

Configuration files are sourced `bash` scripts, which avoids building a custom parser and keeps the code smaller and easier to maintain.

Both `multmux` and `install.sh` require `bash` 4.4 or later because the loader relies on `shopt -s inherit_errexit` and `local -`. Each script checks `BASH_VERSINFO` at startup and exits with an error on older versions (`multmux` prints `error: multmux needs bash 4.4 or later (found <version>).` and `install.sh` prints `[multmux] ERROR: bash >= 4.4 required (found <version>).`).

### Installation and `/etc` guards

Both `/etc/multmux.conf` and `~/.config/multmux.conf` are copies of [`defaults/multmux.conf`](../defaults/multmux.conf), which explains every setting. System packages install `/etc/multmux.conf`, overwrite it on every package update, and create `/etc/multmux.conf.d/`. The one-line installer (`install.sh`, also invoked by `multmux update` via `perform_update`) installs `~/.config/multmux.conf` from `defaults/multmux.conf`, overwrites it on every install and update, and creates `~/.config/multmux.conf.d/`. Neither install method touches the other pair of paths, and neither file should be edited.

`install.sh` never places the executable, the completion files, or the configuration under `/etc`, and `multmux uninstall` (`cmd_uninstall`) never removes anything under `/etc`. Temporary downloads in `install.sh` (`tmp_multmux`, `tmp_defaults`, `tmp_bash_completion`, `tmp_zsh_completion`) go wherever `mktemp` puts them and are not covered by the `/etc` destination guard. Both scripts make a relative `HOME` or `MULTMUX_ETC_DIR` absolute against `PWD` at startup, before deriving `ETC_DIR`, `SYSTEM_CONF_FILE`, `SYSTEM_CONF_D`, `CONF_FILE`, `CONF_D`, `CONF_DIR`, `CACHE_DIR`, or `INSTALL_DIR`. Both scripts then check paths with `in_etc_tree`, which walks up the physical directory tree with `CDPATH='' cd -P` and compares directory identity against `ETC_DIR` with `-ef`. Comparing directory identity catches symlinks followed by `..`, case-insensitive path spellings, and unusual bytes in file names. When `in_etc_tree` cannot complete its walk (a missing path component containing `..`, where `mkdir -p` could create directories outside the walk, a dangling symlink on the way up, or a directory it cannot enter), it returns status `2` and the caller refuses to proceed.

Right after its dependency checks and before its first write, `install.sh` calls `check_install_destinations`:
- Any target directory it creates or writes into (`INSTALL_DIR`, `~/.local/share/bash-completion/completions`, `~/.local/share/zsh/site-functions`, or `~/.config/multmux.conf.d`) must stay outside `ETC_DIR`, and `install.sh` refuses if one is inside `ETC_DIR` or if the check cannot be completed (a directory it cannot enter, a dangling symlink on the way up, or a missing path containing `..`).
- Target file paths `${INSTALL_DIR}/multmux`, `~/.local/share/bash-completion/completions/multmux`, and `~/.local/share/zsh/site-functions/_multmux` must not be existing directories. Because `install.sh` installs the executable and completions with `mv`, a symlink at any of those three paths is replaced with the new file.
- Because `install.sh` writes `~/.config/multmux.conf` with `cp`, it resolves any symlink chain at `${CONF_DIR}/multmux.conf` step by step with `readlink -n`. It refuses when a tool the check needs is missing (`readlink` when `~/.config/multmux.conf` is a symlink, or `find` when the resolved target already exists as a regular file), when the chain exceeds 40 links or loops, when the link is dangling, or when the resolved target exists as a directory, FIFO, or other non-regular file. It also refuses when the target's parent directory is inside `ETC_DIR` or cannot be checked (a directory it cannot enter, a dangling symlink on the way up, or a missing path containing `..`), or when `find` fails. Finally, it refuses when the target is an existing regular file with more than one hard link (`find "${target}" -prune -links +1 -print`), even when every link is outside `/etc`, because `install.sh` cannot tell where the other link lives without scanning the disk. Once those checks pass, `cp` writes through the symlink to the target regular file.

After confirmation and before deleting anything, `cmd_uninstall` calls `check_uninstall_entries` with the five paths it removes (`${INSTALL_DIR}/multmux`, both completion files, `${CACHE_DIR}`, and `${CONF_FILE}`). For each path, `check_uninstall_entries` checks the parent directory (`${entry%/*}`) with `in_etc_tree` and aborts without removing anything if that directory is inside `ETC_DIR` or cannot be checked. Because `rm` does not follow a symlink at the final path component, removing a symlink or hard link whose parent directory is outside `ETC_DIR` remains safe.

Tests can point both `multmux` and `install.sh` at a fake system directory by setting `MULTMUX_ETC_DIR`, which overrides the default `/etc` value for `ETC_DIR`.

### Discovery and `.d` ordering

`config_files` populates the `CONFIG_FILES` array with the layer files that exist, in load order (`SYSTEM_CONF_FILE`, `SYSTEM_CONF_D`, `CONF_FILE`, `CONF_D`). Inside each `.d` directory, only regular files (`[[ -f "${f}" ]]`) matching `*.conf` are included. Dotfiles, directories named `*.conf`, and other file names are ignored.

To guarantee byte-order sorting and literal `*.conf` matching regardless of the caller's environment, `config_files` uses `local -` to save shell flags, runs `set +f` to disable `noglob`, saves `nocaseglob`, `failglob`, and `dotglob` with `shopt -p`, turns all three off, and calls `config_files_glob`. Next, `config_files_glob` declares local `LC_ALL=C`, `GLOBSORT=name` (used by `bash` 5.3 and ignored by earlier versions), and `GLOBIGNORE=''`. `config_files` restores the saved `shopt` state only after `config_files_glob` returns and unwinds its local `GLOBIGNORE`, because unwinding `GLOBIGNORE` can re-enable `dotglob`.

### Single-pass loader

Every `multmux` invocation that needs configuration runs its own load: `cmd_start`, `cmd_reset_layout`, `cmd_add`, `cmd_remove`, and `cmd_auto_rename` (which `tmux` runs as `multmux _auto-rename` from the `window-renamed` hook installed by `write_temp_configs`). A `start` call that finds both servers already running returns before calling `load_config`.

During a load, `run_config_loader` spawns a single child `bash` process that runs `CONFIG_LOADER`. That child starts with `set -euo pipefail` and `shopt -s inherit_errexit`, sources every file in `CONFIG_FILES` once in order, and emits the resulting settings at the end. Running all layers in one child process means each file runs once per load, later files can build on or append to values set by earlier files (for example `OVERFLOW_PANES=$((OVERFLOW_PANES + 1))` or `BASE_CONF+=$'\n...'`), shell option changes made by one file persist into subsequent files, and `multmux` never parses configuration files itself.

`multmux` has no built-in default values for the runtime settings. `load_config` requires every variable listed in `CONFIG_VARS` (`START_DIR`, `MAIN_PANE_WIDTH`, `OVERFLOW_PANES`, `INNER_SESSIONS`, `BASE_CONF`, `OUTER_CONF`, `INNER_CONF`, `SESSION_NAME_COMPONENT_MAX`, `SESSION_NAME_TOTAL_MAX`):
- Empty `CONFIG_FILES`: `load_config` dies with `No configuration found. Looked in: <SYSTEM_CONF_FILE>, <SYSTEM_CONF_D>/*.conf, <CONF_FILE>, <CONF_D>/*.conf`.
- Loader failure after a file started: `CONFIG_ERROR` is `Could not load configuration: <last file started> (exit status <n>)`, and `load_config` dies with that message after whatever `bash` and the configuration files printed to standard error.
- Pre-file loader failure: `CONFIG_ERROR` is `Could not load configuration (exit status <n>)`, or `unknown` if the exit record itself is missing.
- Unset required variables after the loader finishes: `load_config` dies with `Missing required configuration setting(s): <names>. Reinstall multmux to restore its default configuration.`
- Value validation after all nine variables are present: `load_config` checks that `INNER_SESSIONS` is an integer from 1 to 99, that `OVERFLOW_PANES` is an integer from 0 to 7, and that `SESSION_NAME_TOTAL_MAX` is at least `SESSION_NAME_COMPONENT_MAX + 2`.

`read_update_settings` also calls `config_files` and `run_config_loader`, requesting only `AUTO_UPDATE` and `AUTO_UPDATE_CHECK_INTERVAL_DAYS`. It initializes those two variables to `true` and `7` beforehand, redirects the loader's standard error to `/dev/null`, and returns `0` with the fallback values if no configuration files exist or if `run_config_loader` fails. `check_for_update` calls it at the top of `cmd_start`, on every `start`. A `start` that reaches `load_config` therefore performs two configuration loads (one in `read_update_settings` and one in `load_config`), so each configuration file runs twice during such a `start`; a `start` that finds both servers already running returns before `load_config` and performs only the `read_update_settings` load.

### Loader protocol and mechanics

How it works:
- **Records.** The child moves its stdout to fd 3 (`exec 3>&1 1>&2`) and writes only loader records there, as `name NUL value NUL` pairs: `__mm_loading` with each file's path before it runs that file, then, from a final loop step after the last file, each requested setting that is set and `__mm_loaded`. Config files run with fd 3 closed and stdout on stderr, so their output, and anything their `EXIT` traps print, goes to stderr. A wrapper in the process substitution adds `__mm_exit` with the child's exit status after the child has exited.
- **Reading.** The parent reads pairs with `read -r -d ''` and stops at `__mm_exit`, so it never waits for the end of the stream. A background job started by a config file can keep a copy of the record pipe (bash saves the original fd 3 while it runs `source` with `3>&-`), and it cannot hold the load. Names are passed to the child as separate arguments, values are read as data and set with `printf -v`, and only requested names are accepted. Nothing received is ever evaluated as code, and nothing goes through a here-string or a temp file.
- **Acceptance.** Settings are set only when the child exited 0 and wrote `__mm_loaded`. Otherwise nothing is set and the failure names the last file the child started. The child writes the settings and `__mm_loaded` only from the final step of its loop, after the last file, so a `break` that exits the loader's loop, which a top-level `break` in any file does, the last file included, ends the loop before that step and fails the load instead of applying a partial merge. A bare `break` inside a file's own loop only ends that loop, while `break 2` there can exit the loader's loop as well and then fails the load. This does not depend on any trap or variable a config file could change, and it still names the last file started when the child is killed. An `EXIT` trap set by an earlier file runs when the child exits, so a non-zero status from it is reported against the last file started.
- **Diagnostics.** The child's stderr is never captured. In `load_config` it is multmux's stderr, so bash's own message (syntax error, unbound variable) and anything the files printed before the failure come first, followed by the `error:` line. Output from a background job that a file started can still arrive after that line, since it shares the same stderr. `read_update_settings` sends it to `/dev/null`.
- **Environment.** The child unsets the requested names before running any file, so a setting can only come from a layer, never from the environment. `load_config` unsets the settings listed in `CONFIG_VARS` before it calls the loader for the same reason. The child starts with `BASH_ENV` empty, so a user's `BASH_ENV` file never runs inside the loader. Ordinary exported variables such as `HOME` reach config files. multmux does not explicitly export its internal variables. A scalar one such as `CACHE_DIR` still reaches config files, with the value multmux assigned, when it carries the export attribute at launch: a name the user's environment already exported, or automatic exporting such as `set -a` in a `BASH_ENV` file of the outer shell. Arrays such as `CONFIG_VARS` never reach them, since bash does not export arrays. On main config files saw every internal variable, because they ran in multmux's own shell. No other promise is made for names that collide with variables multmux or the loader set themselves.
- **Discovery.** `config_files` uses `local -` to turn noglob off and restore it, turns off `nocaseglob`, `failglob` and `dotglob`, and calls `config_files_glob`, which globs with a local `LC_ALL=C`, `GLOBSORT=name` (ignored before bash 5.3) and an empty `GLOBIGNORE`. `config_files` restores the saved glob options only after `config_files_glob` has returned, because unwinding a local `GLOBIGNORE` can turn `dotglob` back on.
- **Caller state.** `load_config` and `read_update_settings` declare `CONFIG_FILES` and `CONFIG_ERROR` local, so `config_files` and `run_config_loader` work on those locals and a load never changes the caller's variables of the same names. `run_config_loader` matches each record against its arguments one by one, so a caller's `IFS` cannot change which settings are accepted.
- **Trust.** Config files are trusted code that runs with the user's rights, as on main, where they ran inside multmux itself. The loader keeps the result correct against mistakes: stray output, traps that print, a changed `IFS` or glob setting, background jobs, early exit. It does not try to stop a file that deliberately writes loader records to fd 3 from an `EXIT` trap, or changes the reserved `__mm_` variables. fd 3 and names starting with `__mm_` are reserved for the loader.
- **Failure rules.** Each file runs with `source` in a bash that starts with `set -euo pipefail` and `shopt -s inherit_errexit`. The load fails, naming the file, whenever that bash stops before it has run every file. Which commands make it stop is bash's own behavior for those options:
  - `set -e` (errexit) stops it when a command or pipeline fails and the failure is not handled. A failure is handled in an `if`, `while` or `until` condition, in a `&&` or `||` list except its last command, and after `!`. With `pipefail`, which is on unless a file turns it off, a pipeline fails when any of its commands fails. Without it, only the pipeline's last command counts. Handling also covers a `$(...)` inside such a command: in `if X="$(false; printf y)"; then`, the substitution runs to its end.
  - `$(...)` and `( )` run in a subshell. `exit`, an unhandled failure or an unbound variable inside one ends only that subshell, with a non-zero status for the last two. The loader shell sees only the status of the command around it: a command made only of assignments takes the status of its last substitution, and builtins such as `:`, `echo` and `export` return their own status, which hides the substitution's. That status then follows the errexit rule above: `if X="$(exit 7)"; then` takes status 7, and the load continues because the `if` condition handles it.
  - `set -u` (nounset) stops it at an unbound variable in the loader shell, also inside an `if` condition and also while errexit is off.
  - `exit` at file level stops it, whatever the status.
  - A syntax error written in a file, also inside `$(...)`, makes `source` return non-zero, which stops the load while errexit is on. `eval` of a malformed string is a failing command like any other.
  - `source` returns the status of the file's last command, so a file whose last command returns non-zero stops the load while errexit is on, even when that failure was handled inside the file. `[[ -d ~/code ]] && START_DIR=~/code` as the last line fails when `~/code` is missing. Write it with `if`.
  - A file can turn these options off and back on (`set +e`, `set -e`, `set +u`), and each change lasts for the rest of the load until a file changes it again.
  - A config file must not read input. Its stdin is multmux's stdin, and `read` at end of input is a failing command like any other.
  - `return 0` or `continue` at file level ends that file early, and the load goes on with the next file. A non-zero `return` makes `source` return that status, which stops the load while errexit is on. `break` at file level, in any file including the last, exits the loader's loop before its final step, which fails the load (see Acceptance). A bare `break` inside a loop of the file's own only ends that loop. `break 2` there can exit the loader's loop too, which fails the load.
  - Examples, all verified through the reference loader on bash 5.3 and 4.4, each followed by another command in the file. Run as a file's last command, every one in the second list still loads except `false && true`, which then stops the load by the last-command rule:
    - stop the load: `false`, `true && false`, `false | true`, `X="$(false)"`, `X="$(: $NOPE)"`, `local L="$(false)"` at file level (`local` fails outside a function), `X=$NOPE`, `if [[ $NOPE ]]; then :; fi`, `exit 0`, `read -r x` at end of input, a syntax error in the file, `: "$(if then fi)"`, `X="$(eval "if then fi")"`, `X=$NOPE` or `exit 0` after `set +e`, `set +e`, `false`, `set -e`, `false` in that order (the second `false` stops it), `return 7`, and `break` or `break 2` in any file, the last one included
    - do not stop it: `if false; then :; fi`, `false && true` (not as the file's last command), `! false`, `: "$(false)"`, `echo "$(false)"`, `export E="$(false)"`, `X="$(false)" Y="$(true)"`, `X="$(exit 0)"`, `: "$(: $NOPE)"`, `if X="$(false; printf y)"; then :; fi`, `if X="$(eval "if then fi"; printf y)"; then :; fi`, `: "$(eval "if then fi")"`, `if read -r x; then :; fi` at end of input, `false` or `read -r x` after `set +e`, `X=$NOPE` after `set +u`, and `while X="$(exit 7)"; do :; done`, `until X="$(exit 7)"; do break; done`, `X="$(exit 7)" | true` after `set +o pipefail`, `continue` or `return 0` at file level, also in the last file, `set -- a b c` followed by `shift` in a file, and `for x in 1 2 3; do break; done` in the last file. `for x in 1 2; do break 2; done` in the last file, by contrast, stops the load
- Both callers check that `CONFIG_FILES` is not empty before calling `run_config_loader`.
