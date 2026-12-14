# Packaging `multmux`

## Configuration

Packaged installs write [`defaults/multmux.conf`](../defaults/multmux.conf) to `/etc/multmux.conf`, overwrite it on every package update, and create `/etc/multmux.conf.d/` for system-wide `*.conf` drop-in files. See [Configuration layering](development.md#configuration-layering) for how `multmux` loads and merges configuration across all four layers.

## Why `update` and `uninstall` need changes

Both commands act on what `install.sh` installs under the user's home directory, which does not match a packaged install:
- `multmux update` fetches and runs `install.sh` from GitHub. Running it installs a second copy of `multmux` in `~/.local/bin/multmux`, writes completion files under `~/.local/share/`, and overwrites `~/.config/multmux.conf`.
- `multmux uninstall` deletes `~/.local/bin/multmux`, the completion files under `~/.local/share/`, `~/.cache/multmux`, and `~/.config/multmux.conf`, while leaving the packaged files in place.

## What to change

The package must depend on tmux 3.5 or later, because `multmux` refuses older tmux on every command except `uninstall`.

When building a package, adjust `multmux` and both completion scripts so users manage the installation through their package manager:
- Replace the bodies of `cmd_update` and `cmd_uninstall` in `multmux` with a `die` call that tells the user to update or remove `multmux` with their package manager. Keep both dispatch cases in the main `case` block and keep the `uninstall` bypass on the `tmux` presence and version checks, so `multmux update`, `multmux update --dry-run`, and `multmux uninstall` print that message instead of failing as unknown commands.
- Delete the `update` and `uninstall` lines from the help text in `cmd_help`.
- Rewrite the `printf` line in `cmd_commands` without `update` and `uninstall`. Both completion scripts read command names from `multmux _commands`, so removing them here drops both commands from first-word tab completion.
- Delete the `update)` case from `completions/multmux.bash` and `completions/multmux.zsh` so tab completion no longer offers `--dry-run` after `multmux update`. Neither completion file has an `uninstall)` case.

## Recipe

The commands below apply all seven edits from the root of the repository, using one `sed -i.bak` call per edit. Each step checks with `grep -c` that its anchor lines match exactly once before running `sed`, and then verifies the result after `sed` finishes, so the build stops right away when an anchor no longer matches exactly once or when an after-check fails. Applying a patch file works as well.

```bash
set -euo pipefail

# Replace the body of cmd_update
test "$(grep -c '^cmd_update() {$' multmux)" -eq 1
test "$(grep -c '^        report_latest_version$' multmux)" -eq 1
sed -i.bak '/^cmd_update() {$/,/^}$/c\
cmd_update() {\
    die "Update multmux with your package manager."\
}' multmux && rm -f multmux.bak
test "$(grep -c '^        report_latest_version$' multmux)" -eq 0
test "$(grep -c '^cmd_update() {$' multmux)" -eq 1
test "$(sed -n '/^cmd_update() {$/,/^}$/p' multmux | grep -c '^    die "Update multmux with your package manager\."$')" -eq 1
test "$(grep -c '^    update)$' multmux)" -eq 1

# Replace the body of cmd_uninstall
test "$(grep -c '^cmd_uninstall() {$' multmux)" -eq 1
test "$(grep -c '^    rm -rf "\${CACHE_DIR}"$' multmux)" -eq 1
sed -i.bak '/^cmd_uninstall() {$/,/^}$/c\
cmd_uninstall() {\
    die "Remove multmux with your package manager."\
}' multmux && rm -f multmux.bak
test "$(grep -c '^    rm -rf "\${CACHE_DIR}"$' multmux)" -eq 0
test "$(grep -c '^cmd_uninstall() {$' multmux)" -eq 1
test "$(sed -n '/^cmd_uninstall() {$/,/^}$/p' multmux | grep -c '^    die "Remove multmux with your package manager\."$')" -eq 1
test "$(grep -c '^    uninstall)$' multmux)" -eq 1

# Delete update and uninstall from cmd_help
test "$(grep -c '^  update \[--dry-run\]    Update multmux to the latest version$' multmux)" -eq 1
sed -i.bak '/^  update \[--dry-run\]    Update multmux to the latest version$/d' multmux && rm -f multmux.bak
test "$(grep -c '^  update \[--dry-run\]    Update multmux to the latest version$' multmux)" -eq 0

test "$(grep -c '^  uninstall             Remove multmux and ~/\.config/multmux\.conf (asks for confirmation)$' multmux)" -eq 1
sed -i.bak '\|^  uninstall             Remove multmux and ~/\.config/multmux\.conf (asks for confirmation)$|d' multmux && rm -f multmux.bak
test "$(grep -c '^  uninstall             Remove multmux and ~/\.config/multmux\.conf (asks for confirmation)$' multmux)" -eq 0

# Rewrite the printf line in cmd_commands
old_cmds="    printf '%s\\\\n' start stop attach detach add remove rename status reset-layout update uninstall help version"
new_cmds="    printf '%s\\\\n' start stop attach detach add remove rename status reset-layout help version"
test "$(grep -c "^${old_cmds}\$" multmux)" -eq 1
sed -i.bak "s/^${old_cmds}\$/${new_cmds}/" multmux && rm -f multmux.bak
test "$(grep -c "^${old_cmds}\$" multmux)" -eq 0
test "$(grep -c "^${new_cmds}\$" multmux)" -eq 1

# Delete the update case from both completion scripts
test "$(grep -c '^    update)$' completions/multmux.bash)" -eq 1
sed -i.bak '/^    update)$/,/^        ;;$/d' completions/multmux.bash && rm -f completions/multmux.bash.bak
test "$(grep -c '^    update)$' completions/multmux.bash)" -eq 0

test "$(grep -c '^    update)$' completions/multmux.zsh)" -eq 1
sed -i.bak '/^    update)$/,/^        ;;$/d' completions/multmux.zsh && rm -f completions/multmux.zsh.bak
test "$(grep -c '^    update)$' completions/multmux.zsh)" -eq 0

bash -n multmux
bash -n completions/multmux.bash
zsh -n completions/multmux.zsh
```

## Automatic updates

Automatic updates are out of scope for now because `check_for_update` has no caller in `multmux`. This guide will be updated when that call is restored.
