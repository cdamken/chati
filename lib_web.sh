#!/bin/bash
#==============================================================================
# LIB_WEB.SH - Web research helpers: URL fetch, SearXNG search, decomposition
#==============================================================================
# Pure bash + curl + jq. These used to be the python/ helpers
# (url_fetch.py, web_search.py, decompose.py); the ports keep the exact
# output contracts — chati pattern-matches the "Error: ..." strings.
#
# Requires lib_chat.sh to be sourced first (active_model, trim_ws,
# ollama_chat_oneshot, tunables). lib_chat.sh sources this file itself,
# so consumers only ever source lib_chat.sh.

# --- URL fetch (/url) --------------------------------------------------------

# Truncate stdin to $1 bytes, then drop any partial trailing UTF-8 char.
# head -c cuts on a byte boundary and can split a multibyte character,
# which then reaches the LLM as a mojibake byte; iconv -c strips the
# incomplete tail. Falls back to plain byte truncation if iconv is absent.
utf8_truncate() {
    if command -v iconv >/dev/null 2>&1; then
        head -c "$1" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null
    else
        head -c "$1"
    fi
}

# Render a webpage to readable text via lynx. Prints the text capped at
# MAX_URL_CHARS, or an "Error: ..." line the caller can pattern-match.
# Always returns 0 — errors travel in the output string, same as the old
# python helper.
fetch_url() {
    local url="$1"
    local max_chars="${MAX_URL_CHARS:-15000}"
    local timeout="${URL_FETCH_TIMEOUT:-30}"

    local lynx_bin
    lynx_bin=$(command -v lynx)
    [[ -z "$lynx_bin" && -x /opt/homebrew/bin/lynx ]] && lynx_bin=/opt/homebrew/bin/lynx
    if [[ -z "$lynx_bin" ]]; then
        echo 'Error: lynx is not installed. Run `brew install lynx`.'
        return 0
    fi

    # Bash-only timeout: macOS has no `timeout` command, so run lynx in
    # the background and let a watchdog kill it after $timeout seconds.
    local out_file
    out_file=$(mktemp)
    "$lynx_bin" -dump -nolist -display_charset=utf-8 "$url" >"$out_file" 2>/dev/null &
    local pid=$!
    # Redirect the watchdog's stdio: inside $(fetch_url …) it would otherwise
    # inherit the command-substitution pipe, and its `sleep` keeps that pipe open
    # for the FULL timeout even after lynx finishes — so a fast fetch still blocked
    # the whole $timeout. lynx already writes to $out_file, not stdout.
    ( sleep "$timeout"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    local watchdog=$!
    local rc=0
    wait "$pid" 2>/dev/null || rc=$?
    kill "$watchdog" 2>/dev/null
    wait "$watchdog" 2>/dev/null

    if (( rc == 143 )); then
        # Exactly the watchdog's SIGTERM → a real timeout. Other signals
        # (e.g. 130 = user Ctrl-C) are NOT timeouts and shouldn't claim to
        # be — they fall through to the generic branch below.
        rm -f "$out_file"
        echo "Error: fetch timed out."
        return 0
    elif (( rc != 0 )); then
        rm -f "$out_file"
        echo "Error: could not fetch URL."
        return 0
    fi
    if ! grep -q '[^[:space:]]' "$out_file" 2>/dev/null; then
        rm -f "$out_file"
        # "Error:" prefix: callers treat only `Error*` as a failure; without it
        # this sentence was sent to the model as if it were the page (#117).
        echo "Error: could not extract text from this page."
        return 0
    fi
    utf8_truncate "$max_chars" < "$out_file"
    rm -f "$out_file"
}

# --- SearXNG search (/w) -----------------------------------------------------

# Format a SearXNG JSON response (stdin) into the compact text block the
# LLM consumes: one block per hit (title / snippet / [engine] url), plus
# up to 2 infoboxes and 2 direct answers. Split out from web_search so it
# can be unit-tested against a fixture. Empty output = nothing usable.
format_search_results() {
    local max_results="${SEARXNG_MAX_RESULTS:-10}"
    jq -r --argjson max "$max_results" '
        def clean: gsub("^\\s+|\\s+$"; "");
        [ ((.results // [])[:$max][]
            | [ ((.title // "") | clean),
                ((.content // "") | clean),
                (if ((.url // "") | length) > 0
                 then (if ((.engine // "") | length) > 0
                       then "[\(.engine)] \(.url | clean)"
                       else (.url | clean) end)
                 else "" end) ]
            | map(select(length > 0)) | join("\n")),
          ((.infoboxes // [])[:2][]
            | select(((.content // "") | length) > 0)
            | "[infobox] \(.infobox // "")\n\(.content | clean)"),
          ((.answers // [])[:2][] | "[answer] \(.)")
        ] | map(select(length > 0)) | join("\n\n")
    ' 2>/dev/null
}

# Build a curl config file carrying the SearXNG credentials, so they are
# NOT exposed on the command line. `curl -u user:pass` is visible to any
# local user via `ps`; a --config file (600 perms) keeps them off the
# argv. Prints the temp file path when creds are set (caller passes
# --config "$f" and rm's it right after the request), else nothing.
#
# $1 = the endpoint the request goes to. Credentials are only ever attached
# to an https:// endpoint: SEARXNG_USER/PASS are one pair for the whole
# SEARXNG_URLS list, and sending them to a plain-http entry (typically the
# local instance, which needs none) would put the password on the wire in
# clear text. No argument keeps the old "always" behaviour for callers that
# have no endpoint at hand.
searxng_auth_config() {
    [[ -n "${SEARXNG_USER:-}" && -n "${SEARXNG_PASS:-}" ]] || return 0
    [[ $# -eq 0 || "$1" == https://* ]] || return 0
    local f
    f=$(mktemp) || return 0
    chmod 600 "$f"
    # curl reads the value as a double-quoted string, so a literal " or \
    # in the password would end the string early / eat the next char →
    # wrong credentials → silent 401. Escape backslash first, then quote.
    local u="$SEARXNG_USER" p="$SEARXNG_PASS"
    u=${u//\\/\\\\}; u=${u//\"/\\\"}
    p=${p//\\/\\\\}; p=${p//\"/\\\"}
    printf 'user = "%s:%s"\n' "$u" "$p" > "$f"
    printf '%s' "$f"
}

# Print the configured SearXNG endpoints, one per line. Prefers the
# SEARXNG_URLS list (comma- or newline-separated, for round-robin over
# several instances/IPs); falls back to the single SEARXNG_URL. Each
# entry is trimmed and its trailing slash stripped. Adding a server
# later is just one more entry in SEARXNG_URLS — no code change.
searxng_endpoints() {
    local raw="${SEARXNG_URLS:-${SEARXNG_URL:-}}"
    # `|| [[ -n "$u" ]]` so the LAST entry is processed even with no
    # trailing newline — otherwise a single SEARXNG_URL (no comma → no
    # newline) would be silently dropped.
    printf '%s' "$raw" | tr ',' '\n' | while IFS= read -r u || [[ -n "$u" ]]; do
        u=$(trim_ws "$u"); u="${u%/}"
        [[ -n "$u" ]] && printf '%s\n' "$u"
    done
}

# --- Rate-limit cooldown (per endpoint) ---
# After a 429/503 from an endpoint, skip it for SEARXNG_COOLDOWN seconds
# so sustained load (e.g. a 400-call batch) flows to the healthy IPs
# instead of hammering the throttled one. State = a tiny file per URL.
_searxng_cooldown_file() {
    printf '%s/.rl_%s' "${WEB_CACHE_DIR:-/tmp}" "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
}
searxng_in_cooldown() {   # $1=url → 0 if still cooling down
    local f; f=$(_searxng_cooldown_file "$1")
    [[ -f "$f" ]] || return 1
    local until; until=$(cat "$f" 2>/dev/null); until=${until:-0}
    (( $(date +%s) < until ))
}
searxng_mark_cooldown() { # $1=url
    mkdir -p "${WEB_CACHE_DIR:-/tmp}" 2>/dev/null
    printf '%s' "$(( $(date +%s) + ${SEARXNG_COOLDOWN:-60} ))" > "$(_searxng_cooldown_file "$1")"
}

# Query ONE SearXNG endpoint. stdout = formatted results (or "No results
# found."); return: 0 ok · 1 rate-limited (429/503) · 2 transport/other
# error (stdout = the "Error: ..." message).
_searxng_query_one() {
    local base="$1" query="$2"
    local timeout="${SEARXNG_TIMEOUT:-30}" max_chars="${MAX_WEB_CHARS:-6000}"
    local auth_cfg; auth_cfg=$(searxng_auth_config "$base")
    local -a auth=(); [[ -n "$auth_cfg" ]] && auth=(--config "$auth_cfg")
    local body http_code curl_rc
    body=$(mktemp) || { echo "Error: mktemp failed."; return 2; }
    http_code=$(curl -sS -G --max-time "$timeout" --connect-timeout "${SEARXNG_CONNECT_TIMEOUT:-3}" "${auth[@]}" \
        -H "Accept: application/json" \
        --data-urlencode "q=$query" --data-urlencode "format=json" \
        -o "$body" -w '%{http_code}' "$base/search" 2>/dev/null)
    curl_rc=$?
    [[ -n "$auth_cfg" ]] && rm -f "$auth_cfg"
    if (( curl_rc != 0 )); then
        rm -f "$body"
        (( curl_rc == 28 )) && echo "Error: search timed out at $base." || echo "Error: cannot reach SearXNG at $base."
        return 2
    fi
    case "$http_code" in
        429|503) rm -f "$body"; return 1 ;;
        2*)      : ;;
        401)     rm -f "$body"; echo "Error: SearXNG rejected the credentials (HTTP 401). Check SEARXNG_USER / SEARXNG_PASS."; return 2 ;;
        *)       rm -f "$body"; echo "Error: SearXNG HTTP $http_code at $base."; return 2 ;;
    esac
    if ! jq -e . "$body" >/dev/null 2>&1; then
        rm -f "$body"; echo "Error: SearXNG returned non-JSON (auth challenge?)."; return 2
    fi
    local out rc
    out=$(_searxng_render_body "$body"); rc=$?
    rm -f "$body"
    printf '%s' "$out"
    return $rc
}

# Turn a SearXNG JSON body (already fetched: HTTP 2xx, valid JSON) into the
# text handed back to the caller. stdout = formatted hits, "No results
# found.", or an "Error: ..." line. Return: 0 for real hits OR a GENUINE
# empty (the engines answered, there was just nothing), 2 when the backend
# is DEGRADED — SearXNG replied 200 but every engine that would have
# answered was unavailable (CAPTCHA / ban / rate-limit), so the empty is an
# artifact of a broken search, not of the query. That distinction is the
# whole point: a consumer (a pipeline, `chati --search`) must be able to
# tell "searched, found nothing" from "search is broken and gave up", or it
# runs on blindly. Kept separate from _searxng_query_one so it is unit-
# testable from a JSON fixture with no live SearXNG.
_searxng_render_body() {
    local body="$1" max_chars="${MAX_WEB_CHARS:-6000}"
    local text; text=$(format_search_results < "$body")
    # Any real hit wins outright: unresponsive_engines is routinely non-empty
    # even on a good search (one engine throttled while others answered), so
    # it must NEVER downgrade a non-empty result — only classify an empty one.
    if [[ -n "$text" ]]; then
        printf '%s' "$text" | utf8_truncate "$max_chars"
        return 0
    fi
    local unresp; unresp=$(jq -r '
        (.unresponsive_engines // [])
        | map(if type == "array" then (.[0] | tostring)
              elif type == "object" then (.engine // .name // "engine")
              else tostring end)
        | unique | join(", ")' "$body" 2>/dev/null)
    if [[ -n "$unresp" ]]; then
        echo "Error: SearXNG returned no results; every engine was unavailable ($unresp)."
        return 2
    fi
    echo "No results found."
    return 0
}

# Preflight: is the web-search backend usable RIGHT NOW? SearXNG is an
# external service we don't control, so this lets /web be honest — say
# "no web available" up front instead of enabling the mode and silently
# returning N/A for every query. Checks EACH configured endpoint, prints
# a per-endpoint ✓/✗ line to stderr, and returns 0 if ANY is up.
web_search_available() {
    local -a urls=(); local u
    while IFS= read -r u; do urls+=("$u"); done < <(searxng_endpoints)
    if [[ ${#urls[@]} -eq 0 ]]; then
        echo "SEARXNG_URLS / SEARXNG_URL is not set." >&2
        return 1
    fi
    local timeout="${SEARXNG_PREFLIGHT_TIMEOUT:-5}"
    local ok=0 code rc auth_cfg
    local -a auth
    for u in "${urls[@]}"; do
        auth_cfg=$(searxng_auth_config "$u")
        auth=(); [[ -n "$auth_cfg" ]] && auth=(--config "$auth_cfg")
        code=$(curl -s -o /dev/null --max-time "$timeout" --connect-timeout "${SEARXNG_CONNECT_TIMEOUT:-3}" "${auth[@]}" -G \
            --data-urlencode "q=ping" --data-urlencode "format=json" \
            -w '%{http_code}' "$u/search" 2>/dev/null)
        rc=$?
        [[ -n "$auth_cfg" ]] && rm -f "$auth_cfg"
        if (( rc != 0 )); then echo "  ✗ $u (offline/unreachable)" >&2; continue; fi
        case "$code" in
            2*)      echo "  ✓ $u" >&2; ok=1 ;;
            429|503) echo "  ✓ $u (up, currently rate-limited)" >&2; ok=1 ;;
            401)     echo "  ✗ $u (HTTP 401 — check SEARXNG_USER/PASS)" >&2 ;;
            *)       echo "  ✗ $u (HTTP $code)" >&2 ;;
        esac
    done
    (( ok == 1 )) && return 0
    return 1
}

# Echo the FIRST configured endpoint that lives on this machine (localhost /
# 127.0.0.1 / ::1), else nothing. Only a local SearXNG can be started from
# here; a remote one (the cloud server) is out of our hands. Pure (no I/O), so
# it is unit-testable from SEARXNG_URLS alone.
_searxng_local_endpoint() {
    local u host
    while IFS= read -r u; do
        host=$(printf '%s' "$u" | sed -E 's#^[a-z]+://##; s#/.*$##; s#:[0-9]+$##')
        case "$host" in
            localhost|127.0.0.1|::1|0.0.0.0) printf '%s\n' "$u"; return 0 ;;
        esac
    done < <(searxng_endpoints)
    return 1
}

# If a LOCAL SearXNG endpoint is configured but not answering, start it via the
# shared chati_start_searxng helper (which owns the granian/venv launch) and
# wait for it to come up. Only acts on a local endpoint; with a remote-only
# config there is nothing to start. Returns 0 when a local endpoint is up
# afterward, 1 otherwise (no local endpoint, not installed, or it did not come
# up in time). Mirrors how chati auto-starts a local Ollama.
ensure_searxng_running() {
    local localurl; localurl=$(_searxng_local_endpoint) || return 1
    # Already up? nothing to do.
    curl -fsS --max-time 3 "$localurl/search?q=ping&format=json" >/dev/null 2>&1 && return 0
    # chati_start_searxng lives in chati-common.sh; source it if not loaded yet.
    if ! declare -f chati_start_searxng >/dev/null 2>&1; then
        local common="${CHATI_DIR:-$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/chati-common.sh"
        [[ -r "$common" ]] || return 1
        # shellcheck source=/dev/null
        source "$common"
    fi
    chati_searxng_installed || return 1
    echo "🔎 Local SearXNG ($localurl) is down — starting it..." >&2
    chati_start_searxng >/dev/null 2>&1
    local i
    for i in $(seq 1 "${SEARXNG_START_WAIT:-15}"); do
        sleep 1
        if curl -fsS --max-time 3 "$localurl/search?q=ping&format=json" >/dev/null 2>&1; then
            echo "   ✅ SearXNG is up." >&2
            return 0
        fi
    done
    echo "   ⚠️  SearXNG didn't come up in time — check: chati --status" >&2
    return 1
}

# ONE query pass over SearXNG across the configured endpoints with RANDOM
# round-robin + failover + per-endpoint rate-limit cooldown. Prints formatted
# results, "No results found.", or an "Error: ..." line. Always returns 0 —
# chati's do_web_research dispatches on the string prefix. Spreads load
# over several IPs (~1/N each) so a heavy batch multiplies the rate-limit
# ceiling; a 429'd endpoint is parked (cooldown) so traffic flows to the
# healthy ones instead of bouncing off the limited one.
_web_search_once() {
    local query="$1"
    local -a urls=(); local u
    while IFS= read -r u; do urls+=("$u"); done < <(searxng_endpoints)
    if [[ ${#urls[@]} -eq 0 ]]; then
        echo "Error: SEARXNG_URLS / SEARXNG_URL is not configured. Set it in your .env, e.g.:"
        echo "  export SEARXNG_URLS=\"http://localhost:8890, https://searx.example.com\""
        return 0
    fi

    local n=${#urls[@]} start=$(( RANDOM % ${#urls[@]} ))
    local i idx url out rc any_live=0 last="No results found."
    # Pass 1: random start, walk the rest; skip endpoints in cooldown.
    for (( i = 0; i < n; i++ )); do
        idx=$(( (start + i) % n )); url="${urls[$idx]}"
        searxng_in_cooldown "$url" && continue
        any_live=1
        out=$(_searxng_query_one "$url" "$query"); rc=$?
        case $rc in
            0) printf '%s' "$out"; return 0 ;;
            1) searxng_mark_cooldown "$url"; last="Error: search engine is rate-limiting this client." ;;
            2) last="$out" ;;
        esac
    done
    # Pass 2: only if EVERY endpoint was in cooldown — try them anyway
    # (better a throttled answer than none).
    if (( any_live == 0 )); then
        for (( i = 0; i < n; i++ )); do
            idx=$(( (start + i) % n )); url="${urls[$idx]}"
            out=$(_searxng_query_one "$url" "$query"); rc=$?
            case $rc in
                0) printf '%s' "$out"; return 0 ;;
                1) searxng_mark_cooldown "$url"; last="Error: search engine is rate-limiting this client." ;;
                2) last="$out" ;;
            esac
        done
    fi
    printf '%s' "$last"
}

# web_search = _web_search_once + RETRY WITH BACKOFF. The upstream engines a
# SearXNG instance depends on are intermittently flaky over the SAME query: a
# request can come back empty or rate-limited and then succeed a few seconds
# later (an engine cycling in and out of a soft block). That intermittency is
# exactly what made --search unreliable for automated callers, who saw a
# transient empty as a final "nothing found". So when a pass yields no real
# hits (a genuine/soft empty OR an Error), wait and try again, up to
# WEB_SEARCH_RETRIES times (default 2 → 3 attempts total) with a short growing
# backoff (WEB_SEARCH_RETRY_DELAY, default 2s). A pass with real hits returns
# at once, so a healthy query pays nothing. Set WEB_SEARCH_RETRIES=0 to
# restore the old single-pass behavior. Still always returns 0.
web_search() {
    local query="$1"
    local retries="${WEB_SEARCH_RETRIES:-2}" delay="${WEB_SEARCH_RETRY_DELAY:-2}"
    local attempt=0 out
    while : ; do
        out=$(_web_search_once "$query")
        # Real hits → done. Only a genuine/soft empty or an Error is retried.
        case "$out" in
            "No results found."*|"Error:"*) : ;;
            *) printf '%s' "$out"; return 0 ;;
        esac
        (( attempt >= retries )) && break
        # Misconfiguration is not transient — never worth retrying.
        [[ "$out" == "Error: SEARXNG_URLS"* ]] && break
        sleep $(( delay + attempt * delay ))
        attempt=$(( attempt + 1 ))
    done
    printf '%s' "$out"
}

# Run several web_search calls with BOUNDED CONCURRENCY, preserving input order.
# Args: the queries. Output: each query's result in order, separated by a NUL
# byte (read with `while IFS= read -r -d ''`). Searching a multi-query /web turn
# in parallel is the big latency win — 8 serial searches at up to 30s each
# become a few concurrent batches. Concurrency = WEB_SEARCH_CONCURRENCY
# (default 3, deliberately modest); web_search's per-endpoint cooldown +
# random round-robin keep the parallelism from hammering one instance. Raise it
# only if you run several SEARXNG_URLS. Falls back to serial if mktemp fails.
web_search_many() {
    local conc="${WEB_SEARCH_CONCURRENCY:-3}"; (( conc < 1 )) && conc=1
    local n=$# i=0 running=0 td q
    (( n == 0 )) && return 0
    if ! td=$(mktemp -d "${WEB_CACHE_DIR:-/tmp}/wsm.XXXXXX" 2>/dev/null); then
        for q in "$@"; do web_search "$q" 2>/dev/null; printf '\0'; done
        return 0
    fi
    local -a pids=()
    for q in "$@"; do
        web_search "$q" > "$td/$i.out" 2>/dev/null &
        pids+=("$!"); i=$((i+1)); running=$((running+1))
        if (( running >= conc )); then wait "${pids[@]}"; pids=(); running=0; fi
    done
    [[ ${#pids[@]} -gt 0 ]] && wait "${pids[@]}"
    for (( i = 0; i < n; i++ )); do
        cat "$td/$i.out" 2>/dev/null
        printf '\0'
    done
    rm -rf "$td"
}


# --- Query decomposition (/w) --------------------------------------------------

# Normalize raw decomposer output into clean search queries: strip list
# bullets and "1." / "1)" numbering, trim whitespace, drop comment lines
# and fragments under 4 chars, cap at $1 lines. stdin → stdout. Split out
# from decompose_query for unit testing.
#
# Numbering is only stripped when the digits are followed by "." or ")" —
# the old python version stripped ANY leading digit run, which mangled
# subjects like "3M" into "M" (chati's subject re-attach then papered
# over it).
clean_subqueries() {
    local max="$1"
    sed -E 's/^[[:space:]]*[-*•·]+[[:space:]]*//; s/^[0-9]+[.)][[:space:]]*//' \
        | awk -v max="$max" '
            { gsub(/^[ \t]+|[ \t]+$/, "") }
            length($0) >= 4 && $0 !~ /^#/ { print; if (++n >= max) exit }'
}

# Drop duplicate queries, case- and whitespace-insensitive, keeping first-seen
# order. The decomposer sometimes emits near-identical lines; searching each is
# a wasted round-trip. stdin → stdout. Original text (not the normalized key) is
# what gets printed, so the search still uses the model's phrasing.
dedup_queries() {
    awk '{
        key = tolower($0); gsub(/[[:space:]]+/, " ", key)
        sub(/^ /, "", key); sub(/ $/, "", key)
        if (key != "" && !(key in seen)) { seen[key] = 1; print }
    }'
}

# Triage: does this query need a LIVE web search, or can the model answer
# from its own knowledge? Prints "SEARCH" or "DIRECT". This is what makes
# /web smart instead of all-or-nothing — a joke, a coding question or an
# explanation answers DIRECT (no search), while prices, news, "latest" or
# recent data answer SEARCH.
#
# Bias is deliberate: ANY failure, timeout, or unclear reply → SEARCH. A
# needless search costs a few seconds; a confidently stale answer is worse.
# The model is chosen by router_model() — a small installed model when one
# is available (so the decision is near-instant), with no per-machine
# config needed; WEB_ROUTER_MODEL still overrides it.
# True when the message carries an explicit recency marker ("latest", "today",
# "última", "heute"…). The model router flip-flopped on exactly these: the same
# "latest stable version of X" question was answered DIRECT once ("I have no
# internet access") and SEARCH a minute later (#119). A marker decides it
# without asking the model. A needless search costs seconds; a stale answer
# stated as current is worse.
web_query_has_recency_marker() {
    printf '%s' "$1" | grep -qiE \
        '(^|[^[:alnum:]])(latest|newest|today|tonight|currently|current|right now|this (week|month|year)|[uúÚ]ltim[oa]s?|m[aá]s recientes?|hoy|actualmente|ahora mismo|aktuell(e[rsnm]?)?|heute|neueste[rsnm]?|derni[eè]re?s?|aujourd.hui)([^[:alnum:]]|$)'
}

# True when the user plainly ASKS for a web search ("búscalo en la web", "look it
# up", "such im Internet"). With /web on, the model router answered DIRECT to
# "puedes buscar eso de X en la web?" and the answer then claimed it could not
# browse. Somebody who asks for the web gets the web, in any mode.
web_query_asks_for_web() {
    printf '%s' "$1" | grep -qiE \
        '(^|[^[:alnum:]])((en|por|de|del) (la |el )?(web|internet)|en l(i|í)nea|(on|in|from) the (web|internet)|(search|look|check|find)( (it|this|that|him|her|them))?( up)? online|web ?search|search (the )?web|look (it|this|that) up|google(a|al[oa]|ar|e|n)|google (it|this|that)|im (web|internet|netz)|sur (le web|internet))([^[:alnum:]]|$)'
}

# True when a reply is a non-answer: "N/A", "no tengo información", "I can't
# browse the web"… With /web on and the router having said DIRECT, that means
# the model did not know after all, and the turn is retried WITH a search.
# Only short replies count: a long answer that mentions a gap is still an answer.
web_answer_is_unknown() {
    local a; a=$(printf '%s' "$1" | tr '\n' ' ' | sed -E 's/^[[:space:]*_`"]+//; s/[[:space:]*_`".]+$//')
    [[ -z "$a" ]] && return 0
    printf '%s' "$a" | grep -qiE '^(n/?a|not available|no disponible|data not available|unknown|desconocido)$' && return 0
    (( ${#a} > 1200 )) && return 1
    printf '%s' "$a" | grep -qiE \
        '(no tengo (informaci|datos|acceso|la capacidad)|no (lo )?s(e|é)([^[:alnum:]]|$)|no conozco|no estoy segur|no puedo (navegar|buscar|acceder)|no encuentro informaci|i (do not|don.t|cannot|can.t) (have|know|browse|access|search)|i.m not (sure|familiar|aware)|i am not (sure|familiar|aware)|no information (about|on)|not familiar with|ich wei(ß|ss) (es )?nicht|keine information|kenne ich nicht|je ne sais pas)'
}

# True when the message only demands the web and names nothing to look up:
# "SI OCUPAS WEB!", "búscalo en internet", "use the web", "look it up". The
# thing to search is then the question before it (see web_search_subject).
web_query_is_bare_web_demand() {
    local q; q=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[[:punct:]¡¿]+/ /g')
    printf ' %s ' "$q" | grep -qE ' (web|internet|búscalo|buscalo|busca|buscar|búscala|search|google|googlea|look) ' || return 1
    local rest; rest=$(printf ' %s ' "$q" | sed -E 's/ / _ /g; s/ (web|internet|búscalo|buscalo|búscala|busca|buscar|search|google|googlea|look|it|up|sí|si|yes|no|pues|ocupas|ocupa|usa|use|usar|utiliza|necesitas|need|you|the|la|el|en|lo|que|te|dije|ya|por|favor|please|on|in|for|that|eso|then|entonces|online|ahora|now|do|just|solo|im|suche|such|das|es|ja|doch|mal) / /g; s/ (web|internet|busca|buscar|search|it|up|sí|si|la|el|en|lo|que|te|the|on|in|por|favor|ya|eso|use|usa|you|need|ocupas|pues|then|yes|no|do|just|now) / /g; s/_//g; s/[[:space:]]+//g')
    [[ -z "$rest" ]]
}

# What to search for this message. A bare demand ("SI OCUPAS WEB!") carries no
# subject, so the search goes to the most recent user question that was a
# lookup; failing that, to the last user message. $_RECENT_TURNS holds lines
# "user: …" / "assistant: …". Anything else is returned unchanged.
web_search_subject() {
    local m="$1"
    web_query_is_bare_web_demand "$m" || { printf '%s' "$m"; return 0; }
    local line last="" pick=""
    while IFS= read -r line; do
        [[ "$line" == "user: "* ]] || continue
        line="${line#user: }"
        web_query_is_bare_web_demand "$line" && continue
        last="$line"
        if web_query_is_lookup "$line" || web_query_asks_for_web "$line"; then pick="$line"; fi
    done <<< "${_RECENT_TURNS:-}"
    [[ -z "$pick" ]] && pick="$last"
    printf '%s' "${pick:-$m}"
}

# True when the message is a plain lookup question: "qué es un calupoh", "who
# is X", "where is Y", or a bare follow-up to the previous turn ("Y calupet?").
# The small router model answered DIRECT to exactly these, and the answer model
# then guessed or said "N/A". With /web on, a who/what/where/when/which question
# is looked up; "how"/"why" explanations and questions addressed to the
# assistant itself ("qué opinas", "who are you") are left to the model.
web_query_is_lookup() {
    local q; q=$(printf '%s' "$1" | sed -E 's/^[[:space:]]*(¿)?[[:space:]]*//')
    printf '%s' "$q" | grep -qiE \
        '^(qu(e|é)|qui(e|é)n(es)?|what|who) (opinas|piensas|crees|eres|puedes|sabes|haces|me |te |do you|can you|are you|would you|should)' && return 1
    printf '%s' "$q" | grep -qiE \
        '^(qu(e|é)|qui(e|é)n(es)?|cu(a|á)l(es)?|d(o|ó)nde|cu(a|á)ndo|what|who|whom|which|where|when|wer|was|wo|wann|welche[rsn]?)[[:space:]]' && return 0
    # "Y calupet?" / "and the other one?": only as a follow-up to something.
    [[ -n "${_RECENT_TURNS:-}" ]] && printf '%s' "$q" | grep -qiE '^(y|and|und|et)[[:space:]]+[^?]{1,60}\?[[:space:]]*$' && return 0
    return 1
}

web_query_needs_search() {
    local query="$1" agent_on="${2:-}"
    if web_query_asks_for_web "$query"; then
        echo "SEARCH"; return 0
    fi
    if web_query_is_bare_web_demand "$query"; then
        echo "SEARCH"; return 0
    fi
    if web_query_is_lookup "$query"; then
        # In Agent mode "what is in my Downloads folder" is a local question.
        if [[ "$agent_on" != "ON" && "$agent_on" != "1" ]] || ! printf '%s' "$query" | grep -qiE \
            '(^|[^[:alnum:]])(mi|mis|my|carpetas?|folders?|archivos?|files?|directorios?|director(y|ies)|disco|disk|sistema|system|procesos?|process(es)?|puertos?|ports?|instalad[oa]s?|installed|ordner|dateien?|rechner|computadora|computer|mac|laptop|terminal|repo|branch|commit)([^[:alnum:]]|$)|[~/]|\.[a-z]{2,4}([^[:alnum:]]|$)'; then
            echo "SEARCH"; return 0
        fi
    fi
    # Not in Agent mode: there "today's downloads" is usually a local action,
    # and the model below gets the agent note to decide.
    if [[ "$agent_on" != "ON" && "$agent_on" != "1" ]] && web_query_has_recency_marker "$query"; then
        echo "SEARCH"; return 0
    fi
    local model
    model=$(router_model)
    local timeout="${WEB_ROUTER_TIMEOUT:-30}"

    # When Agent Mode is on the user can run local commands, so a "do X on my
    # machine/files" request is a LOCAL action, not a web query (#33).
    local agent_note=""
    if [[ "$agent_on" == "ON" || "$agent_on" == "1" ]]; then
        agent_note="
The user is in AGENT mode: they can run commands on their own computer (organize/move/read files, run tools). Treat a request to DO something on the machine or its files as a LOCAL ACTION → DIRECT, unless it must fetch something from the internet."
    fi

    # The last turns, so a bare follow-up ("Y calupet?") is read in context.
    local recent_note=""
    if [[ -n "${_RECENT_TURNS:-}" ]]; then
        recent_note="
Recent conversation, for context only (oldest first):
$(printf '%s\n' "$_RECENT_TURNS" | tail -n 4)
"
    fi

    local prompt="You are a router that decides whether a user message needs a LIVE WEB SEARCH to be answered well.

Answer SEARCH if answering needs fresh, real-time, or external facts: current events, news, weather, prices, stock/financial figures, sports scores, release dates, live status, or anything tied to 'today'/'now'/'latest'/'current', or specific recent data a language model likely does not know. ALSO answer SEARCH if fulfilling the request first requires DISCOVERING or researching WHAT to fetch (e.g. 'download some cat pictures' — you have to find images first).

ALSO answer SEARCH when the message asks about a specific NAME or TERM (a person, product, company, place, breed, brand, word) that is not common textbook knowledge, or that you do not recognize for certain: the user turned web search on, so look it up rather than guess. A short follow-up such as \"and X?\" continues the previous question: if that one was about looking something up, so is this one.

Answer DIRECT if a language model can answer from its own knowledge (jokes, creative writing, code, explanations of well-known concepts, math, translation, rewriting or summarizing text the user gave, opinions, small talk, textbook general or historical knowledge), OR if the request is an ACTION on the user's OWN computer or files that needs no research: organizing a folder, moving/renaming/reading local files, running a local command, inspecting the system. Downloading a SPECIFIC named resource from a URL you can construct without searching (a known release or ISO, or an explicit link the user gave) is such an action — the agent just fetches it with curl — so that is DIRECT, NOT search. Search is for finding facts or discovering which thing to fetch, never for running a download whose URL is already known.
$agent_note
Examples:
- \"organize my Downloads into folders by type\" -> DIRECT (local action)
- \"read ~/contract.pdf and summarize it\" -> DIRECT (local file)
- \"move all the invoices to a Facturas folder\" -> DIRECT (local action)
- \"download the Ubuntu Server 26.04 ISO into ~/Downloads\" -> DIRECT (known artifact, fetch with curl)
- \"download https://example.com/file.zip to ~/Downloads\" -> DIRECT (explicit URL)
- \"download cat images into ~/Downloads\" -> SEARCH (must first find WHICH images)
- \"latest USD/EUR exchange rate\" -> SEARCH (fresh data)
- \"what is a calupoh\" -> SEARCH (a name you may not know)
- \"and the xoloitzcuintle?\" -> SEARCH (follow-up about another name)
- \"explain how recursion works\" -> DIRECT (textbook concept)
- \"write a haiku about the sea\" -> DIRECT
$recent_note
Reply with ONLY one word: SEARCH or DIRECT.

User message: $query"

    # OLA_THINK=0: a one-word decision never needs visible reasoning.
    # OLA_FORMAT: pin the reply to exactly "SEARCH" or "DIRECT" so a chatty or
    #   reasoning model can't wrap it in prose and slip past the parse.
    local r OLA_THINK=0 OLA_FORMAT='{"type":"string","enum":["SEARCH","DIRECT"]}'
    r=$(ollama_chat_oneshot "$model" "$prompt" "$timeout") || { echo "SEARCH"; return 0; }
    # Lenient parse — only an explicit DIRECT skips the search. With the enum the
    # reply is a JSON string ("DIRECT"); the substring match covers that and a
    # bare word, and still defaults to SEARCH on anything unexpected.
    case "$(printf '%s' "$r" | tr '[:upper:]' '[:lower:]')" in
        *direct*) echo "DIRECT" ;;
        *)        echo "SEARCH" ;;
    esac
}

# Ask the model to split a user question into atomic search queries, one
# per line, up to DECOMPOSE_MAX_SUBS. $2 (optional) is a context file —
# the session prompt — that tells the decomposer WHAT to look up when the
# query itself is terse (a bare ticker). Falls back to echoing the
# original query on any failure, so /w always has something to search.
#
# DECOMPOSE_MODEL overrides the model just for this call — letting a
# small fast model split the question while a big one writes the final
# answer is often the right tradeoff. DECOMPOSE_MAX_SUBS caps how many
# searches a single question fans out into (default 8). For a big
# enumeration ("presidents of all 54 African countries") raise it, e.g.
# DECOMPOSE_MAX_SUBS=60 — it will run that many searches (slower, and
# heavier on your SearXNG), so it's opt-in rather than the default.

# Preferences for the DECOMPOSE step: mid-size models that still understand a
# domain (finance terms like "p/e", tickers, references) but load and run far
# faster than a 30B answer model. A 3B mangles "p/e de krka" into event tickets;
# the big answer model wastes ~2min cold-loading just to rewrite keywords into
# a search box. Mirrors router_model(): honor DECOMPOSE_MODEL, else the first
# installed preference, else the active model (always works, just slower).
DECOMPOSE_PREFERENCES=("llama3.1:8b" "llama3.1:8b-instruct-q8_0" "gemma4:e4b" "qwen2.5:7b")
decompose_model() {
    if [[ -n "${DECOMPOSE_MODEL:-}" ]]; then printf '%s\n' "$DECOMPOSE_MODEL"; return 0; fi
    local installed pref
    installed=$(ollama list 2>/dev/null | tail -n +2 | awk '{print $1}')
    if [[ -n "$installed" ]]; then
        for pref in "${DECOMPOSE_PREFERENCES[@]}"; do
            if printf '%s\n' "$installed" | grep -qxF "$pref"; then
                printf '%s\n' "$pref"; return 0
            fi
        done
    fi
    active_model
}

# Strip the chat wrapper from a request so what is left is what to search:
# "puedes buscar eso de Calupoh en la web?" -> "Calupoh". The original message
# is always searched as a safety net (#29), and searching the wrapper too
# ("puedes buscar … en la web") only pulls in pages about searching the web.
# Anything that is not such a request comes back untouched.
strip_search_request() {
    local q="$1" orig="$1" re hit=0
    local restore; restore=$(shopt -p nocasematch)
    shopt -s nocasematch
    q="${q#¿}"
    local place='((en|por) (la |el )?(web|internet)|en línea|en linea|online|on the (web|internet)|im (web|internet|netz))'
    # "can you search …" / "búscame …": a polite lead plus a search verb, or a
    # Spanish imperative. A bare English "search"/"find" is too often a noun.
    re='^[[:space:]]*((por favor|please|oye|hey)[,[:space:]]+)?(me )?(puedes|podrias|podrías|can you|could you|kannst du|könntest du)[[:space:]]+(buscarme|buscarlo|buscar|investigar|search for|search|look up|find|google|googlear)[[:space:]]+(.*)$'
    if [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"; hit=1
    else
        re='^[[:space:]]*((por favor|please|oye|hey)[,[:space:]]+)?(búscame|búscalo|buscame|buscalo|busca|investiga|googlea|look up|search for)[[:space:]]+(.*)$'
        if [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"; hit=1; fi
    fi
    re='^(y|and|und|et)[[:space:]]+([^?]{1,60})[?][[:space:]]*$'   # follow-up: "Y calupet?"
    if (( ! hit )) && [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[2]}"; hit=1; fi
    # "qué es un calupoh" / "what is a quokka": the question words find pages
    # about "qué" and "what"; the name alone finds the thing.
    re='^(qué|que|quién|quien|what|who|was|wer)[[:space:]]+(es|son|is|are|ist|sind)[[:space:]]+((un|una|el|la|los|las|a|an|the|ein|eine|der|die|das)[[:space:]]+)?([^[:space:]?]+)[[:space:]?]*$'
    if (( ! hit )) && [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"; hit=1; fi
    re="^${place}[[:space:]]+(.*)\$"                          # "… buscar en internet quién ganó"
    if (( hit )) && [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"; fi
    re="^(.*[^[:space:]])[[:space:]]+${place}[[:space:]]*(por favor|please)?[[:space:]?.!]*\$"
    if [[ "$q" =~ $re ]]; then q="${BASH_REMATCH[1]}"; hit=1; fi
    if (( hit )); then
        re='^(eso|esto|lo|aquello|that|this|the thing)[[:space:]]+(de|del|sobre|about|of)[[:space:]]+(.*)$'
        [[ "$q" =~ $re ]] && q="${BASH_REMATCH[3]}"
        re='^(.*[^[:space:]?.!])[[:space:]?.!]*$'
        [[ "$q" =~ $re ]] && q="${BASH_REMATCH[1]}"
        re='^(eso|esto|lo|it|this|that|das|es)$'
        [[ "$q" =~ $re ]] && hit=0                            # nothing left to search
    fi
    $restore
    if (( hit )) && (( ${#q} >= 2 )); then printf '%s' "$q"; else printf '%s' "$orig"; fi
}

# Drop the decomposer's padding. A small model asked for "up to 8 queries" tends
# to deliver 8: "Calupoh web search", "Calupoh website", "buscador Calupoh",
# "calupoh lyrics"… Each one is a wasted search and noise in the notes. Kept:
#   - queries built only from words of the request (or of the context, when
#     that is allowed) that are a real split: "apple stock price" and
#     "microsoft stock price", one per country, one per framework data point;
#   - failing such a split, at most $3 rewrites that add new words, and only
#     for a request long enough to be worth rewriting (3+ content words).
# Dropped: a query with no word of the request in it, a restatement of the
# request, a query contained in another one, and everything past the cap.
# $1 request · $2 context words allowed ("" = none) · $3 max rewrites. stdin → stdout.
prune_subqueries() {
    # Request and context go in through the environment: awk -v would choke on
    # their newlines and interpret their backslashes.
    PRUNE_QUERY="$1" PRUNE_CTX="$2" awk -v maxx="${3:-1}" '
    function toks(str, set,    n, i, w, parts, c) {
        for (w in set) delete set[w]
        str = tolower(str)
        # Fold accents: the model writes "accion" where the request says "acción".
        gsub(/á|Á|ä|Ä/, "a", str); gsub(/é|É/, "e", str); gsub(/í|Í/, "i", str)
        gsub(/ó|Ó|ö|Ö/, "o", str); gsub(/ú|Ú|ü|Ü/, "u", str); gsub(/ñ|Ñ/, "n", str)
        gsub(/[[:space:][:punct:]]+/, " ", str)
        n = split(str, parts, " "); c = 0
        for (i = 1; i <= n; i++) {
            w = parts[i]
            if (length(w) < 2 || w ~ /^[0-9]+$/ || (w in stop)) continue
            if (length(w) > 3) sub(/s$/, "", w)
            if (!(w in set)) { set[w] = 1; c++ }
        }
        return c
    }
    BEGIN {
        n = split("de la el los las un una unos unas en del al por para con sin que es son y o u a lo su sus the of to in on at for and or is are an as by with what who how was were el und der die das den dem ein eine von zu im ist mit wie was wer web search website online internet buscador buscar busqueda google sitio info informacion information", sw, " ")
        for (i = 1; i <= n; i++) stop[sw[i]] = 1
        nq = toks(ENVIRON["PRUNE_QUERY"], VQ); toks(ENVIRON["PRUNE_CTX"], VC)
    }
    {
        line[NR] = $0
        if (nq == 0) { keep[NR] = 1; next }
        nw[NR] = toks($0, W)
        inq = 0; known = 1; anchor = 0
        for (w in W) {
            words[NR] = words[NR] " " w
            if (w in VQ) { inq++; anchor = 1 }
            else if (w in VC) anchor = 1
            else known = 0
        }
        if (nw[NR] == 0 || !anchor) next
        if (known) { isknown[NR] = 1; if (inq == nw[NR] && inq == nq) dup[NR] = 1 }
        else if (nq >= 3) isextra[NR] = 1
    }
    function subset(i, j,    k, n, p, have) {      # words of i all in j?
        n = split(words[j], p, " "); for (k = 1; k <= n; k++) have[p[k]] = 1
        n = split(words[i], p, " "); for (k = 1; k <= n; k++) if (!(p[k] in have)) return 0
        return 1
    }
    END {
        for (i = 1; i <= NR; i++) {
            if (!isknown[i] || dup[i]) continue
            drop = 0
            for (j = 1; j <= NR; j++) {
                if (j == i || !isknown[j]) continue
                if (subset(i, j) && (nw[i] < nw[j] || j < i)) { drop = 1; break }
            }
            if (!drop) { keep[i] = 1; nkept++ }
        }
        # A rewrite only when the model produced no real split to search.
        if (!nkept) for (i = 1; i <= NR && extras < maxx; i++) if (isextra[i]) { keep[i] = 1; extras++ }
        for (i = 1; i <= NR; i++) if (keep[i]) print line[i]
    }'
}

decompose_query() {
    local query="$1" context_file="${2:-}"
    # What to search, without the "can you look up … on the web" around it.
    query=$(strip_search_request "$query")
    local max_subs="${DECOMPOSE_MAX_SUBS:-8}"
    # A single call, but with a big model it can take 30-120s — use the
    # long streaming timeout, not the meta one.
    local timeout="${DECOMPOSE_TIMEOUT:-${OLA_CURL_TIMEOUT:-600}}"
    # Prefer an installed mid-size model over the big answer model (see
    # decompose_model); DECOMPOSE_MODEL still overrides.
    local model; model=$(decompose_model)

    local context=""
    [[ -n "$context_file" && -s "$context_file" ]] && context=$(cat "$context_file")

    local prompt
    if [[ -n "${context//[[:space:]]/}" ]]; then
        prompt="You are producing web SEARCH QUERIES (NOT full sentences, NOT questions) for the user's CURRENT request.

Use the CONTEXT below — it holds the recent conversation and/or an analysis framework. Two jobs:
(a) RESOLVE REFERENCES: if the current request points back at earlier things (\"those\", \"them\", \"it\", \"that company\", \"all of them\"), figure out from the conversation what they are, and put the concrete names into the queries — never search the literal word \"those\".
(b) If the context is an analysis framework (e.g. a stock prompt asking for ROIC, P/E, moat), look up exactly those data points.

=== CONTEXT (recent conversation and/or analysis framework) ===
$context
=== END CONTEXT ===

STRICT RULES:
1. Produce up to $max_subs concise search queries.
2. 3 to 8 keywords each. NO question marks. NO full sentences. Think like someone typing into a search box.
3. If the request centers on one clear subject (a company, a person, a ticker), include that subject in every query — verbatim, do not drop or abbreviate it (e.g. \"3M\", not \"M\").
4. Each query targets a DIFFERENT data point or a different one of the resolved items.
5. PRESERVE NAMES EXACTLY. Copy every proper noun, brand/product name, domain, username, ticker or technical term character-for-character — NEVER translate, transliterate, spell-\"correct\", or localize them (e.g. keep \"claude.ai\" as \"claude.ai\", never \"claudia\"; keep \"PostgreSQL\", never \"Postgres SQL\").
6. Respond with ONLY the queries, one per line, no numbering, no bullets, no commentary.

Example — context says the conversation is about Kenya, Uganda and Burundi, and the request is \"current presidents of those countries\":
Kenya current president 2026
Uganda current president 2026
Burundi current president 2026

User request: $query"
    else
        prompt="Break the following user question into up to $max_subs short web search queries (3-8 keywords each, NO question marks, NO full sentences — think search box, not chatbot). PRESERVE NAMES EXACTLY: copy every proper noun, brand/product name, domain, username or ticker character-for-character — never translate, transliterate or spell-\"correct\" them (e.g. keep \"claude.ai\" as \"claude.ai\", never \"claudia\"). Respond with ONLY the queries, one per line. No numbering, no bullets, no commentary. If the question is already a single concise lookup, return just the original.

Question: $query"
    fi

    # OLA_THINK=0: the decomposer only rewrites keywords, never needs reasoning.
    # OLA_FORMAT: pin a {queries:[...]} object so the reply is a clean JSON array,
    #   not free lines a chatty or reasoning model can wrap in commentary.
    # OLA_THINK/OLA_FORMAT are read by _ollama_chat_payload via dynamic scope, so
    # the SC2034 "appears unused" below is a false positive.
    local content
    # shellcheck disable=SC2034
    local OLA_THINK=0
    # shellcheck disable=SC2034
    local OLA_FORMAT='{"type":"object","properties":{"queries":{"type":"array","items":{"type":"string"}}},"required":["queries"]}'
    if ! content=$(ollama_chat_oneshot "$model" "$prompt" "$timeout"); then
        printf '%s\n' "$query"
        return 0
    fi
    # Prefer the structured array; fall back to raw lines ONLY if the model ignored
    # the schema (reply is not a {queries:[...]} object — an older model, or an Ollama
    # without `format`), so decompose never breaks. A schema-compliant but empty
    # {"queries":[]} is a valid "nothing to split" answer: keep lines empty so the
    # original-query prepend below carries it, instead of leaking the raw JSON blob
    # as a junk search term.
    local lines
    if printf '%s' "$content" | jq -e 'type=="object" and has("queries") and (.queries|type=="array")' >/dev/null 2>&1; then
        lines=$(printf '%s' "$content" | jq -r '.queries[]?' 2>/dev/null)
    else
        lines="$content"
    fi
    local subs
    # The context's words may appear in a query only when the request leans on
    # it: an analysis framework, or a reference back to the conversation.
    local ctx_words=""
    if [[ "$context" == *"ANALYSIS FRAMEWORK"* ]] || printf '%s' "$query" | grep -qiE \
        '(^|[^[:alnum:]])(those|them|these|they|it|its|that|this|same|esos|esas|ellos|ellas|eso|esto|ese|esa|aquel|aquella|mismo|misma|diese[rnms]?|davon|dessen|deren)([^[:alnum:]]|$)'; then
        ctx_words="$context"
    fi
    subs=$(printf '%s\n' "$lines" | clean_subqueries "$max_subs" \
        | prune_subqueries "$query" "$ctx_words" "${DECOMPOSE_MAX_REWRITES:-1}")
    # Always search the user's ORIGINAL query verbatim too, as a safety net: the
    # decomposer (a small model) sometimes mangles a proper noun / brand / domain
    # — e.g. \"claude.ai\" → \"claudia ai\" (#29). Prepend the original and dedup
    # (case-insensitively) so the real terms are searched even if a subquery
    # drifted. Capped to \$max_subs.
    # A lone name goes out in quotes: unquoted, the engines "correct" a rare
    # word to a common one (calupet -> Calumet) and never find the real thing.
    local first="$query"
    [[ "$query" =~ ^[^[:space:]\"]{4,}$ ]] && first="\"$query\""
    {
        printf '%s\n' "$first"
        [[ -n "$subs" ]] && printf '%s\n' "$subs"
    } | awk '{ key=tolower($0); sub(/^[ \t]+/,"",key); sub(/[ \t]+$/,"",key) } NF && !seen[key]++' \
      | head -n "$max_subs"
}
