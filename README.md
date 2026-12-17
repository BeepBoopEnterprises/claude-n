# claude-n

[![CI](https://github.com/markddavidoff/claude-n/actions/workflows/ci.yml/badge.svg)](https://github.com/markddavidoff/claude-n/actions/workflows/ci.yml)

Type `claude2` to run Claude Code as a second account, `claude3` for a third, and so on. Each number gets its own config directory, so accounts do not share credentials or settings. There is no per-account setup: the first time you run a new number, you run `/login` inside Claude Code.

`claude1` is your normal account and uses your default Claude Code config.

## Quickstart

```sh
git clone https://github.com/markddavidoff/claude-n.git
cd claude-n
make install                     # symlink onto PATH + add the zsh hook
eval "$(claude-n init zsh)"      # activate this shell (new shells: automatic)
claude2                          # Claude Code as account 2 — run /login once
```

See [Install](#install) for the step-by-step version and [Commands](#commands) for everything else.

## Install

claude-n needs zsh (the macOS default) and Claude Code on your `PATH`.

```sh
git clone https://github.com/markddavidoff/claude-n.git
cd claude-n
make install
```

`make install` does two things:

1. Symlinks `bin/claude-n` into `~/.local/bin` so `claude-n` is on your `PATH`. Install elsewhere with `make install PREFIX=/usr/local` (the symlink goes in `$PREFIX/bin`). If that directory is not on your `PATH`, `make install` prints the `export PATH=…` line to add.
2. Runs `claude-n install`, which appends one line to `$ZDOTDIR/.zshrc` (or `~/.zshrc` when `ZDOTDIR` is unset), after your existing content:

   ```sh
   eval "$(claude-n init zsh)"
   ```

Both steps are safe to repeat: the symlink is refreshed and the hook line is never added twice.

New shells pick up claude-n automatically. To use it in the shell you ran `make install` from — without opening a new one — run the line `make install` prints:

```sh
eval "$(claude-n init zsh)"
```

A `make` target can't reload the shell that invoked it, so this one line is the only manual step, and only for your current shell.

### Install by hand

If you would rather not use `make`, do the two steps yourself: symlink `bin/claude-n` into any directory on your `PATH`, then run `claude-n install`.

## Usage

```sh
claude1      # your default account, no override
claude2      # isolated account 2
claude-2     # account 2, hyphenated spelling
claude7      # isolated account 7
```

`claude2` and `claude-2` are the same account. Leading zeros are ignored, so `claude007` is account 7. Arguments pass through to Claude Code: `claude2 --resume` runs `claude --resume` under account 2.

`claude0`, `claude-0`, and any name that is not `claude` followed by a number fall through to your shell's normal "command not found" behavior.

An account you have not used before starts logged out. Run `/login` once; after that the account stays logged in.

## How isolation works

For each account N of 2 or more, claude-n creates `~/.claude-n/N` and launches Claude Code with `CLAUDE_CONFIG_DIR` set to that directory. Claude Code keeps the account's settings and session data there. On macOS it keeps the login credential itself in the system **Keychain**, not in that directory (see [Credentials and logging out](#credentials-and-logging-out)); claude-n never reads or writes tokens itself.

Account 1 sets no override, so it uses Claude Code's default config location.

To keep account directories somewhere other than `~/.claude-n`, set `CLAUDE_N_HOME`. Export it, for example `export CLAUDE_N_HOME=~/accounts` in `.zshrc` above the `eval` line. It must be exported: `ls`, `rm`, `prune`, and `which` run as child processes and only see exported variables, so an unexported value makes the shell hook and the CLI disagree about where accounts live.

## Commands

| Command | What it does |
|---|---|
| `claude-n install` | Add the hook line to your zsh rc. |
| `claude-n uninstall` | Remove the hook line from your zsh rc. |
| `claude-n init zsh` | Print the zsh integration. The rc line evaluates this output. |
| `claude-n ls` | List accounts under `~/.claude-n` with the email each is logged in as, or `not logged in`. |
| `claude-n rm <N> [--yes]` | Remove account N and clear its login credential (on macOS, its Keychain entry). Asks for confirmation unless you pass `--yes`. Refuses account 1. |
| `claude-n prune <N> [--yes]` | Log account N out — delete its login credential (on macOS, its Keychain entry) but keep its config directory. Refuses account 1. |
| `claude-n prune --orphans [--yes]` | Delete login credentials (macOS Keychain) that no longer match any account directory. |
| `claude-n which <N>` | Print the config directory for account N. For account 1, prints a note that it uses the default Claude config (no managed directory). |
| `claude-n --help`, `claude-n --version` | Show usage or the version. |

`rm` moves `~/.claude-n/N` to `~/.claude-n/.trash-N-<timestamp>` instead of deleting it, so you can recover the account's settings and history. On macOS the backup holds no credentials — the token is in the Keychain, which `rm` clears separately (see below). On a system that stores the token in the config directory (for example Linux), the backup *does* still contain it, so delete the backup when you no longer want that credential on disk.

### Credentials and logging out

On macOS, Claude Code does not keep the account's OAuth token in the config directory. It stores it in the login **Keychain**, under a service name derived from the config directory's path (`Claude Code-credentials-<hash>`). Moving or deleting the config directory therefore does **not** log the account out: because the name comes from the path, re-creating account N reuses the same path, finds the same Keychain entry, and stays logged in. (The service-name scheme is Claude Code's own — verified against the current release on macOS. If a future release changes it, `rm` and `prune <N>` clear nothing rather than touch the wrong entry — they report that no Keychain credential was stored.)

So `claude-n rm` also deletes that Keychain entry, and `claude-n prune <N>` deletes it without removing the directory (a plain "log this account out"). Over time, removed or renamed accounts can leave Keychain entries behind; `claude-n prune --orphans` finds and deletes the ones that no longer map to a live account directory.

If the Keychain is locked or denies access, clearing the credential can fail. `rm` still moves the directory to its backup, but exits non-zero and warns that the account may still be signed in; unlock the Keychain and run `claude-n prune <N>` to finish logging it out. `prune <N>` likewise exits non-zero in that case.

`prune --orphans` only knows the accounts under your current `CLAUDE_N_HOME`, so if you keep accounts under more than one home, an entry from the other one looks orphaned. It lists every entry it will delete and asks first; with `--yes` it still prints the list but skips the prompt. Because it deletes whatever does *not* match that home's accounts, it is the one command a wrong `CLAUDE_N_HOME` (or a future Claude Code naming change) could misfire: so under `--yes` it refuses unless at least one of this home's accounts has a matching Keychain credential — proof the match is working. (That proof is also missing when every account is simply logged out, so a `--yes` sweep is refused then too.) Point `CLAUDE_N_HOME` at the right home, or run without `--yes` to review the list first. On systems without the macOS Keychain (for example Linux, where Claude Code keeps the token inside the config directory and it moves into the backup with the directory), these credential steps are no-ops — there `rm`'s trash backup still holds the token, so delete it to remove the credential.

## Uninstall

```sh
make uninstall
```

This removes the hook line from your zsh rc and the `claude-n` symlink from `~/.local/bin` (pass the same `PREFIX` you installed with). It leaves a `claude-n` in that directory alone if it is not the symlink `make install` created. Account directories stay where they are; remove each one with `claude-n rm <N>`, then delete the clone.

To reverse the hook line only, without removing the symlink, run `claude-n uninstall`.

## Caveats

**An existing `claudeN` command wins.** claude-n runs from zsh's `command_not_found_handler`, which fires only for names that resolve to nothing else. If a `claude2` alias, shell function, or executable on your `PATH` already exists (from another tool, for example), zsh runs that and claude-n never sees the call. When a number does not route to the account you expect, check what zsh resolves it to:

```sh
type claude2
```

Remove or rename the conflicting alias, function, or binary.

**Other not-found handlers keep working.** If another tool already defined a `command_not_found_handler` (mise and Homebrew's command-not-found are common), claude-n saves it and calls it for every name that is not `claudeN`. Keep the `eval` line after those tools in your rc so claude-n can capture their handler. One known edge: if the earlier handler is a zsh autoload stub that has not loaded yet, claude-n may fail to capture it, and the chain breaks.

**zsh only.** bash and fish are not supported yet, and `claude-n init` rejects any shell other than `zsh`.

## License

MIT. See `LICENSE`.
