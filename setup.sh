#!/bin/bash
#==============================================================================
# setup.sh — one-command, do-everything installer for chati
#==============================================================================
# Run this ONCE after cloning the repo. It brings a fresh Mac from
# "just cloned" to a FULLY WORKING system — CLI chat, the OpenWebUI browser
# app, AND local web search (SearXNG) — and is safe to re-run any time.
#
# Design goals (why this file exists):
#   * DO EVERYTHING by default — one command, no follow-up steps to remember.
#   * PATH-INDEPENDENT — resolved relative to this script; works from any dir.
#   * IDEMPOTENT — each step checks before acting; re-running is safe.
#   * FAIL-LOUD, FAIL-CLEAR — prerequisites checked with actionable messages.
#   * NEVER HANG — a slow OpenWebUI first boot is tolerated, not fatal.
#   * REVERSIBLE — `--remove-all` tears the whole install back down.
#
# It does NOT clone the repo or run `gh auth login` — those must happen first
# (you need the code before you can run this). See README "Quick Start".
#==============================================================================
set -euo pipefail

# ---- Configuration -----------------------------------------------------------
# The repo root is wherever THIS script lives — never assume ~/chati.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BREWFILE="$REPO_ROOT/installer/Brewfile"

# Fallback chat model if memory detection fails. Normally the model is chosen
# from the Mac's unified memory (recommend_model). Override with --model NAME.
DEFAULT_CHAT_MODEL="gemma4:26b-a4b-it-qat"
SEARXNG_LOCAL_URL="http://127.0.0.1:8890"

# Install everything by default; flags only subtract or tweak.
WANT_WEBUI=1
WANT_SEARXNG=1
WANT_PULL=1
REMOVE_ALL=0
REMOVE_WEBUI=0
REMOVE_SEARXNG=0
CLIENT_ONLY=0                    # 1 for --client / --client-minimal
CLIENT_MODE=""                   # "full" (--client) or "minimal" (--client-minimal)
CLIENT_HOST=""                   # optional remote Ollama host given after the flag
CLIENT_SEARXNG=""                # optional remote SearXNG URL (--searxng) for /web
ASSUME_YES=0
UPDATE_MODE=0                    # 1 for --update: re-apply respecting the installed profile
WITH_SERVICES=0                  # 1 for --services: with --update, ALSO upgrade/start the third-party stack
FORCE_WEBUI=0                    # 1 for --force-webui: reinstall the OpenWebUI venv from scratch
MODEL_EXPLICIT=0                 # set to 1 when the user forces --model
CHAT_MODEL="$DEFAULT_CHAT_MODEL"
WANT_EXTRA_MODELS=1              # pull the big general models by default (--no-extra-models to skip)
FORCE_MODELS=0                   # 1 for --force-models: pull the big models even on a low-RAM box

# Detect unified memory (GB) and pick a model that fits. Apple Silicon shares
# RAM between CPU and GPU, so the model must leave room for the OS. gemma4:26b-a4b-it-qat
# (~15 GB) is the target on any Mac that can hold it (>=32 GB); smaller Macs
# get progressively lighter models so setup never picks something that won't run.
detect_ram_gb() { echo $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 )); }
recommend_model() {
    local gb="$1"
    if   (( gb >= 32 )); then echo "gemma4:26b-a4b-it-qat"                  # ~15 GB — the default target
    elif (( gb >= 16 )); then echo "llama3.1:8b-instruct-q8_0"   # ~8.5 GB — fast, fits comfortably
    elif (( gb >=  1 )); then echo "gemma3:4b"                   # ~3.3 GB — lightweight
    else                      echo "$DEFAULT_CHAT_MODEL"; fi     # detection failed → fallback
}

# Which models to ensure present BEYOND the RAM-selected chat model, given the
# machine's RAM and the flags. Pure (no ollama, no network) so it is unit-
# testable. Echoes a space-separated list.
#
#   bge-m3       — RAG embedding model. Always ensured: it is tiny (~1.2 GB) and
#                  broadly useful, so every install has it.
#   gemma4:31b   — dense, max-quality general model (the "judge").
#   gemma4:26b-a4b-it-qat   — faster MoE alternative.
#
# The two gemma4 give every machine the SAME pair of general models, so a
# multi-host pool can route work to any box and get comparable output. They are
# ~34 GB together, on by default (want=1). They are skipped when opted out
# (want=0) OR when the box lacks the RAM to actually run a ~19 GB model
# (< BIG_MODELS_MIN_GB), unless forced. A model that can't load is pure wasted
# disk, so the RAM guard protects small boxes without changing the default on a
# machine that can run them.
#
# EXACT tags matter: gemma4:31b is NOT gemma4:31b-it-qat (a different, quantized
# model). Tooling that asks for `gemma4:31b` must get that exact tag.
BIG_MODELS_MIN_GB=24
select_extra_models() {  # $1=ram_gb  $2=want_big(0/1)  $3=force(0/1)
    local ram="$1" want="$2" force="$3" out="bge-m3"
    if [[ "$want" -eq 1 ]] && { (( ram >= BIG_MODELS_MIN_GB )) || [[ "$force" -eq 1 ]]; }; then
        out="$out gemma4:31b gemma4:26b-a4b-it-qat"
    fi
    printf '%s' "$out"
}

# ---- Pretty output helpers ---------------------------------------------------
step() { printf '\n\033[1;36m==> %s\033[0m\n' "$1"; }
ok()   { printf '   \033[32m✅ %s\033[0m\n' "$1"; }
warn() { printf '   \033[33m⚠️  %s\033[0m\n' "$1"; }
die()  { printf '\n\033[31m❌ %s\033[0m\n' "$1" >&2; exit 1; }

usage() {
    cat <<'USAGE'
setup.sh — one-command, do-everything installer for chati

By default it installs EVERYTHING: Homebrew deps, Ollama + a chat model,
the OpenWebUI browser app, and a local SearXNG for /web — all started.

  ./setup.sh                brew deps + Ollama + model + OpenWebUI + SearXNG
  ./setup.sh --minimal      CLI only — skip OpenWebUI and SearXNG (still installs full deps)
  ./setup.sh --client [HOST] [--searxng URL]
                             FULL client (remote Ollama): chat + local OCR + /web
                             via a remote SearXNG. No local server/models/WebUI.
                             e.g. --client heather --searxng http://heather:8890
  ./setup.sh --client-minimal [HOST]
                             BARE client: only curl/jq/lynx/ollama-CLI. Chat only
                             (no OCR, no /web). Smallest footprint for old machines.
                             HOST optional for both (e.g. heather → heather:11434; set later with /host)
  ./setup.sh --no-webui     skip OpenWebUI only
  ./setup.sh --no-searxng   skip SearXNG only
  ./setup.sh --model NAME    force a chat model, skipping the memory-based pick
  ./setup.sh --no-pull       do not pull a model (assume one already exists)
  ./setup.sh --no-extra-models  pull ONLY bge-m3 alongside the chat model; skip
                             the two big gemma4 models (~34 GB)
  ./setup.sh --force-models  pull the big gemma4 models even on a low-RAM box
  ./setup.sh --update --services   same, and ALSO upgrade Homebrew packages, SearXNG
                             and OpenWebUI and start them (a plain --update, which
                             is what `chati --upgrade` runs, leaves all of that alone)
  ./setup.sh --update        re-apply over an existing install, respecting its
                             profile (touches OpenWebUI/SearXNG only if already
                             installed; no heavy reinstalls). Run by `chati --upgrade`.
  ./setup.sh --force-webui   force a clean OpenWebUI venv reinstall (repair)
  ./setup.sh --remove-all    UNINSTALL everything this script set up (asks first)
  ./setup.sh --remove-webui   uninstall ONLY OpenWebUI (wipes its data/DB; fixes a
                             wedged UI). Ollama, models, chati, SearXNG untouched.
  ./setup.sh --remove-searxng uninstall ONLY the local SearXNG. Everything else kept.

The chat model is chosen from unified memory: >=32 GB -> gemma4:26b-a4b-it-qat (~15 GB),
16-31 -> llama3.1:8b-instruct-q8_0 (~8.5 GB), <16 -> gemma3:4b (~3.3 GB).
By default setup also ensures three shared models so every machine matches:
gemma4:31b + gemma4:26b-a4b-it-qat (general models, ~34 GB total) and bge-m3 (RAG
embeddings, ~1.2 GB). The two gemma4 are auto-skipped below 24 GB RAM (a ~19 GB
model needs headroom); bge-m3 is always pulled. Use --no-extra-models for
bge-m3 only, or --force-models to pull them on a small box anyway.
  ./setup.sh --remove-all --yes   same, without the confirmation prompt
  ./setup.sh --help          show this help

--remove-all keeps Homebrew and its packages (shared with other tools); it
removes OpenWebUI, SearXNG, the `chati` PATH link, logs, pulled Ollama
models, and this repo's local state (.env, sessions, active-model file).
USAGE
    exit 0
}

# ---- Argument parsing --------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        --minimal)   WANT_WEBUI=0; WANT_SEARXNG=0 ;;
        --no-webui)  WANT_WEBUI=0 ;;
        --no-searxng) WANT_SEARXNG=0 ;;
        --webui)     WANT_WEBUI=1 ;;     # accepted for compatibility (now default)
        --searxng)   WANT_SEARXNG=1       # compat on a server (now default); on a
                     # client, an optional URL after it points /web at a remote SearXNG.
                     if [[ -n "${2:-}" && "$2" != -* ]]; then CLIENT_SEARXNG="$2"; shift; fi ;;
        --no-pull)   WANT_PULL=0 ;;
        --no-extra-models) WANT_EXTRA_MODELS=0 ;; # skip the big gemma4 pair (still pulls bge-m3)
        --force-models)    FORCE_MODELS=1 ;;      # pull the big models even on a low-RAM box
        --update)    UPDATE_MODE=1 ;;   # re-apply over an existing install (used by `chati --upgrade`)
        --services)  WITH_SERVICES=1 ;; # with --update: also upgrade Homebrew pkgs/SearXNG/OpenWebUI and start them
        --force-webui) FORCE_WEBUI=1 ;; # force a clean OpenWebUI venv reinstall
        --model)     CHAT_MODEL="${2:?--model needs a model name}"; MODEL_EXPLICIT=1; shift ;;
        --client)    CLIENT_ONLY=1; CLIENT_MODE="full"
                     if [[ -n "${2:-}" && "$2" != -* ]]; then CLIENT_HOST="$2"; shift; fi ;;
        --client-minimal) CLIENT_ONLY=1; CLIENT_MODE="minimal"
                     if [[ -n "${2:-}" && "$2" != -* ]]; then CLIENT_HOST="$2"; shift; fi ;;
        --remove-all) REMOVE_ALL=1 ;;
        --remove-webui)   REMOVE_WEBUI=1 ;;
        --remove-searxng) REMOVE_SEARXNG=1 ;;
        --yes|-y)    ASSUME_YES=1 ;;
        -v|--version) echo "chati $(cat "$REPO_ROOT/VERSION" 2>/dev/null || echo unknown)"; exit 0 ;;
        -h|--help)   usage ;;
        *)           die "Unknown option: $1 (try --help)" ;;
    esac
    shift
done

# ---- Re-apply mode (--update) ------------------------------------------------
# `chati --upgrade` runs `setup.sh --update` after pulling new code, so a code
# update actually gets applied instead of the user having to remember to re-run
# setup. A re-apply must NOT change the machine's profile: it re-applies config,
# wiring and permissions, and touches OpenWebUI / SearXNG ONLY if they are
# already installed — so it never turns a --minimal or --client box into a full
# one. The initial install still honors the flags/defaults above.
if [[ "$UPDATE_MODE" -eq 1 ]]; then
    [[ -d "$HOME/openwebui" ]]            && WANT_WEBUI=1   || WANT_WEBUI=0
    [[ -f "$HOME/searxng/settings.yml" ]] && WANT_SEARXNG=1 || WANT_SEARXNG=0
    # A code re-apply must NOT pull models: the box already has the set it was
    # installed with. Without this, every `chati --upgrade` re-ran the model
    # section — re-verifying the extras each time, and on a --no-pull/--minimal
    # box it could download the full ~17 GB set it was installed WITHOUT. An
    # explicit `--update --model X` still pulls that one model.
    [[ "$MODEL_EXPLICIT" -eq 1 ]] || WANT_PULL=0
fi

# A code update is NOT a stack update. `chati --upgrade` exists to install new
# chati code; it must not, as a side effect, upgrade Homebrew packages, pull a
# new SearXNG, move OpenWebUI to whatever PyPI published that day (a DB
# migration the user never asked for), or START services that were not running.
# So in --update mode the third-party stack is left exactly as it is, unless
# the user opts in with --services. A normal install (no --update) is unchanged.
APPLY_SERVICES=1
if [[ "$UPDATE_MODE" -eq 1 && "$WITH_SERVICES" -eq 0 ]]; then APPLY_SERVICES=0; fi

# ---- Uninstall path (--remove-all) ------------------------------------------
# Tears down everything setup.sh creates, so an install can be tested and
# then cleanly removed. Deliberately does NOT touch Homebrew or its packages
# (jq, curl, ollama, …) — those are shared with the rest of your system and
# removing them is out of scope for this project's installer.
# The data home chati itself uses, resolved the way lib_chat.sh does: a value
# from .env or the environment, else $XDG_DATA_HOME/chati, else
# ~/.local/share/chati. The old hard-coded fallback missed XDG_DATA_HOME and a
# CHATI_DATA_HOME set in .env, so --remove-all left that data behind (#127).
chati_data_home() {
    local d=""
    if [[ -f "$REPO_ROOT/.env" ]]; then
        # shellcheck disable=SC1091
        d=$( source "$REPO_ROOT/.env" >/dev/null 2>&1; printf '%s' "${CHATI_DATA_HOME:-}" ) || d=""
    fi
    printf '%s\n' "${d:-${CHATI_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/chati}}"
}

remove_all() {
    local data_home; data_home="$(chati_data_home)"
    # Make brew visible so `brew --prefix` works (for the chati symlink path).
    if [[ -x /opt/homebrew/bin/brew ]]; then eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x /usr/local/bin/brew ]]; then eval "$(/usr/local/bin/brew shellenv)"; fi
    local brew_bin=""; command -v brew >/dev/null 2>&1 && brew_bin="$(brew --prefix)/bin"

    # `|| true`: with Ollama stopped (the normal state after `chati --stop`)
    # `ollama list` fails, and under `set -euo pipefail` that used to end the
    # script right here, silently, before the confirmation was even printed.
    # List the LOCAL server, the same one the removal below targets, so the
    # confirmation never shows a remote's models (#113).
    local models=""
    command -v ollama >/dev/null 2>&1 \
        && models="$(OLLAMA_HOST=localhost:11434 ollama list 2>/dev/null | tail -n +2 | awk '{print $1}')" || true

    echo "🧹 --remove-all will DELETE the following (Homebrew & its packages are kept):"
    echo "     • OpenWebUI:        ~/openwebui"
    echo "     • Local SearXNG:    ~/searxng"
    echo "     • Logs:             chati, ollama, searxng and webui logs in ~/logs"
    echo "     • PATH link:        ${brew_bin:-<brew bin>}/chati (and any old ailocal link)"
    echo "     • Autostart agent:  ~/Library/LaunchAgents/com.chati.ailocal.plist (older installs)"
    echo "     • Repo state:       .env, .active_ollama_model.txt, .web_cache,"
    echo "                         conversation_histories/, ola_chat/instances/"
    echo "     • User data home:   $data_home"
    echo "                         (saved sessions, per-terminal buffers, model choice,"
    echo "                          settings, fine-tune logs)"
    echo "     • Ollama models:    all pulled models${models:+ ($(printf '%s' "$models" | paste -sd, -))}"
    echo "   (The repo code and Homebrew packages are NOT removed.)"

    if [[ "$ASSUME_YES" -ne 1 ]]; then
        printf '\nProceed? [y/N] '
        local reply; read -r reply
        [[ "$reply" == [yY] || "$reply" == [yY][eE][sS] ]] || die "Aborted — nothing removed."
    fi

    # Remove models FIRST, while Ollama can still answer: `ollama rm` talks to
    # the running server, so stopping services before this would make every
    # removal silently fail. Start the server if it isn't up.
    step "Removing Ollama models"
    if command -v ollama >/dev/null 2>&1; then
        if ! curl -fsS --max-time 2 http://localhost:11434/api/tags >/dev/null 2>&1; then
            nohup ollama serve </dev/null >/dev/null 2>&1 &
            for _ in {1..10}; do
                curl -fsS --max-time 2 http://localhost:11434/api/tags >/dev/null 2>&1 && break
                sleep 1
            done
        fi
        # Force the LOCAL server for list/rm. `ollama` obeys an exported
        # OLLAMA_HOST, so without this a user pointed at a remote (via /host or
        # .env) could have --remove-all delete models on that REMOTE box while
        # uninstalling locally. The health check above already targets localhost.
        local to_rm; to_rm="$(OLLAMA_HOST=localhost:11434 ollama list 2>/dev/null | tail -n +2 | awk '{print $1}')" || true
        if [[ -n "$to_rm" ]]; then
            printf '%s\n' "$to_rm" | while read -r m; do [[ -n "$m" ]] && OLLAMA_HOST=localhost:11434 ollama rm "$m" >/dev/null 2>&1 || true; done
            ok "Models removed ($(printf '%s' "$to_rm" | paste -sd, -))"
        else
            ok "No models to remove"
        fi
    else
        ok "Ollama not installed — no models to remove"
    fi

    step "Stopping services"
    [[ -x "$REPO_ROOT/libexec/chati-stop" ]] && "$REPO_ROOT/libexec/chati-stop" >/dev/null 2>&1 || true
    pkill -f 'granian.*searx\.webapp' >/dev/null 2>&1 || true
    ok "Services stopped"

    step "Removing the 'chati' PATH link (and any old 'ailocal' leftover)"
    if [[ -n "$brew_bin" ]]; then
        [[ -L "$brew_bin/chati" ]] && rm -f "$brew_bin/chati"
        [[ -L "$brew_bin/ailocal" ]] && rm -f "$brew_bin/ailocal"
    fi
    ok "Links removed"

    step "Removing the login autostart agent (if any)"
    launchctl bootout "gui/$(id -u)/com.chati.ailocal" 2>/dev/null \
        || launchctl unload "$HOME/Library/LaunchAgents/com.chati.ailocal.plist" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/com.chati.ailocal.plist"
    ok "Autostart agent removed"

    step "Clearing LAN exposure and keep-awake"
    launchctl unsetenv OLLAMA_HOST 2>/dev/null || true
    _cf=$(cat "$HOME/.config/chati/caffeinate.pid" 2>/dev/null) && [[ -n "$_cf" ]] && kill "$_cf" 2>/dev/null || true
    rm -rf "$HOME/.config/chati"
    ok "LAN env + caffeinate + chati config cleared"

    step "Removing installed apps and state"
    rm -rf "$HOME/openwebui" "$HOME/searxng"
    # ~/logs is a shared, generic directory: remove only the files chati and its
    # services write there, then the directory itself if that left it empty.
    rm -f "$HOME/logs/chati.log" "$HOME/logs/ollama.log" "$HOME/logs/searxng.log" \
          "$HOME/logs/webui.log" "$HOME/logs/webui_upgrade.log" "$HOME"/logs/chati_install_*.log
    rmdir "$HOME/logs" 2>/dev/null || true
    rm -rf "$REPO_ROOT/.env" "$REPO_ROOT/.active_ollama_model.txt" \
           "$REPO_ROOT/.web_cache" "$REPO_ROOT/ola_chat/instances"
    rm -rf "$REPO_ROOT/conversation_histories"/* 2>/dev/null || true
    # Stable data home (1.10+): saved sessions, active-session pointer, settings.
    # Never rm -rf a data home that points at / or at the home directory itself.
    case "${data_home%/}" in
        ""|"${HOME%/}") warn "Data home is '$data_home'; not removing it." ;;
        *) rm -rf "$data_home" ;;
    esac
    ok "Apps and local state removed"

    printf '\n\033[1;32m✅ Removed. Homebrew and its packages were left intact.\033[0m\n'
    echo "Re-install anytime with: ./setup.sh"
    exit 0
}

# ---- Partial uninstall: OpenWebUI only (--remove-webui) ---------------------
# For when a pre-existing OpenWebUI DB (e.g. one created with auth/users) has
# the UI wedged and you just want a clean slate for the browser app without
# touching Ollama, your pulled models, chati or SearXNG (#6). Wipes ~/openwebui
# entirely — app venv AND its data/DB — so the next start comes up fresh and
# login-less.
remove_webui() {
    echo "🧹 --remove-webui will DELETE OpenWebUI only:"
    echo "     • App + venv + data/DB: ~/openwebui  (users & settings included)"
    echo "   Ollama, your pulled models, chati and SearXNG are NOT touched."
    if [[ "$ASSUME_YES" -ne 1 ]]; then
        printf '\nProceed? [y/N] '
        local reply; read -r reply
        [[ "$reply" == [yY] || "$reply" == [yY][eE][sS] ]] || die "Aborted — nothing removed."
    fi
    step "Stopping OpenWebUI"
    pkill -f 'open-webui serve' >/dev/null 2>&1 || true
    step "Removing OpenWebUI app + data"
    rm -rf "$HOME/openwebui"
    ok "OpenWebUI removed (Ollama, models, chati and SearXNG left intact)"
    echo "Re-install just OpenWebUI with: ./setup.sh --no-searxng --no-pull"
    exit 0
}

# ---- Partial uninstall: SearXNG only (--remove-searxng) ---------------------
remove_searxng() {
    echo "🧹 --remove-searxng will DELETE the local SearXNG only:"
    echo "     • Source + venv + settings: ~/searxng"
    echo "   Ollama, your pulled models, chati and OpenWebUI are NOT touched."
    if [[ "$ASSUME_YES" -ne 1 ]]; then
        printf '\nProceed? [y/N] '
        local reply; read -r reply
        [[ "$reply" == [yY] || "$reply" == [yY][eE][sS] ]] || die "Aborted — nothing removed."
    fi
    step "Stopping SearXNG"
    pkill -f 'granian.*searx\.webapp' >/dev/null 2>&1 || true
    step "Removing SearXNG"
    rm -rf "$HOME/searxng"
    ok "SearXNG removed (Ollama, models, chati and OpenWebUI left intact)"
    echo "Re-install just SearXNG with: ./setup.sh --no-webui --no-pull"
    exit 0
}

# ---- CLIENT installs: use a remote Ollama, run nothing heavy locally --------
# Two tiers, both offload inference to a remote Ollama (no local server, no
# models pulled, no OpenWebUI, no LOCAL SearXNG service):
#   --client          FULL client — also installs the OCR stack (Apple Vision +
#                     tesseract/poppler/imagemagick/ghostscript) so /ocr
#                     and /file on images/PDFs work, and can do /web by pointing
#                     at a remote SearXNG URL.
#   --client-minimal  BARE client — only curl/jq/lynx + the ollama CLI. Chat
#                     only: no OCR, no /web. Tiny footprint for old machines.
# Helper: write a single KEY=value line into .env, replacing any existing one.
_env_set() {
    local key="$1" val="$2" env="$REPO_ROOT/.env" tmp; tmp="$(mktemp)"
    if [[ -f "$env" ]]; then
        grep -vE "^[[:space:]]*(export[[:space:]]+)?${key}=" "$env" > "$tmp" 2>/dev/null || : > "$tmp"
    else : > "$tmp"; fi
    printf 'export %s="%s"\n' "$key" "$val" >> "$tmp"
    ( umask 077; mv "$tmp" "$env" )
}
client_install() {
    local host="$CLIENT_HOST" full=0
    [[ "$CLIENT_MODE" == "full" ]] && full=1

    if (( full )); then
        step "Full client install (remote Ollama + local OCR + /web via remote SearXNG)"
        brew install curl jq lynx ollama tesseract tesseract-lang imagemagick ghostscript poppler \
            || die "Could not install client packages."
        ok "Installed chat + OCR tools (no models, no local Ollama server, no OpenWebUI/SearXNG service)"
    else
        step "Minimal client install (remote Ollama, chat only — nothing heavy runs here)"
        brew install curl jq lynx ollama || die "Could not install client packages."
        ok "Installed curl, jq, lynx, ollama (CLI only — no models, no OCR, no /web)"
    fi

    mkdir -p "$HOME/logs" "$REPO_ROOT/conversation_histories"
    chmod +x "$REPO_ROOT/chati" \
             "$REPO_ROOT/ola_chat/ola" "$REPO_ROOT/ola_chat/mola" \
             "$REPO_ROOT/ola_chat/ola_model" "$REPO_ROOT/docr/docr" 2>/dev/null || true
    chmod +x "$REPO_ROOT"/libexec/chati-* 2>/dev/null || true
    local brew_bin; brew_bin="$(brew --prefix)/bin"
    ln -sf "$REPO_ROOT/chati"            "$brew_bin/chati"   2>/dev/null
    ok "Linked 'chati' onto your PATH"

    # FULL: build the Apple Vision OCR helper (fast, reads HEIC; falls back to
    # tesseract if swiftc is missing).
    if (( full )) && command -v swiftc >/dev/null 2>&1 && [[ -f "$REPO_ROOT/docr/ocr_vision.swift" ]]; then
        swiftc -O "$REPO_ROOT/docr/ocr_vision.swift" -o "$REPO_ROOT/docr/ocrvision" 2>/dev/null \
            && ok "Apple Vision OCR ready (docr/ocrvision)" \
            || warn "Vision helper didn't compile — OCR will use tesseract."
    fi

    # Point at the remote Ollama, persisted in .env (survives restarts).
    if [[ -n "$host" ]]; then
        [[ "$host" != *:* ]] && host="$host:11434"     # default the port
        _env_set OLLAMA_HOST "$host"
        ok "Pointed at remote Ollama: $host (saved in .env)"
        if curl -fsS --max-time 4 "http://$host/api/version" >/dev/null 2>&1; then
            ok "Remote Ollama is reachable."
        else
            warn "Can't reach $host yet — chati will use it once it's up (or pick another with /host)."
        fi
    else
        warn "No remote host given. Start chati and run:  /host <name-or-ip>   (e.g. /host heather)"
    fi

    # FULL: point /web at a remote SearXNG if one was given.
    if (( full )); then
        if [[ -n "$CLIENT_SEARXNG" ]]; then
            _env_set SEARXNG_URLS "$CLIENT_SEARXNG"
            ok "Web search (/web) points at: $CLIENT_SEARXNG (saved in .env)"
        else
            warn "No SearXNG given — /web is off until you set SEARXNG_URLS in .env (e.g. http://heather:8890)."
            warn "Pass it with:  ./setup.sh --client HOST --searxng http://heather:8890"
        fi
    fi

    cat <<EOF

$(printf '\033[1;32m')✅ Client install complete!$(printf '\033[0m')
────────────────────────────────────────────
Start chatting:          chati
Point at a server:       /host <name-or-ip>     (inside chati; saved to .env)
List / switch servers:   /host
This machine runs NO local Ollama server, models, or OpenWebUI — inference is on the remote.
EOF
    (( full )) \
        && echo "OCR (/ocr, /file on images/PDFs) runs locally; /web uses the remote SearXNG you set." \
        || echo "Chat only: no OCR and no /web on this machine (use --client for those)."
    exit 0
}

if [[ "$REMOVE_ALL"     -eq 1 ]]; then remove_all;     fi
if [[ "$REMOVE_WEBUI"   -eq 1 ]]; then remove_webui;   fi
if [[ "$REMOVE_SEARXNG" -eq 1 ]]; then remove_searxng; fi

# ---- Install transcript log --------------------------------------------------
# Capture the WHOLE install (every step, every `ollama pull`, every warning) to
# a timestamped logfile. The console scrolls and callers often pipe us through
# `tail`, so the early steps — including which models got pulled and by which
# step — used to be unrecoverable after the fact. The log keeps all of it.
# Uninstalls are intentionally NOT logged here (remove_all deletes these logs).
INSTALL_LOG="$HOME/logs/chati_install_$(date +%Y%m%d_%H%M%S).log"
mkdir -p "$HOME/logs"
# Tee stdout+stderr to the log while still showing it on the console.
exec > >(tee -a "$INSTALL_LOG") 2>&1
echo "==> chati --install log — $(date)"
echo "    repo=$REPO_ROOT client_only=$CLIENT_ONLY${CLIENT_MODE:+/$CLIENT_MODE} webui=$WANT_WEBUI searxng=$WANT_SEARXNG pull=$WANT_PULL model=$CHAT_MODEL"

echo "🚀 chati setup — repo at: $REPO_ROOT"

# ---- 1. Platform check -------------------------------------------------------
step "Checking platform"
[[ "$OSTYPE" == darwin* ]] || die "This installer targets macOS. Detected: $OSTYPE"
ok "macOS detected"

# ---- 2. Homebrew -------------------------------------------------------------
step "Ensuring Homebrew is installed"
if ! command -v brew >/dev/null 2>&1; then
    warn "Homebrew not found — installing (you may be prompted for your password)…"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
# Make brew usable in THIS shell whether it's Apple-silicon or Intel.
if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
fi
command -v brew >/dev/null 2>&1 || die "Homebrew still not on PATH. Open a new terminal and re-run ./setup.sh"
ok "Homebrew ready ($(brew --version | head -1))"

# Thin client stops here: minimal deps + remote host, none of the heavy stack.
if [[ "$CLIENT_ONLY" -eq 1 ]]; then client_install; fi

# ---- 3. Homebrew packages ----------------------------------------------------
# Single source of truth = installer/Brewfile. No second package list to drift.
step "Installing Homebrew packages (from installer/Brewfile)"
[[ -f "$BREWFILE" ]] || die "Brewfile missing at $BREWFILE — is the checkout complete?"
if [[ "$APPLY_SERVICES" -eq 1 ]]; then
    brew bundle --file="$BREWFILE"
    ok "Packages installed / up to date"
else
    # Install what a new chati version may need, but never upgrade what is
    # already there (and skip Homebrew's own auto-update).
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_BUNDLE_NO_UPGRADE=1 brew bundle install --no-upgrade --file="$BREWFILE"
    ok "Packages present (installed ones left at their current version)"
fi

# ---- 4. Directories ----------------------------------------------------------
step "Creating local directories"
mkdir -p "$HOME/logs" "$REPO_ROOT/conversation_histories"
ok "logs/ and conversation_histories/ ready"

# ---- 5. Executable permissions ----------------------------------------------
# Only the real entry points — a stale name here would abort under set -e.
step "Setting executable permissions"
chmod +x "$REPO_ROOT/chati" \
         "$REPO_ROOT/docr/docr" \
         "$REPO_ROOT/ola_chat/ola" "$REPO_ROOT/ola_chat/mola" "$REPO_ROOT/ola_chat/ola_model" \
         "$REPO_ROOT/tests/run_tests.sh" \
         "$REPO_ROOT/installer/install_searxng.sh" 2>/dev/null || true
chmod +x "$REPO_ROOT"/libexec/chati-* 2>/dev/null || true
ok "Scripts are executable"

# ---- 5b. Make `chati` runnable from anywhere -------------------------------
# One command: symlink chati into Homebrew's bin (already on PATH and
# user-writable). chati resolves symlinks to locate its repo, so it works from
# any directory. Everything else is a `chati <subcommand>`.
step "Linking 'chati' onto your PATH"
BREW_BIN="$(brew --prefix)/bin"
# Clean up the old ailocal symlink from pre-1.36 installs (ailocal is gone).
[[ -L "$BREW_BIN/ailocal" ]] && rm -f "$BREW_BIN/ailocal" 2>/dev/null
if ln -sf "$REPO_ROOT/chati" "$BREW_BIN/chati" 2>/dev/null; then
    ok "You can now run 'chati' from anywhere"
else
    warn "Couldn't link into $BREW_BIN — run it as ./chati, or add the repo to your PATH."
fi

# ---- 5c. Apple Vision OCR helper (macOS) ------------------------------------
# Compile the native Vision text-recognition helper so chati's OCR uses it
# (much faster + more accurate than tesseract on real photos, reads HEIC
# directly). Non-fatal: if swiftc is missing or the build fails, chati falls
# back to docr/tesseract automatically.
step "Building the Apple Vision OCR helper"
if command -v swiftc >/dev/null 2>&1 && [[ -f "$REPO_ROOT/docr/ocr_vision.swift" ]]; then
    if swiftc -O "$REPO_ROOT/docr/ocr_vision.swift" -o "$REPO_ROOT/docr/ocrvision" 2>/dev/null; then
        ok "Apple Vision OCR ready (docr/ocrvision) — the default OCR engine on macOS"
    else
        warn "Vision helper didn't compile — chati will use docr/tesseract for OCR."
    fi
else
    warn "swiftc not found — skipping Vision helper; chati will use docr/tesseract for OCR."
fi

# ---- 6. Start Ollama ---------------------------------------------------------
# A model pull (and chati itself) needs the server up. Start it in the
# background and wait until the API answers, so nothing downstream fails with
# "could not connect to ollama server".
if [[ "$APPLY_SERVICES" -eq 0 && "$WANT_PULL" -eq 0 ]]; then
    step "Ollama and models"
    ok "Left as they are (a code update does not start Ollama or change models)"
else
step "Starting Ollama service"
ollama_up() { curl -fsS --max-time 2 http://localhost:11434/api/tags >/dev/null 2>&1; }
if ollama_up; then
    ok "Ollama already running"
else
    # Apple Silicon perf tuning (Homebrew ollama formula's recommended flags):
    # flash attention + q8 KV cache. GPU/MLX acceleration is automatic.
    export OLLAMA_FLASH_ATTENTION="${OLLAMA_FLASH_ATTENTION:-1}"
    export OLLAMA_KV_CACHE_TYPE="${OLLAMA_KV_CACHE_TYPE:-q8_0}"
    nohup ollama serve </dev/null >"$HOME/logs/ollama.log" 2>&1 &
    for _ in {1..15}; do ollama_up && break; sleep 1; done
    ollama_up && ok "Ollama is ready" || die "Ollama didn't come up. Check ~/logs/ollama.log"
fi

# ---- 7. Ensure a chat model --------------------------------------------------
step "Ensuring a chat model is available"
installed_models() { ollama list 2>/dev/null | tail -n +2 | awk '{print $1}'; }
have_any_model() { [[ -n "$(installed_models)" ]]; }

# Pick a model sized for this Mac's memory, unless the user forced --model.
RAM_GB=$(detect_ram_gb)
if [[ "$MODEL_EXPLICIT" -ne 1 ]]; then
    CHAT_MODEL="$(recommend_model "$RAM_GB")"
    ok "Detected ${RAM_GB} GB unified memory → selected model: $CHAT_MODEL"
fi
# Ensure the shared general models + the RAG embedder alongside the chat model,
# so every box in a multi-host pool runs the SAME models (see select_extra_models).
EXTRA_MODELS="$(select_extra_models "$RAM_GB" "$WANT_EXTRA_MODELS" "$FORCE_MODELS")"
if [[ "$EXTRA_MODELS" == *gemma4* ]]; then
    warn "Will also ensure: $EXTRA_MODELS (the two gemma4 are ~34 GB together — skip with --no-extra-models)."
elif [[ "$WANT_EXTRA_MODELS" -eq 1 ]]; then
    warn "Only ${RAM_GB} GB RAM: skipping the big gemma4 models (a ~19 GB model needs ≥ ${BIG_MODELS_MIN_GB} GB). Ensuring: $EXTRA_MODELS. Force with --force-models."
else
    ok "--no-extra-models: ensuring only $EXTRA_MODELS alongside the chat model."
fi

# Small helpers for /web, pulled alongside the chat model so web research is
# fast out of the box: llama3.2:3b decides SEARCH vs DIRECT (router), and
# llama3.1:8b rewrites the question into search queries (decompose). Both load
# and run far faster than a big answer model, so /web never cold-loads the big
# model just to triage or make keywords. If absent, /web still works but falls
# back to the chat model for those steps (slow — that is the delay to avoid).
WEB_HELPER_MODELS="llama3.2:3b llama3.1:8b"

if [[ "$WANT_PULL" -eq 0 ]]; then
    have_any_model \
        && ok "Using existing model(s): $(installed_models | paste -sd, -)" \
        || warn "--no-pull set but no model installed. Run: ollama pull $CHAT_MODEL"
else
    if installed_models | grep -qxF "$CHAT_MODEL"; then
        ok "Model '$CHAT_MODEL' already present"
    else
        warn "Pulling '$CHAT_MODEL' (first download can take a few minutes)…"
        ollama pull "$CHAT_MODEL"
        ok "Pulled '$CHAT_MODEL'"
    fi
    # Point chati at a model we know exists (only if unset or stale). This must be
    # the GLOBAL model file chati actually reads — $CHATI_DATA_HOME, not the repo
    # dir (data moved out of the checkout in 1.10). Writing it under $REPO_ROOT
    # made `setup.sh --model X` print "Set active model" while changing nothing.
    active_file="$(chati_data_home)/.active_ollama_model.txt"
    mkdir -p "$(dirname "$active_file")" 2>/dev/null
    current="$(cat "$active_file" 2>/dev/null || true)"
    if ! installed_models | grep -qxF "$current"; then
        printf '%s\n' "$CHAT_MODEL" > "$active_file"
        ok "Set active model → $CHAT_MODEL"
    fi
    # Also ensure the extra models (kept available; active stays $CHAT_MODEL).
    for _m in $EXTRA_MODELS; do
        [[ "$_m" == "$CHAT_MODEL" ]] && { ok "Extra model '$_m' is the chat model already"; continue; }
        if installed_models | grep -qxF "$_m"; then
            ok "Extra model '$_m' already present"
        else
            warn "Pulling extra model '$_m' (first download can take a while)…"
            ollama pull "$_m" && ok "Pulled '$_m'" || warn "Could not pull '$_m' (skipped)"
        fi
    done
    # Pull the /web helper models (skip any that already is the chat model).
    for _m in $WEB_HELPER_MODELS; do
        [[ "$_m" == "$CHAT_MODEL" ]] && { ok "Web helper '$_m' is the chat model already"; continue; }
        if installed_models | grep -qxF "$_m"; then
            ok "Web helper '$_m' already present"
        else
            warn "Pulling /web helper '$_m'…"
            ollama pull "$_m" && ok "Pulled '$_m'" \
                || warn "Could not pull '$_m' (skipped; /web falls back to the chat model)"
        fi
    done
fi
fi  # end: Ollama + models (skipped on a plain --update)

# ---- 8. SearXNG web search (default; skip with --no-searxng/--minimal) -------
# Installed BEFORE OpenWebUI on purpose: OpenWebUI reads its web-search config
# from the environment at boot, so SearXNG must already be present when the UI
# starts for its "search via SearXNG" toggle to come up enabled. Wires chati's
# /web too. NON-FATAL throughout — web search is a bonus, never fails setup.
SEARXNG_STARTED=0
if [[ "$WANT_SEARXNG" -eq 1 && "$APPLY_SERVICES" -eq 1 ]]; then
    step "Installing local SearXNG (powers /web)"
    if "$REPO_ROOT/installer/install_searxng.sh"; then
        ok "SearXNG installed"
        # Point /web at the local instance — but never clobber an endpoint the
        # user already configured (e.g. a cloud SearXNG in .env).
        env_file="$REPO_ROOT/.env"
        if [[ ! -f "$env_file" ]]; then
            [[ -f "$REPO_ROOT/.env.example" ]] && cp "$REPO_ROOT/.env.example" "$env_file" || touch "$env_file"
        fi
        if grep -qE '^[[:space:]]*(export[[:space:]]+)?SEARXNG_URLS?=' "$env_file"; then
            ok "SearXNG endpoint already set in .env (left as-is)"
        else
            printf '\nexport SEARXNG_URLS="%s"\n' "$SEARXNG_LOCAL_URL" >> "$env_file"
            ok "Wired /web to $SEARXNG_LOCAL_URL in .env"
        fi
        step "Starting SearXNG"
        if ( CHATI_DIR="$REPO_ROOT"; source "$REPO_ROOT/chati-common.sh"; chati_start_searxng ) >/dev/null 2>&1 \
           && curl -fsS --max-time 5 "$SEARXNG_LOCAL_URL/healthz" >/dev/null 2>&1; then
            SEARXNG_STARTED=1
            ok "SearXNG running at $SEARXNG_LOCAL_URL — toggle it in chati with /web"
        else
            warn "SearXNG didn't confirm startup — check ~/logs/searxng.log; it also comes up on demand when you use /web."
        fi
    else
        warn "SearXNG install failed (see output above) — /web stays off. Chat and OpenWebUI are unaffected."
    fi
fi

# ---- 9. OpenWebUI (default; skip with --minimal) ----------------------------
# Install the venv, then start it (with SearXNG already up from step 8, so its
# web search comes up enabled). The start is NON-FATAL: OpenWebUI's first boot
# migrates its DB and can be slow, so a timeout must not abort setup.
WEBUI_STARTED=0
if [[ "$WANT_WEBUI" -eq 1 && "$APPLY_SERVICES" -eq 1 ]]; then
    step "Installing OpenWebUI (browser UI)"
    # Idempotent by default: install_webui.sh runs `uv pip install --upgrade`,
    # which only downloads a new open-webui if PyPI has one and is a fast no-op
    # otherwise. This is what makes re-running setup (e.g. every `chati --upgrade`)
    # cheap. --force wipes and reinstalls the venv from scratch (repair a broken
    # install); opt in with `setup.sh --force-webui`.
    if [[ "$FORCE_WEBUI" -eq 1 ]]; then
        "$REPO_ROOT/installer/install_webui.sh" --force
    else
        "$REPO_ROOT/installer/install_webui.sh"
    fi
    ok "OpenWebUI installed"
    step "Starting OpenWebUI (first boot can take a minute)"
    if "$REPO_ROOT/libexec/chati-webui"; then
        WEBUI_STARTED=1
        ok "OpenWebUI running at http://127.0.0.1:8888"
    else
        warn "OpenWebUI didn't confirm startup in time (it may still be booting)."
        warn "Check ~/logs/webui.log, or just run: chati --webui"
    fi
fi

# ---- 10. Done ----------------------------------------------------------------
# Descriptions go BEFORE the command so every trailing token is a clean,
# copy-pasteable command (no trailing "# ..." to trip up zsh).
if [[ "$APPLY_SERVICES" -eq 0 ]]; then
    step "Third-party stack"
    ok "Not touched: Homebrew package versions, Ollama, models, SearXNG, OpenWebUI"
    echo "   Nothing was upgraded or started. To update those as well, on purpose:"
    echo "     \"$REPO_ROOT/setup.sh\" --update --services"
    echo
    echo "$(printf '\033[1;32m')✅ chati code applied.$(printf '\033[0m')"
    echo "Install log:             ${INSTALL_LOG:-$HOME/logs/chati_install_*.log}"
    echo
    exit 0
fi
cat <<EOF

$(printf '\033[1;32m')✅ Setup complete!$(printf '\033[0m')
────────────────────────────────────────────
Start the CLI chat:      chati
EOF
if [[ "$WANT_WEBUI" -eq 1 ]]; then
    if [[ "$WEBUI_STARTED" -eq 1 ]]; then
        echo "Browser UI (running):    open http://127.0.0.1:8888"
    else
        echo "Browser UI (start it):   chati --webui"
    fi
fi
if [[ "$WANT_SEARXNG" -eq 1 && "$SEARXNG_STARTED" -eq 1 ]]; then
    echo "Web search (/web):       ready — toggle with /web inside chati"
fi
cat <<EOF
Service status:          chati --status
Stop everything:         chati --stop
Shared models:           gemma4:31b + gemma4:26b-a4b-it-qat + bge-m3 (default; --no-extra-models to skip)
/web helpers:            llama3.2:3b (route) + llama3.1:8b (queries) — auto-pulled
Uninstall everything:    ./setup.sh --remove-all
EOF
echo "  (Ollama has no auth and stays on localhost. To share it on a server, start it as"
echo "   OLLAMA_HOST=0.0.0.0:11434 ollama serve on a trusted network or over Tailscale.)"
echo "Install log:             ${INSTALL_LOG:-$HOME/logs/chati_install_*.log}"
echo
