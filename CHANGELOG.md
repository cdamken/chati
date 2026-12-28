# Changelog

All notable changes to this project are documented here. The format is based
on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The version here tracks the **project/repo** as a whole. The `chati` CLI also
carries its own internal version (shown by `chati --version`).

## [1.43.3] - 2026-12-28

### Removed
- **The automatic "act" nudge added in 1.43.2 is gone, and so is
  `CHATI_AGENT_NUDGE`.** It re-prompted the model on its own when a reply talked
  about `[EXEC:]` instead of using it. Under `/sY` that could end in a command
  nobody asked for, and it added an environment variable for something `/s` and
  `/sY` already govern. The two instruction fixes from 1.43.2 stay: the model is
  told the truth about `/sY`, and a file listing does not count as having read
  the files.

## [1.43.2] - 2026-12-28

### Fixed
- **Shell mode: the model reads the files instead of explaining why it has not.**
  With `/sY` on, a question like "did you review the files?" got a long excuse:
  the model said it had only seen the file list, described the `[EXEC:]` tool
  instead of using it, told the user to press `y` at a prompt that never appears
  under `/sY`, and even sent them to a new session. Three changes:
  - The instructions now match the real state. Under `/sY` the model is told
    that commands run at once and nobody is asked; before, it was always told
    that every command is confirmed.
  - A new rule: a file listing is not the files. Asked whether it read them, the
    model says "not yet" in one line and reads them in the same reply. It may not
    explain the tool, ask which file to start with, or hand the job to someone
    else.
  - A safety net in the loop: when a reply talks about `[EXEC:]` or claims it has
    no access, chati tells the model once to act and lets it try again. The usual
    gate (`Execute?` or `/sY`) still applies. Turn it off with
    `CHATI_AGENT_NUDGE=0`.

## [1.43.1] - 2026-12-26

### Changed
- **`/m` opens the editor after 2 seconds instead of 5.** The pause that keeps
  the "Compose your message" banner readable was longer than it needed to be.
  Enter still opens the editor at once, and `CHATI_MULTI_DELAY` still tunes or
  disables it (whole seconds; `0` = no wait).

## [1.43.0] - 2026-12-23

### Added
- **OpenWebUI update awareness (#139).** `chati --upgrade` still deliberately
  leaves the OpenWebUI stack alone (a code update must never trigger an OpenWebUI
  DB migration the user never asked for), but it no longer leaves you guessing:
  after a successful upgrade, and once a day at startup, chati prints a one-line
  hint when the installed OpenWebUI is behind the latest PyPI release
  (`🆕 OpenWebUI X is available … Update: chati --upgrade-webui`). The check is a
  pure notice: short timeout, never blocks, and stays silent when there is no
  local OpenWebUI or PyPI is unreachable. Suppressed by `CHATI_NO_UPDATE_CHECK`.
- **`chati --upgrade-webui`.** Explicit, opt-in command to upgrade OpenWebUI in
  place to the latest PyPI release. Delegates to the same installer
  `setup.sh --services` uses, which snapshots the data/DB before touching
  anything (restore with `installer/install_webui.sh restore`). When OpenWebUI is
  running, it says to restart it, since the old version keeps answering until then.

## [1.42.21] - 2026-12-23

### Fixed
- **The input line no longer wraps early and overwrites itself after the window
  is resized.** readline (`read -e`) reads the terminal width once and then only
  follows a resize while a prompt is waiting, so a terminal RESIZED while the
  model was answering left the next prompt wrapping at the old width: typing
  past that old edge cut the line and redrew over the same row. Before each
  prompt chati now compares the live size (`stty size`) with the last one and,
  when it changed, sends itself the `SIGWINCH` readline missed. Setting
  `COLUMNS`/`LINES` is not enough on the bash 3.2 that macOS ships.

## [1.42.20] - 2026-12-22

### Fixed
- **A command with huge output no longer crashes chati.** In Shell mode the
  output of an `[EXEC:]` command was captured whole into a shell variable, and
  bash dies with "Segmentation fault" once a captured string passes 2 GB:
  `grep -ri X .` over a large home directory killed the whole session.
  `agent_run_capped` now sends the output to a file through a byte limit
  (`CHATI_AGENT_OUTPUT_MAX`, default 1 MiB). At the limit the command is
  stopped, the user sees a warning, and the model is told the output is
  incomplete and to run something narrower.

## [1.42.19] - 2026-12-18

### Fixed
- **`/web` no longer pads a question into 8 searches.** Asked for "up to 8
  queries", the decomposer model delivered 8: "Calupoh web search", "Calupoh
  website", "buscador Calupoh", "Calupoh online"… `prune_subqueries` now drops a
  query with no word of the request in it, a restatement of the request, a
  query contained in another one, and the wrapper's own words (web, search,
  online, buscador). Real splits stay: one query per named thing, per item a
  reference points at, per data point of an analysis framework.
- **The chat wrapper is not searched.** "puedes buscar eso de Calupoh en la
  web?" searches `"Calupoh"`; "Y calupet?" searches `"calupet"`; "qué es un
  calupoh" searches `"calupoh"`. A lone name goes out in quotes, because
  unquoted the engines "correct" a rare word to a common one (calupet →
  Calumet) and never find the real thing.
- **With `/web` on, not knowing means searching.** A who/what/where/when
  question, a follow-up ("Y calupet?") and a bare "use the web" ("SI OCUPAS
  WEB!", which now searches the question it is about) decide SEARCH without
  asking the small router model, in Agent mode too unless the question is about
  the local machine. And when the router did say "no search needed" but the
  reply is a non-answer ("N/A", "no tengo información", "I can't browse"), the
  turn is answered again with a search.

## [1.42.18] - 2026-12-18

### Fixed
- **Asking for a web search now gets one.** With `/web` on, the router that
  decides per message whether to search is a small model, and it answered
  DIRECT to "puedes buscar eso de X en la web?"; the reply then claimed it could
  not browse. A plain request for the web ("en la web", "en internet", "look it
  up", "search the web", "im Internet"…) now decides SEARCH without asking the
  model, in Agent mode too. Merely mentioning the web or Google does not.

## [1.42.17] - 2026-12-17

### Fixed
- **Cancelling a request can no longer leave the user turn behind.** `ola` armed
  its Ctrl-C/TERM handler just after appending the turn to the buffer, so a
  signal landing in between ended it without the rollback. The handler is now
  armed before the append.

## [1.42.16] - 2026-12-17

### Fixed
- **`/session` shows the real message count of the active session.** A live
  conversation exists only in its terminal's buffer until a switch or exit, and
  the list counted the history file, so the session you were in showed
  `(0 msgs)` however long the chat was. The list now counts the buffer for the
  active session, and for a session that is live in another terminal.

## [1.42.15] - 2026-12-09

### Fixed
- **`setup.sh --remove-all` removes the data home chati really uses.** It already
  deleted `~/.local/share/chati`, but it ignored `XDG_DATA_HOME` and a
  `CHATI_DATA_HOME` set in `.env`, so with either of those the saved
  conversations, per-terminal buffers, model choice and fine-tune logs stayed on
  disk. The path is now resolved the same way `lib_chat.sh` does, shown in the
  confirmation, and never removed when it points at `/` or the home directory.
  `setup.sh --model` writes the active model to that same resolved path. The
  README now lists the data home among the things `--remove-all` deletes (#127).

## [1.42.14] - 2026-12-09

### Fixed
- **`/web` always searches when the question asks for something recent.** With
  words like "latest", "today", "última", "hoy" or "heute" the router no longer
  asks the model whether to search; it did so inconsistently, sometimes
  answering "I have no internet access" with web search on.

## [1.42.13] - 2026-12-09

### Fixed
- **Internal model calls no longer put your prompt on a command line.** The
  one-shot call behind the web router, autorename and compress passed the whole
  request as a `curl` argument: visible in `ps`, and failing outright on a very
  long conversation. It now goes through a file and stdin, as in chati-linux.
- **`--upgrade` is no longer blocked by untracked files** in the checkout; only
  modified tracked files stop it.

## [1.42.12] - 2026-12-09

### Fixed
- **An explicit Ollama error no longer gets the "cold-loading / low on memory"
  hint.** When Ollama answers with an error (for example a model that cannot be
  loaded), chati shows that message and suggests re-pulling or switching model.
- **OCR via docr no longer picks another file's text.** With `factura.pdf` and
  `factura2.pdf` in one folder the fallback could attribute the wrong output.

## [1.42.11] - 2026-12-09

### Fixed
- **`/batch` no longer misreads file names that start with digits and a dash.**
  `10-K.txt` was parsed as range `10-` plus file `K.txt`. A range now needs a
  space after it, and `08-10` is read as decimal.
- **`/host https://…` survives a restart.** The scheme was dropped when saving to
  `.env`, so the next launch used plain http. `/host` also refuses arguments that
  are not a host, host:port or URL.
- **`/url` on a page with no extractable text reports an error** instead of
  sending "Could not extract text from this page." to the model as the page.
- **`/lang` only accepts exact language codes** (`/lang ..` was accepted).

## [1.42.10] - 2026-12-09

### Fixed
- **Deleting a session now deletes its fine-tune log too.** The per-session
  `finetune/<session>.jsonl` (full transcript plus the context sent) was left on
  disk after `/session delete`, and a rename orphaned it. It is now removed and
  renamed with the session, and the README documents the log and
  `CHATI_FINETUNE_LOG=0`.

## [1.42.9] - 2026-12-09

### Fixed
- **A conversation that is live in one terminal can no longer be deleted from
  another.** `/session rename --auto all` removes empty sessions, and a live
  conversation looks empty on disk (its turns are in that terminal's buffer). It
  now skips sessions another terminal has open, and switching sessions saves the
  buffer even if its history file has disappeared.
- **Two sessions created or renamed alike in the same minute no longer overwrite
  each other.** The second one gets a `_2` suffix.

## [1.42.8] - 2026-12-09

### Fixed
- **Shell mode refuses a proposed command that contains control characters.** A
  carriage return or an ANSI escape inside `[EXEC: …]` let the text shown at the
  "Execute? (y/N)" prompt differ from the command that ran. Such a call is now
  rejected (tabs are still allowed).
- **`agent_cmd_is_safe` no longer treats these as read-only:** `env <command>`,
  `find` with `-fprint`/`-fls` or a tab-separated `-delete`, `rg --pre`, and the
  mutating forms of `git branch` / `git tag` / `git remote`. This only affects the
  "may modify…" warning; every command still asks. The stale comment claiming
  safe commands run without a prompt is corrected.

## [1.42.7] - 2026-12-09

### Fixed
- **Cancelling a reply with Ctrl-C no longer leaves the cancelled message in the
  conversation.** `ola` appended the user turn before the request and only rolled
  it back on a failed request; Ctrl-C killed it before that, so the message stayed
  in the buffer and was sent as context on the next turn, where Shell mode could
  act on something the user had just cancelled. `ola` now rolls the turn back on
  INT/TERM and exits 130.

## [1.42.6] - 2026-12-09

### Fixed
- **`setup.sh --remove-all` no longer exits silently when Ollama is stopped.**
  Listing the models failed, and under `set -euo pipefail` the unguarded
  assignment ended the script before the confirmation was printed: no message,
  nothing removed. The listing is now guarded.
- **The `--remove-all` confirmation lists the models it will actually delete.** It
  listed whatever `OLLAMA_HOST` pointed at (possibly a remote) while the removal
  targeted the local server; both now use the local one.
- **`--remove-all` keeps other tools' files in `~/logs`.** It deleted the whole
  directory; it now removes only chati's, Ollama's, SearXNG's and OpenWebUI's log
  files, and the directory only if that leaves it empty.

## [1.42.5] - 2026-12-09

### Fixed
- **docr's internal AI queries no longer write into the live conversation.** The
  side-query set only `CHATI_DATA_HOME` to a scratch dir, but chati had already
  exported the live per-session paths (`MESSAGES_FILE`, `LAST_RESPONSE_FILE`, …)
  and those win over the defaults, so each "analyze these OCR words" turn was
  appended to the user's buffer. The child now runs without them (the model
  choice is still inherited).
- **docr no longer runs `./ola` from the current directory.** `find_chat_command`
  tried cwd-relative executables before the install's own, so starting chati
  inside an untrusted folder could execute a file from it. It now resolves only
  from `$OLA_DIR`, the `ola_chat` dir next to docr, and `PATH`.

## [1.42.4] - 2026-12-09

### Fixed
- **Shell mode runs the command the model wrote, not a TeX-prettified version of
  it.** The reply is prettified before it is stored, and an `[EXEC: …]` line is
  plain prose to the prettifier, so the command was rewritten before
  `extract_exec_cmd` read it: `awk '{print $1}'` became `awk '{print 1}'`, a
  `find … ! \( … \) -delete` lost its parentheses (changing what gets deleted),
  `backup_2` became `backup₂`, `HEAD^1` became `HEAD¹`. The prettifier now passes
  any line carrying `[EXEC: ` through untouched; prose around it is still
  converted.

## [1.42.3] - 2026-12-09

### Fixed
- **Shell mode no longer re-runs the previous command when the model call fails.**
  `send_and_capture` returns non-zero and keeps `LAST_RESPONSE` at the previous
  reply when Ollama dies, times out, or rejects an over-long prompt. The agent loop
  ignored that return code and parsed the stale reply again, so the same `[EXEC:]`
  ran once more: with `/sY` up to the 25-step cap without asking, with `/s` as a
  repeated prompt for a command already executed. The loop now stops the turn on a
  failed call.

## [1.42.2] - 2026-12-09

### Fixed
- **`chati --doctor` no longer reports an auth-protected SearXNG as down.** The
  probe hit each endpoint without credentials, so an instance behind Basic auth
  answered 401 and showed up as "no responde" while `/web` and `--search` (which
  do send `SEARXNG_USER`/`SEARXNG_PASS`) worked fine. The doctor now probes the
  way `/web` does (credentials to https endpoints only, through a 600 config
  file, never on argv) and tells a 401 ("pide credenciales") apart from an
  endpoint that does not answer.
- README version badge was left at 1.42.0 by the 1.42.1 release; it tracks
  `VERSION` again.

## [1.42.1] - 2026-12-08

### Fixed
- **The `/web` decomposer no longer searches a raw `{"queries":[]}` blob.** When a
  structured model legitimately answered with an empty array ("nothing to split"),
  the old fallback fed the raw JSON to `clean_subqueries` as a junk search term. The
  fallback to line parsing now fires only when the reply is not a `{queries:[...]}`
  object; a schema-compliant empty array is honoured, leaving just the original
  query to be searched.

### Internal
- **Shellcheck ratchet made green under shellcheck 0.12.0.** The `OLA_THINK` /
  `OLA_FORMAT` locals in `lib_web.sh` (read by `_ollama_chat_payload` via dynamic
  scope) now carry `# shellcheck disable=SC2034` to silence the false positive, and
  `setup.sh`'s ceiling rises to 4 for the SC2337 `grep -q` pipefail check that 0.12.0
  added (version drift, not a regression).

## [1.42.0] - 2026-12-07

### Changed
- **The `/web` router and the decomposer use structured outputs and skip
  thinking.** Both one-shots used to depend on the model formatting plain text,
  which a chatty or reasoning model breaks. The router now pins Ollama's `format`
  to an enum (`"SEARCH"`/`"DIRECT"`), and the decomposer pins a `{queries:[...]}`
  object read with `jq` (falling back to line parsing if a model ignores the
  schema, so it never breaks). The router, decomposer, autorename and compress
  one-shots now set `OLA_THINK=0`, so a reasoning model like gemma4 no longer
  burns ~1700 extra tokens and 6-8x the latency for a one-word decision or a
  keyword list. `ollama_chat_oneshot` learned two opt-in env vars, `OLA_THINK`
  and `OLA_FORMAT`, emitted only when set, so every other one-shot is unchanged;
  the meta calls set them locally so an interactive `/think` never leaks in.

## [1.41.0] - 2026-12-04

### Changed
- **`/m` (compose in `$EDITOR`) pauses on the banner before opening the editor.**
  The editor used to take over the screen instantly, hiding the "Compose your
  message… save & quit to send" instruction before you could read it. Now there
  is a short readable pause (default 5s) that you can skip by pressing Enter, or
  tune/disable with `CHATI_MULTI_DELAY` (seconds; `0` = no wait).

## [1.40.0] - 2026-12-03

### Fixed
- **Shell Mode no longer runs away.** With Shell Mode armed (`/s`, `/sY`) the
  agent loop had no brake: a small model could read a greeting as a filename
  (`hola` -> `[EXEC: cat hola]`), and when the user kept denying it just retried
  forever (one saved session denied `hola` 52 times). A `ls -R`/`cat biglog`
  could also overflow the context window, which on Ollama >=0.40 is a hard HTTP
  400 that aborts the turn. Fixes:
  - `agent_capability_prompt`: new rule 0 (a greeting / small talk / recall is
    answered in prose, no `[EXEC:]`, and a bare word is not a filename), read
    conversation history from context instead of the disk, rule 8 (respect a
    denial, no cosmetic retries), and the dead `/a` reference corrected to `/s`.
  - `agent_loop_limit_hit`: the autonomous loop now stops after
    `CHATI_AGENT_MAX_DENIALS` consecutive denials (default 3) or
    `CHATI_AGENT_MAX_STEPS` steps (default 25). The denial streak resets when a
    command actually runs.
  - `cap_model_output` default lowered from 100000 to **24000** chars (~6k
    tokens), sized for a 32768-token window; override with `OLA_EXEC_OUTPUT_MAX`.

## [1.39.0] - 2026-12-03

### Changed
- **All session commands now live under one grammar: `/session <sub>`.** The
  flat commands (`/sessions`, `/new`, `/switch`, `/back`, `/rename`,
  `/autorename`, `/delete`) are gone, replaced by `/session` (bare = list),
  `/session new [name]`, `/session change <idx|name>`, `/session back`,
  `/session rename [idx|name] <new>`,
  `/session rename --auto [idx|all|all-force]` and
  `/session delete [-y] <idx|name>`. `mola delete` grew a `-y`/`--yes` flag to
  skip the confirm; `mola list` now marks the active session with ▶ and the
  previous one with ◀.
- **Toggles follow YOU, not the session.** `FORCE_LANG`, web, think, shell (`/s`),
  auto-accept (`/sY`), voice and colors are now user-global and sticky: a session
  change never resets them, it just prints a one-line status banner
  (`▶ <sess> · lang es · web off · think off · shell on`). This removes the
  per-session settings overlay, the factory-reset-on-entry (#60), the
  carry-preferences-across-/new dance and the split `settings_write_defaults`
  writer — "sticky" is now the only behaviour.

### Safety
- Auto-accept (`/sY`) is the one toggle never written to disk: it stays armed for
  the rest of the run (across `/session new/change/back`) but a FRESH launch always
  starts with it OFF, so chati never auto-runs commands on startup without you
  arming it that run (U6). `save_user_settings` scrubs it on the way out.

## [1.38.8] - 2026-11-26

### Changed
- After OpenWebUI is upgraded from an existing version, the installer says how
  to get rid of a stale interface in the browser (hard reload, or clear the
  site's cache and service worker).

## [1.38.7] - 2026-11-26

### Fixed
- **`chati --upgrade` no longer upgrades or starts the third-party stack.** It
  re-ran the whole installer, so a one-line chati release also upgraded
  Homebrew packages, pulled a new SearXNG, moved OpenWebUI to the newest PyPI
  release (with its database migration) and started both services. A code
  update now leaves Homebrew package versions, Ollama, models, SearXNG and
  OpenWebUI exactly as they are. To update those too, on purpose:
  `./setup.sh --update --services`.
- **OpenWebUI opened on a login form for an account nobody can use.** A
  login-less database created before the `.loginless` marker existed was
  booted with authentication on, asking for the password of the built-in
  `admin@localhost` account. Such a database (that account and no other) is
  now recognised and kept login-less. A database with a real account keeps
  its own authentication, as before.

## [1.38.6] - 2026-11-26

### Changed
- **The default chat model is now `gemma4:26b-a4b-it-qat`** (~15 GB) instead of
  `gemma4:26b` (~17 GB). This is what a fresh install selects on a Mac with
  32 GB or more, what `DEFAULT_MODEL` falls back to when no model has been
  chosen yet, and the second of the two shared general models pulled next to
  `gemma4:31b`. An existing install keeps the model you already picked;
  nothing is removed. Force another one with `./setup.sh --model NAME`.

## [1.38.5] - 2026-11-26

### Security
- **SearXNG credentials are sent only to `https://` endpoints.** `SEARXNG_USER`
  / `SEARXNG_PASS` are one pair for the whole `SEARXNG_URLS` list, and they
  were attached to every entry, including a plain-http local instance, which
  put the password on the wire in clear text on each search and preflight.

### Changed
- Docs, examples and tests no longer name a real server: the SearXNG guide,
  the "not configured" hint, `.env.example` and two tests use placeholders.

## [1.38.4] - 2026-11-26

### Fixed
- **`chati --upgrade` failed with "git fetch failed"** on a checkout where any
  local tag differs from the remote one. The upgrade fetched every tag, and git
  refuses the whole fetch in that case. It now fetches only the release tag it
  is about to install.
- **The upgrade message showed `→ ??`** instead of the target version.

**If you are on 1.38.0 to 1.38.3 and the upgrade fails,** update once by hand
and later upgrades work again:
`git -C "$(dirname "$(readlink "$(command -v chati)")")" pull --ff-only`

## [1.38.3] - 2026-11-25

### Fixed
- **A 403 from Ollama is named as such.** An Ollama bound to loopback rejects a
  Host header that is not an IP, `localhost` or the machine's short hostname,
  for example a full `*.ts.net` name reached through `tailscale serve`. chati
  used to report this as "unreachable", as a timeout or as a missing model.
  `chati --status` and the chat path now say it is a 403 and suggest the short
  host name or the Tailscale IP.

### Changed
- Tests: a guard that fails when `VERSION` and `CHATI_VERSION` differ, and one
  that checks the helper-model pickers fall back to the chat model, never to an
  embedding model, on a box with only a chat model and an embedder.

## [1.38.2] - 2026-11-25

### Changed
- **Shell mode and auto-accept stay on once you turn them on.** `/new`,
  `/switch` and `/back` used to reset them, so you had to type `/s` or `/sY`
  again in every conversation. They now stay exactly as you left them until you
  turn them off. After each session change chati says so when they are armed,
  so an active auto-accept is never silent. They are still never saved as
  global defaults.

## [1.38.1] - 2026-11-25

More fixes from the code review: OCR, hints when Ollama runs on another
machine, and two limits.

### Fixed
- **docr: PDFs of 10 or more pages were combined out of order** (1, 10, 11, 2).
  Page files are now zero-padded, and an empty result is reported as a failure
  instead of "Done".
- **docr: the detected language was never used.** The detection captured its
  own progress output, and the OCR ran with the previous language anyway.
- **docr: the AI quality and language checks sent the model a temp-file path**
  instead of the text, and added those turns to the live chat session.
- **docr: the olmocr2 engine failed on real scans** because the image was
  passed on the command line. It now goes through a file.
- **Hints are aware of a remote Ollama.** Against a remote endpoint chati no
  longer says `ollama serve` or `ollama pull` as if it were local, and
  `chati --status` reports whether the remote is reachable instead of "stopped".
  The dead `/ollama` reference is gone.
- **OpenWebUI backup** copies the data folder contents portably.
- **The model preload has a connect timeout,** so an unreachable remote no
  longer hangs for minutes.
- **Huge Shell-mode output is capped** before it is sent back to the model.

### Changed
- The docr tests run as part of the main test suite.

## [1.38.0] - 2026-11-25

Fixes from a full code review of chati and its Linux sibling, plus an upgrade
that installs the release it announces.

### Changed
- **`chati --upgrade` installs the release tag.** It used to `git pull` the tip
  of the branch once a newer release existed, so commits pushed after the tag
  were installed too. It now fetches tags and fast-forwards to `v<latest>`,
  staying on the branch you were on.
- **`chati --upgrade` refuses to drop your commits.** If the checkout has
  commits that are not in the release tag, it stops and lists them instead of
  moving past them.
- **`chati --upgrade` no longer re-pulls models** unless you pass `--model`.
- **`/new` keeps your preferences;** only Shell mode and auto-accept reset.

### Fixed
- **`/models` said "Ollama is not running" while chat worked.** Child processes
  re-read `.env` and pointed the `ollama` CLI back at the configured host after
  a fallback to local. `OLLAMA_HOST` now follows the resolved `OLLAMA_API`; a
  bind-all `0.0.0.0` / `[::]` is left as is for `ollama serve`.
- **`chati --doctor` and `--status` probed localhost** when `.env` only set
  `OLLAMA_HOST`. They now derive the endpoint the same way the chat does.
- **A failed turn reused the previous answer.** With Shell mode and `/sY` that
  re-ran the last command in a loop when Ollama went away mid-session.
- **A `*` or `?` in a normal message was expanded against the current folder,**
  which could send unrelated files to OCR.
- **Conversations were only saved on `/bye`.** Ctrl-D and closing the window
  now save too.
- **Ctrl-C during web research or OCR** now cancels the turn instead of calling
  the model anyway.
- **`/url` always waited the full timeout,** even when the page loaded at once.
- **`/voice <name>`** is honored; **`/host forget <ip>`** works with an address.
- **The Shell-mode prompt went stale** on `/file`, `/url`, `/ocr` and `/batch`.
- **Rollback of a failed first message** failed on macOS (`head -n 0`).
- **`setup.sh --model X`** wrote the active model to a file nothing reads.
- **`setup.sh --remove-all`** could delete models on a remote Ollama; it now
  always targets localhost.
- **Auto-renamed sessions** ending in `_summary`, `_prompt` or `_settings`
  disappeared from the list.
- **A killed background compaction** left a lock that blocked compaction for
  that session for good. The lock now records its PID.
- **Falling back to a local model** could pick an embedding model.
- **prettify** no longer mangles `_digit` in filenames, versions and identifiers.
- Error messages no longer point to the retired `ailocal` command.

## [1.37.0] - 2026-10-22

Commands are dashed again. A command carries a `--`; a bare word is reserved
for a parameter you pass (none defined yet, but the slot is kept free).

### Changed
- **Every command takes a dash:** `chati --install`, `--upgrade`, `--webui`,
  `--stop`, `--status`, `--doctor`, `--search <query>`, `--check-update`, plus
  `--help`/`--version`. This replaces the dashless verbs from 1.36. The rule is
  simple: with a dash it's a command, without a dash it's data for a command, so
  the bare-word position stays open for a future parameter.
- A known command typed without its dash (e.g. `chati status`) now prints a
  one-line pointer to the dashed form and exits non-zero; a bare word that is no
  command is rejected the same way; neither ever drops you into the chat REPL.
  Only a bare `chati` with no arguments starts the interactive chat.
- The dispatcher resolves `--name` to `libexec/chati-name`; docs, help text and
  the README are updated throughout. The README's stale `ailocal` sections (gone
  since 1.36) are rewritten to the three-command model, with manual equivalents
  for the dropped server conveniences (LAN exposure, autostart, keep-awake).

### Note
- This is the last release reachable with the dashless `chati upgrade`: run it
  on a 1.36 box to pull this update; afterwards the command is `chati --upgrade`.

## [1.36.2] - 2026-10-22

### Fixed
- **A removed dashed flag no longer silently launches the chat.** On a machine
  already on 1.36, typing the old `chati --upgrade` (or `--update`, `--install`,
  `--doctor`, `--search`, `--status`, `--stop`, `--webui`) fell through the flag
  parser and started the interactive REPL instead of doing anything. Any
  unrecognized leading-dash argument now prints a one-line pointer to the
  dashless verb (e.g. `use: chati upgrade`) and exits non-zero, and an unknown
  `--flag` is reported as such. The dashless verbs themselves are unchanged.

## [1.36.1] - 2026-10-22

### Fixed
- **SearXNG install now has uv own the Python too.** `install_searxng.sh` runs
  `uv python install 3.12` before building the venv, so a later `brew autoremove`
  can't delete the interpreter out from under it. This is the same robustness fix
  1.36.0 added for OpenWebUI, and it is the breakage that left granian pointing at
  a missing `python@3.12`. Re-run the installer to repair an already-broken venv.

## [1.36.0] - 2026-10-22

One command, three services, no `ailocal`. chati now manages the whole local
stack itself, and the old `ailocal` service manager is gone.

### Added
- **A single `chati` entry point with a git-style dispatcher.** `chati <word>`
  runs `libexec/chati-<word>`, so subcommands stay small and there is no monolith.
- **Three service commands, by design the only ones you need:**
  - `chati webui` starts the browser UI (and Ollama under it).
  - `chati stop` stops OpenWebUI, SearXNG, and Ollama.
  - `chati status` reports all three, read-only.
  Ollama starts on demand when you launch chati; SearXNG starts on demand when
  you use `/web`. There is deliberately **no** manual start/restart for them.
- **`chati install` and `chati upgrade`** (both dashless): one front door to
  `setup.sh` for first install and for pulling + applying the latest release.
- **`chati doctor`** for a quick health check of the stack.
- **`installer/install_webui.sh`** now owns the OpenWebUI venv install/upgrade,
  plus `backup` and `restore` (integrity-checked before overwriting live data).
  uv now **owns the Python** (`uv python install 3.11`), so a later
  `brew autoremove` can't delete the interpreter out from under the venv.

### Removed
- **`ai_local/ailocal` is deleted.** Its OpenWebUI install/backup/restore moved
  into `installer/install_webui.sh` (ported verbatim: external `DATA_DIR`, secret
  key outside the repo, backup-before-upgrade). Its LAN-exposure and keep-awake
  extras are dropped as outside the three-command model.
- **Dashed command aliases are gone:** use `chati upgrade` (not `--update` /
  `--upgrade`), `chati status`/`chati stop` for services, and `chati search`
  stays as the headless query. This is the last release where `chati --upgrade`
  still works, since updating *to* 1.36 runs the old code.

### Changed
- `/web` auto-start and `setup.sh` now drive SearXNG and OpenWebUI through the
  new commands and `chati_start_searxng`, not through `ailocal`.

## [1.35.0] - 2026-10-21

### Added
- **`/web` now auto-starts a local SearXNG that's down.** Toggling `/web` runs
  the backend preflight; if a configured endpoint is local (localhost/127.0.0.1)
  and not answering, chati starts it and re-checks instead of refusing the mode,
  the same way it already auto-starts a local Ollama. A remote-only config is a
  no-op (a cloud SearXNG can't be started from here). The headless `chati search`
  stays a pure query.
- **A shellcheck ratchet lint stage in the test suite.** `shellcheck -x -S warning`
  runs over the bash entry points and fails if any file rises above a per-file
  ceiling, so warning-level regressions can only come down. Skips with a notice
  when shellcheck isn't installed (it's a dev-only tool).

### Fixed
- **`setup.sh --client HOST --searxng URL` now actually sets the client's
  SearXNG.** The arg parser had `--searxng` twice in its `case`; the first arm
  shadowed the second, so the URL was never captured (shellcheck SC2221/2222).

### Removed
- **Dead `GraphPdfOcr.groovy` reference implementation and the `groovy`
  dependency.** No script invoked it (`docr/docr` is the real OCR engine). A new
  bash-only guard in the test suite flags any scripting runtime (python/perl/
  ruby/node/php/groovy) invoked from the shipped shell scripts outside a small
  allowlist.

## [1.33.2] - 2026-09-24

### Changed
- **`/s` now asks `Execute? (y/N)` for EVERY command, read-only ones included.**
  Verification mode used to auto-run whitelisted read-only commands (`ls`, `find`,
  `grep`, `git status`…) with no prompt, so `/s` often executed things without
  asking — surprising, since its whole point is that you approve each command.
  Now every proposed command waits for your `y` in `/s`; commands that could
  modify files, processes, network or system still show a `⚠️` warning first, so
  the risky ones stand out. `/sY` is unchanged: it runs everything without asking.
  The read-only classifier stays, but now only decides whether to show the
  warning, never whether to skip the prompt (`CHATI_AGENT_CONFIRM=all` is gone —
  confirming every command is the default).

## [1.34.1] - 2026-10-14

### Fixed
- **"Thinking: OFF" now actually disables the model's reasoning, fixing an
  intermittent "Empty response" with reasoning models (e.g. `gemma4:26b`).** A
  reasoning model thinks by default and splits its output into a `thinking`
  channel plus `content`; `ola` reads only `content`. With Thinking OFF the
  payload previously *omitted* the `think` flag, so the model still reasoned and,
  under a tight `num_predict` or a long context, could spend its whole budget
  thinking and return empty content — which chati surfaced as
  `Empty response from <model>. The model may be overloaded or misconfigured.`
  `ola` now always sends `think` explicitly (`false` when OFF), so the answer
  lands in `content`. Harmless on non-reasoning models. (#86)

## [1.34.0] - 2026-10-07

### Added
- **`docr` now has a selectable OCR engine (`-e/--engine`).** `tesseract`
  (default) keeps the old behavior; `vision` runs Apple Vision via the bundled
  `ocrvision` binary (best character accuracy on accents/photos, reads PDF/HEIC
  directly); `olmocr2` runs a local Ollama vision-LLM that reconstructs tables
  and structure as text (for dosage tables and layout-heavy scans). Non-tesseract
  engines skip tesseract's multi-profile DPI search, so they don't pay for probing
  they can't use. `-o/--output <dir>` writes OCR files to a chosen directory
  instead of an `OCR_OUTPUTS` folder next to the input, keeping artifacts out of
  an indexed corpus tree.

### Fixed
- **Auto-OCR no longer hijacks a turn that merely mentions a folder.** Naming a
  folder in a message with no read/OCR intent (a code review, or an output dir
  like `~/Downloads`) expanded it to its image/PDF files, and the "too many to
  OCR automatically" guard fired on the file count alone. The count guard now
  lives inside the read/paths-intent branch, and a `no_folders` mode feeds the
  "named but not OCR'd" hint only files named explicitly — so a folder mentioned
  in passing is left alone.
- **The per-session shell/auto-accept reset notice is now unmissable.** Changing
  sessions resets `/s`/`/sY` to the new session's baseline (OFF) by design, but
  the one-line notice was easy to miss, so users blamed whatever command they ran
  next. The notice now names the cause (you armed it in the session you left) and
  the fix (`/s` here, or `/back` to return to the armed session). No behavior
  change.

## [1.33.1] - 2026-09-23

### Fixed
- **`web_search` now retries an intermittent empty/rate-limit before giving
  up.** The upstream engines a SearXNG instance depends on cycle in and out of
  soft blocks over the *same* query: a request comes back empty or throttled
  and then succeeds seconds later. That made `--search` unreliable for
  automated callers, who saw a transient empty as a final "nothing found". When
  a pass yields no real hits (a genuine/soft empty or an `Error:`), `web_search`
  now waits and retries, up to `WEB_SEARCH_RETRIES` times (default 2 → 3 passes)
  with a short growing backoff (`WEB_SEARCH_RETRY_DELAY`, default 2s). A pass
  with real hits returns at once, so a healthy query pays nothing; a
  misconfiguration error is never retried. Set `WEB_SEARCH_RETRIES=0` to restore
  the old single-pass behavior. The single-pass logic moved unchanged into
  `_web_search_once`.

### Added
- **`chati --search` prints a `served by: <engines>` audit line to stderr.**
  Parsed from the `[engine]` tags of the hits, so a caller can tell broad
  coverage from a single thin surviving engine (e.g. only `bing news` when the
  rest are IP-blocked). `stdout` stays results-only.

## [1.33.0] - 2026-09-23

### Added
- **The installer ensures three shared models by default**, so every machine
  in a multi-host pool runs the *same* models and work can be routed to any
  box with comparable output: `gemma4:31b` (dense, max-quality general model),
  `gemma4:26b` (faster MoE alternative) and `bge-m3` (RAG embeddings). These
  are pulled alongside the RAM-selected chat model and the `/web` helpers.
  - **Exact tags matter:** the installer pulls `gemma4:31b`, *not*
    `gemma4:31b-it-qat` (a different, quantized model). Tooling that asks for
    `gemma4:31b` gets that exact tag.
  - **RAM guard:** the two `gemma4` models (~37 GB together) are auto-skipped
    below 24 GB of RAM. A ~19 GB model can't load without headroom, so pulling
    it would just waste disk. `bge-m3` (~1.2 GB) is always pulled.
  - **New flags:** `--no-extra-models` pulls only `bge-m3` alongside the chat
    model (skips the big pair); `--force-models` pulls the big pair even on a
    low-RAM box. The setup summary and `--help` document the sizes.

## [1.32.2] - 2026-09-23

### Fixed
- **`chati --search` no longer reports a broken backend as "No results
  found."** When SearXNG answered `HTTP 200` with an empty result set *because
  every engine was unavailable* (CAPTCHA / IP ban / rate-limit — the
  `unresponsive_engines` list was non-empty), chati printed `No results found.`
  and exited `0`, indistinguishable from a genuine empty. A consumer (a
  pipeline, another agent) could not tell "searched, found nothing" from
  "search is down" and kept running on empty context. A new
  `_searxng_render_body` classifies an empty result set: engines answered →
  genuine empty (`No results found.`, rc 0); engines were unavailable →
  degraded backend (an `Error:` line naming the dead engines, rc 2) which then
  fails over to the next endpoint. A real hit is never downgraded, even when
  some engines were throttled.
- **`chati --search` now carries the outcome in its exit code.** `0` when the
  search actually ran (real hits *or* a genuine empty), `3` when the backend was
  broken (all engines down / rate-limited / transport error). The diagnostic
  `Error:` line goes to `stderr` so `stdout` stays results-only. Previously
  `--search` always exited `0`, so a pipeline could not detect a dead search.

## [1.32.1] - 2026-09-21

### Fixed
- **`/web` no longer sends a file download through the research pipeline.** The
  auto-web router (`web_query_needs_search`) was told to answer SEARCH for
  anything that "must fetch something from the internet, even when saved
  locally", so "download the Ubuntu Server ISO into Downloads" got routed to the
  SearXNG + RAG pipeline, which decomposed the order into 8 search queries and
  returned nothing (it is a research tool, not a downloader). The router now
  treats downloading a specific named resource from a URL it can construct
  without searching (a known release/ISO, or an explicit link) as a local fetch
  action (curl) → DIRECT; SEARCH stays for finding facts or discovering *which*
  thing to fetch (e.g. "download some cat pictures").

## [1.32.0] - 2026-09-15

### Changed
- **`chati --update` now applies the code it pulls.** It used to `git pull` and
  stop, so any change that needed setup (config, wiring, service tweaks) never
  landed until the user remembered to re-run `setup.sh` by hand — the gap behind
  "I updated but nothing changed". After a pull that actually moves HEAD, it now
  runs `setup.sh --update` to apply the change; if the pull brought nothing new
  it says so instead of claiming an update. A thin-client install (remote Ollama)
  is detected and skips the server-side setup, since the pull is all it needs.
- **`setup.sh --update`: re-apply respecting the installed profile.** A new mode
  that re-applies config/wiring and updates only the components already present
  (OpenWebUI/SearXNG touched only if installed), so a re-apply never turns a
  `--minimal` or `--client` box into a full one. The initial install is unchanged.
- **`setup.sh` no longer force-reinstalls OpenWebUI on every run.** The webui step
  was `ailocal upgrade webui --force`, which wiped and rebuilt the venv every time
  and made re-running setup slow. It now uses `ailocal upgrade webui` (a fast
  no-op when PyPI has nothing newer); `--force` is opt-in via `setup.sh
  --force-webui`. This is what makes the new `chati --update` → apply flow cheap.

## [1.31.4] - 2026-09-15

### Changed
- **`chati --version` now matches the repo/release version again.** The CLI's
  internal `CHATI_VERSION` had lagged behind the project `VERSION` (a release that
  only touched `setup.sh` left the binary unchanged), so `chati --version` printed
  an older number than the installed release. Across a fleet of machines that made
  it hard to tell which version each box was really on. Both numbers are bumped
  together here and kept in lockstep from now on.

## [1.31.3] - 2026-09-15

### Added
- **`setup.sh` writes a full install transcript to `~/logs/chati_install_<timestamp>.log`.**
  The console scrolls and callers often pipe the installer through `tail`, so the
  early steps — including which models `ollama pull` fetched and by which step —
  used to be unrecoverable after the fact. The whole install (every step, every
  pull, every warning) is now teed to a timestamped logfile, and its path is
  printed at the end. This is what let us confirm a clean install pulls only the
  chat model plus the two `/web` helpers, so a stray `nomic-embed-text` came from
  an outside client hitting an Ollama that a leaked `OLLAMA_HOST=0.0.0.0` had left
  exposed — not from the installer. Uninstalls are not logged (`--remove-all`
  wipes `~/logs`).

## [1.31.2] - 2026-09-15

### Fixed
- **OpenWebUI stays login-less across reboots.** A login-less database that
  ailocal created itself now keeps `WEBUI_AUTH=False` on every restart. Before,
  OpenWebUI defaults `WEBUI_AUTH` to `True` when it's unset, and the autostart
  LaunchAgent runs a bare `ailocal start` (no env), so on the next reboot an
  existing DB silently got the login wall back — the recurring "why is OpenWebUI
  asking me to log in again", with a `401` on `/ollama/api/tags` and no way in.
  `startwebui` now drops a `.loginless` marker beside the DB the first time it
  goes login-less (fresh DB, or an explicit `WEBUI_AUTH=False`) and re-applies
  `WEBUI_AUTH=False` whenever that marker is present. Pre-existing auth DBs
  without the marker are untouched, and an explicit `WEBUI_AUTH=…` in the
  environment still wins. (ailocal 3.2.1)

## [1.31.1] - 2026-09-15

### Fixed
- **`/new` and `/switch` now announce when Shell/auto-accept is turned OFF.**
  Each session keeps its own settings (#60), so starting or switching sessions
  resets Shell mode and auto-accept to that session's baseline — a deliberate
  safety default so a fresh session never inherits an armed `/sY` from the
  previous chat. But the reset was **silent**: after `/sY` then `/new`, users
  believed shell mode was still on, and their next request was answered by a
  plain chat model that (correctly) said it had no disk access. The session
  change now prints `🐚 Shell mode is OFF in this session (/s to enable)` (or the
  auto-accept equivalent) so the state is never a surprise.

## [1.31.0] - 2026-09-02

### Added
- **Self-update: `chati --update` and `chati --check-update`, plus a once-a-day
  startup notice.** All bash + curl + (jq or grep). `--check-update` compares
  your version to GitHub's latest **release** and prints whether a newer one
  exists; `--update` updates the checkout with `git pull --ff-only` (refuses if
  you have local changes, and prints the tarball URL when it isn't a git
  checkout). At startup chati checks at most once per day (short timeout, cached
  under `STATE_DIR`) and, if a newer release is out, prints one line pointing to
  `chati --update`. Opt out with `CHATI_NO_UPDATE_CHECK=1`; target a fork with
  `CHATI_REPO=owner/name`. Version compare is numeric (`1.9.0` < `1.10.0`).

## [1.30.0] - 2026-09-02

### Changed
- **Don't force OCR — route a file request by intent (#66).** Auto-OCR used to
  fire whenever you named image/PDF files and OCR'd them regardless of intent
  (slow, and big PDFs built multi-MB prompts). Now: compare / dedupe / size /
  date gives a metadata table (size, modified, SHA-256) plus a real text diff
  when files carry extractable text (no OCR; identical SHA-256 = duplicate);
  read / analyze / extract or a bare file drop still OCRs; a file named with no
  read/compare intent shows its metadata and offers `/ocr` instead of silently
  OCR-ing.

## [1.29.1] - 2026-09-02

### Fixed
- **A big OCR message no longer hits `ARG_MAX` (#65).** OCR-ing many files builds
  one message that can be several MB; passed to `ola` as an argv it exceeded
  macOS's 1 MB `ARG_MAX` and died with "Argument list too long". chati now writes
  the message to a temp file (`OLA_MESSAGE_FILE`) and `ola` reads it, encoding the
  turn with `jq --rawfile` instead of `--arg`.

## [1.29.0] - 2026-08-12

### Changed
- **Two client tiers now (both use a remote Ollama, run no local server/models/
  WebUI):**
  - **`--client [HOST] [--searxng URL]`** is now the **full** client: chat +
    **local OCR** (Apple Vision + tesseract/poppler/imagemagick/ghostscript/
    groovy, so `/ocr` and `/file` on images/PDFs work) + `/web` pointed at a
    remote SearXNG (`--searxng http://heather:8890`, saved as `SEARXNG_URLS`).
    The AI steps of `/web` run on the remote Ollama. No local SearXNG service.
  - **`--client-minimal [HOST]`** is the previous bare thin client: only
    `curl`, `jq`, `lynx` and the `ollama` CLI. Chat only (no OCR, no `/web`).
    Smallest footprint for old / low-disk machines.
  - New `--searxng URL` flag writes `SEARXNG_URLS` to `.env` (usable with
    `--client`). `/web` never needs a *local* SearXNG — it's a URL you point at.

## [1.28.0] - 2026-08-12

### Added
- **`./setup.sh --client [HOST]` — a thin-client install for old / low-disk
  machines.** Installs ONLY what the chat path needs — `curl`, `jq`, `lynx` and
  the `ollama` CLI (tens of MB) — and points chati at a **remote** Ollama. No
  local Ollama server, no models pulled, no OpenWebUI, no SearXNG, and none of
  the OCR stack (groovy/JVM, python, tesseract, imagemagick, ghostscript,
  poppler). `--client heather` writes `OLLAMA_HOST=heather:11434` to `.env` and
  checks reachability; omit HOST and set it later with `/host`. (`--minimal`
  still installs the full Homebrew deps — it only skips the OpenWebUI/SearXNG
  services — so `--client` is the one to use when disk is tight.)

## [1.27.2] - 2026-08-11

### Fixed
- **`/lang ar` (and hi/ja/ko/zh) now reliably answers in that language.** The
  forced-language directive injected the bare code ("Respond ONLY in ar"), which
  small models sometimes read as a stray token and answered with one odd English
  word ("point") instead of switching. Every supported code now maps to its full
  English name in the directive ("Respond ONLY in Arabic"), so the instruction is
  unambiguous. es/de/fr/pt/it/ru/en were already mapped; this adds ar, hi, ja,
  ko, zh.

## [1.27.1] - 2026-08-11

### Fixed
- **Each chat truly keeps its own settings now — a new/switched session no
  longer inherits the previous one's toggles (#60).** Per-session settings
  (#37) saved correctly on leave, but `load_active_settings` didn't reset to a
  baseline first, so a `/new` (or `/switch`/`/back` into a session with no saved
  settings, and no global `/defaults`) kept the toggles from the session you
  just left. Loading is now layered — **factory reset → global defaults → this
  session's own settings** — captured from a one-time snapshot of the built-in
  values at startup. A fresh session starts clean (and never silently keeps
  Shell / auto-accept armed from a previous one); returning to a saved session
  restores exactly its settings.

## [1.27.0] - 2026-08-11

### Changed
- **`/host` is now the single command for Ollama endpoints.** It absorbed
  `/ollama`: `/host` lists discovered + saved servers (localhost + Tailscale
  peers) with versions and the current default; `/host <n|name|local>` sets the
  default (saved to `.env`); `/host <n|name> session` switches for this run only
  (not saved); `/host forget <n|name>` drops a saved one. A bare host still
  defaults to `:11434`.

### Removed
- **Dropped legacy command aliases and the retired-name notices** (single-user
  cleanup, no migration path needed): `/ollama` and `/endpoint` (use `/host`),
  `/prompt` (use `/persona`), `/colors` (use `/color`), and `/agent` / `/a` /
  `/aY` (use `/shell` / `/s` / `/sY`). The designed word+short-form pairs stay:
  `/file`+`/f`, `/batch`+`/b`, `/talk`+`/t`, `/web`+`/w`, `/shell`+`/s`.
- **Removed the old `~/chat` → `~/chati` folder migration** from `setup.sh` and
  the README (the rename is long done; nobody runs the old path).

## [1.26.2] - 2026-08-11

### Changed
- **`ailocal lan on` now enables auto-heal automatically** (and `lan off`
  disables it). Exposing Ollama on the network is exactly when the sleep/wake
  bind-wedge bites (#55), so the self-healer that keeps remote clients from
  losing the server after the Mac naps is now coupled to LAN exposure instead of
  being a separate step you had to know about. `setup.sh` does **not** expose
  Ollama by default (it has no auth); its final summary points to `ailocal lan
  on` for those who want to serve other machines, noting it also turns on
  auto-heal.

## [1.26.1] - 2026-08-11

### Fixed
- **chati no longer hangs at startup when `.env` points at an unreachable
  Ollama.** If a saved `OLLAMA_HOST` (via `/host`) named a remote box that was
  down, startup tried to launch a LOCAL `ollama serve` and wait for it — but
  with `OLLAMA_HOST` set to a remote address the server can't even bind, so the
  readiness loop spun and the session appeared frozen right after the banner
  (`🚀 Starting 'ollama serve'…`). Now startup detects a remote endpoint and,
  instead of starting a local server, **falls back to localhost when it
  answers** (so chats keep working) or prints a clear note and continues —
  never blocks. Point back at the remote with `/host <name>` once it's up.

## [1.26.0] - 2026-08-11

### Added
- **`ailocal autoheal` — self-heal Ollama's LAN/Tailscale bind after a
  sleep/wake (#55).** After the Mac sleeps and wakes (or Ollama auto-updates in
  the background), the daemon can keep running yet stop accepting on the real
  interfaces while `localhost` still works, so remote clients get `connection
  reset` / `empty reply` even though `pgrep` says Ollama is up. `ailocal
  autoheal on` installs a LaunchAgent that probes reachability off-localhost
  every 120s (configurable via `AUTOHEAL_INTERVAL`) and restarts Ollama when the
  bind is wedged; launchd also fires it right after wake, so it recovers within
  one interval. `ailocal heal` runs the check once by hand. No-op unless `ailocal
  lan on` is set.

### Changed
- **`/model` / `/models`.** `/models` is now accepted as an alias of `/model`
  (it used to say "Unknown command"). When the active Ollama endpoint is
  **remote** and unreachable, the error now says the remote machine is
  asleep/unexposed and points to `/ollama` or `/host local`, instead of the
  misleading "start it with ailocal startollama" (which only applies locally).

## [1.25.5] - 2026-08-11

### Changed
- **`/host` and `/ollama` default the port to 11434 consistently.** A bare host
  already worked (`/host heather` → `heather:11434`); now a full URL with a
  scheme but no port does too (`/host http://heather` used to hit `:80`, now
  `heather:11434`). An explicit port or a URL with a path is left untouched.
  Help text for `/host` now spells out the default.

## [1.25.4] - 2026-08-08

### Fixed
- **A cold big model no longer trips the streaming stall guard (#50).** The guard
  aborts a stream after ~300s under 1 byte/sec, but a cold-loading big model
  (e.g. `gemma4:31b`, ~19 GB) can emit zero bytes for minutes while it loads, so
  the load itself looked like a stall (`curl: (28) Operation too slow`). `ola`
  now warms the model first (`POST /api/generate` with just the model name, a
  generous `OLA_LOAD_TIMEOUT`=900s and no stall guard), so cold-load time never
  counts against the stream; the guard then only catches real mid-stream stalls.
  A model already resident returns from the preload instantly.

## [1.25.3] - 2026-08-07

### Fixed
- **Ctrl-C no longer quits chati — it interrupts the current turn and returns
  to the prompt.** With no INT trap in the main REPL, pressing Ctrl-C while the
  model was streaming killed the foreground `ola` and the signal propagated up,
  terminating the whole session. Now a main-shell trap catches SIGINT: it stops
  the in-flight generation (or a pending Shell-mode command / confirmation) and
  drops you back to `> `. The prompt reprints on Ctrl-C at idle; Ctrl-D (EOF)
  still exits cleanly. The `/batch` cancel handler was restoring `trap - INT`
  (uncaught) on finish — it now reinstalls the main-loop handler so the next
  Ctrl-C after a batch is still caught.

## [1.25.2] - 2026-08-07

### Changed
- **Retired the old Shell-mode names `/agent`, `/a`, `/aY` (#47).** After the
  1.19.0 rename to Shell, they were kept as aliases; now they no longer do
  anything except point you to the new command. This matters most for `/aY`: a
  reflex keystroke can no longer arm auto-accept — it just prints
  `ℹ️ '/aY' was renamed. Use /shell (/s)… /sY for auto-accept.` The working
  commands are `/shell` (`/s`) and `/sY`.

## [1.25.1] - 2026-08-07

### Changed
- **Friendlier first-launch message per terminal.** A brand-new terminal (its
  own tty, no session yet) used to greet you with a scary `⚠️ Current session
  missing. Starting a new one...` — it isn't missing, it's just your first one.
  Now it says `✨ Starting a new session…`. The `⚠️` warning is kept only for the
  real case: an active session whose file was actually deleted/moved. `/settings`
  also shows `(new — none yet)` instead of the literal `active` before the first
  session exists.

## [1.25.0] - 2026-08-07

### Changed
- **Per-terminal isolation by default (#37, part 2).** With no explicit
  `CHATI_INSTANCE`, chati now derives one from the controlling terminal (tty),
  so each window/pane keeps its OWN active session, live buffer and model — two
  terminals no longer clobber each other's session or model. The same terminal
  resumes its state across relaunches; a different terminal is independent (it
  starts fresh — your saved sessions are still shared, reachable with
  `/switch`). Falls back to the shared instance when there's no tty (pipes,
  scripts, tests), so non-interactive use is unchanged. **Model is now
  per-terminal** (`/model` in one window doesn't change another), falling back
  to the global default (your usual model) when a terminal hasn't chosen one.

## [1.24.0] - 2026-08-07

### Added
- **Per-session settings + editable global defaults (#37, part 1).** Your
  toggles now travel WITH the session: `/lang`, `/web`, `/think`, Shell (`/s`,
  `/sY`), Talk/`/voice`/`/speed`, and the chat/TTS colors are saved when you
  leave or `/switch` a session (and at exit), and restored when you come back —
  so each conversation keeps its own config instead of losing it on exit. A NEW
  session inherits the **global defaults**: `/defaults save` snapshots the
  current settings as that default, `/defaults` shows them, `/defaults clear`
  resets. Settings live in a `${session}_settings` companion (renamed/deleted
  with the session). (Per-terminal TTY isolation and per-session *model* are
  part 2, still tracked in #37.)

## [1.23.0] - 2026-08-07

### Added
- **Remembered Ollama servers + auto-fallback to localhost (#39 follow-up).**
  - Every server you switch to (via `/host` or `/ollama <addr>`) is **saved** to
    `~/.local/share/chati/ollama_hosts`, so `/ollama` lists it again later even
    while it's asleep (shown as `saved, offline` but still pickable). Multiple
    servers are supported; drop one with `/ollama forget <n|host>`. localhost is
    never saved (always implied).
  - **Auto-fallback:** if the remote Ollama you're pointed at goes away
    mid-session (asleep, off-network), chati drops back to **localhost**
    automatically (only when localhost actually answers) and re-picks a valid
    local model, so you're never stuck. Disable with `CHATI_OLLAMA_FALLBACK=0`.

## [1.22.1] - 2026-08-07

### Docs
- **Clarified that the remote-Ollama endpoint is not Tailscale-only.** `/host`,
  `/ollama <addr>` and `OLLAMA_HOST` accept ANY reachable address (a LAN IP like
  `192.168.1.50:11434`, a hostname, or a Tailscale name). Only `/ollama`'s
  auto-discovery is Tailscale-based (it scans localhost + Tailscale peers); you
  can always point at a plain LAN IP by hand. Updated `.env.example`, the README
  note, and the `/ollama` empty-list hint.

## [1.22.0] - 2026-08-07

### Added
- **`/host` — set and persist the default Ollama endpoint from inside chati.**
  Follow-up to #39: `/ollama` switches for the current session only; `/host
  <host|url|local>` writes `OLLAMA_HOST` to your `.env` so it survives restarts
  (and applies immediately). `/host` alone shows the current + saved endpoint;
  `/host local` resets to localhost and removes it from `.env`. Rewrites `.env`
  in place (keeps comments and other vars, no duplicate lines, `600` perms). No
  more hand-editing `.env` to point at a remote Ollama.

## [1.21.0] - 2026-08-07

### Added
- **Use an external / remote Ollama, with discovery (#39).** Point chati at a
  more powerful machine's Ollama for BOTH chat and model ops. Set `OLLAMA_HOST`
  in `.env` (the same var the `ollama` CLI reads; chati derives its API URL from
  it via `resolve_ollama_api`, so `/model`, list and pull hit the same box), or
  switch live with the new **`/ollama`** command: it discovers reachable servers
  (localhost + online Tailscale peers on :11434), lists them with versions, and
  switches to the one you pick (`/ollama <n|host|url|local>`). Each server has
  its own models, so `/settings` shows the endpoint next to the model when it's
  remote. A `0.0.0.0` bind is treated as localhost for the client.

## [1.20.0] - 2026-08-07

### Changed
- **Unified color config + `/persona` (naming polish).** All color settings now
  live under one `/color` command: `/color` alone shows a menu (chat text +
  voice/TTS highlight); `/color you|ai <name>` sets the chat colors and
  `/color tts <fg/bg>` the spoken-highlight colors. This retires the confusing
  near-twins `/color` vs `/colors` (the old `/colors fg/bg` still works as an
  alias). And `/prompt` is now **`/persona`** (clearer: it sets the session's
  role/persona; `/prompt` kept as an alias). `/settings` shows "Persona" and a
  `tts=` entry in the Colors line.

## [1.19.0] - 2026-08-07

### Changed
- **"Agent Mode" renamed to "Shell Mode" (`/shell`, `/s`, `/sY`).** In 2026
  "agent" means an autonomous process you dispatch; chati's feature is the
  opposite — the model proposes ONE shell command and you approve it. The new
  name says what it does: enable shell commands (you stay in the loop). `/shell`
  (`/s`) toggles it, `/sY` is auto-accept. The old `/agent`, `/a`, `/aY` keep
  working as aliases, so nothing breaks. `/settings` and help now say "Shell".
  To free `/s`, the `/batch` short alias moved to **`/b`** (`/batch` still works).

## [1.18.3] - 2026-08-07

### Fixed
- **Streaming no longer hangs for 10+ minutes on a stuck/cold-loading model, and
  background compaction stops timing out (#35).** Two causes:
  1. The chat stream only had an overall `--max-time`, so a wedged or cold-
     loading big model (or a sleeping host) produced 0 bytes for the whole
     timeout before failing with a generic error. Added a stall guard
     (`--speed-limit 1 --speed-time $OLA_STALL_TIMEOUT`, default 300s, plus a
     10s connect timeout) so it aborts in minutes, and the error now names the
     likely cause (big model cold-loading / low memory / asleep) with fixes
     (smaller model via /model, `ailocal awake on`).
  2. Background memory compaction and auto-titling used the big ANSWER model
     (`active_model`), so they timed out behind it and silently dropped the
     summary. They now use a small `compress_model` (COMPRESS_MODEL overrides).
  Also: the test suite no longer writes to the real `~/logs/chati.log`.

## [1.18.2] - 2026-08-07

### Changed
- **Smarter /web triage: local/disk actions no longer trigger a web search (#33).**
  With `/web` on, the router ran on every message and, being SEARCH-biased with
  no notion of local work, would web-search a disk task ("organize my Downloads",
  "read ~/contract.pdf"). It now reasons on two axes and takes the Agent-Mode
  signal: an action on your own machine/files -> DIRECT (no search), while a task
  that must FETCH from the internet -> SEARCH even if it then saves locally
  (e.g. "download cat images into ~/Downloads"). `augment_message` passes the
  `/a`/`/aY` state to the router. Verified live: organize/read-local -> DIRECT,
  download-images/current-price -> SEARCH.

## [1.18.1] - 2026-08-06

### Fixed
- **Web search no longer mangles proper nouns / brands / domains (#29).** The
  query decomposer (a small model) rewrote names it "recognized" — e.g. a
  question about **claude.ai** was searched as **"claudia ai"**. The decomposer
  prompt now hard-requires copying every proper noun, brand/product name, domain,
  username and ticker character-for-character (no translate/transliterate/spell-
  "correct"), and chati now ALWAYS also searches the user's original query
  verbatim as a safety net, so the real terms are searched even if a subquery
  drifts.

## [1.18.0] - 2026-08-06

### Added
- **Apple Vision OCR — much faster and far more accurate on real photos (#28).**
  chati now picks the best OCR engine per file instead of always shelling out to
  docr/tesseract:
  1. **Digital PDFs** (with a text layer) → `pdftotext` (poppler) — instant,
     lossless, no OCR at all.
  2. **Images (incl. HEIC/WEBP/AVIF) and scanned PDFs** → **Apple Vision** on
     macOS, a tiny native helper (`docr/ocr_vision.swift`, compiled by `setup.sh`
     to `docr/ocrvision`, no Python) using the system's on-device text
     recognition. Reads HEIC directly (no ImageMagick conversion) and is *far*
     better than tesseract on angled/glare/low-light photos.
  3. **Fallback** → docr/tesseract when Vision isn't available (non-macOS, or the
     helper didn't build).
  Measured on a real HEIC photo of a screen: **Vision 2.3 s, usable text** vs
  **tesseract 8.6 s producing garbage** (it read the angled photo rotated).
  Force an engine with `CHATI_OCR_ENGINE=auto|vision|tesseract`; set Vision's
  languages with `CHATI_OCR_LANGS` (default `es-ES en-US de-DE`). New OCR-able
  formats: WEBP, AVIF, HEIF. `poppler` added to the Brewfile. The `/ocr` command
  and auto-OCR both use the new engine selection.

## [1.17.0] - 2026-08-06

### Added
- **Fine-tuning-ready JSONL session log (#12).** chati now appends one JSONL
  record per user turn — `{ts, session, model, instruction, context_sent,
  response}` — to `~/.local/share/chati/finetune/<session>.jsonl`, a clean
  training/history stream separate from `conversation_histories`. Captured once
  per turn (before agent sub-steps). Disable with `CHATI_FINETUNE_LOG=0`.

### Changed
- **`ailocal lan status` / `lan on` now print the raw Tailscale IPv4 too (#20).**
  MagicDNS names aren't resolvable by every client (Python `urllib`'s
  `getaddrinfo`, some HTTP libs) even when `curl` resolves them — so scripts and
  agents reaching a shared Ollama over Tailscale got a name that didn't work.
  Both commands now show the MagicDNS name **and** the raw `100.x` IP, noting the
  raw IP is the robust choice for programmatic/cross-machine use.
- **Agent mode: "act, don't draft" (#13).** `agent_capability_prompt` gains a
  rule forbidding the model from pasting a file's new contents as prose/markdown/
  code-fence instead of emitting the command that writes it, with append/create/
  `sed`-edit worked examples. (The multi-part **decomposition** half of #13 was
  already covered by the existing "PLAN multi-part work first" rule.)

## [1.16.0] - 2026-08-06

### Changed
- **Install folder renamed `chat` → `chati`, with automatic migration (#10).**
  The project began as a Pharia "chat" app and the docs installed it to `~/chat`;
  it's `chati` now, so the canonical path is **`~/chati`**. On the next deploy the
  rename happens by itself: `setup.sh` run from an old `~/chat` checkout **moves
  it to `~/chati` and re-execs** from there (re-pointing the `chati`/`ailocal`
  PATH links), and the README's get-the-code one-liner does the same `mv` up
  front. Safe: user data already lives outside the checkout (`~/.local/share/chati`
  since 1.10), so only code + `.env` + local scratch move; saved sessions are
  untouched. Docs, the SearXNG installer hint, and internal comments updated to
  `~/chati`. Internal names (`ola_chat/`, `lib_chat.sh`, `conversation_histories/`)
  are unchanged — only the install path moved.

## [1.15.3] - 2026-08-06

### Changed
- **Live progress while OCR runs, so it never looks frozen (#21).** docr can take
  a minute or more per file (HEIC/photos longer) and ran silently — with no GPU
  activity (OCR is CPU/tesseract work), it looked like a crash. `ocr_files_to_text`
  now prints a per-file `[i/N]` header, a live `⏳ working… Ns` elapsed counter
  that ticks each second, and a `✓ done in Ns` (or a clear warning with docr's
  last output if nothing was extracted). Up-front note that OCR is CPU-bound so
  no GPU activity is expected. Used by both `/ocr` and auto-OCR.

### Changed
- **Auto-OCR reuses a path you gave earlier in the session (#21).** If you name
  a PDF/image (or a folder) and then a few turns later say *"lee los pdfs"* or
  *"resume ese documento"* without repeating the path, chati now looks back
  through the recent conversation, finds the most recent image/PDF path or
  folder you mentioned, and OCRs it — instead of asking you to type it again.
  Scans only the last handful of your turns (so a stale path from long ago
  doesn't resurface) and still respects `CHATI_AUTO_OCR_MAX`; if it finds
  nothing, it falls back to the hint from 1.15.1.

## [1.15.1] - 2026-08-05

### Changed
- **Auto-OCR is more forgiving, and never leaves the model to bluff (#21).**
  Follow-up to 1.15.0's auto-OCR: (1) naming a **folder** now OCRs the image/PDF
  files inside it (`lee los pdfs de ~/Downloads/facturas`), not just individual
  files; (2) a safety cap (`CHATI_AUTO_OCR_MAX`, default 8) means a huge folder
  isn't silently OCR'd — chati points you to `/ocr` instead; (3) when your
  message clearly asks to **read a document but names no path chati can find**,
  it now prints a short hint (name the file, drag it in, or use `/ocr`) instead
  of letting a small model hallucinate that it "can't do OCR." Triggers only on a
  document/OCR keyword **plus** a read/analyze cue, so casual mentions of a PDF
  don't trip it.

## [1.15.0] - 2026-08-05

Consolidated release of three merged PRs (#11, #14, #22).

### Added
- **Automatic OCR of images/PDFs you mention (#21, PR #22).** chati now reaches
  for the `docr` OCR tool on its own: when your message names an image or PDF
  that exists on disk — typed, tab-completed, or drag-and-dropped (escaped
  spaces handled) — it OCRs the file and folds the text into the prompt, so
  *"resume ~/Downloads/factura.pdf"* just works with no `/ocr` step. Conservative
  by design: only real, on-disk, OCR-able paths (`jpg/jpeg/png/pdf/tif/tiff/bmp/
  gif/heic`) trigger it, so a bare ".pdf" mention or a `.txt` path never does.
  Toggle with `CHATI_AUTO_OCR=0`; `/ocr` is unchanged. Extraction is now a shared
  `ocr_files_to_text` helper used by both paths.
- **Headless `chati search <query>` (PR #14).** A one-shot subcommand that runs
  the SearXNG web search and prints results — no REPL, no LLM call — so scripts,
  pipelines and other machines/agents can pull fresh web facts. Reuses the same
  `SEARXNG_URLS` round-robin as `/web`. Exit codes: `2` on missing query, `1` if
  no backend is configured.

### Fixed
- **A LAN-exposed Ollama is reachable on *every* start, not just after a manual
  restart (PR #11).** When `ailocal lan on` is set, other machines must always
  reach Ollama (LAN/Tailscale) — after login autostart and reboots too. Two gaps
  broke that: `startollama` short-circuited on "already running" without checking
  the daemon was actually reachable off-localhost (so one that came up before the
  LAN marker, or with a wedged/IPv6-only socket, stayed invisible forever), and
  it applied the marker as `${OLLAMA_HOST:-…}`, letting a stale value win. Now the
  marker is authoritative on every start, and if LAN is on but the daemon isn't
  reachable on the Mac's LAN/Tailscale address, `startollama` restarts it to apply
  the bind. New `ollama_lan_reachable` helper probes the real external addresses.

## [1.14.1] - 2026-08-02

### Fixed
- **`/think` now detects reasoning models reliably.** The capability gate parsed
  `ollama show` text, whose layout shifts between CLI/server versions — on a
  client≠server setup it wrongly reported "no thinking" for capable models
  (deepseek-r1, gemma4), so `/think` refused to turn on. It now asks Ollama's
  JSON API (`/api/show` capabilities) via `model_can_think`, and stays lenient
  if the check itself cannot run so a capable model is never wrongly blocked.

## [1.14.0] - 2026-08-02

### Added
- **`/think` — see the model's reasoning.** Toggle it and a reasoning model's
  thinking streams live in bright gray under a 💭 header, then the answer follows
  in the normal color. The reasoning is display-only: it never enters the saved
  answer or the conversation history. Sends Ollama's `"think": true` and renders
  the separate `.message.thinking` channel (`ola_stream_thinking`). Off by
  default, so a normal turn is byte-for-byte unchanged. `/think` gates on the
  model's reported capability (`ollama show`) — on a plain model it says there's
  nothing to show and points you to `/model` (e.g. `deepseek-r1:7b`). gemma4,
  deepseek-r1, and qwen3 report the capability.

## [1.13.0] - 2026-08-02

### Added
- **Agent mode (`/a`, `/aY`) plans multi-part tasks before acting.** For a
  request with several parts or that touches many files ("organize Downloads
  into subfolders, index each file, and group the yusuf files"), the agent now
  writes a short numbered plan of subtasks first, then works them one `[EXEC:]`
  at a time and doesn't stop until every step is done. Ported from chati-gh's
  task-decomposition (#27) so a big instruction no longer loses a part midway.
  Single simple requests are unchanged (no plan, straight to the command).

## [1.12.1] - 2026-08-02

### Changed
- **`/web` decompose no longer cold-loads the big answer model.** Splitting a
  question into search queries used to run on the active (answer) model — a 30B
  paying ~2 minutes of cold-load just to rewrite keywords was the real "/web is
  slow" delay (the search itself is ~1s). A new `decompose_model()` picker now
  prefers an installed mid model (`llama3.1:8b`, then `…q8_0`, `gemma4:e4b`,
  `qwen2.5:7b`), honoring `DECOMPOSE_MODEL`, and only falls back to the active
  model when none is installed. The **answer** still uses the active model, so
  analysis quality is unchanged. Works with no `.env` config.

### Added
- **`setup.sh` pulls the `/web` helper models** (`llama3.2:3b` for routing,
  `llama3.1:8b` for decompose) alongside the chat model, so web research is fast
  out of the box after a fresh `git pull` + `./setup.sh`. Skipped under
  `--no-pull` (then `/web` falls back to the chat model for those steps).

## [1.12.0] - 2026-08-02

### Changed
- **`/web` searches its subqueries in parallel.** `do_web_research` ran each
  decomposed subquery one after another (up to 30s each); it now searches them
  concurrently with a bounded pool (`WEB_SEARCH_CONCURRENCY`, default 3),
  preserving order — a multi-query turn drops from the sum of the searches to a
  few batches. The per-endpoint cooldown and random round-robin keep the
  parallelism from hammering a single SearXNG instance.

### Added
- **`web_search_many` (lib_web.sh):** run several `web_search` calls with bounded
  concurrency; results come back in input order, NUL-delimited.
- **`dedup_queries` (lib_web.sh):** drop case/whitespace-duplicate subqueries
  before searching, so a decomposer that repeats itself no longer costs extra
  round-trips.

## [1.11.1] - 2026-07-30

### Fixed
- **SearXNG installer never prompts on the venv again (#5, hardening).** The
  1.10 fix reused an existing `~/searxng/.venv` only when it had a working
  interpreter; a half-created or broken venv still fell through to a bare
  `uv venv`, which prompts *"A virtual environment already exists … replace it?
  [y/N]"* and aborts an unattended re-run when answered "no". Now a broken venv
  is recreated **non-interactively** with `uv venv --clear` (safe — a venv holds
  no config; `settings.yml` is preserved and deps are reinstalled anyway), so
  the installer can never hang or fail on that prompt.

## [1.11.0] - 2026-07-30

### Added
- **Prettier answers: inline TeX is rendered as Unicode as it streams (#8).**
  Models often emit LaTeX-style math — `$\rightarrow$`, `\alpha`, `x^{2}`,
  `\leq`, `\sum` — which reads as noise in a terminal. chati now rewrites the
  common commands to their glyphs on the fly (`→`, `α`, `x²`, `≤`, `∑`), plus
  Greek letters, arrows, set/logic operators, and digit super/subscripts. It's
  deliberately conservative: fenced ` ``` ` code blocks and inline `` `code` ``
  spans pass through untouched, and `$…$` is unwrapped **only** when it really
  contains a command (so `$5`, `$PATH`, `$(cmd)` and `snake_case` are safe).
  Turn it off with `CHATI_PRETTY=0`. (Emoji already work — that's the model.)

## [1.10.0] - 2026-07-30

### Fixed
- **Saved sessions no longer disappear after an upgrade or re-clone (#7).**
  All persistent user data — saved sessions, the active-session pointer, the
  model choice, per-instance buffers, the default prompt — used to live *inside*
  the checkout (`$BASE_DIR`). Cloning chati to a new path (e.g. re-cloning to
  `~/chat` when an older install had lived elsewhere) started from an empty
  state, so every session looked deleted — while the originals sat untouched in
  the old directory. Data now lives in a stable, checkout-independent location
  (`$CHATI_DATA_HOME`, default `~/.local/share/chati`, override with the env
  var). On first run of 1.10, any in-checkout sessions/settings are **moved**
  there once (non-destructive, idempotent) so they survive all future upgrades.
- **OpenWebUI no longer wedges on a pre-existing database (#6).** `ailocal`
  forced `WEBUI_AUTH=False` on every start; on a DB that had been created *with*
  auth and real accounts, that left the UI loaded but with no way to sign in or
  reach chat. It now forces login-less mode only on a **fresh** DB; on an
  existing one it honours whatever the DB was set up with (an explicit
  `WEBUI_AUTH=…` still wins).
- **SearXNG re-install/upgrade no longer fails on an existing venv (#5).**
  `install_searxng.sh` reuses `~/searxng/.venv` when present instead of calling
  `uv venv` (which errors when the venv exists and you decline to replace it);
  dependencies are still (re)installed and `settings.yml` is preserved.

### Added
- **`setup.sh --remove-webui`** — uninstall *only* OpenWebUI (wipes `~/openwebui`,
  app + data/DB), the clean-slate fix for a wedged UI. Ollama, pulled models,
  chati and SearXNG are left untouched. Symmetric **`--remove-searxng`** removes
  just the local SearXNG. (#6)
- `chati --version` now tracks the project version (was pinned at 1.6.2, which
  made upgrades look like no-ops). (#7)

## [1.9.2] - 2026-07-30

### Fixed
- The clone-or-update one-liner (#4) again: the 1.9.1 version used `git pull`,
  which fails with *"no tracking information for the current branch"* when the
  local `main` has no upstream configured (as on a machine set up by
  re-pointing the remote). Now uses
  `… || (cd ~/chat && git fetch origin && git reset --hard origin/main)`,
  which works regardless of tracking or divergence and only discards local
  code edits (config/chats are gitignored). Reproduced and verified.

## [1.9.1] - 2026-07-30

### Fixed
- Docs: the clone step failed with *"destination path already exists"* when
  `~/chat` was already cloned. The Quick Start / Fresh Mac Setup now use a
  clone-or-update one-liner:
  `git clone … ~/chat 2>/dev/null || git -C ~/chat pull`. (#4)

## [1.9.0] - 2026-07-29

### Fixed
- `ailocal start`/`restart` no longer **hangs when run non-interactively**
  (piped or backgrounded). The Ollama and OpenWebUI launches didn't redirect
  stdin, so `</dev/null` is now added to both (matching SearXNG) — an open
  input fd kept the caller's pipe from seeing EOF. Same fix applied to the
  `ollama serve` launches in `chati` and `setup.sh`. (#1)

### Added
- **`/multi` (`/m`)**: compose a multiline message in `$EDITOR`; on save it's
  sent through the normal path (web/lang/agent all apply). (#2)
- **Chat text colors**: your input and the AI reply can each have their own
  color so a long transcript is easy to scan. `/color [user|ai] <name>` live,
  or `CHATI_USER_COLOR` / `CHATI_AI_COLOR` in `.env`. Defaults: you=cyan,
  AI=terminal default. Distinct from `/colors` (TTS highlighting). (#3)

## [1.8.1] - 2026-07-28

### Changed
- Keep-awake now uses `caffeinate -s` instead of `-i`: it prevents sleep **only
  while on AC power**, so a laptop on battery sleeps normally and doesn't drain.
  (`awake on|off|status` unchanged.)

## [1.8.0] - 2026-07-28

### Added
- **`ailocal awake on|off|status`** — keep the Mac from idle-sleeping while it
  serves, so a shared Ollama endpoint stays reachable over LAN/Tailscale. Uses
  `caffeinate` (no sudo), persisted via a marker and re-armed by `ailocal start`
  / autostart. Fixes the "Ollama alive but returns empty generations" symptom
  that happens when the host is in low-power sleep. `--remove-all` cleans it up
  (plus the LAN `launchctl setenv` and `~/.config/chati`).

## [1.7.1] - 2026-07-22

### Added
- `ailocal lan on` / `lan status` now also show the machine's **Tailscale
  MagicDNS address** (e.g. `http://host.tailnet.ts.net:11434`) when Tailscale
  is up. Because LAN mode binds `0.0.0.0`, Ollama is reachable over Tailscale
  too — and the MagicDNS name is stable across IP changes, so it's the
  recommended way to reach it from other machines. README updated.

## [1.7.0] - 2026-07-22

### Added
- **`ailocal lan on|off|status`** — expose the Ollama API to other computers.
  `on` sets `OLLAMA_HOST=0.0.0.0:11434` via `launchctl setenv` (seen by the
  whole login session, incl. the autostart agent) and persists it in a marker
  so it survives reboots (`startollama` re-applies it); prints the LAN address.
  Replaces the fragile `~/.zshrc` export, which didn't reliably reach the
  auto-started Ollama. `off` returns to localhost. Ollama has no auth — LAN only.
- On a ≥32 GB Mac, `setup.sh` now also pulls **`gemma4:31b`** (~19 GB, dense,
  max-quality) alongside the active `gemma4:26b` (MoE). Switch with `/model`.

## [1.6.1] - 2026-07-22

### Changed
- Auto-accept is now **only** `/aY` (capital Y) — removed the `/ay` and `/aa`
  aliases so it can't be triggered by a lowercase reflex; it must be deliberate.
- `/a` and `/aY` both de-escalate to **verification** (never leave you in an
  insecure state): `/a` from auto-accept → verification; `/aY` again →
  verification. The only difference between `/a` and `/aY` is that `/a` asks and
  `/aY` doesn't (and warns). There is no agent mode without safety unless you
  explicitly type `/aY`.

## [1.6.0] - 2026-07-22

### Added
- **`/aY` auto-accept mode** in Agent Mode. `/aY` (aliases `/ay`, `/aa`) turns
  Agent Mode on and runs **every** proposed command **without asking** —
  including destructive ones — for a hands-off task you're actively watching. A
  prominent warning is shown on enable; `/settings` shows a red AUTO-ACCEPT
  status; `/aY` again (or `/a`) turns it off. Default stays the safe whitelist.

## [1.5.0] - 2026-07-22

### Changed
- **Agent Mode is now a whitelist, not a prompt-for-everything gate.** Clearly
  read-only commands (`ls`, `cat`, `grep`, `find`, `ps`, `git status`,
  `brew list`, `ollama list`, … with no pipes/redirects/`$()`) run without a
  prompt; anything that could modify files/processes/network/system — or any
  composed command — shows a warning and still asks `Execute? (y/N)` (denied by
  default). Deny-by-default is preserved: anything unrecognized asks first, and
  composition/redirection/substitution always prompts (so `ls; rm -rf ~` can't
  slip through). `CHATI_AGENT_CONFIRM=all` restores confirm-everything. New unit
  tests cover the safe/risky classification.

## [1.4.0] - 2026-07-22

### Added
- **Login autostart.** `ailocal autostart on|off|status` installs/removes a
  macOS LaunchAgent that runs `ailocal start` at login, so Ollama + OpenWebUI
  + SearXNG come up automatically. It runs through a login shell, so terminal
  env applies (e.g. `OLLAMA_HOST=0.0.0.0` for LAN access carries over).
  `./setup.sh --remove-all` removes the agent.

## [1.3.0] - 2026-07-22

### Added
- Memory-based model selection (done right this time): `setup.sh` detects
  unified memory and auto-selects a model that fits — **≥32 GB → `gemma4:26b`**
  (so a 48 GB Mac gets gemma4:26b automatically, no `--model` needed),
  16–31 GB → `llama3.1:8b-instruct-q8_0`, <16 GB → `gemma3:4b`. `--model NAME`
  still forces a specific model. Unlike the 1.2.0 attempt, the table is
  gemma-centric so it doesn't override gemma4:26b on typical Macs.

## [1.2.2] - 2026-07-22

### Changed
- The installer's default model is **`gemma4:26b`**, installed automatically
  by `./setup.sh` with no flags. Reverted the RAM-based auto-selection added
  in 1.2.0, which silently overrode that default (e.g. picking `llama3.3:70b`
  on a 48 GB Mac). RAM detection is gone; the default is flat and predictable.
  Use `--model NAME` for anything else (e.g. `llama3.3:70b` on a high-RAM Mac).

## [1.2.1] - 2026-07-22

### Added
- Apple Silicon performance tuning: the Ollama service is now started with
  `OLLAMA_FLASH_ATTENTION=1` and `OLLAMA_KV_CACHE_TYPE=q8_0` (the Homebrew
  formula's recommended flags) in `ailocal`, `chati` and `setup.sh` — less
  memory and faster inference for large models. Both are overridable via env.
  GPU/MLX acceleration remains automatic; documented in the README.

## [1.2.0] - 2026-07-22

### Added
- **RAM-aware model selection.** `setup.sh` now detects the Mac's unified
  memory (`sysctl hw.memsize`) and auto-picks a chat model sized for it:
  ≥48 GB → `llama3.3:70b` (~42 GB), 32–47 GB → `gemma4:26b` (~17 GB),
  16–31 GB → `llama3.1:8b-instruct-q8_0` (~8.5 GB), <16 GB → `gemma3:4b`.
  `--model NAME` forces a specific model and skips the auto-pick. A very
  large auto-pick (the 70B) asks before the multi-GB download, and is never
  auto-pulled in a non-interactive run (use `--yes` or `--model`).

## [1.1.0] - 2026-07-22

### Changed
- Default chat model is now **`gemma4:26b`** (was `gemma3:4b`) — a large,
  high-quality model (~17 GB). Made consistent across the whole project: the
  `lib_chat.sh` fallback `DEFAULT_MODEL` was still `llama3.2:1b`, so running
  `chati` without `setup.sh` fell back to a tiny model instead of the
  documented default; it now matches. Override with `./setup.sh --model NAME`
  (e.g. the lighter `gemma3:4b`) or `/model` in-chat.

## [1.0.2] - 2026-07-12

### Added
- `ailocal` is now also symlinked onto `$PATH` by `setup.sh` (alongside
  `chati`), so `ailocal status|start|stop|upgrade …` works from any directory.
  `--remove-all` cleans up both links.

## [1.0.1] - 2026-07-11

### Fixed
- OpenWebUI's SearXNG web search now actually comes up enabled. Its search
  settings are OpenWebUI "PersistentConfig" (read from env only on first boot,
  then DB-authoritative), so on an existing DB the env was ignored. `ailocal`
  now sets `ENABLE_PERSISTENT_CONFIG=False` so the web-search env is applied on
  every boot, and `setup.sh` installs SearXNG **before** starting OpenWebUI so
  it's present when the UI first reads its config.

## [1.0.0] - 2026-07-11

First public release.

### Added
- **`setup.sh`** — one-command, idempotent, do-everything installer: Homebrew
  deps, Ollama + a default chat model, the OpenWebUI browser app, and a local
  SearXNG for `/web` — all installed and started. Options: `--minimal`,
  `--no-webui`, `--no-searxng`, `--model NAME`, `--no-pull`.
- **`setup.sh --remove-all`** — reversible teardown of everything the installer
  creates (keeps Homebrew and its shared packages).
- `chati` is symlinked onto `$PATH`, so it runs from any directory.
- OpenWebUI ships login-less by default (`WEBUI_AUTH=False`, override with
  `WEBUI_AUTH=True`) and its web search is auto-wired to the local SearXNG.
- MIT license; `CHANGELOG.md`; `VERSION`.

### Changed
- Default chat model is `gemma3:4b`.
- README rewritten around a top-of-file Quick Start; install commands are
  copy-paste safe on macOS zsh (no `#` comments / stray quotes that strand the
  shell at a `quote>` prompt).

### Fixed
- `chati` no longer fails every turn when the configured model isn't installed
  (falls back to an installed one; a stale explicit selection self-heals).
- `install_searxng.sh` import smoke test runs like the real runtime (no false
  "searx import failed").
- `installer/Brewfile` no longer carries obsolete `tap` lines that broke
  `brew bundle` on modern Homebrew.
- `docr` no longer hardcodes a personal home path for the language-list file.
