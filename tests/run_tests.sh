#!/bin/bash
#==============================================================================
# Test runner — sanity checks for the chati scripts.
#==============================================================================
# Three phases, run in order:
#
#   1. Syntax + smoke. Validates every bash/python file parses and that each
#      CLI entry point responds to --help / --version with exit 0. No external
#      dependencies. Always runs.
#
#   2. Unit tests. Exercises pure helpers from lib_chat.sh and chati
#      against a SANDBOXED $BASE_DIR (mktemp). Real $HOME is never touched.
#      Always runs.
#
#   3. Integration. Round-trips through `ola` / `ollama_chat_oneshot`
#      against a real Ollama at $OLLAMA_API. Auto-skipped if `ollama_running`
#      returns false. Run with `RUN_INTEGRATION=1 ./run_tests.sh` to require it.
#
# Usage:
#   ./tests/run_tests.sh              # phases 1+2 always, phase 3 if Ollama up
#   RUN_INTEGRATION=1 ./tests/run_tests.sh   # fail if Ollama isn't reachable
#   FAST=1 ./tests/run_tests.sh       # phase 1 only (fastest)
#
# Exits 0 on all-pass, 1 if any test failed, 2 on harness error.
#==============================================================================

set -o pipefail
# Do NOT `set -e` — assertions must be allowed to fail and be counted.

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR" || { echo "Can't cd to project dir"; exit 2; }

# --- Color helpers (skipped when stdout isn't a TTY) ---
if [[ -t 1 ]]; then
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_DIM=$'\033[2m';   C_BOLD=$'\033[1m'; C_RESET=$'\033[0m'
else
    C_RED=""; C_GREEN=""; C_YELLOW=""; C_DIM=""; C_BOLD=""; C_RESET=""
fi

# --- Test harness ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
CURRENT_TEST=""
FAIL_REASONS=()

phase() { printf '\n%s── %s ──%s\n' "$C_BOLD" "$1" "$C_RESET"; }

run_test() {
    local name="$1"; shift
    CURRENT_TEST="$name"
    local out
    out=$("$@" 2>&1)
    local rc=$?
    if (( rc == 0 )); then
        printf '  %s✓%s %s\n' "$C_GREEN" "$C_RESET" "$name"
        ((TESTS_PASSED++))
    else
        printf '  %s✗%s %s\n' "$C_RED" "$C_RESET" "$name"
        if [[ -n "$out" ]]; then
            printf '%s%s%s\n' "$C_DIM" "$(printf '%s\n' "$out" | sed 's/^/      /')" "$C_RESET"
        fi
        FAIL_REASONS+=("$name")
        ((TESTS_FAILED++))
    fi
}

skip_test() {
    printf '  %s○%s %s %s(%s)%s\n' "$C_YELLOW" "$C_RESET" "$1" "$C_DIM" "$2" "$C_RESET"
    ((TESTS_SKIPPED++))
}

# --- Assertions (return 0/1 so run_test can count them) ---

assert_eq() {
    local actual="$1" expected="$2" what="${3:-value}"
    if [[ "$actual" != "$expected" ]]; then
        printf '%s mismatch: expected %q, got %q\n' "$what" "$expected" "$actual" >&2
        return 1
    fi
}

assert_match() {
    local actual="$1" pattern="$2" what="${3:-value}"
    if ! [[ "$actual" =~ $pattern ]]; then
        printf '%s did not match /%s/: got %q\n' "$what" "$pattern" "$actual" >&2
        return 1
    fi
}

assert_file_exists() {
    local f="$1"
    [[ -f "$f" ]] || { printf 'expected file %q to exist\n' "$f" >&2; return 1; }
}

assert_file_absent() {
    local f="$1"
    [[ ! -e "$f" ]] || { printf 'expected %q to be absent\n' "$f" >&2; return 1; }
}

#==============================================================================
# PHASE 1 — Syntax + smoke
#==============================================================================
phase "PHASE 1: syntax + smoke"

test_bash_syntax() {
    local f
    for f in chati chati-common.sh lib_chat.sh lib_web.sh ola_chat/ola ola_chat/mola ola_chat/ola_model \
             libexec/chati-status libexec/chati-stop libexec/chati-webui libexec/chati-install libexec/chati-doctor \
             setup.sh installer/install_searxng.sh installer/install_webui.sh tests/run_tests.sh; do
        bash -n "$f" || { echo "$f failed bash -n"; return 1; }
    done
}
run_test "bash -n every script" test_bash_syntax

test_required_tools() {
    # The whole stack is bash + these two. No python dependency anymore.
    command -v jq >/dev/null   || { echo "jq not installed"; return 1; }
    command -v curl >/dev/null || { echo "curl not installed"; return 1; }
    # halt_error(1) in ola's stream filter needs jq >= 1.6.
    local v
    v=$(jq --version 2>/dev/null)
    case "$v" in
        jq-1.[0-5]*) echo "jq too old ($v) — need >= 1.6 for halt_error"; return 1 ;;
    esac
}
run_test "jq >= 1.6 and curl are available" test_required_tools

test_chati_help() {
    local out
    out=$(./chati --help 2>&1) || return 1
    assert_match "$out" "Usage: chati" "chati --help"
}
run_test "chati --help exits 0 with usage text" test_chati_help

test_chati_version() {
    local out
    out=$(./chati --version 2>&1) || return 1
    assert_match "$out" "chati [0-9]+\.[0-9]+" "chati --version"
}
run_test "chati --version prints a version" test_chati_version

test_bareword_and_unknown_dont_launch_chat() {
    # Commands are dashed. A bare word (reserved for a future parameter, none
    # defined yet) and an unknown --flag must NOT fall through to the chat REPL:
    # they error with guidance and a non-zero exit. Only a bare `chati` starts chat.
    local out
    # A known command typed WITHOUT its dash points at the dashed form.
    out=$(./chati status </dev/null 2>&1); [[ $? -eq 2 ]] || { echo "bare 'status' should exit 2" >&2; return 1; }
    assert_match "$out" "chati --status" "bare command points to the dashed form" || return 1
    # An unrelated bare word is not a command.
    out=$(./chati frobnicate </dev/null 2>&1); [[ $? -eq 2 ]] || { echo "bare 'frobnicate' should exit 2" >&2; return 1; }
    assert_match "$out" "commands start with --" "bare word is rejected with guidance" || return 1
    # An unknown dashed flag is reported as unknown.
    out=$(./chati --bogus </dev/null 2>&1); [[ $? -eq 2 ]] || { echo "--bogus should exit 2" >&2; return 1; }
    assert_match "$out" "unknown command" "unknown --flag is reported" || return 1
    # None of these may print the REPL banner.
    if printf '%s' "$out" | grep -q "Current Chati Settings"; then
        echo "an invalid argument launched the chat REPL" >&2; return 1
    fi
}
run_test "bare words and unknown flags guide, never launch chat" test_bareword_and_unknown_dont_launch_chat

test_mola_help() {
    local out
    out=$(./ola_chat/mola --help 2>&1) || return 1
    assert_match "$out" "Usage: mola" "mola --help"
}
run_test "mola --help exits 0" test_mola_help

test_ola_model_help() {
    local out
    out=$(./ola_chat/ola_model --help 2>&1) || return 1
    assert_match "$out" "Usage:" "ola_model --help"
}
run_test "ola_model --help exits 0" test_ola_model_help

test_chati_status_runs() {
    # Read-only: just pgrep checks, safe anywhere. The three services chati
    # cares about must all be reported.
    local out
    out=$(./chati --status 2>&1) || return 1
    assert_match "$out" "Ollama" "status reports Ollama" \
        && assert_match "$out" "OpenWebUI" "status reports OpenWebUI" \
        && assert_match "$out" "SearXNG" "status reports SearXNG"
}
run_test "chati status reports the three services" test_chati_status_runs

test_service_commands_present() {
    # The three user-facing service commands exist and are executable.
    local s
    for s in status stop webui install; do
        [[ -x "$PROJECT_DIR/libexec/chati-$s" ]] \
            || { echo "libexec/chati-$s missing or not executable" >&2; return 1; }
    done
    # No manual start/restart for ollama/searxng by design — those stubs are gone.
    for s in ollama searxng restart start; do
        [[ -e "$PROJECT_DIR/libexec/chati-$s" ]] \
            && { echo "libexec/chati-$s should not exist (no manual start/restart)" >&2; return 1; }
    done
    return 0
}
run_test "the three service commands exist, no manual start/restart" test_service_commands_present

test_install_webui_guards() {
    # The OpenWebUI installer must keep the hard-won safety: a backup BEFORE the
    # upgrade, uv OWNING the Python (survives brew autoremove), and a restore
    # that integrity-checks the snapshot before overwriting live data.
    local f="$PROJECT_DIR/installer/install_webui.sh"
    [[ -x "$f" ]] || { echo "install_webui.sh missing" >&2; return 1; }
    grep -q 'create_backup' "$f"            || { echo "no backup-before-upgrade" >&2; return 1; }
    grep -q 'uv python install' "$f"        || { echo "uv must own the Python (uv python install)" >&2; return 1; }
    grep -q 'integrity_check' "$f"          || { echo "restore must integrity-check the backup" >&2; return 1; }
    grep -q 'DATA_DIR\|OPENWEBUI_DATA_DIR' "$f" || { echo "external DATA_DIR fix lost" >&2; return 1; }
}
run_test "install_webui.sh keeps backup + uv-owned Python + safe restore" test_install_webui_guards

# D6: the OpenWebUI backup must copy data-dir CONTENTS with the portable "/." idiom.
# `cp -R src/ dest/` copies contents on BSD but nests into dest/<basename> on GNU,
# which buries uploads/vector_db and loses them on restore.
test_webui_backup_copies_contents_portably() {
    local f="$PROJECT_DIR/installer/install_webui.sh"
    [[ -f "$f" ]] || return 0   # installer is optional in some checkouts
    grep -q 'cp -R "\$OPENWEBUI_DATA_DIR/\." "\$staging/data/"' "$f" \
        || { echo "backup must use cp -R \"\$OPENWEBUI_DATA_DIR/.\" (portable contents copy)" >&2; return 1; }
    if grep -q 'cp -R "\$OPENWEBUI_DATA_DIR/" "\$staging/data/"' "$f"; then
        echo "backup still uses the trailing-slash form that nests on GNU (D6)" >&2; return 1
    fi
}
run_test "OpenWebUI backup copies data contents portably (D6)" test_webui_backup_copies_contents_portably

test_setup_searxng_case_not_shadowed() {
    # Regression (#88): --searxng appeared twice in the arg case; the first match
    # (WANT_SEARXNG=1) shadowed the second, so `--client H --searxng URL` never
    # set CLIENT_SEARXNG. The merged case must be unique AND capture the URL.
    local n; n=$(grep -cE '^[[:space:]]*--searxng\)' "$PROJECT_DIR/setup.sh")
    [[ "$n" -eq 1 ]] || { echo "expected exactly one --searxng) case, found $n" >&2; return 1; }
    # The single case both enables searxng and captures the optional client URL.
    awk '/^[[:space:]]*--searxng\)/{f=1} f{print} /;;[[:space:]]*$/{if(f)exit}' \
        "$PROJECT_DIR/setup.sh" | grep -q 'CLIENT_SEARXNG=' \
        || { echo "--searxng case must capture CLIENT_SEARXNG" >&2; return 1; }
}
run_test "setup.sh --searxng case is unique and captures the URL" test_setup_searxng_case_not_shadowed

test_update_applies_setup() {
    # chati --update must APPLY what it pulls (run setup --update), not just pull.
    grep -q 'setup.sh" --update' "$PROJECT_DIR/chati" \
        || { echo "chati --update should run 'setup.sh --update' after a pull" >&2; return 1; }
    # setup --update re-applies respecting the installed profile (derives webui/
    # searxng from what's on disk, never forcing a full profile onto a client box).
    grep -qE 'UPDATE_MODE=1' "$PROJECT_DIR/setup.sh" \
        && grep -q 'HOME/openwebui' "$PROJECT_DIR/setup.sh" \
        || { echo "setup.sh --update must derive the profile from what's installed" >&2; return 1; }
    # --help documents both new flags.
    local out; out=$(./setup.sh --help 2>&1) || return 1
    assert_match "$out" "update.*respecting" "setup --update in help" \
        && assert_match "$out" "force-webui" "setup --force-webui in help" || return 1
    # The webui step is idempotent by default: the --force is gated behind
    # FORCE_WEBUI, and a plain (no --force) invocation exists as the default path.
    grep -q 'FORCE_WEBUI" -eq 1' "$PROJECT_DIR/setup.sh" \
        && grep -qE 'install_webui\.sh"$' "$PROJECT_DIR/setup.sh" \
        || { echo "setup.sh webui step should be idempotent, --force gated by FORCE_WEBUI" >&2; return 1; }
}
run_test "chati --update applies setup, idempotently (#70 follow-up)" test_update_applies_setup

# `chati --upgrade` runs `setup.sh --update`. That is a CODE update: it must not
# upgrade Homebrew packages, SearXNG or OpenWebUI, nor start services, unless
# the user opts in with --services. (It once moved OpenWebUI two minor versions
# and started it as a side effect of a one-line chati release.)
test_update_leaves_services_alone() {
    local setup="$PROJECT_DIR/setup.sh" snippet
    snippet=$(awk '/^APPLY_SERVICES=1$/,/APPLY_SERVICES=0; fi$/' "$setup")
    [[ -n "$snippet" ]] || { echo "APPLY_SERVICES derivation not found" >&2; return 1; }
    local r
    r=$(UPDATE_MODE=1 WITH_SERVICES=0; eval "$snippet"; echo "$APPLY_SERVICES")
    assert_eq "$r" "0" "plain --update leaves the stack alone" || return 1
    r=$(UPDATE_MODE=1 WITH_SERVICES=1; eval "$snippet"; echo "$APPLY_SERVICES")
    assert_eq "$r" "1" "--update --services opts in" || return 1
    r=$(UPDATE_MODE=0 WITH_SERVICES=0; eval "$snippet"; echo "$APPLY_SERVICES")
    assert_eq "$r" "1" "a normal install is unchanged" || return 1
    # Every third-party step is gated on it.
    grep -q '"$WANT_WEBUI" -eq 1 && "$APPLY_SERVICES" -eq 1' "$setup" \
        || { echo "OpenWebUI install/start must be gated on APPLY_SERVICES" >&2; return 1; }
    grep -q '"$WANT_SEARXNG" -eq 1 && "$APPLY_SERVICES" -eq 1' "$setup" \
        || { echo "SearXNG install/start must be gated on APPLY_SERVICES" >&2; return 1; }
    grep -q 'brew bundle install --no-upgrade' "$setup" \
        || { echo "--update must not upgrade Homebrew packages" >&2; return 1; }
    grep -q '"$APPLY_SERVICES" -eq 0 && "$WANT_PULL" -eq 0' "$setup" \
        || { echo "--update must not start Ollama" >&2; return 1; }
    local out; out=$(./setup.sh --help 2>&1) || return 1
    assert_match "$out" "update --services" "setup --update --services in help"
}
run_test "chati --upgrade is a code update: it leaves the third-party stack alone" test_update_leaves_services_alone

# #139: OpenWebUI drifts because --upgrade (rightly) never bumps it. chati must
# make that drift visible (a hint) and offer an explicit, opt-in bump, without
# the notice ever changing anything or blocking when there is no local webui.
test_webui_update_notice_and_command() {
    local f="$PROJECT_DIR/chati"
    # The explicit opt-in command exists and is listed in help.
    local out; out=$(./chati --help 2>&1) || return 1
    assert_match "$out" "--upgrade-webui" "--upgrade-webui in help" || return 1
    grep -q '^[[:space:]]*--upgrade-webui)' "$f" \
        || { echo "no --upgrade-webui dispatcher case" >&2; return 1; }
    # A successful --upgrade surfaces the hint; the opt-in command delegates to
    # the same installer that snapshots before upgrading.
    grep -q 'webui_update_hint' "$f" || { echo "no webui_update_hint call" >&2; return 1; }
    grep -q 'install_webui.sh' "$f"  || { echo "--upgrade-webui must delegate to install_webui.sh" >&2; return 1; }
    # A server left running keeps serving the old version: the command says so.
    awk '/^chati_upgrade_webui\(\) \{/,/^}$/' "$f" | grep -q 'chati_svc_running "\$CHATI_WEBUI_PROC"' \
        || { echo "--upgrade-webui must tell the user to restart a running OpenWebUI" >&2; return 1; }
    # The hint is a pure, safe no-op when there is no local OpenWebUI.
    eval "$(awk '/^version_gt\(\) /' "$f")"
    eval "$(awk '/^webui_installed_version\(\) \{/,/^}$/' "$f")"
    eval "$(awk '/^webui_latest_version\(\) \{/,/^}$/' "$f")"
    eval "$(awk '/^webui_update_hint\(\) \{/,/^}$/' "$f")"
    local hint rc
    hint=$(CHATI_WEBUI_VENV=/nonexistent/venv webui_update_hint); rc=$?
    assert_eq "$rc" "0" "webui_update_hint exits 0 with no local webui" || return 1
    assert_eq "$hint" "" "webui_update_hint stays silent with no local webui" || return 1
    # And it honors the suppression switch.
    hint=$(CHATI_NO_UPDATE_CHECK=1 webui_update_hint)
    assert_eq "$hint" "" "CHATI_NO_UPDATE_CHECK suppresses the webui hint"
}
run_test "OpenWebUI update: visible drift + opt-in --upgrade-webui, safe no-op (#139)" test_webui_update_notice_and_command

test_no_retired_ailocal_hints() {
    cd "$PROJECT_DIR" || return 1
    # 'ailocal' is the pre-1.36 name and is gone. It may only appear in setup.sh's
    # cleanup of old symlinks, never as a hint printed to the user.
    local hits
    hits=$(grep -rnE 'ailocal (start|awake|stop)' "$PROJECT_DIR/chati" "$PROJECT_DIR/ola_chat" "$PROJECT_DIR/lib_chat.sh" 2>/dev/null)
    if [[ -n "$hits" ]]; then
        echo "retired 'ailocal <cmd>' hint still shown to users:" >&2
        printf '%s\n' "$hits" >&2
        return 1
    fi
}
run_test "no retired 'ailocal <cmd>' hints in user messages" test_no_retired_ailocal_hints

# --- #8/R2: save on exit via the EXIT trap, NOT via HUP/TERM handlers ---
# bash fires the EXIT trap even on untrapped SIGHUP/SIGTERM (verified on bash 3.2
# and 5.3), so chati_on_exit covers Ctrl-D, window close and kill. Trapping the
# signals instead deferred them until the foreground stream returned — a mid-
# stream `kill` would hang. Anchor both halves so neither regresses.
test_save_on_exit_no_signal_traps() {
    cd "$PROJECT_DIR" || return 1
    local f="$PROJECT_DIR/chati"
    awk '/^chati_on_exit\(\)/{g=1} g&&/MOLA_CMD" save/{print;exit}' "$f" | grep -q 'save' \
        || { echo "chati_on_exit must save the conversation" >&2; return 1; }
    grep -q "trap 'chati_on_exit' EXIT" "$f" \
        || { echo "chati_on_exit must be wired to the EXIT trap" >&2; return 1; }
    if grep -Eq "trap .* (HUP|TERM)\b" "$f"; then
        echo "must NOT trap HUP/TERM (defers the signal until the stream ends)" >&2
        return 1
    fi
}
run_test "save-on-exit rides the EXIT trap, no HUP/TERM traps (#8/R2)" test_save_on_exit_no_signal_traps

# U1: release-mode upgrade installs the release TAG, not origin/main's tip —
# otherwise commits pushed after the tag run (as root, on a system install).
test_upgrade_release_pins_tag() {
    # Functional, against a throwaway origin: the REAL chati_self_update must land
    # on the release tag (not main's unreleased tip), stay on the branch, survive
    # an unrelated local tag that differs from the remote one, and refuse to move
    # past local commits.
    cd "$PROJECT_DIR" || return 1
    local T g="git -c user.name=t -c user.email=t@t -c advice.detachedHead=false"
    T=$(mktemp -d "${TMPDIR:-/tmp}/chati-upg.XXXXXX") || return 1
    trap 'rm -rf "$T"' RETURN
    mkdir -p "$T/origin" || return 1
    ( cd "$T/origin" && git init -q -b main . && echo 1.0.0 > VERSION && $g add . && $g commit -qm v1 \
        && $g tag v1.0.0 && $g tag v0.9.0 && echo 2.0.0 > VERSION && $g commit -qam v2 && $g tag -a v2.0.0 -m rel \
        && echo 3.0.0 > VERSION && $g commit -qam "unreleased" ) || return 1
    local rel; rel=$(git -C "$T/origin" rev-parse 'v2.0.0^{commit}')
    git clone -q "$T/origin" "$T/a" && git -C "$T/a" reset -q --hard v1.0.0 || return 1
    # A local tag that DIFFERS from the remote one: `git fetch --tags` dies on this
    # ("would clobber existing tag"), which broke every upgrade on such a checkout.
    git -C "$T/a" tag -f v0.9.0 "$rel" >/dev/null 2>&1
    eval "$(awk '/^version_gt\(\) /' "$PROJECT_DIR/chati")"
    eval "$(awk '/^chati_self_update\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
    chati_latest_version() { printf '2.0.0'; }
    local out
    out=$(CHATI_DIR="$T/a" CHATI_VERSION="1.0.0" chati_self_update 2>&1) \
        || { echo "upgrade failed with a clobbering local tag: $out" >&2; return 1; }
    assert_eq "$(git -C "$T/a" rev-parse HEAD)" "$rel" "landed on the release tag, not main's tip" \
        && assert_eq "$(cat "$T/a/VERSION")" "2.0.0" "release content installed" \
        && assert_eq "$(git -C "$T/a" branch --show-current)" "main" "stayed on the branch" \
        && assert_match "$out" "1.0.0 → 2.0.0" "announces both versions" || return 1
    # A checkout with a local commit must be refused and left untouched.
    git clone -q "$T/origin" "$T/b" && git -C "$T/b" reset -q --hard v1.0.0 || return 1
    ( cd "$T/b" && echo x > mine && $g add mine && $g commit -qm local ) || return 1
    local before; before=$(git -C "$T/b" rev-parse HEAD)
    if out=$(CHATI_DIR="$T/b" CHATI_VERSION="1.0.0" chati_self_update 2>&1); then
        echo "upgrade must refuse a checkout with local commits" >&2; return 1
    fi
    assert_eq "$(git -C "$T/b" rev-parse HEAD)" "$before" "local commit left in place" \
        && assert_match "$out" "commits not in release" "says why it refused" || return 1
    unset -f chati_latest_version
}
run_test "release-mode upgrade pins the release tag, not main's tip (U1)" test_upgrade_release_pins_tag

# bash 3.2 in a UTF-8 locale folds a multibyte character into the variable name
# that precedes it: "$latest…" expanded to nothing and printed garbage ("→ ??").
# Any variable followed directly by a non-ASCII byte must use braces.
test_no_var_glued_to_multibyte() {
    local hits
    hits=$(LC_ALL=C grep -nE $'\\$[A-Za-z_][A-Za-z_0-9]*[\x80-\xff]' "$PROJECT_DIR/chati" "$PROJECT_DIR/lib_chat.sh" \
        "$PROJECT_DIR/lib_web.sh" "$PROJECT_DIR/chati-common.sh" "$PROJECT_DIR/setup.sh" "$PROJECT_DIR"/ola_chat/ola* \
        "$PROJECT_DIR/ola_chat/mola" "$PROJECT_DIR"/libexec/* 2>/dev/null)
    if [[ -n "$hits" ]]; then
        echo "variable glued to a multibyte character (use \${var}):" >&2; printf '%s\n' "$hits" >&2; return 1
    fi
}
run_test "no \$var glued to a multibyte character (bash 3.2)" test_no_var_glued_to_multibyte

# The VERSION file and chati's CHATI_VERSION must agree: the upgrade reads VERSION
# for the "Pulled chati $newver" line, so a drift announces the wrong version (and
# misleads anything comparing against the file). A bump must touch BOTH.
test_version_file_matches_chati_version() {
    local cv fv
    cv=$(grep -m1 '^CHATI_VERSION=' "$PROJECT_DIR/chati" | sed 's/.*="//; s/".*//')
    fv=$(tr -d '[:space:]' < "$PROJECT_DIR/VERSION" 2>/dev/null)
    assert_eq "$fv" "$cv" "VERSION file ($fv) must match chati's CHATI_VERSION ($cv)"
}
run_test "VERSION file matches CHATI_VERSION" test_version_file_matches_chati_version

# M2: the fallback / stale-selection model picker must skip embedding-only models
# (bge-*/*-embed), which can't chat, instead of blindly taking head -1.
test_ensure_valid_model_skips_embeddings() {
    cd "$PROJECT_DIR" || return 1
    local body; body=$(awk '/^ensure_valid_model\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    printf '%s' "$body" | grep -q "grep -viE 'embed|\^bge-'" \
        || { echo "ensure_valid_model must skip embedding models when re-picking (M2)" >&2; return 1; }
}
run_test "ensure_valid_model skips embedding-only models (M2)" test_ensure_valid_model_skips_embeddings

test_ollama_proc_pattern() {
    # The process-match pattern must catch ollama at a path/word boundary
    # but NOT a lookalike like "myollama serve". Eval the real value from
    # the script so the test tracks it.
    eval "$(grep '^CHATI_OLLAMA_PROC=' "$PROJECT_DIR/chati-common.sh")"
    OLLAMA_PROC="$CHATI_OLLAMA_PROC"
    echo "/opt/homebrew/bin/ollama serve" | grep -qE "$OLLAMA_PROC" \
        || { echo "pattern should match the real path form" >&2; return 1; }
    echo "ollama serve" | grep -qE "$OLLAMA_PROC" \
        || { echo "pattern should match the bare form" >&2; return 1; }
    if echo "myollama serve" | grep -qE "$OLLAMA_PROC"; then
        echo "pattern wrongly matches 'myollama serve'" >&2; return 1
    fi
}
run_test "CHATI_OLLAMA_PROC matches ollama, not lookalikes" test_ollama_proc_pattern

test_ola_dash_m_no_hang() {
    # `ola -m` with no value used to infinite-loop (shift 2 on 1 arg never
    # advances → re-matches -m forever). Must now exit promptly, not hang.
    "$PROJECT_DIR/ola_chat/ola" -m >/dev/null 2>&1 &
    local pid=$! i
    for i in 1 2 3 4 5 6; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null
        echo "ola -m hung (infinite loop regression)" >&2
        return 1
    fi
    wait "$pid"; (( $? != 0 ))   # should exit non-zero (the guard errored)
}
run_test "ola -m with no value errors instead of hanging" test_ola_dash_m_no_hang

test_ola_argmax_safe() {
    # A megabyte-scale message (OCR of many files) must never travel as an
    # argv string, or the kernel's ARG_MAX kills it with "Argument list too
    # long" before ola runs. ola must (a) read the message from
    # OLA_MESSAGE_FILE when none is on the command line, and (b) encode the
    # user turn with jq --rawfile, not --arg (which would re-hit ARG_MAX).
    grep -q 'OLA_MESSAGE_FILE' "$PROJECT_DIR/ola_chat/ola" \
        || { echo "ola no longer reads OLA_MESSAGE_FILE" >&2; return 1; }
    grep -q 'rawfile c' "$PROJECT_DIR/ola_chat/ola" \
        || { echo "ola user turn must use jq --rawfile, not --arg" >&2; return 1; }
    if grep -q -- '--arg c "\$MESSAGE"' "$PROJECT_DIR/ola_chat/ola"; then
        echo "ola still passes MESSAGE via --arg (ARG_MAX regression)" >&2; return 1
    fi
    # chati must feed the message through the file, not as ola's argv.
    grep -q 'OLA_MESSAGE_FILE=' "$PROJECT_DIR/chati" \
        || { echo "chati send_and_capture no longer routes via OLA_MESSAGE_FILE" >&2; return 1; }
}
run_test "ola/chati route big messages via file, not argv (ARG_MAX)" test_ola_argmax_safe

# M6: the model-preload POST allows a long --max-time (a cold load of a big model
# can take minutes) but must bound the TCP connect, or an unreachable REMOTE
# endpoint would hang the whole turn up to that full timeout before failing.
test_ola_preload_has_connect_timeout() {
    # The preload is the only curl using OLA_LOAD_TIMEOUT; it must also bound the
    # connect (OLA_CONNECT_TIMEOUT) so an unreachable remote fails fast instead of
    # hanging up to the full load timeout.
    grep -q 'OLA_LOAD_TIMEOUT' "$PROJECT_DIR/ola_chat/ola" \
        || { echo "ola preload (OLA_LOAD_TIMEOUT) not found" >&2; return 1; }
    grep -q 'connect-timeout "${OLA_CONNECT_TIMEOUT' "$PROJECT_DIR/ola_chat/ola" \
        || { echo "ola preload must bound the connect so an unreachable remote fails fast (M6)" >&2; return 1; }
}
run_test "ola model preload bounds the TCP connect (M6)" test_ola_preload_has_connect_timeout

# M6: a huge [EXEC:] output must be capped before it is fed back to the model.
# --- agent_run_capped: a command's output is bounded, never held whole ---
eval "$(awk '/^agent_run_capped\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
test_agent_run_capped() {
    local f rc; f=$(mktemp)
    # Small output: untouched, real exit code, stderr included.
    agent_run_capped 'echo hola; echo err >&2; exit 3' "$f"; rc=$?
    assert_eq "$rc" "3" "exit code of the command" || { rm -f "$f"; return 1; }
    assert_eq "$(cat "$f")" $'hola\nerr' "stdout and stderr captured" || { rm -f "$f"; return 1; }
    assert_eq "$AGENT_OUTPUT_TRUNCATED" "0" "not truncated" || { rm -f "$f"; return 1; }
    # An endless producer: cut at the limit and STOPPED (this would otherwise
    # never return, and captured whole it crashed bash past 2 GB).
    CHATI_AGENT_OUTPUT_MAX=5000 agent_run_capped 'yes aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$f"
    assert_eq "$(wc -c < "$f" | tr -d ' ')" "5000" "output cut at the limit" || { rm -f "$f"; return 1; }
    assert_eq "$AGENT_OUTPUT_TRUNCATED" "1" "flagged as truncated" || { rm -f "$f"; return 1; }
    # Exactly at the limit is not truncation.
    CHATI_AGENT_OUTPUT_MAX=5 agent_run_capped 'printf 12345' "$f"
    assert_eq "$AGENT_OUTPUT_TRUNCATED" "0" "exactly the limit is complete"; rc=$?
    rm -f "$f"; return $rc
}
run_test "agent_run_capped bounds a command's output and stops a runaway" test_agent_run_capped

eval "$(awk '/^cap_model_output\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
test_cap_model_output() {
    # Small output passes through untouched.
    local small; small=$(OLA_EXEC_OUTPUT_MAX=1000 cap_model_output "hello world")
    assert_eq "$small" "hello world" "short output is passed through verbatim" || return 1
    # Oversized output is truncated, keeps head and tail, and announces the cut.
    local big capped
    big=$(head -c 5000 /dev/zero | tr '\0' 'A')
    big="HEAD_MARKER${big}TAIL_MARKER"
    capped=$(OLA_EXEC_OUTPUT_MAX=1000 cap_model_output "$big")
    [[ ${#capped} -lt ${#big} ]] || { echo "oversized output was not capped" >&2; return 1; }
    printf '%s' "$capped" | grep -q 'HEAD_MARKER' || { echo "cap must keep the head" >&2; return 1; }
    printf '%s' "$capped" | grep -q 'TAIL_MARKER' || { echo "cap must keep the tail" >&2; return 1; }
    printf '%s' "$capped" | grep -q 'chati truncated' || { echo "cap must mark the truncation" >&2; return 1; }
}
run_test "cap_model_output truncates huge [EXEC] output head+tail (M6)" test_cap_model_output

# The DEFAULT cap must be tight enough for the 32768-token shared window: a
# raw `ls -R`/`cat biglog` of ~60k chars must be truncated with NO env override.
# (Regression: the old 100000-char default let such output overflow num_ctx,
# which in Ollama >=0.40 is a hard HTTP 400 that aborted the whole turn.)
test_cap_model_output_default_is_tight() {
    local big capped
    big=$(head -c 60000 /dev/zero | tr '\0' 'A')
    capped=$(unset OLA_EXEC_OUTPUT_MAX; cap_model_output "$big")
    [[ ${#capped} -lt ${#big} ]] || { echo "default cap did not truncate 60k chars" >&2; return 1; }
    printf '%s' "$capped" | grep -q 'chati truncated' || { echo "default cap must mark the truncation" >&2; return 1; }
}
run_test "cap_model_output default cap fits the 32768 window" test_cap_model_output_default_is_tight

# Runaway guard: the autonomous [EXEC:] loop must stop on a step cap OR a run of
# consecutive denials (the 'hola -> cat hola' spiral denied 52x, and the
# ls -R autonomous overflow, both came from this loop having no brake).
eval "$(awk '/^agent_loop_limit_hit\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
test_agent_loop_limit_hit() {
    # Well within both limits -> keep going (return 1).
    ! agent_loop_limit_hit 3 0 || { echo "stopped too early (3 steps, 0 denials)" >&2; return 1; }
    ! agent_loop_limit_hit 0 2 || { echo "stopped too early (0 steps, 2 denials)" >&2; return 1; }
    # Default step cap (25) reached -> stop (return 0).
    agent_loop_limit_hit 25 0 || { echo "did not stop at the default step cap" >&2; return 1; }
    # Default denial cap (3) reached -> stop.
    agent_loop_limit_hit 1 3 || { echo "did not stop at the default denial cap" >&2; return 1; }
    # Env overrides are honored.
    CHATI_AGENT_MAX_STEPS=5 agent_loop_limit_hit 5 0 || { echo "CHATI_AGENT_MAX_STEPS override ignored" >&2; return 1; }
    CHATI_AGENT_MAX_DENIALS=1 agent_loop_limit_hit 0 1 || { echo "CHATI_AGENT_MAX_DENIALS override ignored" >&2; return 1; }
}
run_test "agent_loop_limit_hit stops on step cap and consecutive denials" test_agent_loop_limit_hit

# The agent capability prompt must not steer a small model into the runaway:
# no dead /a command, a carve-out so a greeting/recall is answered in prose, a
# rule to read history from context (not disk), and a rule to respect a denial.
test_agent_prompt_guards() {
    local p
    p=$(awk '/^agent_capability_prompt\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    printf '%s' "$p" | grep -qF 'typing /s' || { echo "prompt must reference the real toggle /s" >&2; return 1; }
    printf '%s' "$p" | grep -qF 'typing /a' && { echo "prompt still names the dead /a command" >&2; return 1; }
    printf '%s' "$p" | grep -qiE 'greeting|small talk' || { echo "prompt must carve out greetings/chat from EXEC" >&2; return 1; }
    printf '%s' "$p" | grep -qi 'already in your context' || { echo "prompt must say history is in context, not on disk" >&2; return 1; }
    printf '%s' "$p" | grep -qi 'denied execution' || { echo "prompt must tell the model to respect a denial" >&2; return 1; }
    return 0
}
run_test "agent prompt carves out chat, history-recall, and denials" test_agent_prompt_guards

test_chati_help_documents_aliases() {
    # chati's standard: full word + short alias, both shown in help.
    local out
    out=$(awk '/^show_help\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    assert_match "$out" "/talk +\(/t\)" "/talk alias" \
        && assert_match "$out" "/web +\(/w\)" "/web alias" \
        && assert_match "$out" "/shell +\(/s\)" "/shell alias" \
        && assert_match "$out" "/file +\(/f\)" "/file alias" \
        && assert_match "$out" "/batch +\(/b\)" "/batch alias"
}
run_test "chati help documents word+alias standard" test_chati_help_documents_aliases

test_chati_dispatch_has_long_forms() {
    # The dispatcher must accept BOTH forms for every aliased command.
    local dispatch
    dispatch=$(sed -n '/case "\$cmd_name" in/,/esac/p' "$PROJECT_DIR/chati")
    assert_match "$dispatch" "/file\|/f\)" "/file|/f arm" \
        && assert_match "$dispatch" "/batch\|/b\)" "/batch|/b arm" \
        && assert_match "$dispatch" "/talk\|/t\)" "/talk|/t arm" \
        && assert_match "$dispatch" "/web\|/w\)" "/web|/w arm" \
        && assert_match "$dispatch" "/shell\|/s" "/shell|/s arm" \
        && assert_match "$dispatch" "/host\)" "/host arm"
}
run_test "chati dispatcher accepts long and short forms" test_chati_dispatch_has_long_forms

test_multi_pauses_before_editor() {
    # /m shows the compose banner, then holds for a beat (CHATI_MULTI_DELAY) so
    # the banner is readable before $editor takes over the screen — Enter opens
    # it now. The pause must come BEFORE the editor launches.
    local arm
    arm=$(sed -n '/\/m|\/multi)/,/;;/p' "$PROJECT_DIR/chati")
    assert_match "$arm" 'CHATI_MULTI_DELAY' "the pause is configurable via CHATI_MULTI_DELAY" \
        && assert_match "$arm" 'read -t "\$_md"' "it waits with a timeout the user can skip with Enter" || return 1
    assert_match "$arm" 'CHATI_MULTI_DELAY:-2}' "the default pause is 2 seconds" || return 1
    # The read must appear before the "$editor" "$_multi" launch line.
    local pause_ln editor_ln
    pause_ln=$(printf '%s\n' "$arm" | grep -n 'read -t "\$_md"' | head -1 | cut -d: -f1)
    editor_ln=$(printf '%s\n' "$arm" | grep -n '"\$editor" "\$_multi"' | head -1 | cut -d: -f1)
    [[ -n "$pause_ln" && -n "$editor_ln" && "$pause_ln" -lt "$editor_ln" ]] \
        || { echo "the pause must run before the editor launches" >&2; return 1; }
}
run_test "/m pauses on the banner before opening the editor" test_multi_pauses_before_editor

test_shell_mode_rename_retires_old_names() {
    # Shell Mode: /shell,/s,/sY are the ONLY working commands. The old /agent,
    # /a, /aY are GONE (#47) — no arm at all, so a reflex /aY is just an unknown
    # command and can't arm auto-accept.
    local dispatch
    dispatch=$(sed -n '/case "\$cmd_name" in/,/esac/p' "$PROJECT_DIR/chati")
    assert_match "$dispatch" "/shell\|/s\)" "/shell|/s arm present" || return 1
    assert_match "$dispatch" "/sY\)" "/sY arm present" || return 1
    # The old names must not appear anywhere in the dispatcher — not on a toggle
    # arm, not on a notice arm.
    if printf '%s' "$dispatch" | grep -qE '/aY\b'; then
        echo "/aY still referenced in the dispatcher (must be fully gone)" >&2; return 1
    fi
    if printf '%s' "$dispatch" | grep -qE '/agent\b'; then
        echo "/agent still referenced in the dispatcher (must be fully gone)" >&2; return 1
    fi
    local settings; settings=$(awk '/^show_settings\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    assert_match "$settings" "Shell:" "settings shows Shell"
}
run_test "Shell Mode: /agent,/a,/aY fully removed (do not toggle) (#47)" test_shell_mode_rename_retires_old_names

if [[ "${FAST:-0}" == "1" ]]; then
    phase "FAST mode: skipping phases 2 + 3"
    exit_code=0
    (( TESTS_FAILED > 0 )) && exit_code=1
    echo ""
    printf '%sResults:%s %s%d passed%s · %s%d failed%s · %s%d skipped%s\n' \
        "$C_BOLD" "$C_RESET" \
        "$C_GREEN" "$TESTS_PASSED" "$C_RESET" \
        "$C_RED" "$TESTS_FAILED" "$C_RESET" \
        "$C_YELLOW" "$TESTS_SKIPPED" "$C_RESET"
    exit $exit_code
fi

#==============================================================================
# PHASE 2 — Unit tests (sandboxed)
#==============================================================================
phase "PHASE 2: unit tests (sandboxed)"

# Build a sandbox under /tmp and rewrite the lib_chat.sh paths so nothing
# touches the real ~/chat state. The trap fires whether we exit cleanly,
# fail an assertion, or get killed.
SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/chat-tests.XXXXXX")
trap 'rm -rf "$SANDBOX" 2>/dev/null' EXIT
export BASE_DIR="$SANDBOX"
# Keep the checkout-independent data home inside the sandbox too (1.10+), so the
# derived STATE_DIR / mkdir never touch the real ~/.local/share during tests.
export CHATI_DATA_HOME="$SANDBOX"
# Pin the instance so tests never auto-derive one from the tty (#37).
export CHATI_INSTANCE="test"
# Keep test logging out of the user's real ~/logs/chati.log.
export LOG_FILE="$SANDBOX/chati.log"
export OLA_DIR="$SANDBOX/ola_chat"
export DOCR_DIR="$SANDBOX/docr"
export HISTORY_DIR="$SANDBOX/conversation_histories"
export ACTIVE_MODEL_FILE="$SANDBOX/.active_ollama_model.txt"
export MESSAGES_FILE="$OLA_DIR/.messages.active.ola.txt"
export ACTIVE_FILE="$MESSAGES_FILE"
export PREVIOUS_FILE="$OLA_DIR/.ola_previous.txt"
export BACK_FILE="$OLA_DIR/.ola_back.txt"
export DEFAULT_SYSTEM_PROMPT="$OLA_DIR/.system_prompt.txt"
export LAST_RESPONSE_FILE="$OLA_DIR/.last_response.txt"
mkdir -p "$OLA_DIR" "$HISTORY_DIR"

# Source the lib AFTER the env overrides so the helpers see our paths.
# `active_model` etc. read from $ACTIVE_MODEL_FILE directly so this works.
source "$PROJECT_DIR/lib_chat.sh"

# --- trim_ws ---
test_trim_ws_both_sides() {
    local r; r=$(trim_ws "   hello world   ")
    assert_eq "$r" "hello world" "both-sides trim"
}
run_test "trim_ws strips leading + trailing whitespace" test_trim_ws_both_sides

test_trim_ws_already_clean() {
    local r; r=$(trim_ws "hello")
    assert_eq "$r" "hello" "no-op trim"
}
run_test "trim_ws is a no-op for clean input" test_trim_ws_already_clean

test_trim_ws_only_whitespace() {
    local r; r=$(trim_ws "     ")
    assert_eq "$r" "" "all-whitespace input"
}
run_test "trim_ws of all-whitespace returns empty" test_trim_ws_only_whitespace

# --- active_model ---
# With NO selection, active_model must return a *usable* model: one that
# appears in `ollama list`, or $DEFAULT_MODEL when nothing is installed /
# ollama is unreachable. It must NEVER return an uninstalled name while
# other models exist — that was the fresh-machine bug (default llama3.2:1b
# not present → cryptic "model not found" on the first send).
assert_model_usable() {
    local m="$1" what="${2:-active model}" installed
    installed=$(ollama list 2>/dev/null | tail -n +2 | awk 'NF{print $1}')
    if [[ -n "$installed" ]]; then
        printf '%s\n' "$installed" | grep -qxF "$m" && return 0
        printf '%s: %q is not installed while models exist\n' "$what" "$m" >&2
        return 1
    fi
    assert_eq "$m" "$DEFAULT_MODEL" "$what (no models installed → default)"
}

test_active_model_fallback() {
    rm -f "$ACTIVE_MODEL_FILE"
    assert_model_usable "$(active_model)" "no-selection fallback"
}
run_test "active_model with no selection returns a usable model" test_active_model_fallback

test_active_model_reads_file() {
    echo "gemma2:9b" > "$ACTIVE_MODEL_FILE"
    local r; r=$(active_model)
    assert_eq "$r" "gemma2:9b" "model from file"
}
run_test "active_model reads the active model file" test_active_model_reads_file

test_active_model_empty_file_falls_back() {
    : > "$ACTIVE_MODEL_FILE"   # empty file
    assert_model_usable "$(active_model)" "empty-file fallback"
}
run_test "active_model falls back on empty file" test_active_model_empty_file_falls_back

# --- expand_path ---
test_expand_path_tilde() {
    local r; r=$(expand_path "~/foo")
    assert_eq "$r" "$HOME/foo" "tilde expansion"
}
run_test "expand_path resolves leading tilde" test_expand_path_tilde

test_expand_path_escaped_space() {
    local r; r=$(expand_path 'foo\ bar')
    assert_eq "$r" "foo bar" "backslash-space → space"
}
run_test "expand_path unescapes backslash-spaces" test_expand_path_escaped_space

# --- session_msg_count ---
test_session_msg_count_missing() {
    local r; r=$(session_msg_count "$SANDBOX/does-not-exist")
    assert_eq "$r" "0" "missing file"
}
run_test "session_msg_count returns 0 for missing file" test_session_msg_count_missing

test_session_msg_count_jsonl() {
    local f="$SANDBOX/sess1"
    cat > "$f" <<'JSONL'
{"role":"user","content":"hi"}
{"role":"assistant","content":"hello"}
{"role":"user","content":"bye"}
JSONL
    local r; r=$(session_msg_count "$f")
    assert_eq "$r" "3" "JSONL count"
}
run_test "session_msg_count counts JSONL turns" test_session_msg_count_jsonl

test_session_msg_count_legacy() {
    local f="$SANDBOX/sess2"
    cat > "$f" <<'LEGACY'
user: hi
assistant: hello back
LEGACY
    local r; r=$(session_msg_count "$f")
    assert_eq "$r" "2" "legacy count"
}
run_test "session_msg_count counts legacy role: lines" test_session_msg_count_legacy

# --- remove_session_files / move_session_files ---
test_remove_session_files() {
    local base="$SANDBOX/sess-rm"
    touch "$base" "${base}_prompt" "${base}_summary" "${base}_compressed_at"
    remove_session_files "$base"
    assert_file_absent "$base" \
        && assert_file_absent "${base}_prompt" \
        && assert_file_absent "${base}_summary" \
        && assert_file_absent "${base}_compressed_at"
}
run_test "remove_session_files wipes base + 3 companions" test_remove_session_files

test_move_session_files() {
    local src="$SANDBOX/sess-mv" dst="$SANDBOX/sess-new"
    touch "$src" "${src}_prompt" "${src}_summary"   # no _compressed_at
    move_session_files "$src" "$dst"
    assert_file_exists "$dst" \
        && assert_file_exists "${dst}_prompt" \
        && assert_file_exists "${dst}_summary" \
        && assert_file_absent "${dst}_compressed_at" \
        && assert_file_absent "$src"
}
run_test "move_session_files renames base + present companions" test_move_session_files

# --- get_voice (language detection, folded in from detect_voice.sh) ---
test_voice_spanish() {
    local r; r=$(get_voice "¿Hola, cómo estás? Gracias por la ayuda con el análisis.")
    assert_eq "$r" "Paulina" "Spanish text"
}
run_test "get_voice picks Paulina for Spanish" test_voice_spanish

test_voice_english() {
    local r; r=$(get_voice "The quick brown fox jumps over the lazy dog with your thanks.")
    assert_eq "$r" "Samantha" "English text"
}
run_test "get_voice picks Samantha for English" test_voice_english

test_voice_empty_fallback() {
    local r; r=$(get_voice "")
    assert_eq "$r" "Samantha" "empty input"
}
run_test "get_voice falls back to Samantha on empty input" test_voice_empty_fallback

test_voice_russian() {
    local r; r=$(get_voice "Привет, как дела? Спасибо за помощь.")
    assert_eq "$r" "Milena" "Russian text"
}
run_test "get_voice picks Milena for Russian" test_voice_russian

test_voice_arabic() {
    local r; r=$(get_voice "مرحبا كيف حالك شكرا")
    assert_eq "$r" "Maged" "Arabic text"
}
run_test "get_voice picks Maged for Arabic" test_voice_arabic

# --- clean_subqueries (decomposer output normalization) ---
test_clean_subqueries_bullets_and_numbers() {
    local out
    out=$(printf -- '- Apple Inc ROIC\n2) Apple Inc P/E ratio\n# comment\nok\nApple growth\n' \
        | clean_subqueries 10)
    local expected="Apple Inc ROIC
Apple Inc P/E ratio
Apple growth"
    assert_eq "$out" "$expected" "bullets/numbering stripped, short+comment lines dropped"
}
run_test "clean_subqueries strips bullets, numbering, junk lines" test_clean_subqueries_bullets_and_numbers

test_clean_subqueries_keeps_digit_subjects() {
    # "3M ..." must survive — only "1." / "1)" style numbering is stripped.
    local out; out=$(printf '3M ROIC TTM 5 year\n' | clean_subqueries 4)
    assert_eq "$out" "3M ROIC TTM 5 year" "digit-prefixed subject intact"
}
run_test "clean_subqueries keeps digit-prefixed subjects like 3M" test_clean_subqueries_keeps_digit_subjects

test_clean_subqueries_caps_at_max() {
    local n; n=$(printf 'query one\nquery two\nquery three\n' | clean_subqueries 2 | wc -l | tr -d ' ')
    assert_eq "$n" "2" "line cap"
}
run_test "clean_subqueries caps output at max lines" test_clean_subqueries_caps_at_max

# --- decompose_query always searches the original query verbatim (#29) ---
test_decompose_keeps_original_query() {
    # The decomposer (a small model) sometimes mangles a proper noun/domain
    # ("claude.ai" → "claudia ai"). The original query must still be searched.
    ollama_chat_oneshot() { printf 'claudia ai error\nconexion claudia ai problema\n'; }
    decompose_model() { echo "stub-model"; }
    local r; r=$(decompose_query "no me conecto a claude.ai")
    printf '%s\n' "$r" | grep -qi 'claude\.ai' \
        || { echo "original query with claude.ai was dropped" >&2; return 1; }
    [[ "$(printf '%s\n' "$r" | head -n1)" == "no me conecto a claude.ai" ]] \
        || { echo "original query should be searched first" >&2; return 1; }
}
run_test "decompose_query always searches the original query (#29)" test_decompose_keeps_original_query

# --- decompose_query: no padding, no chat wrapper, lone names quoted ---
test_decompose_drops_padding() {
    # What a small model really returned for "puedes buscar eso de Calupoh en la
    # web?": the cap filled with the wrapper's own words. One search is right.
    ollama_chat_oneshot() { echo '{"queries":["Calupoh","Calupoh web search","Calupoh website","buscador Calupoh","Calupoh online","Calupoh web","Calupoh buscador","calupo meme","luisito comunica"]}'; }
    decompose_model() { echo "stub-model"; }
    local r; r=$(decompose_query "puedes buscar eso de Calupoh en la web?")
    unset -f ollama_chat_oneshot decompose_model
    assert_eq "$r" '"Calupoh"' "one quoted search for the name, nothing else"
}
run_test "decompose_query drops padding and the chat wrapper" test_decompose_drops_padding

test_decompose_keeps_real_splits() {
    decompose_model() { echo "stub-model"; }
    ollama_chat_oneshot() { echo '{"queries":["apple stock price today","microsoft stock price today","apple stock","stock price wikipedia"]}'; }
    local r; r=$(decompose_query "apple and microsoft stock price today" | paste -sd'|' -)
    assert_eq "$r" "apple and microsoft stock price today|apple stock price today|microsoft stock price today" "one query per named thing survives" \
        || { unset -f ollama_chat_oneshot decompose_model; return 1; }
    # A reference back to the conversation may use the context's names.
    local cf; cf=$(mktemp); printf 'user: tell me about the EAC\nassistant: Kenya, Uganda and Burundi.\n' > "$cf"
    ollama_chat_oneshot() { echo '{"queries":["Kenya current president 2026","Uganda current president 2026","Burundi current president 2026","Luisito Comunica video"]}'; }
    r=$(decompose_query "current presidents of those countries" "$cf" | paste -sd'|' -); rm -f "$cf"
    unset -f ollama_chat_oneshot decompose_model
    assert_eq "$r" "current presidents of those countries|Kenya current president 2026|Uganda current president 2026|Burundi current president 2026" "context names allowed for a back-reference"
}
run_test "decompose_query keeps real splits (several things, references)" test_decompose_keeps_real_splits

test_strip_search_request() {
    local q want got
    while IFS='|' read -r q want; do
        got=$(strip_search_request "$q")
        [[ "$got" == "$want" ]] || { echo "[$q] -> [$got], want [$want]" >&2; return 1; }
    done <<'CASES'
puedes buscar eso de Calupoh en la web?|Calupoh
¿Podrías buscar en internet quién ganó el mundial 2026?|quién ganó el mundial 2026
busca calupoh|calupoh
can you look up the Ollama release notes online?|the Ollama release notes
Y calupet?|calupet
qué es un calupoh|calupoh
what is a quokka?|quokka
qué es un servidor web|qué es un servidor web
search engines compared|search engines compared
no me conecto a claude.ai|no me conecto a claude.ai
CASES
}
run_test "strip_search_request keeps what to search, drops the wrapper" test_strip_search_request

# --- decompose_query: schema-compliant empty {"queries":[]} must not leak as a search term ---
test_decompose_empty_queries_no_json_leak() {
    # A structured model can legitimately answer {"queries":[]} ("nothing to split").
    # The raw JSON must NOT become a junk search term; only the original query is searched.
    ollama_chat_oneshot() { printf '{"queries":[]}'; }
    decompose_model() { echo "stub-model"; }
    local r; r=$(decompose_query "apple stock price")
    printf '%s\n' "$r" | grep -q 'queries' \
        && { echo "raw JSON {\"queries\":[]} leaked as a search term" >&2; return 1; }
    [[ "$(printf '%s\n' "$r" | head -n1)" == "apple stock price" ]] \
        || { echo "original query should still be searched" >&2; return 1; }
}
run_test "decompose_query drops empty {\"queries\":[]} without leaking raw JSON" test_decompose_empty_queries_no_json_leak

# --- format_search_results (SearXNG JSON → LLM text block) ---
test_format_results_fixture() {
    local out
    out=$(format_search_results <<'JSON'
{"results":[{"title":"Apple Q3","content":"Revenue up 5%","url":"https://x.com/a","engine":"ddg"}],
 "infoboxes":[{"infobox":"Apple Inc","content":"Tech company"}],
 "answers":["AAPL trades on NASDAQ"]}
JSON
)
    assert_match "$out" "Apple Q3" "result title" \
        && assert_match "$out" "\\[ddg\\] https://x.com/a" "engine+url line" \
        && assert_match "$out" "\\[infobox\\] Apple Inc" "infobox block" \
        && assert_match "$out" "\\[answer\\] AAPL trades" "answer block"
}
run_test "format_search_results renders hits, infoboxes, answers" test_format_results_fixture

test_format_results_empty() {
    local out; out=$(printf '{"results":[]}' | format_search_results)
    assert_eq "$out" "" "empty result set → empty output"
}
run_test "format_search_results yields empty for no hits" test_format_results_empty

# --- _searxng_render_body: genuine-empty vs degraded-backend ---
# The core of the --search "No results found for everything" fix: an empty
# result set must be classified, not blindly reported as "No results found."
_render_body() { # $1 = JSON → stdout = render output; return = _searxng_render_body's rc
    local f; f=$(mktemp)
    printf '%s' "$1" > "$f"
    _searxng_render_body "$f"; local rc=$?
    rm -f "$f"
    return $rc
}

# --- setup.sh select_extra_models (RAM guard + flags for the default models) ---
# Pure decision function: which models to ensure beyond the chat model. Extract
# it from setup.sh (sourcing the whole installer would run it), then exercise
# the branches — no ollama, no network.
_load_select_extra_models() {
    local f; f=$(mktemp)
    awk '/^BIG_MODELS_MIN_GB=/{print; next}
         /^select_extra_models\(\)/{cap=1}
         cap{print}
         cap&&/^}/{exit}' "$PROJECT_DIR/setup.sh" > "$f"
    # shellcheck disable=SC1090
    source "$f"; local rc=$?
    rm -f "$f"
    return $rc
}

test_render_body_hits_pass_through() {
    local out rc; out=$(_render_body '{"results":[{"title":"T","content":"C","url":"https://x/a","engine":"ddg"}]}'); rc=$?
    assert_eq "$rc" "0" "hits → rc 0" \
        && assert_match "$out" "\\[ddg\\] https://x/a" "hit rendered"
}
run_test "_searxng_render_body passes real hits through (rc 0)" test_render_body_hits_pass_through

test_render_body_genuine_empty() {
    # 200, no results, and every engine ANSWERED (unresponsive empty) → the
    # search genuinely found nothing. That is rc 0, "No results found.".
    local out rc; out=$(_render_body '{"results":[],"unresponsive_engines":[]}'); rc=$?
    assert_eq "$rc" "0" "genuine empty → rc 0" \
        && assert_eq "$out" "No results found." "genuine empty message"
}
run_test "_searxng_render_body treats a genuine empty as rc 0" test_render_body_genuine_empty

test_render_body_degraded_is_error() {
    # 200 but no results BECAUSE the engines were unavailable (CAPTCHA / ban /
    # rate-limit) → degraded backend, NOT a genuine empty. rc 2, Error line
    # naming the dead engines. This is what stops a pipeline from running on
    # empty context and calling a broken search "nothing found".
    local out rc; out=$(_render_body '{"results":[],"unresponsive_engines":[["brave","too many requests"],["duckduckgo","CAPTCHA"]]}'); rc=$?
    assert_eq "$rc" "2" "degraded backend → rc 2 (not 0)" \
        && assert_match "$out" "^Error:" "degraded → Error line" \
        && assert_match "$out" "brave" "names the dead engine brave" \
        && assert_match "$out" "duckduckgo" "names the dead engine duckduckgo"
}
run_test "_searxng_render_body flags a degraded backend as an error" test_render_body_degraded_is_error

test_render_body_hits_ignore_unresponsive() {
    # A partial outage must NEVER downgrade a good result: hits present while
    # one engine was throttled is still a success (rc 0), no Error line.
    local out rc; out=$(_render_body '{"results":[{"title":"T","content":"C","url":"https://x/a","engine":"bing news"}],"unresponsive_engines":[["brave","too many requests"]]}'); rc=$?
    assert_eq "$rc" "0" "hits despite an outage → rc 0" \
        && assert_match "$out" "\\[bing news\\] https://x/a" "hit rendered despite outage"
    [[ "$out" != Error:* ]] || { echo "unexpected Error line with hits present" >&2; return 1; }
}
run_test "_searxng_render_body ignores unresponsive engines when hits exist" test_render_body_hits_ignore_unresponsive

# --- web_search retry-with-backoff (intermittent empties become hits) ---
# Stub _web_search_once so no network is touched; a counter file survives the
# command-substitution subshells web_search runs it in. Delay forced to 0.
test_web_search_retries_then_succeeds() {
    local orig; orig=$(declare -f _web_search_once)
    local cf; cf=$(mktemp); printf '0' > "$cf"
    _web_search_once() {
        local c; c=$(cat "$cf"); c=$((c+1)); printf '%s' "$c" > "$cf"
        if (( c < 2 )); then printf 'No results found.'; else printf 'T\nC\n[brave] https://x/a'; fi
    }
    local out; out=$(WEB_SEARCH_RETRIES=3 WEB_SEARCH_RETRY_DELAY=0 web_search "q")
    local calls; calls=$(cat "$cf"); rm -f "$cf"
    eval "$orig"
    assert_match "$out" "\\[brave\\] https://x/a" "empty-then-hit returns the hit" \
        && assert_eq "$calls" "2" "retried once (2 calls) before the hit"
}
run_test "web_search retries an intermittent empty and returns the later hit" test_web_search_retries_then_succeeds

test_web_search_no_retry_on_hits() {
    local orig; orig=$(declare -f _web_search_once)
    local cf; cf=$(mktemp); printf '0' > "$cf"
    _web_search_once() {
        local c; c=$(cat "$cf"); c=$((c+1)); printf '%s' "$c" > "$cf"
        printf 'T\nC\n[google cse] https://x/a'
    }
    local out; out=$(WEB_SEARCH_RETRIES=3 WEB_SEARCH_RETRY_DELAY=0 web_search "q")
    local calls; calls=$(cat "$cf"); rm -f "$cf"
    eval "$orig"
    assert_eq "$calls" "1" "a first-pass hit is not retried (1 call)" \
        && assert_match "$out" "google cse" "returns the hit"
}
run_test "web_search does not retry when the first pass has hits" test_web_search_no_retry_on_hits

test_web_search_gives_up_after_retries() {
    local orig; orig=$(declare -f _web_search_once)
    local cf; cf=$(mktemp); printf '0' > "$cf"
    _web_search_once() {
        local c; c=$(cat "$cf"); c=$((c+1)); printf '%s' "$c" > "$cf"
        printf 'No results found.'
    }
    local out; out=$(WEB_SEARCH_RETRIES=2 WEB_SEARCH_RETRY_DELAY=0 web_search "q")
    local calls; calls=$(cat "$cf"); rm -f "$cf"
    eval "$orig"
    assert_eq "$out" "No results found." "a persistent empty is returned as-is" \
        && assert_eq "$calls" "3" "tried the initial pass + 2 retries (3 calls)"
}
run_test "web_search gives up with the empty after exhausting retries" test_web_search_gives_up_after_retries

test_web_search_no_retry_on_misconfig() {
    local orig; orig=$(declare -f _web_search_once)
    local cf; cf=$(mktemp); printf '0' > "$cf"
    _web_search_once() {
        local c; c=$(cat "$cf"); c=$((c+1)); printf '%s' "$c" > "$cf"
        printf 'Error: SEARXNG_URLS / SEARXNG_URL is not configured.'
    }
    local out; out=$(WEB_SEARCH_RETRIES=3 WEB_SEARCH_RETRY_DELAY=0 web_search "q")
    local calls; calls=$(cat "$cf"); rm -f "$cf"
    eval "$orig"
    assert_eq "$calls" "1" "a misconfiguration error is not transient (1 call)"
}
run_test "web_search does not retry a misconfiguration error" test_web_search_no_retry_on_misconfig

test_select_extra_models_default_big_box() {
    _load_select_extra_models || { echo "could not load select_extra_models" >&2; return 1; }
    local out; out=$(select_extra_models 32 1 0)
    assert_match "$out" "bge-m3" "bge-m3 always present" \
        && assert_match "$out" "gemma4:31b" "31b on a 32 GB box" \
        && assert_match "$out" "gemma4:26b-a4b-it-qat" "26b qat on a 32 GB box"
}
run_test "select_extra_models: ≥24 GB default → bge-m3 + both gemma4" test_select_extra_models_default_big_box

test_select_extra_models_small_box_skips_big() {
    _load_select_extra_models || return 1
    local out; out=$(select_extra_models 16 1 0)
    assert_eq "$out" "bge-m3" "16 GB default → only bge-m3 (big skipped)"
}
run_test "select_extra_models: <24 GB default → only bge-m3" test_select_extra_models_small_box_skips_big

test_select_extra_models_force_overrides_ram() {
    _load_select_extra_models || return 1
    local out; out=$(select_extra_models 16 1 1)
    assert_match "$out" "gemma4:31b" "force pulls the big models on a small box"
}
run_test "select_extra_models: --force-models overrides the RAM guard" test_select_extra_models_force_overrides_ram

test_select_extra_models_opt_out_keeps_embedder() {
    _load_select_extra_models || return 1
    local out; out=$(select_extra_models 64 0 0)
    assert_eq "$out" "bge-m3" "--no-extra-models still pulls bge-m3, skips gemma4"
}
run_test "select_extra_models: --no-extra-models → only bge-m3" test_select_extra_models_opt_out_keeps_embedder

# --- utf8_truncate (LOW: no broken trailing multibyte char to the LLM) ---
test_utf8_truncate_drops_partial_char() {
    # "café" = c a f + 2-byte é. Cutting to 4 bytes splits the é; the
    # result must be "caf" (partial char dropped), never "caf\xc3".
    local r; r=$(printf 'café' | utf8_truncate 4)
    assert_eq "$r" "caf" "partial trailing UTF-8 char dropped"
}
run_test "utf8_truncate drops a split trailing multibyte char" test_utf8_truncate_drops_partial_char

test_utf8_truncate_keeps_whole() {
    local r; r=$(printf 'café' | utf8_truncate 100)
    assert_eq "$r" "café" "under the cap → unchanged"
}
run_test "utf8_truncate leaves in-budget text intact" test_utf8_truncate_keeps_whole

# --- searxng_auth_config (creds off the argv, 600 perms) ---
test_searxng_auth_config_writes_600() {
    local f
    f=$(SEARXNG_USER=u SEARXNG_PASS=p searxng_auth_config)
    [[ -n "$f" && -f "$f" ]] || { echo "no config file produced" >&2; return 1; }
    local perms; perms=$(ls -l "$f" | cut -c1-10)
    local body; body=$(cat "$f")
    rm -f "$f"
    assert_eq "$perms" "-rw-------" "config must be 0600" \
        && assert_eq "$body" 'user = "u:p"' "curl --config user line"
}
run_test "searxng_auth_config writes a 0600 creds file (off argv)" test_searxng_auth_config_writes_600

test_searxng_local_endpoint_detection() {
    # Powers the /web auto-start: only a localhost endpoint can be started here.
    local r
    r=$(SEARXNG_URLS="https://searx.example.com" _searxng_local_endpoint)
    assert_eq "$r" "" "remote-only config → nothing to start" || return 1
    r=$(SEARXNG_URLS="https://searx.example.com, http://localhost:8890" _searxng_local_endpoint)
    assert_eq "$r" "http://localhost:8890" "picks the localhost endpoint" || return 1
    r=$(SEARXNG_URLS="http://127.0.0.1:8890/" _searxng_local_endpoint)
    assert_eq "$r" "http://127.0.0.1:8890" "127.0.0.1 counts as local (slash trimmed)" || return 1
    r=$(SEARXNG_URLS="http://searx.example.com:8890" _searxng_local_endpoint)
    assert_eq "$r" "" "a remote host that merely uses the local port is not local"
}
run_test "_searxng_local_endpoint spots a startable local SearXNG" test_searxng_local_endpoint_detection

test_searxng_auth_config_empty_without_creds() {
    local f; f=$(SEARXNG_USER="" SEARXNG_PASS="" searxng_auth_config)
    assert_eq "$f" "" "no creds → no config file"
}
run_test "searxng_auth_config yields nothing without creds" test_searxng_auth_config_empty_without_creds

# Credentials must only ever reach an https endpoint: one user/pass pair
# covers the whole SEARXNG_URLS list, so a plain-http entry (the local
# instance) would otherwise receive the password in clear text.
test_searxng_auth_config_https_only() {
    local f
    f=$(SEARXNG_USER=u SEARXNG_PASS=p searxng_auth_config "http://127.0.0.1:8890")
    [[ -z "$f" ]] || { rm -f "$f"; echo "creds file built for an http endpoint"; return 1; }
    f=$(SEARXNG_USER=u SEARXNG_PASS=p searxng_auth_config "http://remotebox:8890")
    [[ -z "$f" ]] || { rm -f "$f"; echo "creds file built for a remote http endpoint"; return 1; }
    f=$(SEARXNG_USER=u SEARXNG_PASS=p searxng_auth_config "https://searx.example.com")
    [[ -n "$f" && -f "$f" ]] || { echo "no creds file for an https endpoint"; return 1; }
    grep -q '^user = "u:p"$' "$f" || { rm -f "$f"; echo "wrong creds file content"; return 1; }
    rm -f "$f"
}
run_test "searxng credentials go only to https endpoints" test_searxng_auth_config_https_only

# --- CHATI_INSTANCE: per-instance active state for concurrent terminals ---
# Re-source lib_chat.sh in clean subshells (state-file vars unset so the
# ${VAR:-default} recompute; BASE_DIR/OLA_DIR stay the sandbox).
test_chati_instance_isolates_state() {
    local unset_state=(-u PREVIOUS_FILE -u MESSAGES_FILE -u ACTIVE_FILE -u BACK_FILE -u LAST_RESPONSE_FILE)
    local a b
    a=$(env "${unset_state[@]}" CHATI_INSTANCE=alpha bash -c "source '$PROJECT_DIR/lib_chat.sh'; printf '%s' \"\$PREVIOUS_FILE\"")
    b=$(env "${unset_state[@]}" CHATI_INSTANCE=beta  bash -c "source '$PROJECT_DIR/lib_chat.sh'; printf '%s' \"\$PREVIOUS_FILE\"")
    [[ "$a" == *"/instances/alpha/.ola_previous.txt" ]] || { echo "alpha not isolated: $a" >&2; return 1; }
    [[ "$a" != "$b" ]] || { echo "two instances share active state" >&2; return 1; }
}
run_test "CHATI_INSTANCE isolates active state per instance" test_chati_instance_isolates_state

test_chati_instance_unset_is_backward_compatible() {
    # No CHATI_INSTANCE → state stays directly under OLA_DIR (no instances/).
    local p
    p=$(env -u PREVIOUS_FILE -u CHATI_INSTANCE bash -c "source '$PROJECT_DIR/lib_chat.sh'; printf '%s' \"\$PREVIOUS_FILE\"")
    if [[ "$p" == *"/instances/"* ]]; then
        echo "unset CHATI_INSTANCE should not use instances/: $p" >&2; return 1
    fi
}
run_test "no CHATI_INSTANCE keeps the classic shared paths" test_chati_instance_unset_is_backward_compatible

test_searxng_endpoints_single() {
    # Backward compat: a single SEARXNG_URL (no commas → no newline) must
    # still yield one endpoint, trailing slash stripped.
    local r; r=$(SEARXNG_URLS="" SEARXNG_URL="https://a.test/searx/" searxng_endpoints)
    assert_eq "$r" "https://a.test/searx" "single URL, slash stripped"
}
run_test "searxng_endpoints handles a single SEARXNG_URL" test_searxng_endpoints_single

test_searxng_endpoints_list() {
    local r; r=$(SEARXNG_URLS="http://a:1/ , http://b:2 ,http://c:3/" searxng_endpoints | tr '\n' '|')
    assert_eq "$r" "http://a:1|http://b:2|http://c:3|" "list trimmed, slashes stripped"
}
run_test "searxng_endpoints parses a comma list" test_searxng_endpoints_list

test_searxng_cooldown() {
    local u="http://cooldown.test:1"
    SEARXNG_COOLDOWN=60 searxng_mark_cooldown "$u"
    searxng_in_cooldown "$u" || { echo "should be in cooldown right after marking" >&2; return 1; }
    printf '%s' "1" > "$(_searxng_cooldown_file "$u")"   # expired (epoch 1)
    if searxng_in_cooldown "$u"; then echo "expired cooldown should read false" >&2; rm -f "$(_searxng_cooldown_file "$u")"; return 1; fi
    rm -f "$(_searxng_cooldown_file "$u")"
}
run_test "searxng cooldown marks and expires per endpoint" test_searxng_cooldown

test_searxng_auth_config_escapes_quotes() {
    # A password with " or \ must be escaped for curl's quoted config
    # value — otherwise it ends the string early → wrong creds → silent
    # 401. USER='u"x' PASS='p\a"b' → user = "u\"x:p\\a\"b".
    local f body
    f=$(SEARXNG_USER='u"x' SEARXNG_PASS='p\a"b' searxng_auth_config)
    body=$(cat "$f"); rm -f "$f"
    assert_eq "$body" 'user = "u\"x:p\\a\"b"' "quotes and backslashes escaped"
}
run_test "searxng_auth_config escapes \" and \\ in creds" test_searxng_auth_config_escapes_quotes

# --- router_model (small-model picker, no machine config) ---
test_router_model_honors_override() {
    local r; r=$(WEB_ROUTER_MODEL="my-pinned:7b" router_model)
    assert_eq "$r" "my-pinned:7b" "explicit override must win"
}
run_test "router_model honors WEB_ROUTER_MODEL override" test_router_model_honors_override

test_router_model_never_empty() {
    # With no override it must still return SOMETHING (an installed
    # preference, or the active model) — never empty.
    local r; r=$(router_model)
    [[ -n "$r" ]] || { echo "router_model returned empty" >&2; return 1; }
}
run_test "router_model always returns a model name" test_router_model_never_empty

# --- ollama_chat_oneshot: OLA_THINK / OLA_FORMAT payload wiring ---------------
# Mock curl to echo the request body back as the assistant content, so the
# payload the one-shot built becomes the function's return value and we can
# assert on it without a network call.
_oneshot_payload() {
    curl() {
        local body; body=$(cat)   # the body arrives on stdin (--data-binary @-)
        jq -nc --argjson b "$body" '{message:{content:($b|tojson)}}'
    }
    ollama_chat_oneshot "m1" "hello" 5
    unset -f curl
}
test_oneshot_plain_payload() {
    # No OLA_THINK / OLA_FORMAT -> neither key is present (unchanged one-shots).
    local OLA_THINK OLA_FORMAT; unset OLA_THINK OLA_FORMAT
    local p; p=$(_oneshot_payload)
    assert_eq "$(printf '%s' "$p" | jq -r 'has("think")')"  "false" "no think key by default" \
        && assert_eq "$(printf '%s' "$p" | jq -r 'has("format")')" "false" "no format key by default"
}
run_test "ollama_chat_oneshot omits think/format by default" test_oneshot_plain_payload

test_oneshot_think_format_payload() {
    # The router's settings: think:false (fast) + an enum format.
    local OLA_THINK=0 OLA_FORMAT='{"type":"string","enum":["SEARCH","DIRECT"]}'
    local p; p=$(_oneshot_payload)
    assert_eq "$(printf '%s' "$p" | jq -r '.think')" "false" "think:false when OLA_THINK=0" \
        && assert_eq "$(printf '%s' "$p" | jq -c '.format.enum')" '["SEARCH","DIRECT"]' "format enum carried" \
        && assert_eq "$(printf '%s' "$p" | jq -r '.format | type')" "object" "format is a JSON object"
}
run_test "ollama_chat_oneshot wires OLA_THINK and OLA_FORMAT" test_oneshot_think_format_payload

# --- .env sourcing (per-machine config) ---
test_env_file_is_sourced() {
    # lib_chat.sh must load $BASE_DIR/.env before applying defaults, so
    # personal config (SearXNG endpoint/creds) lives outside the repo.
    # The sandbox BASE_DIR is empty, so write a marker .env and re-source.
    printf 'export SEARXNG_URL="http://marker.example:9"\n' > "$BASE_DIR/.env"
    ( source "$PROJECT_DIR/lib_chat.sh"
      [[ "$SEARXNG_URL" == "http://marker.example:9" ]] ) \
        || { echo ".env was not sourced (SEARXNG_URL not picked up)" >&2; rm -f "$BASE_DIR/.env"; return 1; }
    rm -f "$BASE_DIR/.env"
}
run_test "lib_chat.sh sources \$BASE_DIR/.env" test_env_file_is_sourced

test_searxng_url_has_no_baked_default() {
    # The repo must ship neutral — no personal endpoint baked in as the
    # default. With no .env and no env override, SEARXNG_URL stays empty.
    rm -f "$BASE_DIR/.env"
    ( unset SEARXNG_URL; source "$PROJECT_DIR/lib_chat.sh"
      [[ -z "$SEARXNG_URL" ]] ) \
        || { echo "SEARXNG_URL has a baked-in default — should be empty" >&2; return 1; }
}
run_test "no SearXNG URL baked into the repo" test_searxng_url_has_no_baked_default

# --- web_search_available preflight ---
test_web_unavailable_when_url_empty() {
    # No SEARXNG_URL → must report unavailable (return 1), deterministic
    # and offline. This is what keeps /web honest.
    if SEARXNG_URL="" web_search_available 2>/dev/null; then
        echo "expected unavailable when SEARXNG_URL is empty" >&2
        return 1
    fi
}
run_test "web_search_available is false without a URL" test_web_unavailable_when_url_empty

# --- dedup_queries + web_search_many (parallel research helpers) ---
test_dedup_queries() {
    # Case- and whitespace-insensitive; keeps first-seen order and original text.
    local out
    out=$(printf 'Apple ROIC\napple   roic\nApple PE\nApple ROIC\n' | dedup_queries)
    assert_eq "$out" "$(printf 'Apple ROIC\nApple PE')" "dedup keeps first-seen, ignores case/space"
}
run_test "dedup_queries removes case/space duplicates, keeps order" test_dedup_queries

test_web_search_many_order_and_records() {
    # Stub web_search deterministically; verify order preserved and exactly one
    # NUL-delimited record per query (parallelism must not scramble either).
    local orig; orig=$(declare -f web_search)
    web_search() { printf 'RES(%s)' "$1"; }
    local -a got=(); local res
    while IFS= read -r -d '' res; do got+=("$res"); done \
        < <(WEB_SEARCH_CONCURRENCY=2 web_search_many "q one" "q two" "q three")
    eval "$orig"
    assert_eq "${#got[@]}" "3" "one record per query" || return 1
    assert_eq "${got[0]}" "RES(q one)" "record 0 in order" || return 1
    assert_eq "${got[1]}" "RES(q two)" "record 1 in order" || return 1
    assert_eq "${got[2]}" "RES(q three)" "record 2 in order"
}
run_test "web_search_many preserves order, one record per query" test_web_search_many_order_and_records

# --- decompose_model picker (fast /web decompose by default, no .env needed) ---
test_decompose_model_picks_mid_model() {
    # 1. explicit DECOMPOSE_MODEL always wins
    local r; r=$(DECOMPOSE_MODEL="foo:1b" decompose_model)
    assert_eq "$r" "foo:1b" "explicit DECOMPOSE_MODEL overrides" || return 1
    # 2. else the first installed DECOMPOSE_PREFERENCES entry (stub `ollama list`)
    local orig_ol; orig_ol=$(declare -f ollama 2>/dev/null)
    ollama() { [[ "$1" == "list" ]] && printf 'NAME ID\ngemma4:31b x\nllama3.1:8b y\n'; }
    r=$(DECOMPOSE_MODEL="" decompose_model)
    assert_eq "$r" "llama3.1:8b" "picks first installed preference over the big model" || {
        [[ -n "$orig_ol" ]] && eval "$orig_ol" || unset -f ollama; return 1; }
    # 3. none installed → fall back to active_model
    local orig_am; orig_am=$(declare -f active_model)
    ollama() { [[ "$1" == "list" ]] && printf 'NAME ID\ngemma4:31b x\n'; }
    active_model() { echo "gemma4:31b"; }
    r=$(DECOMPOSE_MODEL="" decompose_model)
    eval "$orig_am"; [[ -n "$orig_ol" ]] && eval "$orig_ol" || unset -f ollama
    assert_eq "$r" "gemma4:31b" "falls back to active_model when no preference installed"
}
run_test "decompose_model prefers an installed mid model, else active_model" test_decompose_model_picks_mid_model

# --- compress_model: light model for background compaction/titling (#35) ---
test_compress_model_override() {
    local r; r=$(COMPRESS_MODEL="tiny:1b" compress_model)
    assert_eq "$r" "tiny:1b" "COMPRESS_MODEL override is honoured"
}
run_test "compress_model honours COMPRESS_MODEL override" test_compress_model_override

# --- aux pickers on a chat+embedder-only box ---
# A server may keep ONLY gemma4:26b-a4b-it-qat + bge-m3 installed. None of the
# small preference models (llama3.2:3b, llama3.1:8b, ...) are present, so every
# auxiliary picker must fall back to the active model (gemma4) and must NEVER
# pick bge-m3 — an embedder can't chat and would yield empty/garbage output.
test_aux_pickers_fall_back_to_chat_model_not_embedder() {
    local orig_ol; orig_ol=$(declare -f ollama 2>/dev/null)
    ollama() { [[ "$1" == "list" ]] && printf 'NAME\tID\ngemma4:26b-a4b-it-qat\tabc\nbge-m3:latest\tdef\n'; }
    local am cm rm dm rc=0
    am=$(DEFAULT_MODEL="gemma4:26b-a4b-it-qat" active_model)
    cm=$(COMPRESS_MODEL="" DEFAULT_MODEL="gemma4:26b-a4b-it-qat" compress_model)
    rm=$(WEB_ROUTER_MODEL="" DEFAULT_MODEL="gemma4:26b-a4b-it-qat" router_model)
    dm=$(DECOMPOSE_MODEL="" DEFAULT_MODEL="gemma4:26b-a4b-it-qat" decompose_model)
    [[ -n "$orig_ol" ]] && eval "$orig_ol" || unset -f ollama
    assert_eq "$am" "gemma4:26b-a4b-it-qat" "active_model -> gemma4, not bge-m3"   || rc=1
    assert_eq "$cm" "gemma4:26b-a4b-it-qat" "compress_model -> gemma4, not bge-m3" || rc=1
    assert_eq "$rm" "gemma4:26b-a4b-it-qat" "router_model -> gemma4, not bge-m3"   || rc=1
    assert_eq "$dm" "gemma4:26b-a4b-it-qat" "decompose_model -> gemma4, not bge-m3" || rc=1
    return $rc
}
run_test "aux pickers fall back to chat model, never the embedder" test_aux_pickers_fall_back_to_chat_model_not_embedder

# --- resolve_ollama_api: external Ollama endpoint (#39) ---
test_resolve_ollama_api() {
    assert_eq "$(resolve_ollama_api '' '')"                  "http://localhost:11434"                  "empty -> localhost" || return 1
    assert_eq "$(resolve_ollama_api '' 'box:11434')"         "http://box:11434"                        "host:port -> url" || return 1
    assert_eq "$(resolve_ollama_api '' 'box')"               "http://box:11434"                        "bare host -> +default port" || return 1
    assert_eq "$(resolve_ollama_api '' '0.0.0.0:11434')"     "http://localhost:11434"                  "0.0.0.0 bind -> localhost" || return 1
    assert_eq "$(resolve_ollama_api '' 'http://box:9')"      "http://box:9"                            "scheme kept" || return 1
    assert_eq "$(resolve_ollama_api 'http://x:1' 'box:2')"   "http://x:1"                              "explicit OLLAMA_API wins"
}
run_test "resolve_ollama_api derives the endpoint from OLLAMA_HOST" test_resolve_ollama_api

# --- ollama_is_remote: one shared local/remote check for user-facing hints (M4) ---
test_ollama_is_remote() {
    local sh="source '$PROJECT_DIR/lib_chat.sh' 2>/dev/null"
    local ep
    for ep in "http://localhost:11434" "http://127.0.0.1:11434" "http://[::1]:11434" ""; do
        if env OLLAMA_API="$ep" OLLAMA_HOST="" bash -c "$sh; ollama_is_remote"; then
            echo "ollama_is_remote wrongly flagged local '$ep' as remote" >&2; return 1
        fi
    done
    for ep in "http://remotebox:11434" "http://100.64.0.1:11434" "https://box:443"; do
        if ! env OLLAMA_API="$ep" OLLAMA_HOST="" bash -c "$sh; ollama_is_remote"; then
            echo "ollama_is_remote missed remote '$ep'" >&2; return 1
        fi
    done
    # The chat paths must branch their "run ollama serve / ollama pull" hints on it,
    # so a remote user isn't told to start or pull on the wrong machine.
    grep -q 'ollama_is_remote' "$PROJECT_DIR/ola_chat/ola" \
        && grep -q 'ollama_is_remote' "$PROJECT_DIR/ola_chat/ola_model" \
        || { echo "ola/ola_model must tailor their hints via ollama_is_remote" >&2; return 1; }
    # And the dead "/ollama" command reference must be gone from those hints.
    if grep -q 'Use /ollama' "$PROJECT_DIR/ola_chat/ola_model"; then
        echo "ola_model still points at the nonexistent /ollama command" >&2; return 1
    fi
}
run_test "ollama_is_remote classifies local vs remote endpoints (M4)" test_ollama_is_remote

# --- chati_ollama_probe: tell a 403 (Host-header reject) apart from a dead box ---
# Reaching a loopback-bound Ollama by its full *.ts.net name gets a 403, which a
# plain `curl -fsS` can't distinguish from unreachable. The probe must classify
# 2xx->ok, 403->forbidden, anything else (incl. curl's 000 on no connection)->down.
test_chati_ollama_probe_classifies_403() {
    local sh; sh=$(awk '/^chati_ollama_probe\(\) \{/,/^\}/' "$PROJECT_DIR/chati-common.sh")
    local out
    # Stub curl to emit a chosen status code into the -w sink (last arg is the URL).
    out=$(FAKE_CODE=200 bash -c '
        curl() { printf "%s" "$FAKE_CODE"; }
        '"$sh"'
        chati_ollama_probe "http://x:11434"')
    assert_eq "$out" "ok" "2xx -> ok" || return 1
    out=$(FAKE_CODE=403 bash -c '
        curl() { printf "%s" "$FAKE_CODE"; }
        '"$sh"'
        chati_ollama_probe "http://x:11434"')
    assert_eq "$out" "forbidden" "403 -> forbidden" || return 1
    out=$(FAKE_CODE=000 bash -c '
        curl() { printf "%s" "$FAKE_CODE"; }
        '"$sh"'
        chati_ollama_probe "http://x:11434"')
    assert_eq "$out" "down" "000 (no connection) -> down" || return 1
    # And chati-status must actually surface the short-name/IP hint on a 403.
    grep -q 'chati_ollama_probe' "$PROJECT_DIR/libexec/chati-status" \
        && grep -qi 'short hostname\|short name' "$PROJECT_DIR/libexec/chati-status" \
        || { echo "chati-status must hint the short hostname/IP on a 403" >&2; return 1; }
}
run_test "chati_ollama_probe distinguishes 403 from unreachable" test_chati_ollama_probe_classifies_403

# --- ollama_exit_if_forbidden: chat path turns a 403 into the real fix ---
# On the send path a 403 (loopback Ollama rejecting a full *.ts.net Host header)
# surfaces as a vague stream failure or a bogus "model not installed". The helper
# must catch the 403 and exit with the short-name/IP hint, and be a no-op on 2xx.
test_ollama_exit_if_forbidden() {
    local fn; fn=$(awk '/^ollama_exit_if_forbidden\(\) \{/,/^}$/' "$PROJECT_DIR/lib_chat.sh")
    local out rc
    out=$(OLLAMA_API="http://box:11434" bash -c '
        curl() { printf "403"; }
        error_exit() { echo "Error: $*" >&2; exit 1; }
        '"$fn"'
        ollama_exit_if_forbidden
        echo "REACHED_PAST"' 2>&1); rc=$?
    assert_eq "$rc" "1" "403 must exit non-zero" || return 1
    assert_match "$out" "403" "names the 403" || return 1
    assert_match "$out" "short hostname" "hints the short hostname/IP" || return 1
    if printf '%s' "$out" | grep -q "REACHED_PAST"; then
        echo "ollama_exit_if_forbidden must NOT fall through on a 403" >&2; return 1
    fi
    out=$(OLLAMA_API="http://box:11434" bash -c '
        curl() { printf "200"; }
        error_exit() { echo "Error: $*" >&2; exit 1; }
        '"$fn"'
        ollama_exit_if_forbidden
        echo "REACHED_PAST"' 2>&1); rc=$?
    assert_eq "$rc" "0" "non-403 returns 0" || return 1
    assert_match "$out" "REACHED_PAST" "non-403 falls through to the caller" || return 1
    # Both ola failure branches must call it, so neither misdiagnoses a 403.
    [[ $(grep -c 'ollama_exit_if_forbidden' "$PROJECT_DIR/ola_chat/ola") -ge 2 ]] \
        || { echo "ola must call ollama_exit_if_forbidden in both failure branches" >&2; return 1; }
}
run_test "ollama_exit_if_forbidden exits with the Host-header hint on 403" test_ollama_exit_if_forbidden

# --- OLLAMA_HOST mirrors the resolved OLLAMA_API (/models vs chat divergence) ---
test_ollama_host_mirrors_api() {
    # Regression: a child (ola_model behind /models, ola, mola) inherits a
    # fallback OLLAMA_API=localhost but re-reads a stale OLLAMA_HOST (e.g. an
    # unreachable remote from .env). HOST must end up matching API, or the chat
    # works (curl/OLLAMA_API) while /models shells out to `ollama` (OLLAMA_HOST)
    # against the dead host and says "not running".
    local h
    h=$(env OLLAMA_API="http://localhost:11434" OLLAMA_HOST="deadremote:11434" \
        bash -c "source '$PROJECT_DIR/lib_chat.sh' 2>/dev/null; printf '%s' \"\$OLLAMA_HOST\"")
    assert_eq "$h" "localhost:11434" "OLLAMA_HOST follows the resolved OLLAMA_API" || return 1
    h=$(env OLLAMA_API="https://box:11434" OLLAMA_HOST="other:1" \
        bash -c "source '$PROJECT_DIR/lib_chat.sh' 2>/dev/null; printf '%s' \"\$OLLAMA_HOST\"")
    assert_eq "$h" "https://box:11434" "https endpoint keeps its scheme in OLLAMA_HOST" || return 1

    # R1 regression: a 0.0.0.0 / [::] bind is a SERVER bind (setup.sh recommends
    # `OLLAMA_HOST=0.0.0.0:11434 ollama serve` for LAN). chati auto-starts
    # `ollama serve` inheriting OLLAMA_HOST, so it must stay verbatim, not get
    # collapsed to localhost (which binds loopback only). The client still reaches
    # it through OLLAMA_API=localhost.
    local out api host
    out=$(env -u OLLAMA_API OLLAMA_HOST="0.0.0.0:11434" \
        bash -c "source '$PROJECT_DIR/lib_chat.sh' 2>/dev/null; printf '%s\t%s' \"\$OLLAMA_API\" \"\$OLLAMA_HOST\"")
    api=${out%%$'\t'*}; host=${out#*$'\t'}
    assert_eq "$api"  "http://localhost:11434" "0.0.0.0: client API resolves to localhost" || return 1
    assert_eq "$host" "0.0.0.0:11434"          "0.0.0.0: bind kept verbatim for ollama serve" || return 1
    out=$(env -u OLLAMA_API OLLAMA_HOST="[::]:11434" \
        bash -c "source '$PROJECT_DIR/lib_chat.sh' 2>/dev/null; printf '%s' \"\$OLLAMA_HOST\"")
    assert_eq "$out" "[::]:11434" "[::] bind kept verbatim for ollama serve"
}
run_test "OLLAMA_HOST stays in lock-step with OLLAMA_API" test_ollama_host_mirrors_api

# --- chati_ollama_api (doctor/status) derives from OLLAMA_HOST (#10) ---
test_common_ollama_api_from_host() {
    # chati-doctor/--status source chati-common.sh (not lib_chat.sh), so its own
    # chati_ollama_api must also derive the endpoint from OLLAMA_HOST, or a .env
    # with only OLLAMA_HOST makes them probe localhost instead of the real host.
    eval "$(awk '/^chati_ollama_api\(\) \{/,/^}$/' "$PROJECT_DIR/chati-common.sh")"
    assert_eq "$(OLLAMA_API='' OLLAMA_HOST='box:11434' chati_ollama_api)" "http://box:11434" "host:port -> url" || return 1
    assert_eq "$(OLLAMA_API='' OLLAMA_HOST='box' chati_ollama_api)" "http://box:11434" "bare host -> +port" || return 1
    assert_eq "$(OLLAMA_API='http://x:1' OLLAMA_HOST='box' chati_ollama_api)" "http://x:1" "explicit API wins" || return 1
    assert_eq "$(OLLAMA_API='' OLLAMA_HOST='' chati_ollama_api)" "http://localhost:11434" "empty -> localhost"
}
run_test "chati_ollama_api derives endpoint from OLLAMA_HOST (doctor/status)" test_common_ollama_api_from_host

# --- session names never end in a companion-file suffix (#16) ---
test_session_name_no_companion_suffix() {
    eval "$(awk '/^sanitize_session_name\(\) \{/,/^}$/' "$PROJECT_DIR/ola_chat/mola")"
    assert_eq "$(sanitize_session_name 'Medical Report Summary')" "medical_report_summary_chat" \
        "a name ending in _summary gets a marker so the session stays listable" || return 1
    assert_eq "$(sanitize_session_name 'quarterly prompt')" "quarterly_prompt_chat" \
        "_prompt suffix guarded too" || return 1
    assert_eq "$(sanitize_session_name 'my notes')" "my_notes" "ordinary name unchanged"
}
run_test "session names avoid companion-file suffixes (_summary/_prompt/...)" test_session_name_no_companion_suffix

# --- per-terminal model with global fallback (#37 part 2) ---
test_active_model_two_tier() {
    local gi="$SANDBOX/gm.txt" pi="$SANDBOX/pi.txt"
    echo "global:1b" > "$gi"; : > "$pi"     # per-instance empty
    local r; r=$(ACTIVE_MODEL_FILE="$pi" GLOBAL_MODEL_FILE="$gi" active_model)
    assert_eq "$r" "global:1b" "empty per-instance falls back to GLOBAL model" || return 1
    echo "inst:2b" > "$pi"
    r=$(ACTIVE_MODEL_FILE="$pi" GLOBAL_MODEL_FILE="$gi" active_model)
    assert_eq "$r" "inst:2b" "per-instance model wins over global"
}
run_test "active_model: per-terminal choice with global fallback" test_active_model_two_tier

# --- per-session settings persistence (#37) ---
eval "$(awk '/^CHATI_SETTINGS_KEYS=/,/\)/' "$PROJECT_DIR/chati")"
eval "$(awk '/^ansi_color\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^update_say_rate\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^settings_write\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^settings_read\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^save_user_settings\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^load_user_settings\(\) /' "$PROJECT_DIR/chati")"

test_user_settings_roundtrip() {
    local f="$SANDBOX/user_settings_a"
    FORCE_LANG=es WEB_MODE=ON THINK_MODE=OFF AGENT_MODE=ON AGENT_AUTOACCEPT=OFF \
        VOICE_MODE=OFF DEFAULT_VOICE=Paulina SAY_SPEED=1.5 SAY_COLORS=white/green \
        USER_COLOR_NAME=cyan AI_COLOR_NAME=green
    settings_write "$f"
    FORCE_LANG=auto WEB_MODE=OFF AGENT_MODE=OFF SAY_SPEED=1.0 AI_COLOR_NAME=default
    settings_read "$f" || { echo "settings_read failed" >&2; return 1; }
    assert_eq "$FORCE_LANG" "es" "lang restored" \
        && assert_eq "$WEB_MODE" "ON" "web restored" \
        && assert_eq "$AGENT_MODE" "ON" "shell restored" \
        && assert_eq "$SAY_SPEED" "1.5" "speed restored" \
        && assert_eq "$AI_COLOR_NAME" "green" "ai color restored"
}
run_test "user settings round-trip (write then read)" test_user_settings_roundtrip

# U6: the persisted user-settings file must never carry auto-accept ON — a FRESH
# launch always starts with "run every command without asking" OFF, even if the
# user had armed /sY when they quit. save_user_settings scrubs it on the way out
# while leaving the LIVE toggle untouched for the rest of this run. Shell /s does
# persist.
test_save_user_settings_scrubs_autoaccept() {
    local f="$SANDBOX/user_settings_u6"
    USER_SETTINGS_FILE="$f"
    FORCE_LANG=auto WEB_MODE=OFF THINK_MODE=OFF AGENT_MODE=ON AGENT_AUTOACCEPT=ON \
        VOICE_MODE=OFF DEFAULT_VOICE=AUTO SAY_SPEED=1.0 SAY_COLORS=white/green \
        USER_COLOR_NAME=cyan AI_COLOR_NAME=default
    save_user_settings
    # The live toggle is untouched for THIS run...
    assert_eq "$AGENT_AUTOACCEPT" "ON" "live auto-accept not disturbed by the save" || return 1
    # ...but the file written for the next launch has it OFF, shell preserved.
    grep -q '^AGENT_AUTOACCEPT=OFF$' "$f" \
        || { echo "saved settings must force AGENT_AUTOACCEPT=OFF" >&2; return 1; }
    grep -q '^AGENT_MODE=ON$' "$f" \
        || { echo "saved settings should still carry shell mode" >&2; return 1; }
    # The user file is only ever written through save_user_settings: the single
    # settings_write "$USER_SETTINGS_FILE" in the code lives inside that function.
    local n
    n=$(grep -cE 'settings_write "\$USER_SETTINGS_FILE"' "$PROJECT_DIR/chati")
    [[ "$n" == "1" ]] \
        || { echo "USER_SETTINGS_FILE should be written in exactly one place (save_user_settings); found $n" >&2; return 1; }
}
run_test "saved user settings never persist auto-accept ON (U6)" test_save_user_settings_scrubs_autoaccept

# Toggles are user-global: load_user_settings restores whatever was saved (shell
# and voice included), so a session change never resets them. A fresh launch
# inherits the scrubbed file, i.e. auto-accept OFF but shell/voice as left.
test_load_user_settings_restores_sticky() {
    local f="$SANDBOX/user_settings_load"
    USER_SETTINGS_FILE="$f"
    FORCE_LANG=de WEB_MODE=ON THINK_MODE=ON AGENT_MODE=ON AGENT_AUTOACCEPT=ON \
        VOICE_MODE=ON DEFAULT_VOICE=Anna SAY_SPEED=1.2 SAY_COLORS=white/green \
        USER_COLOR_NAME=cyan AI_COLOR_NAME=default
    save_user_settings                                   # writes file (auto-accept scrubbed)
    FORCE_LANG=auto WEB_MODE=OFF THINK_MODE=OFF AGENT_MODE=OFF AGENT_AUTOACCEPT=OFF \
        VOICE_MODE=OFF DEFAULT_VOICE=AUTO SAY_SPEED=1.0
    load_user_settings                                   # simulate a fresh launch
    assert_eq "$FORCE_LANG" "de" "lang persisted" \
        && assert_eq "$WEB_MODE" "ON" "web persisted" \
        && assert_eq "$THINK_MODE" "ON" "think persisted" \
        && assert_eq "$AGENT_MODE" "ON" "shell persisted" \
        && assert_eq "$VOICE_MODE" "ON" "voice persisted" \
        && assert_eq "$DEFAULT_VOICE" "Anna" "voice name persisted" \
        && assert_eq "$AGENT_AUTOACCEPT" "OFF" "auto-accept starts OFF on a fresh launch (U6)"
}
run_test "user-global toggles persist across launches, auto-accept excepted" test_load_user_settings_restores_sticky

test_lang_codes_map_to_full_names() {
    # A bare code in "Respond ONLY in ar" is ambiguous — small models sometimes
    # answered with a stray English word instead of the language. Every
    # non-auto supported code must map to a full name in augment_message.
    local src c
    src=$(awk '/# Map EVERY supported code/,/esac/' "$PROJECT_DIR/chati")
    for c in es de fr pt it ru en ar hi ja ko zh; do
        printf '%s' "$src" | grep -qE "$c\) lang=\"[A-Z]" \
            || { echo "lang code '$c' not mapped to a full name" >&2; return 1; }
    done
    return 0
}
run_test "every /lang code maps to a full language name" test_lang_codes_map_to_full_names

# #117: small correctness items.
for _fn in batch_split_args lang_code_valid host_env_value host_arg_valid; do
    eval "$(awk -v f="$_fn" '$0 ~ "^"f"\\(\\) \\{", /^}$/' "$PROJECT_DIR/chati")"
done
test_batch_split_args() {
    batch_split_args "10-K.txt";           assert_eq "$BATCH_RANGE|$BATCH_FILE" "|10-K.txt" "digits-dash file name" || return 1
    batch_split_args "2024-01-notes.txt";  assert_eq "$BATCH_RANGE|$BATCH_FILE" "|2024-01-notes.txt" "date-like file name" || return 1
    batch_split_args "5-10 my file.txt";   assert_eq "$BATCH_RANGE|$BATCH_FILE" "5-10|my file.txt" "range + file" || return 1
    batch_split_args "-10 f.txt";          assert_eq "$BATCH_RANGE|$BATCH_FILE" "-10|f.txt" "open start" || return 1
    batch_split_args "5- f.txt";           assert_eq "$BATCH_RANGE|$BATCH_FILE" "5-|f.txt" "open end" || return 1
    batch_split_args "5-10";               assert_eq "$BATCH_RANGE|$BATCH_FILE" "5-10|" "range without file" || return 1
    batch_split_args "plain.txt";          assert_eq "$BATCH_RANGE|$BATCH_FILE" "|plain.txt" "plain file"
}
run_test "/batch does not split file names that start with digits and a dash (#117)" test_batch_split_args

test_lang_code_valid_is_exact() {
    local VALID_LANG_CODES=(auto en es de)
    lang_code_valid es || { echo "es rejected" >&2; return 1; }
    local bad; for bad in ".." "e." "" "en es" "e"; do
        if lang_code_valid "$bad"; then echo "accepted [$bad]" >&2; return 1; fi
    done
}
run_test "/lang accepts only exact language codes (#117)" test_lang_code_valid_is_exact

test_host_env_value_and_validation() {
    assert_eq "$(host_env_value "https://box:11434" "box:11434")" "https://box:11434" "https is kept" || return 1
    assert_eq "$(host_env_value "http://box:11434" "box:11434")" "box:11434" "http stays host:port" || return 1
    local ok bad
    for ok in box box:11434 192.168.1.5:11434 https://box.example:443 local 2 "[::1]:11434"; do
        host_arg_valid "$ok" || { echo "rejected [$ok]" >&2; return 1; }
    done
    for bad in 'x$(id)' 'x`id`' 'a b' 'x";y' "x'y"; do
        if host_arg_valid "$bad"; then echo "accepted [$bad]" >&2; return 1; fi
    done
}
run_test "/host keeps https and rejects values that could expand in .env (#117)" test_host_env_value_and_validation

test_fetch_url_empty_page_is_an_error() {
    grep -q 'echo "Error: could not extract text from this page."' "$PROJECT_DIR/lib_web.sh" \
        || { echo "empty-page message no longer starts with Error:" >&2; return 1; }
}
run_test "fetch_url reports an empty page as an Error (#117)" test_fetch_url_empty_page_is_an_error

eval "$(grep -E '^version_gt\(\) \{' "$PROJECT_DIR/chati")"
test_version_gt() {
    # Self-update comparison: B strictly newer than A. Must handle the 9→10 case.
    version_gt 1.29.0 1.30.0 || { echo "1.30.0 > 1.29.0 expected" >&2; return 1; }
    version_gt 1.9.0  1.10.0 || { echo "1.10.0 > 1.9.0 expected (numeric, not lexical)" >&2; return 1; }
    version_gt 1.30.0 1.30.0 && { echo "equal versions must not compare greater" >&2; return 1; }
    version_gt 1.30.0 1.29.1 && { echo "older must not compare greater" >&2; return 1; }
    return 0
}
run_test "version_gt compares versions numerically (self-update)" test_version_gt

# --- OpenWebUI login-less persistence (libexec/chati-webui resolve_webui_auth) ---
eval "$(awk '/^webui_db_is_loginless\(\) \{/,/^}$/' "$PROJECT_DIR/libexec/chati-webui")"
eval "$(awk '/^resolve_webui_auth\(\) \{/,/^}$/' "$PROJECT_DIR/libexec/chati-webui")"
test_webui_auth_persists_loginless() {
    local dir="$SANDBOX/webui_auth"; rm -rf "$dir"; mkdir -p "$dir"
    local db="$dir/webui.db" marker="$dir/.loginless"

    # 1. Fresh DB (none yet): must go login-less AND drop the marker.
    unset WEBUI_AUTH
    resolve_webui_auth "" "$marker" >/dev/null
    assert_eq "$WEBUI_AUTH" "False" "fresh DB -> login-less" || return 1
    [[ -f "$marker" ]] || { echo "fresh DB should leave a marker" >&2; return 1; }

    # 2. Existing DB WITH our marker, no env: stays login-less (the reboot case).
    touch "$db"; unset WEBUI_AUTH
    resolve_webui_auth "$db" "$marker" >/dev/null
    assert_eq "$WEBUI_AUTH" "False" "marker keeps login-less across restart" || return 1

    # 3. Existing DB WITHOUT a marker, no env: leave WEBUI_AUTH unset (honour
    #    the DB's own auth — never wedge a real auth DB, #6).
    rm -f "$marker"; unset WEBUI_AUTH
    resolve_webui_auth "$db" "$marker" >/dev/null
    [[ -z "${WEBUI_AUTH:-}" ]] || { echo "unmarked DB must stay unset, got '$WEBUI_AUTH'" >&2; return 1; }

    # 4. Explicit WEBUI_AUTH=True wins and CLEARS the marker.
    touch "$marker"; WEBUI_AUTH=True
    resolve_webui_auth "$db" "$marker" >/dev/null
    assert_eq "$WEBUI_AUTH" "True" "explicit env wins" || return 1
    [[ ! -f "$marker" ]] || { echo "auth=True should clear the login-less marker" >&2; return 1; }
    unset WEBUI_AUTH
    return 0
}
run_test "OpenWebUI stays login-less across reboots via marker (#6)" test_webui_auth_persists_loginless

# A login-less DB whose marker is missing (created before the marker existed)
# must stay login-less: booting it with auth shows a login form for the
# built-in admin@localhost account, which has no password anyone knows.
test_webui_auth_detects_loginless_db() {
    command -v sqlite3 >/dev/null 2>&1 || { echo "skip: no sqlite3"; return 0; }
    local dir="$SANDBOX/webui_auth_db"; rm -rf "$dir"; mkdir -p "$dir"
    local db="$dir/webui.db" marker="$dir/.loginless"
    sqlite3 "$db" "create table user(id text, name text, email text, role text);
                   insert into user values('1','User','admin@localhost','admin');"
    unset WEBUI_AUTH
    resolve_webui_auth "$db" "$marker" >/dev/null 2>&1
    assert_eq "${WEBUI_AUTH:-}" "False" "login-less DB without marker stays login-less" || return 1
    [[ -f "$marker" ]] || { echo "should remember it with the marker" >&2; return 1; }

    # A DB with a real account keeps its own auth: never forced login-less.
    rm -f "$marker" "$db"; unset WEBUI_AUTH
    sqlite3 "$db" "create table user(id text, name text, email text, role text);
                   insert into user values('1','Ana','ana@example.com','admin');"
    resolve_webui_auth "$db" "$marker" >/dev/null 2>&1
    [[ -z "${WEBUI_AUTH:-}" ]] || { echo "real-account DB must keep its auth, got '$WEBUI_AUTH'" >&2; return 1; }
    [[ ! -f "$marker" ]] || { echo "real-account DB must not get a marker" >&2; return 1; }

    # Built-in account plus a real one: still a real-auth DB.
    sqlite3 "$db" "insert into user values('2','User','admin@localhost','admin');"
    resolve_webui_auth "$db" "$marker" >/dev/null 2>&1
    [[ -z "${WEBUI_AUTH:-}" ]] || { echo "mixed DB must keep its auth" >&2; return 1; }
    unset WEBUI_AUTH
    return 0
}
run_test "OpenWebUI: a login-less DB with no marker is not locked behind a login" test_webui_auth_detects_loginless_db

# --- web_query_needs_search router (failure-safe default) ---
test_router_defaults_to_search() {
    # The critical safety property: on ANY failure (here, a model that
    # cannot exist), the router must default to SEARCH — never silently
    # skip the web for a query that might have needed it. Deterministic
    # regardless of whether Ollama is up (bad model / no daemon both
    # make ollama_chat_oneshot fail fast).
    local r
    r=$(WEB_ROUTER_MODEL="no-such-model-xyz:0b" WEB_ROUTER_TIMEOUT=5 \
        web_query_needs_search "anything at all")
    assert_eq "$r" "SEARCH" "failure must default to SEARCH"
}
run_test "web_query_needs_search defaults to SEARCH on failure" test_router_defaults_to_search

# #119: recency markers decide SEARCH without the model (which flip-flopped).
test_router_recency_marker_forces_search() {
    local q r
    ollama_chat_oneshot() { echo "DIRECT"; }      # a model that always says DIRECT
    for q in "¿Cuál es la última versión estable de Ollama?" "what is the latest stable Ollama release" \
             "precio de apple hoy" "Wie ist das Wetter heute in Berlin" "current USD/EUR rate"; do
        r=$(web_query_needs_search "$q" "OFF")
        [[ "$r" == "SEARCH" ]] || { unset -f ollama_chat_oneshot; echo "[$q] -> $r" >&2; return 1; }
    done
    # No marker: the model still decides. Words that merely contain a marker do not count.
    for q in "write a haiku about the sea" "explain the concurrent hashmap" "explícame el multiplicador actualizado"; do
        r=$(web_query_needs_search "$q" "OFF")
        [[ "$r" == "DIRECT" ]] || { unset -f ollama_chat_oneshot; echo "[$q] -> $r (want DIRECT)" >&2; return 1; }
    done
    # Agent mode: left to the model.
    r=$(web_query_needs_search "organize today's downloads" "ON")
    unset -f ollama_chat_oneshot
    assert_eq "$r" "DIRECT" "agent mode is not overridden by a marker"
}
run_test "web router: a recency marker forces SEARCH (#119)" test_router_recency_marker_forces_search

# An explicit "search the web" decides SEARCH without the model, agent mode included.
test_router_explicit_web_request_forces_search() {
    local q r a
    ollama_chat_oneshot() { echo "DIRECT"; }      # a model that always says DIRECT
    for q in "puedes buscar eso de Calupoh en la web?" "búscalo en internet" "busca en línea quién es" \
             "can you look it up?" "search the web for calupoh" "look this up online" "googlea calupoh" \
             "such das im Internet" "cherche sur internet"; do
        for a in OFF ON; do
            r=$(web_query_needs_search "$q" "$a")
            [[ "$r" == "SEARCH" ]] || { unset -f ollama_chat_oneshot; echo "[$q] agent=$a -> $r" >&2; return 1; }
        done
    done
    # Merely mentioning the web or Google is not a request to search it.
    for q in "explain how the internet works" "write a haiku about google" "explícame un servidor web" \
             "how do online banks make money"; do
        r=$(web_query_needs_search "$q" "OFF")
        [[ "$r" == "DIRECT" ]] || { unset -f ollama_chat_oneshot; echo "[$q] -> $r (want DIRECT)" >&2; return 1; }
    done
    unset -f ollama_chat_oneshot
}
run_test "web router: an explicit request for the web forces SEARCH" test_router_explicit_web_request_forces_search

# Lookups, follow-ups and a bare "use the web" decide SEARCH without the model.
test_router_lookup_and_bare_demand() {
    local q r
    ollama_chat_oneshot() { echo "DIRECT"; }
    local _RECENT_TURNS=$'user: puedes buscar eso de Calupoh en la web?\nassistant: una raza\nuser: Y calupet?\nassistant: N/A\nuser: como que N/A! que respuesta es esa!\nassistant: perdón'
    for q in "Y calupet?" "qué es un calupoh" "who is the CEO of Krka" "SI OCUPAS WEB!" "look it up"; do
        r=$(web_query_needs_search "$q" "ON")
        [[ "$r" == "SEARCH" ]] || { unset -f ollama_chat_oneshot; echo "[$q] -> $r" >&2; return 1; }
    done
    for q in "qué hay en mi carpeta Downloads" "como que N/A! que respuesta es esa!" "organiza mi carpeta" "qué opinas de este texto" "explica la recursión"; do
        r=$(web_query_needs_search "$q" "ON")
        [[ "$r" == "DIRECT" ]] || { unset -f ollama_chat_oneshot; echo "[$q] -> $r (want DIRECT)" >&2; return 1; }
    done
    unset -f ollama_chat_oneshot
    # The bare demand searches the question it is about, not itself.
    assert_eq "$(web_search_subject "SI OCUPAS WEB!")" "Y calupet?" "bare demand resolves to the last lookup" || return 1
    assert_eq "$(web_search_subject "busca calupoh")" "busca calupoh" "a message with a subject is left alone"
}
run_test "web router: lookups, follow-ups and a bare web demand force SEARCH" test_router_lookup_and_bare_demand

test_web_answer_is_unknown() {
    local a
    for a in "N/A" "**N/A**" "No tengo información en mi base de datos sobre eso. ¿Podrías darme más contexto?" \
             "Como soy una inteligencia artificial, no tengo la capacidad de navegar por la web" "I don't have information about that." ""; do
        web_answer_is_unknown "$a" || { echo "should count as no answer: [$a]" >&2; return 1; }
    done
    for a in "El Calupoh es una raza de perro conocida como el perro lobo mexicano." "Claro, aquí va un haiku sobre el mar"; do
        web_answer_is_unknown "$a" && { echo "is a real answer: [$a]" >&2; return 1; }
    done
    return 0
}
run_test "web_answer_is_unknown spots a non-answer (N/A, no tengo información)" test_web_answer_is_unknown

test_router_parses_and_takes_agent_arg() {
    # Plumbing (semantics are the model's job, tested live): the router accepts
    # the agent-mode 2nd arg (#33) and parses the model's reply either way.
    ollama_chat_oneshot() { echo "DIRECT"; }
    local r; r=$(web_query_needs_search "organiza mi carpeta" "ON")
    assert_eq "$r" "DIRECT" "explicit DIRECT reply honoured, agent arg accepted" || return 1
    ollama_chat_oneshot() { echo "SEARCH please"; }
    r=$(web_query_needs_search "precio de apple hoy" "OFF")
    assert_eq "$r" "SEARCH" "anything not-DIRECT -> SEARCH"
}
run_test "web_query_needs_search parses reply and takes the agent arg (#33)" test_router_parses_and_takes_agent_arg

test_router_prompt_routes_known_download_direct() {
    # A download whose URL is known/derivable is a fetch action (curl), not
    # research. The router prompt must say so, so "download the ISO into
    # Downloads" isn't shoved through the RAG search pipeline (which decomposes
    # it into queries and returns nothing useful). We assert the instruction is
    # present in the prompt; the model's actual call is its job, tested live.
    local pf; pf=$(mktemp)
    ollama_chat_oneshot() { printf '%s' "$2" > "$pf"; echo "DIRECT"; }
    web_query_needs_search "descarga la ISO de ubuntu server 26.04 en Downloads" "ON" >/dev/null
    grep -qi 'known release or ISO' "$pf" \
        && grep -qi 'DIRECT (known artifact' "$pf" \
        || { echo "router prompt should route a known-URL download to DIRECT" >&2; rm -f "$pf"; return 1; }
    rm -f "$pf"
}
run_test "web_query_needs_search routes a known-URL download to DIRECT" test_router_prompt_routes_known_download_direct

# --- ollama_running probe ---
test_ollama_running_returns_boolean() {
    if ollama_running; then
        : # truthy is valid
    else
        : # falsy is valid
    fi
    # The point: it must not error out, just return a status.
}
run_test "ollama_running returns 0 or 1, never errors" test_ollama_running_returns_boolean

# --- chati pure helpers (sourced via eval after the lib is loaded) ---
# We extract specific functions from chati instead of sourcing the whole
# file (which would trigger the REPL).
eval "$(awk '/^normalize_for_decomp\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^extract_subject\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^agent_capability_prompt\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^extract_exec_cmd\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^agent_reply_stalls\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^agent_confirmed\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^agent_cmd_is_safe\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^macro_fola\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^ocr_is_ocrable\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^ocr_vision_bin\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^ocr_collect_files\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^detect_ocrable_in_msg\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^msg_wants_ocr\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
eval "$(awk '/^detect_ocrable_in_history\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"

# --- ocr_collect_files (file / directory / glob) ---
test_ocr_collect_single_file() {
    local img="$SANDBOX/scan.png"; : > "$img"
    local r; r=$(ocr_collect_files "$img")
    assert_eq "$r" "$img" "single file passthrough"
}
run_test "ocr_collect_files accepts a single file" test_ocr_collect_single_file

test_ocr_collect_directory() {
    # A folder with mixed contents → only the image/PDF files, sorted.
    local d="$SANDBOX/ocrdir"; mkdir -p "$d"
    : > "$d/a.jpg"; : > "$d/b.pdf"; : > "$d/notes.txt"; : > "$d/c.png"
    local r; r=$(ocr_collect_files "$d")
    local expected="$d/a.jpg
$d/b.pdf
$d/c.png"
    assert_eq "$r" "$expected" "directory → image/pdf files only (txt excluded)"
}
run_test "ocr_collect_files gathers OCR-able files from a directory" test_ocr_collect_directory

test_ocr_collect_empty_dir() {
    local d="$SANDBOX/emptydir"; mkdir -p "$d"; : > "$d/readme.txt"
    local r; r=$(ocr_collect_files "$d")
    assert_eq "$r" "" "no images/pdf → empty"
}
run_test "ocr_collect_files returns nothing for a dir with no images" test_ocr_collect_empty_dir

test_ocr_collect_glob() {
    local d="$SANDBOX/globdir"; mkdir -p "$d"
    : > "$d/one.jpg"; : > "$d/two.jpg"; : > "$d/skip.txt"
    local n; n=$(ocr_collect_files "$d/*.jpg" | wc -l | tr -d ' ')
    assert_eq "$n" "2" "glob expands to the two jpgs"
}
run_test "ocr_collect_files expands a glob" test_ocr_collect_glob

test_ocr_collect_missing() {
    local r; r=$(ocr_collect_files "$SANDBOX/does-not-exist.png")
    assert_eq "$r" "" "missing path → empty"
}
run_test "ocr_collect_files returns nothing for a missing path" test_ocr_collect_missing

# --- detect_ocrable_in_msg (auto-OCR path detection, #21) ---
test_detect_ocr_existing_pdf() {
    local f="$SANDBOX/factura.pdf"; : > "$f"
    local r; r=$(detect_ocrable_in_msg "resume $f por favor")
    assert_eq "$r" "$f" "existing pdf in a sentence is detected"
}
run_test "detect_ocrable_in_msg finds an existing PDF path" test_detect_ocr_existing_pdf

test_detect_ocr_trailing_punct() {
    local f="$SANDBOX/foto.png"; : > "$f"
    local r; r=$(detect_ocrable_in_msg "mira esto: $f.")
    assert_eq "$r" "$f" "trailing period is trimmed"
}
run_test "detect_ocrable_in_msg trims trailing punctuation" test_detect_ocr_trailing_punct

test_detect_ocr_escaped_space() {
    local d="$SANDBOX/My Scans"; mkdir -p "$d"; : > "$d/recibo.jpg"
    # As Terminal drag-and-drop / tab-completion quote it:
    local r; r=$(detect_ocrable_in_msg "lee $SANDBOX/My\\ Scans/recibo.jpg")
    assert_eq "$r" "$d/recibo.jpg" "backslash-escaped space stays one token"
}
run_test "detect_ocrable_in_msg handles escaped-space paths" test_detect_ocr_escaped_space

test_detect_ocr_bare_mention() {
    # A mention of ".pdf" with no such file must NOT trigger.
    local r; r=$(detect_ocrable_in_msg "quiero exportar un informe a .pdf mañana")
    assert_eq "$r" "" "bare extension mention → nothing"
}
run_test "detect_ocrable_in_msg ignores bare extension mentions" test_detect_ocr_bare_mention

test_detect_ocr_non_ocrable() {
    local f="$SANDBOX/notas.txt"; : > "$f"
    local r; r=$(detect_ocrable_in_msg "lee $f")
    assert_eq "$r" "" "existing .txt is not OCR-able → nothing"
}
run_test "detect_ocrable_in_msg skips non-image/PDF files" test_detect_ocr_non_ocrable

test_detect_ocr_folder() {
    # Naming a folder yields its image/PDF files (not the .txt).
    local d="$SANDBOX/facturas"; mkdir -p "$d"
    : > "$d/a.pdf"; : > "$d/b.png"; : > "$d/notas.txt"
    local r; r=$(detect_ocrable_in_msg "lee los pdfs de $d" | sort | tr '\n' ',')
    assert_eq "$r" "$d/a.pdf,$d/b.png," "folder → its image/PDF files"
}
run_test "detect_ocrable_in_msg expands a named folder" test_detect_ocr_folder

test_detect_ocr_no_folders_flag() {
    # With the no_folders flag, a named folder is NOT expanded — only files
    # named explicitly count. Powers the auto-OCR "named but not OCR'd" hint,
    # which must not fire just because a mentioned folder happens to hold images.
    local d="$SANDBOX/codigo"; mkdir -p "$d"
    : > "$d/diagrama.pdf"; : > "$d/captura.png"; : > "$d/main.py"
    local r; r=$(detect_ocrable_in_msg "revisa el codigo en $d" no_folders)
    assert_eq "$r" "" "folder not expanded when no_folders set"
    # An explicitly named file still counts with the flag.
    local f="$SANDBOX/recibo.pdf"; : > "$f"
    r=$(detect_ocrable_in_msg "mira $f" no_folders)
    assert_eq "$r" "$f" "explicit file still detected with no_folders"
}
run_test "detect_ocrable_in_msg honors the no_folders flag" test_detect_ocr_no_folders_flag

test_msg_wants_ocr_intent() {
    msg_wants_ocr "Para leer los pdfs tiene que usar el docr, si puedes?" \
        || { echo "should detect read-a-pdf intent" >&2; return 1; }
    msg_wants_ocr "can you read the invoice pdf" \
        || { echo "should detect english intent" >&2; return 1; }
}
run_test "msg_wants_ocr detects a read-document request" test_msg_wants_ocr_intent

test_msg_wants_ocr_no_false_positive() {
    # Casual mention of a pdf, or an unrelated 'read', must NOT trip the hint.
    if msg_wants_ocr "el pdf estaba genial, gracias"; then
        echo "casual pdf mention should not trigger" >&2; return 1
    fi
    if msg_wants_ocr "read me a poem about the sea"; then
        echo "unrelated read should not trigger" >&2; return 1
    fi
}
run_test "msg_wants_ocr does not fire on casual mentions" test_msg_wants_ocr_no_false_positive

test_detect_ocr_history_reuses_earlier_path() {
    # A folder named a few turns ago is reused even when the latest turns don't
    # mention it — so "read the pdfs" needn't repeat the path.
    local d="$SANDBOX/hist-facturas"; mkdir -p "$d"; : > "$d/a.pdf"; : > "$d/b.png"
    local mf="$SANDBOX/hist-messages.jsonl"
    jq -nc --arg d "$d" '{role:"user",content:("organiza mi carpeta " + $d)}'  >  "$mf"
    jq -nc '{role:"assistant",content:"listo"}'                                  >> "$mf"
    jq -nc '{role:"user",content:"gracias"}'                                     >> "$mf"
    local r; r=$(MESSAGES_FILE="$mf" detect_ocrable_in_history | sort | tr '\n' ',')
    assert_eq "$r" "$d/a.pdf,$d/b.png," "reuses the folder named earlier"
}
run_test "detect_ocrable_in_history reuses an earlier-mentioned path" test_detect_ocr_history_reuses_earlier_path

test_detect_ocr_history_empty_when_none() {
    local mf="$SANDBOX/hist-none.jsonl"
    jq -nc '{role:"user",content:"hola que tal"}' > "$mf"
    local r; r=$(MESSAGES_FILE="$mf" detect_ocrable_in_history)
    assert_eq "$r" "" "no path in history → nothing"
}
run_test "detect_ocrable_in_history returns nothing when no path was mentioned" test_detect_ocr_history_empty_when_none

# --- log_finetune_record (fine-tuning JSONL log, #12) ---
test_finetune_log_writes_record() {
    echo "sess-ft" > "$PREVIOUS_FILE"
    CHATI_FINETUNE_LOG=1 log_finetune_record "do X" "do X + context" "did X"
    local f="$CHATI_DATA_HOME/finetune/sess-ft.jsonl"
    assert_file_exists "$f" || return 1
    local r; r=$(jq -r '.instruction + "|" + .context_sent + "|" + .response' "$f")
    assert_eq "$r" "do X|do X + context|did X" "record fields captured"
}
run_test "log_finetune_record writes a JSONL turn record" test_finetune_log_writes_record

test_finetune_log_disabled() {
    echo "sess-off" > "$PREVIOUS_FILE"
    CHATI_FINETUNE_LOG=0 log_finetune_record "x" "y" "z"
    assert_file_absent "$CHATI_DATA_HOME/finetune/sess-off.jsonl"
}
run_test "log_finetune_record honours CHATI_FINETUNE_LOG=0" test_finetune_log_disabled

# --- OCR engine selection (Apple Vision integration) ---
test_ocr_is_ocrable_new_formats() {
    local d="$SANDBOX/fmt"; mkdir -p "$d"
    local e
    for e in webp avif heif heic png pdf; do
        : > "$d/f.$e"
        ocr_is_ocrable "$d/f.$e" || { echo ".$e should be OCR-able" >&2; return 1; }
    done
    : > "$d/f.txt"
    if ocr_is_ocrable "$d/f.txt"; then echo ".txt should NOT be OCR-able" >&2; return 1; fi
    return 0
}
run_test "ocr_is_ocrable accepts webp/avif/heif and rejects txt" test_ocr_is_ocrable_new_formats

test_ocr_vision_bin_detection() {
    # A compiled, executable docr/ocrvision is returned on macOS; empty elsewhere.
    local d="$SANDBOX/docrbin"; mkdir -p "$d"
    printf '#!/bin/bash\n' > "$d/ocrvision"; chmod +x "$d/ocrvision"
    local r; r=$(DOCR_DIR="$d" ocr_vision_bin)
    if [[ "$(uname -s)" == "Darwin" ]]; then
        assert_eq "$r" "$d/ocrvision" "returns the compiled Vision helper on macOS"
    else
        assert_eq "$r" "" "no Vision helper off macOS"
    fi
}
run_test "ocr_vision_bin finds the compiled helper (macOS)" test_ocr_vision_bin_detection

test_normalize_for_decomp_arrow() {
    local r; r=$(normalize_for_decomp "3M <--> US88579Y1010")
    assert_eq "$r" "3M US88579Y1010" "arrow merge"
}
run_test "normalize_for_decomp merges 'Name <--> ID'" test_normalize_for_decomp_arrow

test_normalize_for_decomp_passthrough() {
    local r; r=$(normalize_for_decomp "plain question")
    assert_eq "$r" "plain question" "free-form passthrough"
}
run_test "normalize_for_decomp passes free-form text through" test_normalize_for_decomp_passthrough

test_extract_subject_arrow() {
    local r; r=$(extract_subject "Apple Inc <--> US0378331005")
    assert_eq "$r" "Apple Inc" "subject left of arrow"
}
run_test "extract_subject grabs the left side of '<-->'" test_extract_subject_arrow

test_extract_subject_no_arrow() {
    local r; r=$(extract_subject "just a question")
    assert_eq "$r" "" "no arrow → empty"
}
run_test "extract_subject returns empty on free-form text" test_extract_subject_no_arrow

test_agent_prompt_shape() {
    local r; r=$(agent_capability_prompt)
    assert_match "$r" "RUNTIME HARNESS OVERRIDE" "header line present" \
        && assert_match "$r" "\\[EXEC:" "EXEC tool format present" \
        && assert_match "$r" "find ~ -maxdepth" "few-shot example present"
}
run_test "agent_capability_prompt contains the required sections" test_agent_prompt_shape

test_agent_prompt_plans_multipart() {
    # The task-decomposition rule (ported from chati-gh #27): multi-part work
    # gets a numbered plan first, then one step at a time.
    local r; r=$(agent_capability_prompt)
    assert_match "$r" "PLAN multi-part work first" "planning rule present" \
        && assert_match "$r" "numbered PLAN" "asks for a numbered plan" \
        && assert_match "$r" "not \"done\" until step 5" "plan-completion example present"
}
run_test "agent_capability_prompt tells the agent to plan multi-part tasks" test_agent_prompt_plans_multipart

test_agent_prompt_matches_autoaccept() {
    # Under /sY nothing asks "Execute? (y/N)". Telling the model that every
    # command is confirmed made it send the user off to press a key that never
    # shows up, so the supervision line has to follow the real state.
    local plain auto
    plain=$(agent_capability_prompt); auto=$(agent_capability_prompt auto)
    assert_match "$plain" "supervised by an 'Execute\\? \\(y/N\\)' confirmation prompt" "/s: says every command is confirmed" \
        && [[ "$plain" != *"AUTO-ACCEPT"* ]] \
        && assert_match "$auto" "AUTO-ACCEPT \\(/sY\\)" "/sY: says auto-accept is on" \
        && assert_match "$auto" "runs at once, nobody is asked" "/sY: says nothing is asked" \
        && [[ "$auto" != *"supervised by an 'Execute"* ]] || { echo "/s and /sY wording must not mix" >&2; return 1; }
    # The send path has to pass the state in.
    local body; body=$(awk '/^send_and_capture\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    assert_match "$body" 'AGENT_AUTOACCEPT" == "ON" \]\] && _acp_mode="auto"' "send path reads /sY" \
        && assert_match "$body" 'agent_capability_prompt "\$_acp_mode"' "send path passes it to the prompt"
}
run_test "Shell prompt tells the model the truth about /sY" test_agent_prompt_matches_autoaccept

test_agent_prompt_reads_instead_of_explaining() {
    local r; r=$(agent_capability_prompt)
    assert_match "$r" "YOU HAVE THE ACCESS, HERE, NOW" "rule present" \
        && assert_match "$r" "is NOT the files" "a listing is not the content" \
        && assert_match "$r" "NEVER say that another assistant, a new session" "no handing the job to someone else" \
        && assert_match "$r" "did you actually read those files\\?" "worked example present"
}
run_test "Shell prompt: read the files, do not explain the tool" test_agent_prompt_reads_instead_of_explaining

test_agent_reply_stalls() {
    # Real replies that left the user without help (model with Shell mode on).
    agent_reply_stalls "La nueva Claude SÍ podrá leer porque tiene acceso a la terminal mediante el comando \`[EXEC:]\`." \
        || { echo "explaining [EXEC:] in prose must count as a stall" >&2; return 1; }
    agent_reply_stalls "Tú verás una ventana que pregunta **\"Execute? (y/N)\"** y tienes que presionar y." \
        || { echo "describing the Execute? prompt must count as a stall" >&2; return 1; }
    agent_reply_stalls "Lo siento, no puedo acceder a tus archivos desde aquí." \
        || { echo "a Spanish no-access claim must count as a stall" >&2; return 1; }
    agent_reply_stalls "I cannot access your filesystem." \
        || { echo "an English no-access claim must count as a stall" >&2; return 1; }
    # Ordinary chat must not be pushed into running something.
    ! agent_reply_stalls "¡Hola! ¿En qué te ayudo?" \
        || { echo "a greeting is not a stall" >&2; return 1; }
    ! agent_reply_stalls "¿Cuál carpeta quieres que revise, Documentos o Descargas?" \
        || { echo "a clarifying question is not a stall" >&2; return 1; }
    ! agent_reply_stalls "No puedo recomendarte una acción, no soy asesor financiero." \
        || { echo "an unrelated 'no puedo' is not a stall" >&2; return 1; }
}
run_test "agent_reply_stalls spots talk about commands, not chat" test_agent_reply_stalls

test_agent_loop_nudges_once() {
    local loop; loop=$(awk '/_agent_nudged=0/,/^    done$/' "$PROJECT_DIR/chati")
    assert_match "$loop" '"\$_agent_nudged" == 0' "only when not nudged yet" \
        && assert_match "$loop" 'agent_reply_stalls "\$LAST_RESPONSE"' "uses the detector" \
        && assert_match "$loop" '_agent_nudged=1' "marks the nudge as used" \
        && assert_match "$loop" 'CHATI_AGENT_NUDGE:-1' "can be turned off" \
        && assert_match "$loop" '\[HARNESS\]: Your last reply explained' "sends the harness note"
}
run_test "Shell loop nudges a stalling model once per message" test_agent_loop_nudges_once

# --- #17: agent prompt is synced in send_and_capture, not just the main loop ---
# ola injects OLA_EXTRA_SYSTEM as a role:system message; it must reflect /a for
# every send path (/file, /url, /ocr, /batch), so the sync lives in the one
# choke point, not only in the interactive loop.
test_agent_prompt_synced_in_send_and_capture() {
    local body
    body=$(awk '/^send_and_capture\(\) \{/,/^}$/' "$PROJECT_DIR/chati")
    assert_match "$body" "OLA_EXTRA_SYSTEM" \
        "send_and_capture syncs OLA_EXTRA_SYSTEM for every caller" \
        && assert_match "$body" "agent_capability_prompt" \
        "send_and_capture computes the agent prompt from AGENT_MODE"
}
run_test "agent prompt sync lives in send_and_capture (#17)" test_agent_prompt_synced_in_send_and_capture

# --- A failed model call must end the agent turn, not replay the last [EXEC:] ---
# send_and_capture keeps LAST_RESPONSE at the previous reply when ola fails, so
# the main loop has to check its return code BEFORE extract_exec_cmd; otherwise
# /sY re-runs the previous command up to the step cap.
test_agent_loop_stops_on_failed_send() {
    local loop
    loop=$(awk '/^[[:space:]]*send_and_capture "\$msg"/,/extract_exec_cmd "\$LAST_RESPONSE"/' "$PROJECT_DIR/chati")
    assert_match "$loop" 'send_and_capture "\$msg"; _send_rc=\$\?' \
        "main loop captures send_and_capture's return code" \
        && assert_match "$loop" '_send_rc != 0' \
        "main loop bails out on a failed model call before parsing [EXEC:]"
}
run_test "agent loop stops when the model call fails (no stale [EXEC:] replay)" test_agent_loop_stops_on_failed_send

# #112: cancelling a request must take the user turn back out of the buffer.
# Real ola, stubbed nc/ollama/curl (the chat request just hangs), then a TERM —
# same trap as Ctrl-C; a background job cannot be sent INT from a script.
test_ola_rolls_back_user_turn_on_cancel() {
    local t pid rc; t="$(mktemp -d)"; mkdir -p "$t/bin" "$t/data"
    printf '#!/bin/bash\nexit 0\n' > "$t/bin/nc"
    printf '#!/bin/bash\necho "NAME ID SIZE"; echo "stub:1b x 1"\n' > "$t/bin/ollama"
    printf '#!/bin/bash\ncase "$*" in *"/api/chat"*) sleep 6 ;; *) echo "{}" ;; esac\n' > "$t/bin/curl"
    chmod +x "$t/bin/nc" "$t/bin/ollama" "$t/bin/curl"
    printf '{"role":"user","content":"earlier"}\n{"role":"assistant","content":"ok"}\n' > "$t/buf.jsonl"
    PATH="$t/bin:$PATH" CHATI_DATA_HOME="$t/data" MESSAGES_FILE="$t/buf.jsonl" \
        LAST_RESPONSE_FILE="$t/last.txt" OLLAMA_API="http://127.0.0.1:9" \
        "$PROJECT_DIR/ola_chat/ola" "cancel me" >/dev/null 2>&1 &
    pid=$!
    # Wait until the user turn is in the buffer (the request is in flight).
    local i=0; while ! grep -q 'cancel me' "$t/buf.jsonl" 2>/dev/null && (( i < 50 )); do sleep 0.1; i=$((i+1)); done
    grep -q 'cancel me' "$t/buf.jsonl" || { kill "$pid" 2>/dev/null; rm -rf "$t"; echo "user turn never reached the buffer" >&2; return 1; }
    kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rc=$?
    local lines last; lines=$(wc -l < "$t/buf.jsonl" | tr -d ' '); last=$(tail -n 1 "$t/buf.jsonl")
    rm -rf "$t"
    assert_eq "$rc" "130" "cancelled ola exits 130" \
        && assert_eq "$lines" "2" "buffer is back to the turns before the request" \
        && assert_match "$last" '"assistant"' "the cancelled user turn is gone"
}
run_test "ola rolls the user turn back when the request is cancelled (#112)" test_ola_rolls_back_user_turn_on_cancel

# The cancel trap must be armed before the user turn is appended; armed after
# it, a signal in between killed ola (exit 143) with the turn left in the buffer.
test_ola_cancel_trap_armed_before_append() {
    local f="$PROJECT_DIR/ola_chat/ola" trap_ln app_ln
    trap_ln=$(grep -n "^trap 'rollback_user_turn; exit 130' INT TERM" "$f" | head -n 1 | cut -d: -f1)
    app_ln=$(grep -n "'{role:\"user\",content:\$c}' >> \"\$MESSAGES_FILE\"" "$f" | head -n 1 | cut -d: -f1)
    [[ -n "$trap_ln" && -n "$app_ln" ]] || { echo "trap or append line not found" >&2; return 1; }
    (( trap_ln < app_ln )) || { echo "trap (line $trap_ln) is armed after the append (line $app_ln)" >&2; return 1; }
}
run_test "ola arms the cancel trap before appending the user turn" test_ola_cancel_trap_armed_before_append

# #117: an explicit Ollama error must not get the "cold-loading" hint.
test_ola_explicit_error_has_no_cold_load_hint() {
    local t out; t="$(mktemp -d)"; mkdir -p "$t/bin" "$t/data"
    printf '#!/bin/bash\nexit 0\n' > "$t/bin/nc"
    printf '#!/bin/bash\necho "NAME ID SIZE"; echo "stub:1b x 1"\n' > "$t/bin/ollama"
    printf '%s\n' '#!/bin/bash' 'case "$*" in *"/api/chat"*) echo "{\"error\":\"unable to load model: blob mismatch\"}" ;; *) echo "{}" ;; esac' > "$t/bin/curl"
    chmod +x "$t/bin/nc" "$t/bin/ollama" "$t/bin/curl"
    : > "$t/buf.jsonl"
    out=$(PATH="$t/bin:$PATH" CHATI_DATA_HOME="$t/data" MESSAGES_FILE="$t/buf.jsonl" \
        LAST_RESPONSE_FILE="$t/last.txt" OLLAMA_API="http://127.0.0.1:9" \
        "$PROJECT_DIR/ola_chat/ola" "hi" 2>&1)
    local left; left=$(wc -l < "$t/buf.jsonl" | tr -d ' ')
    rm -rf "$t"
    assert_match "$out" "Ollama error: unable to load model: blob mismatch" "Ollama's own message is shown" || return 1
    assert_eq "$left" "0" "the user turn is rolled back" || return 1
    if [[ "$out" == *cold-loading* ]]; then echo "still prints the cold-loading hint" >&2; return 1; fi
}
run_test "ola shows an explicit Ollama error without the cold-loading hint (#117)" test_ola_explicit_error_has_no_cold_load_hint

eval "$(awk '/^ocr_pick_output\(\) \{/,/^}$/' "$PROJECT_DIR/chati")"
test_ocr_pick_output_exact_base() {
    local t r; t="$(mktemp -d)"; mkdir -p "$t/OCR_OUTPUTS"; : > "$t/ref"; sleep 1
    echo two > "$t/OCR_OUTPUTS/ocr_factura2.txt"; echo one > "$t/OCR_OUTPUTS/ocr_factura.txt"
    r=$(cat "$(ocr_pick_output "$t/OCR_OUTPUTS" factura "$t/ref")")
    assert_eq "$r" "one" "factura gets its own text, not factura2's" || { rm -rf "$t"; return 1; }
    rm -f "$t/OCR_OUTPUTS/ocr_factura.txt"; echo paged > "$t/OCR_OUTPUTS/ocr_factura_combined.txt"
    r=$(cat "$(ocr_pick_output "$t/OCR_OUTPUTS" factura "$t/ref")")
    rm -rf "$t"
    assert_eq "$r" "paged" "falls back to ocr_<base>_*, never ocr_<base>2"
}
run_test "OCR fallback does not pick another file's output (#117)" test_ocr_pick_output_exact_base

# #118: the one-shot call must not put the prompt on any command line, and a
# prompt larger than ARG_MAX must still go through.
test_oneshot_prompt_not_in_argv() {
    local t out; t="$(mktemp -d)"; mkdir -p "$t/bin"
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" > "'"$t"'/argv"; cat > "'"$t"'/body"; echo "{\"message\":{\"content\":\"pong\"}}"' > "$t/bin/curl"
    chmod +x "$t/bin/curl"
    local big; big=$(head -c 400000 /dev/zero | tr '\0' 'x')
    out=$(PATH="$t/bin:$PATH" bash -c 'source "$1/lib_chat.sh" >/dev/null 2>&1; ollama_chat_oneshot stub:1b "SECRET-MARK $2"' _ "$PROJECT_DIR" "$big" 2>&1)
    local in_argv=no in_body=no size
    grep -q 'SECRET-MARK' "$t/argv" 2>/dev/null && in_argv=yes
    grep -q 'SECRET-MARK' "$t/body" 2>/dev/null && in_body=yes
    size=$(wc -c < "$t/body" 2>/dev/null | tr -d ' ')
    rm -rf "$t"
    assert_eq "$out" "pong" "reply comes back" && assert_eq "$in_argv" "no" "prompt is not a curl argument" \
        && assert_eq "$in_body" "yes" "prompt is in the request body" \
        && { (( size > 400000 )) || { echo "body truncated: $size bytes" >&2; return 1; }; }
}
run_test "ollama_chat_oneshot sends the prompt via stdin, not argv (#118)" test_oneshot_prompt_not_in_argv

test_upgrade_ignores_untracked_files() {
    grep -q 'status --porcelain --untracked-files=no' "$PROJECT_DIR/chati" \
        || { echo "--upgrade would be blocked by untracked files" >&2; return 1; }
}
run_test "--upgrade is not blocked by untracked files (#118)" test_upgrade_ignores_untracked_files

# --- ola_stream_thinking (reasoning channel render for /think) ---
test_ola_stream_thinking_shows_reasoning() {
    local out
    out=$(printf '%s\n' \
        '{"message":{"thinking":"paso uno "}}' \
        '{"message":{"thinking":"paso dos"}}' \
        '{"message":{"content":"la respuesta"}}' | ola_stream_thinking)
    assert_match "$out" "💭" "prints the thinking header" \
        && assert_match "$out" "paso uno paso dos" "streams the thinking tokens in order" \
        && { ! printf '%s' "$out" | grep -q "la respuesta"; }   # content stays out of this channel
}
run_test "ola_stream_thinking renders reasoning, excludes the answer" test_ola_stream_thinking_shows_reasoning

test_ola_stream_thinking_silent_without_reasoning() {
    local out; out=$(printf '%s\n' '{"message":{"content":"hola"}}' | ola_stream_thinking)
    assert_eq "$out" "" "no thinking field -> no header, no output"
}
run_test "ola_stream_thinking is silent when there is no reasoning" test_ola_stream_thinking_silent_without_reasoning

# --- model_can_think capability parse (via Ollama /api/show JSON) ---
test_json_has_thinking() {
    printf '%s' '{"capabilities":["tools","thinking","completion"]}' | _json_has_thinking || return 1
    printf '%s' '{"capabilities":["completion","tools"]}' | _json_has_thinking && return 1
    printf '%s' '{}' | _json_has_thinking && return 1        # no capabilities key -> false
    printf '%s' 'not json' | _json_has_thinking && return 1  # garbage -> false, never crashes
    return 0
}
run_test "_json_has_thinking detects the thinking capability from /api/show JSON" test_json_has_thinking

# --- ola always sends the think flag (#86) ---
# A reasoning model (gemma4:26b) thinks by DEFAULT and splits its output into a
# thinking channel + content. ola reads only content, so if "think" is omitted
# the model can spend its whole num_predict budget thinking and return EMPTY
# content → chati's "Empty response" error. ola must send think explicitly:
# false when THINK is OFF (so the answer lands in content), true for /think.
test_ola_payload_always_sends_think() {
    local ola="$PROJECT_DIR/ola_chat/ola" prog
    # Extract ola's real payload jq program (between the argjson-think quote and
    # the redirect) so this stays faithful if the program is edited.
    prog=$(awk '/--argjson think /{grab=1} grab{print} /> "\$PAYLOAD_FILE"/{exit}' "$ola" \
           | sed -E '1 s/.*--argjson think "\$OLA_THINK_BOOL" .//' \
           | sed -E 's/. > "\$PAYLOAD_FILE".*//')
    [[ -n "$prog" ]] || { echo "could not extract ola payload jq program" >&2; return 1; }
    local off on
    off=$(printf '%s\n' '{"role":"user","content":"hi"}' \
          | jq -R -s --arg model m --arg prompt "" --arg summary "" --arg extra "" --argjson think false "$prog" | jq -c '.think')
    on=$(printf '%s\n' '{"role":"user","content":"hi"}' \
          | jq -R -s --arg model m --arg prompt "" --arg summary "" --arg extra "" --argjson think true "$prog" | jq -c '.think')
    assert_eq "$off" "false" "think:false sent when Thinking is OFF" \
        && assert_eq "$on" "true" "think:true sent for /think"
}
run_test "ola sends think:false when OFF so reasoning models don't return empty (#86)" test_ola_payload_always_sends_think

# --- chati-common.sh: subcommand dispatch + config helpers (Fase 1) ---
# shellcheck source=/dev/null
source "$PROJECT_DIR/chati-common.sh"

test_resolve_subcommand() {
    local d; d=$(mktemp -d); mkdir -p "$d/libexec"
    printf '#!/bin/bash\necho hi\n' > "$d/libexec/chati-ping"; chmod +x "$d/libexec/chati-ping"
    printf '#!/bin/bash\n' > "$d/libexec/chati-noexec"   # not executable
    # A reserved command (handled inline by the REPL case) must NOT resolve even
    # if a libexec/chati-<word> exists — otherwise it would silently steal it.
    printf '#!/bin/bash\n' > "$d/libexec/chati-search"; chmod +x "$d/libexec/chati-search"
    local save="$CHATI_DIR"; CHATI_DIR="$d"
    local ok bare none noexec empty resv
    ok=$(chati_resolve_subcommand --ping)          # --command resolves
    bare=$(chati_resolve_subcommand ping)          # a bare word is a parameter, never a command
    none=$(chati_resolve_subcommand --nope)        # missing
    noexec=$(chati_resolve_subcommand --noexec)    # present but not +x
    empty=$(chati_resolve_subcommand "")           # empty name
    resv=$(CHATI_RESERVED_WORDS="search" chati_resolve_subcommand --search)  # reserved
    CHATI_DIR="$save"; rm -rf "$d"
    assert_eq "$ok" "$d/libexec/chati-ping" "a --command resolves to its libexec script" \
        && assert_eq "$bare" "" "a bare word never resolves (reserved for a parameter)" \
        && assert_eq "$none" "" "a missing command does not resolve" \
        && assert_eq "$noexec" "" "a non-executable file does not resolve" \
        && assert_eq "$empty" "" "empty name does not resolve" \
        && assert_eq "$resv" "" "a reserved command does not resolve to libexec"
}
run_test "chati_resolve_subcommand: dashed-command dispatch rule" test_resolve_subcommand

test_no_inline_command_collides_with_libexec() {
    # Every --command the REPL handles inline in its TOP-LEVEL dispatch case
    # (`case "${1:-}" in` ... bottom `esac`) must be reserved (by its bare name,
    # no dashes), so the dispatcher — which runs first — never silently shadows
    # it with a libexec/chati-<name>. Scope to that block only: top-level arms are
    # indented 4 spaces; nested/helper case blocks elsewhere are ignored.
    # shellcheck source=/dev/null
    source "$PROJECT_DIR/chati-common.sh"
    local word hit=""
    while IFS= read -r word; do
        [[ -n "$word" ]] || continue
        if [[ -x "$PROJECT_DIR/libexec/chati-$word" ]]; then
            case " $CHATI_RESERVED_WORDS " in
                *" $word "*) : ;;                     # reserved: fine
                *) hit="$hit $word" ;;                # collision: libexec shadows the case
            esac
        fi
    done < <(
        # Pull the `--name` arms (e.g. `    --upgrade)`), strip the dashes and the
        # trailing |) to get the bare name the reserved-word list must contain.
        awk '/^case "\$\{1:-\}" in/{f=1;next} f&&/^esac/{exit} f' "$PROJECT_DIR/chati" \
            | grep -oE '^    --[a-z][a-z0-9-]*[|)]' \
            | sed -E 's/^ *--//; s/[|)]$//' | sort -u
    )
    assert_eq "$hit" "" "no inline --command is shadowed by a libexec script"
}
run_test "dispatcher: no inline command collides with a libexec script" test_no_inline_command_collides_with_libexec

test_searxng_urls_parse() {
    local out
    out=$(SEARXNG_URLS="http://a:8890/ , https://b/searx" chati_searxng_urls | tr '\n' ',')
    assert_eq "$out" "http://a:8890,https://b/searx," "comma-split, trimmed, trailing slash stripped"
    out=$(SEARXNG_URLS="" SEARXNG_URL="http://only:8890" chati_searxng_urls)
    assert_eq "$out" "http://only:8890" "falls back to single SEARXNG_URL"
}
run_test "chati_searxng_urls parses endpoints (comma/trim/slash)" test_searxng_urls_parse

test_doctor_line_format() {
    # Source the doctor (its guard skips the probes) to get the pure formatter.
    # shellcheck source=/dev/null
    source "$PROJECT_DIR/libexec/chati-doctor"
    local okl faill
    okl=$(_doctor_line ok "Ollama" "up"); faill=$(_doctor_line fail "Ollama" "down")
    assert_match "$okl" "Ollama" "row carries the label" \
        && assert_match "$okl" "✅" "ok row shows the ok icon" \
        && assert_match "$faill" "❌" "fail row shows the fail icon"
}
run_test "chati-doctor _doctor_line formats status rows" test_doctor_line_format

test_doctor_searx_state() {
    # An auth-protected endpoint that answers 401 is UP, not down: the doctor
    # must say "credentials", never "no responde".
    # shellcheck source=/dev/null
    source "$PROJECT_DIR/libexec/chati-doctor"
    assert_eq "$(_doctor_searx_state 200)" "ok"   "200 is serving" \
        && assert_eq "$(_doctor_searx_state 302)" "ok"   "a redirect is serving" \
        && assert_eq "$(_doctor_searx_state 401)" "auth" "401 means credentials, not an outage" \
        && assert_eq "$(_doctor_searx_state 000)" "down" "no answer is down" \
        && assert_eq "$(_doctor_searx_state 502)" "down" "a gateway error is down"
}
run_test "chati-doctor tells a 401 SearXNG apart from a dead one" test_doctor_searx_state

# #113: with Ollama stopped, `ollama list` fails; under `set -euo pipefail` an
# unguarded `cmd && var="$(ollama list | …)"` ends the script silently before the
# confirmation prints. A stub ollama cannot prove this end to end (remove_all
# evals `brew shellenv`, which puts the real ollama first), so pin the guard
# itself: both listings carry `|| true` and target the LOCAL server, so the
# confirmation shows the same models the removal deletes.
test_remove_all_model_listing_is_guarded() {
    local body lines; body=$(awk '/^remove_all\(\) \{/,/^}$/' "$PROJECT_DIR/setup.sh")
    lines=$(printf '%s\n' "$body" | grep -F 'ollama list 2>/dev/null')
    assert_eq "$(printf '%s\n' "$lines" | grep -c .)" "2" "remove_all lists models twice (prompt + removal)" || return 1
    assert_eq "$(printf '%s\n' "$lines" | grep -c '|| true$')" "2" "both listings survive a stopped Ollama" || return 1
    assert_eq "$(printf '%s\n' "$lines" | grep -c 'OLLAMA_HOST=localhost:11434 ollama list')" "2" "both listings target the local server"
}
run_test "setup.sh --remove-all model listing survives a stopped Ollama (#113)" test_remove_all_model_listing_is_guarded

# Smoke: the real script, throwaway HOME, answer "n" -> shows the list and aborts.
test_remove_all_prompts_and_aborts() {
    local h out rc; h="$(mktemp -d)"
    out=$(printf 'n\n' | HOME="$h" bash "$PROJECT_DIR/setup.sh" --remove-all 2>&1); rc=$?
    rm -rf "$h"
    assert_match "$out" "will DELETE the following" "confirmation is shown" \
        && assert_match "$out" "Aborted" "answering n aborts cleanly" \
        && assert_eq "$rc" "1" "abort exit code"
}
run_test "setup.sh --remove-all shows its list and aborts on n" test_remove_all_prompts_and_aborts

# #127: --remove-all must target the data home chati really uses.
test_remove_all_data_home_resolution() {
    local h fn d1 d2 d3 d4; h="$(mktemp -d)"; mkdir -p "$h/repo"
    fn=$(awk '/^chati_data_home\(\) \{/,/^}$/' "$PROJECT_DIR/setup.sh")
    d1=$(env -u CHATI_DATA_HOME -u XDG_DATA_HOME HOME="$h" REPO_ROOT="$h/repo" bash -c "$fn; chati_data_home")
    d2=$(env -u CHATI_DATA_HOME XDG_DATA_HOME="$h/xdg" HOME="$h" REPO_ROOT="$h/repo" bash -c "$fn; chati_data_home")
    d3=$(env CHATI_DATA_HOME="$h/custom" XDG_DATA_HOME="$h/xdg" HOME="$h" REPO_ROOT="$h/repo" bash -c "$fn; chati_data_home")
    printf 'export CHATI_DATA_HOME="%s/fromenv"\n' "$h" > "$h/repo/.env"
    d4=$(env -u CHATI_DATA_HOME -u XDG_DATA_HOME HOME="$h" REPO_ROOT="$h/repo" bash -c "$fn; chati_data_home")
    rm -rf "$h"
    assert_eq "$d1" "$h/.local/share/chati" "default data home" \
        && assert_eq "$d2" "$h/xdg/chati" "XDG_DATA_HOME is honoured" \
        && assert_eq "$d3" "$h/custom" "CHATI_DATA_HOME wins" \
        && assert_eq "$d4" "$h/fromenv" "CHATI_DATA_HOME from .env is honoured"
}
run_test "setup.sh resolves the data home like lib_chat.sh (#127)" test_remove_all_data_home_resolution

test_remove_all_lists_and_guards_data_home() {
    local h out body; h="$(mktemp -d)"
    out=$(printf 'n\n' | env -u CHATI_DATA_HOME HOME="$h" XDG_DATA_HOME="$h/xdg" bash "$PROJECT_DIR/setup.sh" --remove-all 2>&1)
    rm -rf "$h"
    body=$(awk '/^remove_all\(\) \{/,/^}$/' "$PROJECT_DIR/setup.sh")
    assert_match "$out" "User data home:   $h/xdg/chati" "confirmation names the real data home" \
        && assert_match "$body" 'rm -rf "\$data_home"' "removal uses the resolved data home" \
        && assert_match "$body" 'not removing it' "refuses / and the home directory"
}
run_test "setup.sh --remove-all lists and removes the real data home (#127)" test_remove_all_lists_and_guards_data_home

test_remove_all_keeps_foreign_logs() {
    local body; body=$(awk '/^remove_all\(\) \{/,/^}$/' "$PROJECT_DIR/setup.sh")
    if printf '%s' "$body" | grep -qE 'rm -rf[^#]*"\$HOME/logs"'; then
        echo "remove_all still deletes all of ~/logs" >&2; return 1
    fi
    assert_match "$body" 'rmdir "\$HOME/logs"' "~/logs is only removed when left empty"
}
run_test "setup.sh --remove-all only deletes chati's own logs (#113)" test_remove_all_keeps_foreign_logs

test_svc_running_and_stop() {
    # Exercise chati_svc_running / chati_svc_stop against a THROWAWAY process of
    # our own (a sleep with a unique duration as the marker) — never a real
    # service, so the test can't stop Ollama/OpenWebUI/SearXNG.
    local marker=$(( 30000 + (RANDOM % 9000) ))
    sleep "$marker" &
    local pid=$!
    # Give the process a moment to be visible to pgrep.
    local t; for t in 1 2 3 4 5; do chati_svc_running "sleep $marker" && break; sleep 0.1; done
    if ! chati_svc_running "sleep $marker"; then
        kill "$pid" 2>/dev/null; echo "tagged sleep not seen as running" >&2; return 1
    fi
    local out; out=$(chati_svc_stop "sleep $marker" "TestSvc" 5)
    if chati_svc_running "sleep $marker"; then
        kill -9 "$pid" 2>/dev/null; echo "svc_stop left the process alive" >&2; return 1
    fi
    assert_match "$out" "TestSvc stopped" "svc_stop reports the stop" || return 1
    # And a no-op path: nothing matching the pattern.
    out=$(chati_svc_stop "sleep 999888777 nonexistent" "Ghost")
    assert_eq "$out" "Ghost was not running" "svc_stop is a no-op when absent"
}
run_test "chati_svc_running/chati_svc_stop manage a service by proc pattern" test_svc_running_and_stop

# --- extract_exec_cmd ---
test_exec_simple() {
    local r; r=$(extract_exec_cmd "[EXEC: ls -la ~]")
    assert_eq "$r" "ls -la ~" "simple command"
}
run_test "extract_exec_cmd parses a bare EXEC line" test_exec_simple

test_exec_with_prose() {
    local response="I'll list your home directory.
[EXEC: ls -la ~]
Let me know if you want [more detail] afterwards."
    local r; r=$(extract_exec_cmd "$response")
    assert_eq "$r" "ls -la ~" "prose with brackets after the call must not leak in"
}
run_test "extract_exec_cmd ignores brackets on other lines" test_exec_with_prose

test_exec_inner_brackets() {
    local r; r=$(extract_exec_cmd "[EXEC: [[ -f ~/x ]] && echo yes]")
    assert_eq "$r" "[[ -f ~/x ]] && echo yes" "inner [[ ]] preserved"
}
run_test "extract_exec_cmd keeps inner [[ ]] intact" test_exec_inner_brackets

test_exec_none() {
    if extract_exec_cmd "Just a normal answer, no tool call." >/dev/null; then
        echo "expected exit 1 for a response without EXEC" >&2
        return 1
    fi
}
run_test "extract_exec_cmd returns 1 when there is no call" test_exec_none

# --- SECURITY: parser end-anchoring (HIGH #2/#3) ---
test_exec_inner_bracket_not_corrupted() {
    # A legit command whose own text contains ']' must survive intact —
    # the old %]* cut it at the last bracket and ran something different.
    local r; r=$(extract_exec_cmd "[EXEC: test -d ~/d] || mkdir ~/d]")
    assert_eq "$r" "test -d ~/d] || mkdir ~/d" "inner ']' preserved, not truncated"
}
run_test "extract_exec_cmd does not corrupt commands with inner ']'" test_exec_inner_bracket_not_corrupted

test_exec_rejects_unterminated() {
    # A line that doesn't end with the closing bracket isn't a well-formed
    # call — reject it rather than run a half-parsed command.
    if extract_exec_cmd "[EXEC: ls ~ and then some trailing prose" >/dev/null; then
        echo "expected rejection of a line without a closing ']'" >&2
        return 1
    fi
}
run_test "extract_exec_cmd rejects a call with no closing bracket" test_exec_rejects_unterminated

# #115: a carriage return or an escape sequence inside the command would let the
# "Execute?" prompt DISPLAY something other than what runs. Refuse those calls.
test_exec_rejects_control_chars() {
    local cr=$'\r' esc=$'\033' bel=$'\a' tab=$'\t' r
    if extract_exec_cmd "[EXEC: echo real #${cr}ls -la ~/Documents   ]" >/dev/null; then
        echo "accepted a command with an embedded carriage return" >&2; return 1
    fi
    if extract_exec_cmd "[EXEC: echo real ${esc}[2K${esc}[1Gls]" >/dev/null; then
        echo "accepted a command with an ANSI escape" >&2; return 1
    fi
    if extract_exec_cmd "[EXEC: echo a${bel}b]" >/dev/null; then
        echo "accepted a command with a BEL" >&2; return 1
    fi
    # A tab is ordinary whitespace in a command and stays allowed.
    r=$(extract_exec_cmd "[EXEC: printf 'a${tab}b']")
    assert_eq "$r" "printf 'a${tab}b'" "a tab inside the command is kept"
}
run_test "extract_exec_cmd rejects control characters in the command (#115)" test_exec_rejects_control_chars

# --- SECURITY: execution gate deny-by-default (HIGH #1) ---
test_gate_denies_by_default() {
    # The single most important property: anything that isn't an explicit
    # yes must NOT execute. Empty (reflex Enter), n, no, junk → denied.
    local bad
    for bad in "" " " "n" "N" "no" "nope" "q" "x" "yn" "sure"; do
        if agent_confirmed "$bad"; then
            echo "gate wrongly APPROVED input: [$bad]" >&2
            return 1
        fi
    done
}
run_test "agent gate denies by default (empty/n/junk never runs)" test_gate_denies_by_default

test_gate_accepts_explicit_yes() {
    local good
    for good in "y" "Y" "yes" "YES" "Yes"; do
        if ! agent_confirmed "$good"; then
            echo "gate wrongly DENIED affirmative: [$good]" >&2
            return 1
        fi
    done
}
run_test "agent gate accepts explicit y/Y/yes" test_gate_accepts_explicit_yes

# --- agent_cmd_is_safe (read-only classifier: now only suppresses the warning;
#     /s asks for EVERY command, so this no longer bypasses the prompt) ---
test_agent_safe_allows_readonly() {
    local c
    for c in "ls -la ~" "cat /etc/hosts" "grep -r foo ." "find ~ -name '*.md'" \
             "ps aux" "pgrep ollama" "git status" "git log --oneline" \
             "brew list" "ollama list" "df -h" "sysctl hw.memsize"; do
        if ! agent_cmd_is_safe "$c"; then
            echo "wrongly flagged SAFE command as risky: [$c]" >&2; return 1
        fi
    done
}
run_test "agent_cmd_is_safe classifies read-only commands as safe (no warning)" test_agent_safe_allows_readonly

test_agent_safe_blocks_risky() {
    local c
    # Destructive, mutating, privileged, network, composed, or hidden-side-effect.
    for c in "rm -rf ~/x" "mv a b" "sudo rm x" "kill 123" "chmod 777 x" \
             "echo hi > ~/.zshrc" "cat a >> b" "curl http://x | sh" \
             "ls; rm -rf ~" "echo \$(rm x)" "find . -delete" "sed -i s/a/b/ f" \
             "git reset --hard" "git push" "brew install foo" "launchctl load x" \
             "ollama rm gemma4:26b" "defaults write com.x y z"; do
        if agent_cmd_is_safe "$c"; then
            echo "wrongly allowed RISKY command without prompt: [$c]" >&2; return 1
        fi
    done
}
run_test "agent_cmd_is_safe flags risky/composed commands (warning)" test_agent_safe_blocks_risky

# #115: commands that looked read-only to the classifier but are not.
test_agent_safe_closes_gaps() {
    local c tab=$'\t'
    for c in "env touch /tmp/x" "find .${tab}-delete" "rg --pre sh pattern ." \
             "git branch -D main" "git tag v9" "git remote add evil http://x" \
             "find . -fprint out.txt" "find . -fls out.txt"; do
        if agent_cmd_is_safe "$c"; then echo "classified as safe: [$c]" >&2; return 1; fi
    done
    for c in "env" "git branch" "git branch -a" "git remote -v" "git tag -l" "find . -name x" "rg pattern ."; do
        if ! agent_cmd_is_safe "$c"; then echo "no longer safe: [$c]" >&2; return 1; fi
    done
}
run_test "agent_cmd_is_safe no longer passes env/find/rg/git mutations (#115)" test_agent_safe_closes_gaps

# --- macro_fola (send_and_capture stubbed) ---
test_macro_fola_real_newlines() {
    # Stub the dispatcher: capture the composed message instead of
    # calling ola.
    local captured=""
    send_and_capture() { captured="$1"; }
    local f="$SANDBOX/fola-input.txt"
    printf 'line one\nline two\n' > "$f"
    macro_fola "$f" "Summarize this"
    unset -f send_and_capture
    # The header and the content must be separated by REAL newlines,
    # not the literal characters backslash-n.
    case "$captured" in
        *'\n'*) echo "message contains literal backslash-n" >&2; return 1 ;;
    esac
    assert_match "$captured" "Summarize this:" "instruction present" \
        && assert_match "$captured" "line one" "file content present"
}
run_test "macro_fola composes real newlines (no literal \\n)" test_macro_fola_real_newlines

# --- mola CLI subcommands (sandboxed) ---
# Reset the active buffer + previous file for these tests.
: > "$MESSAGES_FILE"; : > "$PREVIOUS_FILE"; : > "$BACK_FILE"
rm -rf "$HISTORY_DIR"; mkdir -p "$HISTORY_DIR"

test_mola_new() {
    "$PROJECT_DIR/ola_chat/mola" new "unit_test_session" >/dev/null
    local active; active=$(cat "$PREVIOUS_FILE")
    assert_match "$active" "^[0-9]{8}_[0-9]{4}_unit_test_session$" "active session name shape"
}
run_test "mola new creates a timestamped session" test_mola_new

test_mola_list_shows_active() {
    local out; out=$("$PROJECT_DIR/ola_chat/mola" list)
    assert_match "$out" "\\[ACTIVE\\]" "active marker"
}
run_test "mola list marks the active session" test_mola_list_shows_active

# The active session's turns live in the terminal buffer until a switch or exit,
# so the list must count the buffer, not the (still empty) history file.
test_mola_list_counts_live_buffer() {
    local t out; t="$(mktemp -d)"
    out=$(env -u CHATI_INSTANCE -u STATE_DIR -u OLA_DIR CHATI_DATA_HOME="$t" HISTORY_DIR="$t/conversation_histories" \
        MESSAGES_FILE="$t/.messages.active.ola.txt" ACTIVE_FILE="$t/.messages.active.ola.txt" \
        PREVIOUS_FILE="$t/.ola_previous.txt" BACK_FILE="$t/.ola_back.txt" bash -c '
        m="$1/ola_chat/mola"
        "$m" new livecount >/dev/null 2>&1
        s=$(cat "$CHATI_DATA_HOME/.ola_previous.txt")
        printf "user: hola\nassistant: que tal\nuser: bien\nassistant: ok\n" > "$CHATI_DATA_HOME/.messages.active.ola.txt"
        [[ -s "$CHATI_DATA_HOME/conversation_histories/$s" ]] && echo "FILE-NOT-EMPTY"
        "$m" list' _ "$PROJECT_DIR" 2>&1)
    rm -rf "$t"
    case "$out" in *FILE-NOT-EMPTY*) echo "setup wrong: history file already has turns" >&2; return 1;; esac
    assert_match "$out" 'livecount[^(]*\(4 msgs\) \[ACTIVE\]' "active session shows its live turns"
}
run_test "mola list counts the active session's live buffer" test_mola_list_counts_live_buffer

test_mola_save_no_active_session() {
    # With an empty PREVIOUS_FILE, save must be a clean no-op — the old
    # code degenerated into `cp file $HISTORY_DIR/` ("is a directory").
    # Save/restore the active-session pointer so later tests still see it.
    local saved_prev; saved_prev=$(cat "$PREVIOUS_FILE" 2>/dev/null)
    : > "$PREVIOUS_FILE"
    local rc=0
    "$PROJECT_DIR/ola_chat/mola" save >/dev/null 2>&1 || rc=1
    printf '%s' "$saved_prev" > "$PREVIOUS_FILE"
    return $rc
}
run_test "mola save is a no-op without an active session" test_mola_save_no_active_session

test_mola_save_then_delete() {
    # Put a fake user turn into the active buffer and save it.
    echo '{"role":"user","content":"hello"}' >> "$MESSAGES_FILE"
    "$PROJECT_DIR/ola_chat/mola" save >/dev/null
    local active; active=$(cat "$PREVIOUS_FILE")
    assert_file_exists "$HISTORY_DIR/$active"

    # Switch away so we can delete the original.
    "$PROJECT_DIR/ola_chat/mola" new "second" >/dev/null
    # `mola delete` requires interactive y/N; pipe "y\n".
    yes | "$PROJECT_DIR/ola_chat/mola" delete "$active" >/dev/null 2>&1
    assert_file_absent "$HISTORY_DIR/$active"
}
run_test "mola save + delete round-trip" test_mola_save_then_delete

test_mola_switch_rejects_traversal() {
    # /switch must not accept a path-traversal name (would read an
    # arbitrary file into the active buffer + poison PREVIOUS_FILE).
    if "$PROJECT_DIR/ola_chat/mola" switch "../../etc/hosts" >/dev/null 2>&1; then
        echo "traversal /switch should have been rejected" >&2; return 1
    fi
}
run_test "mola switch rejects path traversal" test_mola_switch_rejects_traversal

test_mola_delete_rejects_traversal() {
    # /delete must not accept a traversal name (would rm an arbitrary
    # file + companions after the y/N confirm).
    if yes | "$PROJECT_DIR/ola_chat/mola" delete "../../etc/hosts" >/dev/null 2>&1; then
        echo "traversal /delete should have been rejected" >&2; return 1
    fi
}
run_test "mola delete rejects path traversal" test_mola_delete_rejects_traversal

# #111: sessions must not be lost. Each test uses its own throwaway data home
# and two instances ("terminals") A and B.
_mola_as() {   # _mola_as <data home> <instance> <mola args…>
    local home="$1" inst="$2"; shift 2
    env -u MESSAGES_FILE -u ACTIVE_FILE -u HISTORY_DIR -u PREVIOUS_FILE -u BACK_FILE -u STATE_DIR \
        CHATI_DATA_HOME="$home" CHATI_INSTANCE="$inst" "$PROJECT_DIR/ola_chat/mola" "$@"
}
test_mola_same_minute_new_keeps_first() {
    local h; h="$(mktemp -d)"
    _mola_as "$h" A new work >/dev/null
    printf '{"role":"user","content":"keep me"}\n' > "$h/instances/A/.messages.active.ola.txt"
    local first; first=$(cat "$h/instances/A/.ola_previous.txt")
    _mola_as "$h" A new work >/dev/null
    local second; second=$(cat "$h/instances/A/.ola_previous.txt")
    local kept; kept=$(cat "$h/conversation_histories/$first" 2>/dev/null)
    rm -rf "$h"
    assert_eq "$second" "${first}_2" "second same-minute session gets a suffix" \
        && assert_match "$kept" "keep me" "the first session keeps its turns"
}
run_test "mola new twice in one minute does not wipe the first session (#111)" test_mola_same_minute_new_keeps_first

test_mola_autorename_spares_session_live_elsewhere() {
    local h out; h="$(mktemp -d)"
    _mola_as "$h" A new live >/dev/null
    printf '{"role":"user","content":"in flight"}\n' > "$h/instances/A/.messages.active.ola.txt"
    local a_sess; a_sess=$(cat "$h/instances/A/.ola_previous.txt")
    _mola_as "$h" B new other >/dev/null
    out=$(_mola_as "$h" B autorename all 2>&1)
    local still=no; [[ -f "$h/conversation_histories/$a_sess" ]] && still=yes
    rm -rf "$h"
    assert_eq "$still" "yes" "A's live session survives B's cleanup" \
        && assert_match "$out" "in use in another terminal" "the skip is reported"
}
run_test "mola autorename all spares a session live in another terminal (#111)" test_mola_autorename_spares_session_live_elsewhere

test_mola_switch_saves_buffer_when_history_file_is_gone() {
    local h; h="$(mktemp -d)"
    _mola_as "$h" A new target >/dev/null
    local target; target=$(cat "$h/instances/A/.ola_previous.txt")
    _mola_as "$h" A new live >/dev/null
    local live; live=$(cat "$h/instances/A/.ola_previous.txt")
    printf '{"role":"user","content":"only copy"}\n' > "$h/instances/A/.messages.active.ola.txt"
    rm -f "$h/conversation_histories/$live"      # as if removed from another terminal
    _mola_as "$h" A switch "$target" >/dev/null
    local saved; saved=$(cat "$h/conversation_histories/$live" 2>/dev/null)
    rm -rf "$h"
    assert_match "$saved" "only copy" "the buffer is written back before switching"
}
run_test "mola switch saves the buffer even if its history file is gone (#111)" test_mola_switch_saves_buffer_when_history_file_is_gone

test_mola_rename_does_not_overwrite_existing() {
    local h; h="$(mktemp -d)"
    _mola_as "$h" A new one >/dev/null
    local one; one=$(cat "$h/instances/A/.ola_previous.txt")
    printf '{"role":"user","content":"first"}\n' > "$h/instances/A/.messages.active.ola.txt"
    _mola_as "$h" A new two >/dev/null
    _mola_as "$h" A rename one >/dev/null
    local now; now=$(cat "$h/instances/A/.ola_previous.txt")
    local kept; kept=$(cat "$h/conversation_histories/$one" 2>/dev/null)
    rm -rf "$h"
    assert_eq "$now" "${one}_2" "renaming onto an existing name gets a suffix" \
        && assert_match "$kept" "first" "the existing session is not overwritten"
}
run_test "mola rename never overwrites an existing session (#111)" test_mola_rename_does_not_overwrite_existing

# #116: the fine-tune log holds the full transcript; it must follow the session.
test_mola_finetune_log_follows_session() {
    local h; h="$(mktemp -d)"; mkdir -p "$h/finetune"
    _mola_as "$h" A new secret >/dev/null
    local sess; sess=$(cat "$h/instances/A/.ola_previous.txt")
    printf '{"instruction":"x"}\n' > "$h/finetune/$sess.jsonl"
    _mola_as "$h" A rename renamed >/dev/null
    local now; now=$(cat "$h/instances/A/.ola_previous.txt")
    local moved=no; [[ -f "$h/finetune/$now.jsonl" && ! -f "$h/finetune/$sess.jsonl" ]] && moved=yes
    _mola_as "$h" A new other >/dev/null
    yes | _mola_as "$h" A delete "$now" >/dev/null 2>&1
    local left; left=$(ls "$h/finetune" | grep -c . || true)
    rm -rf "$h"
    assert_eq "$moved" "yes" "rename moves the fine-tune log" \
        && assert_eq "$left" "0" "delete removes the fine-tune log"
}
run_test "mola rename/delete take the fine-tune log along (#116)" test_mola_finetune_log_follows_session

# --- prettify_stream (LaTeX-ish math → Unicode, #8) ---
test_prettify_commands() {
    local r; r=$(printf '%s' 'A \rightarrow B, \alpha \leq \beta, x \times y' | prettify_stream)
    assert_eq "$r" "A → B, α ≤ β, x × y" "commands → unicode"
}
run_test "prettify converts common TeX commands" test_prettify_commands

test_prettify_inline_math() {
    local r; r=$(printf '%s' 'the map $\rightarrow$ and $\pi r^2$' | prettify_stream)
    assert_eq "$r" 'the map → and π r²' "unwrap \$…\$ with a command inside"
}
run_test "prettify unwraps inline math with a command" test_prettify_inline_math

test_prettify_keeps_currency() {
    # No backslash inside → NOT math. Currency / shell vars must survive.
    local r; r=$(printf '%s' 'Costs $5 and $10, path $PATH, run $(ls)' | prettify_stream)
    assert_eq "$r" 'Costs $5 and $10, path $PATH, run $(ls)' "currency/vars untouched"
}
run_test "prettify leaves currency and \$VARS alone" test_prettify_keeps_currency

# #110: the [EXEC: ...] line is what Shell mode executes, so the prettifier must
# hand it over byte for byte. Each of these used to be rewritten into a
# different (sometimes destructive) command.
test_prettify_leaves_exec_line_alone() {
    local cmd out
    while IFS= read -r cmd; do
        out=$(printf '[EXEC: %s]\n' "$cmd" | prettify_stream)
        assert_eq "$out" "[EXEC: $cmd]" "EXEC line untouched: $cmd" || return 1
        assert_eq "$(extract_exec_cmd "$out")" "$cmd" "extracted command equals what the model wrote" || return 1
    done <<'CMDS'
awk '{print $1 "\t" $2}' data.tsv
find . -type f ! \( -name '*.keep' -o -name '*.md' \) -print
git log HEAD^1
grep -n '^2026' ~/log.txt
ls ~/work/backup_2
cp $HOME/My\ Docs/a.txt $HOME/b.txt
sed 's/\(foo\)bar/\1/' f.txt
CMDS
    # Prose around it is still prettified.
    out=$(printf 'so \\alpha it is\n[EXEC: echo x_2]\n' | prettify_stream)
    assert_match "$out" "α" "prose line still converted" \
        && assert_match "$out" '\[EXEC: echo x_2\]' "command line next to it untouched"
}
run_test "prettify never rewrites the [EXEC:] command line (#110)" test_prettify_leaves_exec_line_alone

# A window resized while the model answered left readline (read -e) wrapping at
# the old width, so the input line wrapped early and overwrote itself. Runs the
# real function in a pseudo-terminal: prompt at 40 columns, resize to 120, type
# 100 characters at the next prompt and look for a wrap in the echo.
test_prompt_syncs_winsize() {
    local before fn script out
    before=$(grep -B3 'read -e -rp "> "' "$PROJECT_DIR/chati")
    assert_match "$before" '_chati_sync_winsize' "main prompt refreshes terminal width before read -e" || return 1
    command -v python3 >/dev/null 2>&1 || { echo "  (python3 not found: pty check skipped)"; return 0; }
    fn=$(awk '/^_CHATI_LAST_WINSIZE=/,/^}$/' "$PROJECT_DIR/chati")
    script="$SANDBOX/winsize_prompt.sh"
    { echo '#!/bin/bash'; echo "$fn"
      echo '_chati_sync_winsize; read -e -rp "> " a'
      echo 'sleep 1'
      echo '_chati_sync_winsize; read -e -rp "> " b'
      echo 'echo "LEN=${#b}"'; } > "$script"
    out=$(python3 - "$script" <<'PY'
import os, pty, sys, time, fcntl, termios, struct, select, re
pid, fd = pty.fork()
if pid == 0:
    os.environ["TERM"] = "xterm"
    os.environ.pop("COLUMNS", None); os.environ.pop("LINES", None)
    os.execv("/bin/bash", ["bash", sys.argv[1]])
def size(cols): fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, cols, 0, 0))
def rd(t):
    out = b""; end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try: out += os.read(fd, 4096)
            except OSError: break
    return out
size(40); rd(0.5); os.write(fd, b"hi\n"); rd(0.4)
size(120); rd(1.6)
os.write(fd, b"x" * 100); echo = rd(1.0); os.write(fd, b"\n"); tail = rd(0.5)
print("wraps=%d %s" % (len(re.findall(rb"\r|\n", echo)), "LEN=100" if b"LEN=100" in tail else "LEN=?"))
PY
)
    assert_eq "$out" "wraps=0 LEN=100" "echo of 100 characters after the resize"
}
run_test "prompt refreshes terminal width before read -e (resize fix)" test_prompt_syncs_winsize

test_prettify_protects_code_fence() {
    local out; out=$(printf '```\n2^32 and \\alpha\n```\nthen \\alpha\n' | prettify_stream)
    # Inside the fence stays raw; the line after it converts.
    assert_match "$out" '2\^32 and \\alpha' "fenced code stays raw" \
        && assert_match "$out" 'then α' "post-fence line converts"
}
run_test "prettify skips fenced code blocks" test_prettify_protects_code_fence

test_prettify_protects_inline_code() {
    local r; r=$(printf '%s' 'use `\alpha` literally' | prettify_stream)
    assert_eq "$r" 'use `\alpha` literally' "inline \`code\` stays raw"
}
run_test "prettify skips inline code spans" test_prettify_protects_inline_code

test_prettify_disabled() {
    local r; r=$(printf '%s' '\alpha \to \beta' | CHATI_PRETTY=0 prettify_stream)
    assert_eq "$r" '\alpha \to \beta' "CHATI_PRETTY=0 → passthrough"
}
run_test "prettify honours CHATI_PRETTY=0" test_prettify_disabled

test_prettify_preserves_snake_case() {
    local r; r=$(printf '%s' 'file_name and func_call stay intact' | prettify_stream)
    assert_eq "$r" 'file_name and func_call stay intact' "snake_case untouched"
}
run_test "prettify leaves snake_case identifiers alone" test_prettify_preserves_snake_case

test_prettify_leaves_filenames_with_digits() {
    # Regression: "_<digit>" inside a filename / version / identifier must NOT turn
    # into a subscript — CB_20269, foo_1.4.1_1774231091 and name_-_x all got
    # mangled before. A genuinely isolated subscript (x_2) still converts.
    local r
    r=$(printf '%s' 'CB_20269_AE12CL01.pdf foo_1.4.1_1774231091 Marke_-_Joel' | prettify_stream)
    assert_eq "$r" 'CB_20269_AE12CL01.pdf foo_1.4.1_1774231091 Marke_-_Joel' "filename digits untouched" || return 1
    r=$(printf '%s' 'the term x_2 here' | prettify_stream)
    assert_eq "$r" 'the term x₂ here' "isolated subscript still converts"
}
run_test "prettify leaves _digit in filenames/versions alone" test_prettify_leaves_filenames_with_digits

# --- Compare-not-OCR routing (OCR is only for reading the exact text) --------
# Pull the file-comparison helpers out of chati (they only need expand_path
# from the lib we already sourced) and exercise them on real files.
eval "$(sed -n '/^msg_wants_compare()/,/^}/p;/^files_metadata_summary()/,/^}/p;/^file_text_cheap()/,/^}/p;/^msg_is_just_paths()/,/^}/p' "$PROJECT_DIR/chati")"

test_msg_wants_compare_classifies() {
    msg_wants_compare "compara estos dos archivos" || { echo "missed 'compara'" >&2; return 1; }
    msg_wants_compare "¿cuál es más nuevo?"        || { echo "missed 'más nuevo'" >&2; return 1; }
    if msg_wants_compare "resume la factura"; then echo "'resume' wrongly = compare" >&2; return 1; fi
}
run_test "msg_wants_compare: compare/size/date yes, read no" test_msg_wants_compare_classifies

test_metadata_summary_spots_duplicates() {
    local d; d=$(mktemp -d "${TMPDIR:-/tmp}/cmp.XXXXXX")
    printf 'same bytes\n' > "$d/a.txt"; cp "$d/a.txt" "$d/dup.txt"
    printf 'other\n'      > "$d/b.txt"
    local out; out=$(files_metadata_summary "$d/a.txt" "$d/dup.txt" "$d/b.txt")
    rm -rf "$d"
    # a.txt and dup.txt are byte-identical → same short hash appears twice.
    local ha; ha=$(printf '%s\n' "$out" | awk '/a.txt/{print $NF}')
    local hd; hd=$(printf '%s\n' "$out" | awk '/dup.txt/{print $NF}')
    local hb; hb=$(printf '%s\n' "$out" | awk '/b.txt/{print $NF}')
    [[ -n "$ha" && "$ha" == "$hd" && "$ha" != "$hb" ]] \
        || { echo "duplicate hashes not detected: a=$ha dup=$hd b=$hb" >&2; return 1; }
}
run_test "files_metadata_summary flags byte-identical duplicates" test_metadata_summary_spots_duplicates

test_compare_routes_before_ocr() {
    # The auto-OCR block must check msg_wants_compare BEFORE the OCR branches,
    # so comparing never triggers a bulk OCR.
    grep -q 'msg_wants_compare "\$msg" && (( ${#_named_files\[@\]} >= 2 ))' "$PROJECT_DIR/chati" \
        || { echo "compare branch missing / not first in auto-OCR block" >&2; return 1; }
}
run_test "auto-OCR routes compare-intent to metadata, not OCR" test_compare_routes_before_ocr

test_too_many_ocr_is_intent_gated() {
    # Bug: naming a folder (e.g. for a code review, or an output dir like
    # ~/Downloads) expanded to its image/PDF files and the ">max" guard fired
    # the "too many to OCR" banner on count alone, hijacking the turn. The
    # count check must live INSIDE the read/paths-intent branch, never standalone.
    local block; block=$(awk '/Auto-OCR \(#21\)/,/No path in THIS message/' "$PROJECT_DIR/chati")
    # The too-many banner must not sit in a bare "elif (( ... > _ocr_max ))".
    if printf '%s' "$block" | grep -Eq 'elif \(\( \$\{#_ocr_files\[@\]\} > _ocr_max \)\)'; then
        echo "'too many' guard still fires on count alone (no intent gate)" >&2; return 1
    fi
    # And the banner must appear after an OCR-intent condition in the chain.
    printf '%s' "$block" | grep -q 'too many to OCR automatically' \
        || { echo "too-many banner missing" >&2; return 1; }
}
run_test "auto-OCR 'too many' banner is gated by read intent" test_too_many_ocr_is_intent_gated

#==============================================================================
# PHASE 2b — bash-only guard (#89)
#==============================================================================
phase "PHASE 2b: bash-only guard"

# chati is bash-only (AGENTS.md). The only sanctioned scripting runtime left is
# perl (the TeX->Unicode prettifier in lib_chat.sh, marked bash-only-allow until
# its awk port lands, #89). Any other invocation of python/perl/ruby/node/php/
# groovy in a tracked shell script is a regression. A sanctioned line opts out
# with a trailing `# bash-only-allow: <reason>` marker. `[EXEC: ...]` lines are
# skipped: those are model-emitted example commands in the system prompt (run
# sandboxed), not chati's own code, so the bash-only rule doesn't govern them.
# swiftc is out of scope:
# it compiles a native Apple Vision OCR helper that bash cannot replace, not a
# scripting runtime standing in for shell logic.
test_bash_only_no_foreign_runtimes() {
    # The shipped scripts only. The test harness itself is excluded: it names
    # these runtimes on purpose (to enforce this very rule), so scanning it would
    # flag its own strings.
    local scripts=(chati chati-common.sh lib_chat.sh lib_web.sh setup.sh docr/docr
                   libexec/chati-status libexec/chati-stop libexec/chati-webui
                   libexec/chati-install libexec/chati-doctor
                   ola_chat/ola ola_chat/mola ola_chat/ola_model
                   installer/install_searxng.sh installer/install_webui.sh)
    local banned='python3|python|perl|ruby|nodejs|node|php|groovy'
    local f offenders=""
    for f in "${scripts[@]}"; do
        [[ -e "$PROJECT_DIR/$f" ]] || continue
        # A runtime used as a command: the word with a non-identifier char (or
        # line start) before it and whitespace/EOL after. Drop comment-only
        # lines, `command -v X` / `which X` probes, python@3.x formula names,
        # and lines that explicitly opt out with a bash-only-allow marker.
        while IFS= read -r hit; do
            offenders="$offenders
  $f:$hit"
        done < <(
            grep -nE "(^[[:space:]]*|[|;&\`({][[:space:]]*|\\\$\()(${banned})([[:space:]]|\$)" "$PROJECT_DIR/$f" 2>/dev/null \
                | grep -vE ':[[:space:]]*#' \
                | grep -vE 'command -v|which |python@|bash-only-allow' \
                | grep -vE '\[EXEC:'
        )
    done
    [[ -z "$offenders" ]] || {
        echo "foreign scripting runtime(s) outside the bash-only allowlist:$offenders" >&2
        return 1
    }
}
run_test "bash-only: no foreign scripting runtime outside the allowlist" test_bash_only_no_foreign_runtimes

test_no_dead_groovy() {
    # GraphPdfOcr.groovy was a never-invoked reference implementation; it and the
    # groovy brew dependency are gone. Guard against either coming back.
    assert_file_absent "$PROJECT_DIR/docr/GraphPdfOcr.groovy" \
        && { ! grep -qiE '^[^#]*brew .*groovy|^brew "groovy"' "$PROJECT_DIR/setup.sh" "$PROJECT_DIR/installer/Brewfile" 2>/dev/null \
             || { echo "groovy brew dependency is back" >&2; return 1; }; }
}
run_test "bash-only: dead Groovy stays removed" test_no_dead_groovy

#==============================================================================
# PHASE 3 — Integration (needs Ollama)
#==============================================================================
phase "PHASE 3: integration (needs Ollama)"

if ! ollama_running; then
    if [[ "${RUN_INTEGRATION:-0}" == "1" ]]; then
        echo "  ${C_RED}Integration required but Ollama is not running at $OLLAMA_API${C_RESET}"
        ((TESTS_FAILED++))
    else
        skip_test "ollama_chat_oneshot round-trip" "Ollama not running"
        skip_test "ola stream end-to-end"           "Ollama not running"
    fi
else
    # Pick a real installed model to exercise the chat round-trip. Caller
    # can pin via TEST_MODEL; otherwise take the first installed model that
    # is NOT an embedding model — bge-*/nomic-embed/*-embed can't chat and
    # return an empty response, which would fail these tests spuriously.
    TEST_MODEL="${TEST_MODEL:-$(ollama list 2>/dev/null | awk 'NR>1 {print $1}' \
        | grep -viE 'embed|^bge-' | head -n1)}"
    if [[ -z "$TEST_MODEL" ]]; then
        skip_test "ollama_chat_oneshot round-trip" "no models installed"
        skip_test "ola stream end-to-end"           "no models installed"
    else
        echo "  ${C_DIM}(using TEST_MODEL=$TEST_MODEL)${C_RESET}"
        # Big models can take 30-90s on cold start; bump the meta timeout.
        export OLA_CURL_META_TIMEOUT="${OLA_CURL_META_TIMEOUT_TEST:-180}"

        test_oneshot_roundtrip() {
            # This validates the TRANSPORT (curl + jq plumbing returns the
            # assistant's content), not the model's instruction-following —
            # small models routinely ignore "reply with exactly one word",
            # which made the old contains-PONG assertion flaky.
            local r; r=$(ollama_chat_oneshot "$TEST_MODEL" "Say hello.")
            [[ -n "$r" ]] || { echo "empty response from $TEST_MODEL" >&2; return 1; }
        }
        run_test "ollama_chat_oneshot returns assistant content" test_oneshot_roundtrip

        test_ola_stream() {
            # Pin the model for this call so we don't depend on what
            # active_model returns from the sandboxed ACTIVE_MODEL_FILE.
            : > "$LAST_RESPONSE_FILE"
            "$PROJECT_DIR/ola_chat/ola" -m "$TEST_MODEL" "Say hi in one word." \
                >/dev/null 2>&1 || return 1
            [[ -s "$LAST_RESPONSE_FILE" ]] || { echo "LAST_RESPONSE_FILE is empty"; return 1; }
        }
        run_test "ola populates LAST_RESPONSE_FILE" test_ola_stream
    fi
fi

#==============================================================================
# PHASE 4 — Lint (shellcheck ratchet, #96)
#==============================================================================
phase "PHASE 4: lint (shellcheck ratchet)"

# Per-file ceiling of `shellcheck -x -S warning` findings. The lint test fails
# if a file goes ABOVE its number: a ratchet, warnings can only come down. Lower
# these as the backlog is cleared; docr's 52 is the SC2155 "declare and assign
# separately" batch (see #90). setup.sh's 4 are SC2337 (grep -q exit code under
# pipefail), a check that shellcheck 0.12.0 added — version drift, not a new
# regression. A file not listed here gets a ceiling of 0.
_lint_ceiling() {
    # shellcheck is a dev-only tool (needed to run these tests, never at
    # runtime), so setup.sh does NOT pull it onto every client/server box.
    case "$1" in
        docr/docr)        echo 52 ;;
        chati)            echo 2 ;;
        lib_chat.sh)      echo 2 ;;
        setup.sh)         echo 4 ;;
        *)                echo 0 ;;
    esac
}

test_lint_shellcheck() {
    local files=(chati chati-common.sh lib_chat.sh lib_web.sh setup.sh docr/docr
                 installer/install_webui.sh)
    # Include dispatcher subcommands once the chati-<sub> split lands (#87).
    local x
    for x in "$PROJECT_DIR"/libexec/chati-*; do
        [[ -x "$x" ]] && files+=("libexec/${x##*/}")
    done
    local f n ceil over=""
    for f in "${files[@]}"; do
        [[ -e "$PROJECT_DIR/$f" ]] || continue
        n=$(shellcheck -x -S warning -f gcc "$PROJECT_DIR/$f" 2>/dev/null | grep -c .)
        ceil=$(_lint_ceiling "$f")
        (( n > ceil )) && over="$over $f ($n > $ceil)"
    done
    [[ -z "$over" ]] || { echo "shellcheck ratchet exceeded:$over" >&2; return 1; }
}

if command -v shellcheck >/dev/null 2>&1; then
    run_test "shellcheck findings stay at or below the ratchet" test_lint_shellcheck
else
    skip_test "shellcheck ratchet" "shellcheck not installed — brew install shellcheck (dev-only)"
fi

#==============================================================================
# PHASE 5: docr suite (delegated) — one command covers both suites (T3)
#==============================================================================
if [[ -x "$PROJECT_DIR/docr/test_docr.sh" ]]; then
    echo ""
    echo "── PHASE 5: docr suite (docr/test_docr.sh) ──"
    if docr_out=$(bash "$PROJECT_DIR/docr/test_docr.sh" 2>&1); then
        echo "  ✓ $(printf '%s' "$docr_out" | grep -E 'docr tests:' | tail -1)"
        TESTS_PASSED=$((TESTS_PASSED+1))
    else
        echo "  ✗ docr suite failed:"
        printf '%s\n' "$docr_out" | sed 's/^/      /'
        TESTS_FAILED=$((TESTS_FAILED+1))
        FAIL_REASONS+=("docr suite (docr/test_docr.sh)")
    fi
fi

#==============================================================================
# Results
#==============================================================================
echo ""
printf '%sResults:%s %s%d passed%s · %s%d failed%s · %s%d skipped%s\n' \
    "$C_BOLD" "$C_RESET" \
    "$C_GREEN" "$TESTS_PASSED" "$C_RESET" \
    "$C_RED" "$TESTS_FAILED" "$C_RESET" \
    "$C_YELLOW" "$TESTS_SKIPPED" "$C_RESET"

if (( TESTS_FAILED > 0 )); then
    echo ""
    echo "${C_RED}Failed tests:${C_RESET}"
    for r in "${FAIL_REASONS[@]}"; do
        echo "  - $r"
    done
    exit 1
fi
exit 0
