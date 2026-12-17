#!/usr/bin/env bats
# Run from the repo root: bats tests/
#
# These tests cover credential cleanup: `rm` clearing the macOS Keychain entry
# for a removed account, and the `prune` command (log out one account, or sweep
# orphaned entries). They never touch a real keychain: every claude-n run uses a
# hermetic PATH ($SBX) whose only `security` is a fake backed by a flat file.
bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/realhome"
  export H="$BATS_TEST_TMPDIR/h"
  export FAKE_KEYCHAIN_DB="$BATS_TEST_TMPDIR/kc"
  mkdir -p "$HOME" "$H"
  : > "$FAKE_KEYCHAIN_DB"
}

# Compute the Keychain service name claude-n/Claude Code use for a config dir:
# "Claude Code-credentials-<first 8 hex of sha256(dir)>".
cred_svc() {
  local h
  if command -v shasum >/dev/null 2>&1; then
    h=$(printf '%s' "$1" | shasum -a 256 | cut -c1-8)
  else
    h=$(printf '%s' "$1" | sha256sum | cut -c1-8)
  fi
  printf 'Claude Code-credentials-%s' "$h"
}

# Build a hermetic bin dir in $SBX with symlinks to the real tools claude-n
# needs. Pass "withsec" to also install the fake `security`; omit it to model a
# machine with no Keychain tool at all.
make_sandbox() {
  SBX="$BATS_TEST_TMPDIR/sbx"
  rm -rf "$SBX"
  mkdir -p "$SBX"
  local t p
  for t in bash sh env date mv cp mkdir rmdir rm cat tr sed grep cut sort head tail \
           basename dirname find shasum sha256sum mktemp touch printf; do
    p=$(command -v "$t" 2>/dev/null) || continue
    ln -sf "$p" "$SBX/$t"
  done
  if [ "${1:-}" = withsec ]; then
    install_fake_security "$SBX/security"
  fi
}

install_fake_security() {
  cat > "$1" <<'EOS'
#!/usr/bin/env bash
# Minimal `security` stand-in: a flat file ($FAKE_KEYCHAIN_DB), one service per
# line. Implements just the two subcommands claude-n uses.
db="${FAKE_KEYCHAIN_DB:?FAKE_KEYCHAIN_DB unset}"
[ -f "$db" ] || : > "$db"
sub="${1:-}"; shift 2>/dev/null || true
case "$sub" in
  delete-generic-password)
    # Simulate a locked/ACL-denied Keychain: a non-44 error, nothing deleted.
    if [ -n "${FAKE_KEYCHAIN_ERROR:-}" ]; then exit "$FAKE_KEYCHAIN_ERROR"; fi
    svc=""
    while [ "$#" -gt 0 ]; do
      if [ "$1" = -s ]; then svc="${2:-}"; shift 2 2>/dev/null || break; else shift; fi
    done
    # Like the real tool, delete at most ONE matching item per call, so a caller
    # must loop to clear duplicates.
    removed=0
    : > "$db.tmp"
    while IFS= read -r l; do
      if [ "$removed" = 0 ] && [ "$l" = "$svc" ]; then removed=1; continue; fi
      printf '%s\n' "$l" >> "$db.tmp"
    done < "$db"
    mv -f "$db.tmp" "$db"
    [ "$removed" = 1 ] && exit 0 || exit 44 ;;
  dump-keychain)
    # Mirror real `security dump-keychain`, which prints a service twice per
    # item (once as the 0x00000007 attribute, once as "svce"); the code's
    # grep -oE + sort -u must collapse that back to one. This two-line shape
    # was captured from a live macOS login Keychain.
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      printf '    0x00000007 <blob>="%s"\n' "$line"
      printf '    "svce"<blob>="%s"\n' "$line"
    done < "$db"
    exit 0 ;;
  *) exit 0 ;;
esac
EOS
  chmod +x "$1"
}

# Run claude-n under the hermetic sandbox PATH.
run_cn() {
  run env -u PATH PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n "$@"
}

db_has() { grep -qxF -- "$1" "$FAKE_KEYCHAIN_DB"; }

# --- rm clears the Keychain entry -------------------------------------------

@test "rm clears the matching Keychain credential and leaves others" {
  make_sandbox withsec
  local keep="Claude Code-credentials-deadbeef" svc5
  svc5=$(cred_svc "$H/5")
  printf '%s\n%s\n' "$svc5" "$keep" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/5"
  run_cn rm 5 --yes
  [ "$status" -eq 0 ]
  [ ! -d "$H/5" ]
  run db_has "$svc5"; [ "$status" -ne 0 ]
  run db_has "$keep"; [ "$status" -eq 0 ]
}

@test "rm clears duplicate Keychain entries for the same service" {
  make_sandbox withsec
  local svc5
  svc5=$(cred_svc "$H/5")
  printf '%s\n%s\n' "$svc5" "$svc5" > "$FAKE_KEYCHAIN_DB"   # two items, one service
  mkdir -p "$H/5"
  run_cn rm 5 --yes
  [ "$status" -eq 0 ]
  run grep -cxF -- "$svc5" "$FAKE_KEYCHAIN_DB"
  [ "$output" = 0 ]
}

@test "rm succeeds for an account that was never logged in (no Keychain entry)" {
  make_sandbox withsec
  mkdir -p "$H/6"
  run_cn rm 6 --yes
  [ "$status" -eq 0 ]
  [ ! -d "$H/6" ]
  [[ "$output" == *"no Keychain credential was stored"* ]] || false
}

@test "rm warns and does not claim it cleared when the Keychain errors (locked)" {
  make_sandbox withsec
  export FAKE_KEYCHAIN_ERROR=36
  local svc5
  svc5=$(cred_svc "$H/5")
  printf '%s\n' "$svc5" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/5"
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" FAKE_KEYCHAIN_ERROR=36 \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n rm 5 --yes
  [ "$status" -ne 0 ]           # a failed logout is a failed removal
  [ ! -d "$H/5" ]              # ...but the dir is still removed
  [[ "$output" == *"WARNING"* ]] || false
  [[ "$output" != *"cleared the Keychain credential"* ]] || false
  run db_has "$svc5"; [ "$status" -eq 0 ]   # token still present
}

@test "prune <N> reports an error (not a logout) when the Keychain is locked" {
  make_sandbox withsec
  local svc2
  svc2=$(cred_svc "$H/2")
  printf '%s\n' "$svc2" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/2"
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" FAKE_KEYCHAIN_ERROR=36 \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune 2 --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not access"* ]] || false
  [[ "$output" != *"logged out"* ]] || false
  run db_has "$svc2"; [ "$status" -eq 0 ]
}

@test "cred_service_for_dir matches a golden service name (production formula)" {
  # Golden vector: config dir /opt/claude-n/2 hashes to this exact service.
  # Driven through prune (the real cred_service_for_dir), with the expected
  # name hardcoded -- so a change to the sha8/service formula is caught even
  # though the cred_svc test helper mirrors that formula. The formula itself was
  # separately verified against a live macOS login Keychain (Claude Code 2.1.332).
  make_sandbox withsec
  printf '%s\n' "Claude Code-credentials-0da775d2" > "$FAKE_KEYCHAIN_DB"
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="/opt/claude-n" \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune 2 --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"logged out account 2"* ]] || false
  run db_has "Claude Code-credentials-0da775d2"; [ "$status" -ne 0 ]
}

@test "rm still removes the account dir when no Keychain tool is present" {
  make_sandbox            # no fake security -> keychain unavailable
  mkdir -p "$H/7"
  run_cn rm 7 --yes
  [ "$status" -eq 0 ]
  [ ! -d "$H/7" ]
}

# --- prune <N>: log out one account, keep its dir ----------------------------

@test "prune <N> deletes the Keychain credential but keeps the account dir" {
  make_sandbox withsec
  local svc2
  svc2=$(cred_svc "$H/2")
  printf '%s\n' "$svc2" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/2"
  echo keep > "$H/2/marker"
  run_cn prune 2 --yes
  [ "$status" -eq 0 ]
  [ -d "$H/2" ]
  [ "$(cat "$H/2/marker")" = keep ]
  run db_has "$svc2"; [ "$status" -ne 0 ]
}

@test "prune <N> refuses account 1 and never touches the default credential" {
  make_sandbox withsec
  printf '%s\n' "Claude Code-credentials" > "$FAKE_KEYCHAIN_DB"
  run_cn prune 1 --yes
  [ "$status" -ne 0 ]
  run db_has "Claude Code-credentials"; [ "$status" -eq 0 ]
}

@test "prune <N> works even when the account dir is absent" {
  make_sandbox withsec
  local svc9
  svc9=$(cred_svc "$H/9")
  printf '%s\n' "$svc9" > "$FAKE_KEYCHAIN_DB"
  run_cn prune 9 --yes
  [ "$status" -eq 0 ]
  run db_has "$svc9"; [ "$status" -ne 0 ]
}

@test "prune <N> without --yes aborts on 'n' or EOF and proceeds on 'y'" {
  make_sandbox withsec
  local svc2
  svc2=$(cred_svc "$H/2")
  mkdir -p "$H/2"
  printf '%s\n' "$svc2" > "$FAKE_KEYCHAIN_DB"
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune 2 <<<"n"
  [ "$status" -ne 0 ]
  run db_has "$svc2"; [ "$status" -eq 0 ]
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune 2 </dev/null
  [ "$status" -ne 0 ]
  run db_has "$svc2"; [ "$status" -eq 0 ]
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune 2 <<<"y"
  [ "$status" -eq 0 ]
  run db_has "$svc2"; [ "$status" -ne 0 ]
}

@test "prune with no account and no --orphans is a usage error" {
  make_sandbox withsec
  run_cn prune
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage"* ]] || false
}

# --- prune --orphans: sweep entries with no live account ---------------------

@test "prune --orphans removes only unmatched entries, keeping live and default" {
  make_sandbox withsec
  local svc2 svc3 orphan default
  svc2=$(cred_svc "$H/2")
  svc3=$(cred_svc "$H/3")
  orphan="Claude Code-credentials-0badf00d"
  default="Claude Code-credentials"
  printf '%s\n%s\n%s\n%s\n' "$svc2" "$svc3" "$orphan" "$default" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/2" "$H/3"          # accounts 2 and 3 are live
  run_cn prune --orphans --yes
  [ "$status" -eq 0 ]
  run db_has "$svc2";    [ "$status" -eq 0 ]
  run db_has "$svc3";    [ "$status" -eq 0 ]
  run db_has "$default"; [ "$status" -eq 0 ]
  run db_has "$orphan";  [ "$status" -ne 0 ]
}

@test "prune --orphans refuses a --yes sweep when no live accounts exist" {
  make_sandbox withsec
  printf '%s\n' "Claude Code-credentials-0badf00d" > "$FAKE_KEYCHAIN_DB"
  # $H has no numeric account dirs, so no live credential can match.
  run_cn prune --orphans --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing"* ]] || false
  run db_has "Claude Code-credentials-0badf00d"; [ "$status" -eq 0 ]
}

@test "prune --orphans refuses a --yes sweep when no live account matches the Keychain" {
  make_sandbox withsec
  # Accounts 2 and 3 exist on disk, but the Keychain holds only an unrelated
  # entry -- none of their computed credentials are present (wrong CLAUDE_N_HOME
  # or a Claude Code naming change), so the live-set can't be trusted.
  mkdir -p "$H/2" "$H/3"
  printf '%s\n' "Claude Code-credentials-0badf00d" > "$FAKE_KEYCHAIN_DB"
  run_cn prune --orphans --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing"* ]] || false
  run db_has "Claude Code-credentials-0badf00d"; [ "$status" -eq 0 ]
}

@test "prune --orphans returns non-zero and keeps the entry when a delete errors" {
  make_sandbox withsec
  local svc2
  svc2=$(cred_svc "$H/2")
  mkdir -p "$H/2"                         # account 2 is live and matches, so the guard passes
  printf '%s\n%s\n' "$svc2" "Claude Code-credentials-0badf00d" > "$FAKE_KEYCHAIN_DB"
  run env PATH="$SBX" HOME="$HOME" CLAUDE_N_HOME="$H" FAKE_KEYCHAIN_ERROR=36 \
    FAKE_KEYCHAIN_DB="$FAKE_KEYCHAIN_DB" bin/claude-n prune --orphans --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"WARNING"* ]] || false
  run db_has "Claude Code-credentials-0badf00d"; [ "$status" -eq 0 ]
}

@test "prune --orphans reports success and changes nothing when there are none" {
  make_sandbox withsec
  local svc2
  svc2=$(cred_svc "$H/2")
  printf '%s\n' "$svc2" > "$FAKE_KEYCHAIN_DB"
  mkdir -p "$H/2"
  run_cn prune --orphans --yes
  [ "$status" -eq 0 ]
  run db_has "$svc2"; [ "$status" -eq 0 ]
}

@test "prune --orphans does not accept an account number too" {
  make_sandbox withsec
  run_cn prune --orphans 2
  [ "$status" -ne 0 ]
}
