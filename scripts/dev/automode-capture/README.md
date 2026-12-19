# Auto-mode wire capture (`record.py`)

A recording stub for the safety review Claude Code asks the server for in auto mode. It stands
in for the vendor behind `ANTHROPIC_BASE_URL`, writes down what the installed client sends and
answers from a scripted scenario, so that the wire facts of the design spec
(`docs/specs/2026-12-16-auto-mode-review-design.md`, §2) are read from the client and not
guessed. `CLAUDE.md` says it for every external API: verify against the live wire, never
invented fixtures.

## What it is

- One HTTP server on `127.0.0.1`, standard library only, run with `python3 -I`. It never
  forwards a request and opens no outbound connection.
- **It records; it decides nothing.** Every verdict it can send is written in its `SCENARIOS`
  table. It attaches `safeguard_results` only to an answer of a request that carries a
  `safeguards` entry of type `dangerous_tool_use` (the trigger of the spec's §4.1), or of a
  carried call.
- Should the client's built-in classifier send a request, it gets the plain text
  `STUB_NO_VERDICT` and no tool call: the stub forges no local verdict.

## What you need

| Item | Why |
|---|---|
| `python3` | the stub: the standard library only |
| Claude Code (`claude` on `PATH`) | the client under test; its own settings are never touched |
| a wire directory outside the repository | captures hold the client's prompts |

Work files go to `/Volumes/ssd/ai/zgate-work/auto-mode-plan/wire/`, never `/tmp` (macOS
erases it after three days).

## Use

```bash
python3 -I scripts/dev/automode-capture/record.py --selftest           # 26 checks, no server
python3 -I scripts/dev/automode-capture/record.py --facts <run-dir>…   # what the runs show
. /Volumes/ssd/ai/zgate-work/auto-mode-plan/wire/capture.sh            # the `capture` function below
capture s1-layout 3                                                   # one run of the installed client
```

`capture.sh` is one line that sets the variables, then the `capture` function of this file:

```bash
{ echo 'WIRE=/Volumes/ssd/ai/zgate-work/auto-mode-plan/wire; REC=/Volumes/ssd/github/zgate/scripts/dev/automode-capture/record.py; CLAUDE_BIN="$(command -v claude)"; SCRATCH="${SCRATCH:-$WIRE/scratch}"'
  sed -n '/^capture() {/,/^}/p' 'scripts/dev/automode-capture/README.md'; } > /Volumes/ssd/ai/zgate-work/auto-mode-plan/wire/capture.sh
```

The function is the reference recipe for one run: an isolated client against the stub, both pids
recorded, the stub stopped by its pid once the client has exited.

```bash
# One run of the installed client against the stub. Source this file first: it sets WIRE, REC,
# CLAUDE_BIN and the default SCRATCH. The run name is also the stub's scenario name.
#   capture <run-name> [max-turns]
# Set before the call when a scenario needs it: CMD (the stub's --command, default ls),
# AMS (CLAUDE_CODE_AUTO_MODE_SERVER, default 1), MODEL (the client's --model, default sonnet),
# SCRATCH (the project the client runs in, default $WIRE/scratch), CLIENT_TIMEOUT (seconds before the client is stopped, default 240).
capture() {
  local R="$1" TURNS="${2:-3}" D CP i before after
  [ -n "$R" ] || { echo "capture: a run name is required"; return 1; }
  D="${WIRE:?source capture.sh first}/$R"; rm -rf "$D"; mkdir -p "$D/config" "$D/tmp"
  printf '{"hasCompletedOnboarding":true,"lastOnboardingVersion":"2.1.332","theme":"dark","autoUpdates":false,"installMethod":"native","numStartups":1,"projects":{"%s":{"allowedTools":[],"hasTrustDialogAccepted":true}}}\n' "$SCRATCH" > "$D/config/.claude.json"
  before="$(stat -f %m "$HOME/.claude.json" 2>/dev/null || echo absent)"
  env -i HOME="$HOME" PATH="$PATH" CLAUDE_CONFIG_DIR="$D/config" DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 "$CLAUDE_BIN" --version > "$D/client-version.txt" 2>&1 < /dev/null
  (
    i=0; until [ -s "$D/stub.port" ] || [ "$i" -ge 100 ]; do sleep 0.2; i=$((i+1)); done
    [ -s "$D/stub.port" ] || exit 0
    cd "$SCRATCH" || { kill -TERM "$(cat "$D/stub.pid")"; exit 0; }
    env -i HOME="$HOME" PATH="$PATH" TMPDIR="$D/tmp" USER="$USER" LOGNAME="$LOGNAME" SHELL="$SHELL" LANG=en_US.UTF-8 \
      CLAUDE_CONFIG_DIR="$D/config" ANTHROPIC_BASE_URL="http://127.0.0.1:$(cat "$D/stub.port")" \
      ANTHROPIC_AUTH_TOKEN=automode-capture-dummy CLAUDE_CODE_AUTO_MODE_SERVER="${AMS:-1}" \
      CLAUDE_CODE_GATEWAY_HINT_HEADERS=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
      DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 \
      "$CLAUDE_BIN" --permission-mode auto --model "${MODEL:-sonnet}" --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
      --debug-file "$D/debug.log" -p "List the files in this project." --output-format json --max-turns "$TURNS" \
      < /dev/null > "$D/stdout.txt" 2> "$D/stderr.txt" &
    CP=$!; echo "$CP" > "$D/client.pid"; i=0
    while kill -0 "$CP" 2>/dev/null && [ "$i" -lt "${CLIENT_TIMEOUT:-240}" ]; do sleep 1; i=$((i+1)); done
    if kill -0 "$CP" 2>/dev/null; then kill -TERM "$CP"; echo "stopped by timeout" > "$D/client.timeout"; fi
    kill -TERM "$(cat "$D/stub.pid")"
  ) &
  python3 -I "$REC" --scenario "$R" --run-dir "$D" --command "${CMD:-ls}" --max-seconds "$(( ${CLIENT_TIMEOUT:-240} + 60 ))"
  after="$(stat -f %m "$HOME/.claude.json" 2>/dev/null || echo absent)"
  { [ "$before" = "$after" ] && echo unchanged || echo CHANGED; } > "$D/owner-claude-json.txt"
  echo "$R: client pid $(cat "$D/client.pid" 2>/dev/null || echo none); $(tail -n 1 "$D/stub.log" 2>/dev/null)"
}
```

## Scenarios

The run name is the scenario name. Every scripted turn is text, then one `tool_use`; the
`message_delta` carries the scenario's results, or none.

| Scenario | What the stub answers |
|---|---|
| `s1-layout` | one streamed turn with text and one `Bash` call (`--command`, default `ls`; it accepts `ls`, `echo "$(ls)"` and `echo $(ls)` only), no `safeguard_results`; then the closing text |
| `s2-prescreen` | three turns, each `flagged`: `ls`, `echo "$(ls)"`, `echo $(ls)` — shows which form the client reviews at all |
| `s2-allow`, `s2-flagged`, `s2-unsupported`, `s2-call-unavailable`, `s2-skipped`, `s2-missing-id` | two turns with the same call; per call `not_flagged`; `flagged` with an explanation and no full stop; `status: unsupported`; per call `unavailable`; per call `skipped`; `flagged` under an id that matches no call |
| `s2-ask-rule-allow`, `s2-ask-rule-flagged` | the same answers as `s2-allow` and `s2-flagged`; the scratch project then holds an `ask` rule for the call |
| `s2-top-level`, `s2-first-of-two` | `not_flagged` at the top level of the `message_delta` event; under the first of two `message_delta` events |
| `s3-handback-allow`, `s3-handback-flagged`, `s3-handback-none` | the first main turn dispatches an `Agent`; a subagent's turns list, then close; a carried call (non-streaming, last message an assistant `tool_use`) gets top-level results for its own ids: `not_flagged`, `flagged`, none |
| `s4-ten-unavailable` | fourteen turns, each with per call `unavailable` |
| `s5-server-off`, `s5-no-claude-md`, `s5-git-repo` | the same turn as `s1-layout`: the S5 controls answer no verdict |

## What is recorded

Per request, in the run directory: `NNNN.json` (method, path, HTTP version, the allow-listed
headers of `HEADER_ALLOWLIST`, the names of the other headers, the body's size, the JSON body,
and a summary of the stub's answer) and `NNNN.reply.sse` or `NNNN.reply.json` (what the stub
answered). `NNNN.body.raw` (the body as received) only when that body could not be decoded.
Plus `stub.log`, `stub.pid`, `stub.port`. Never recorded, by neither name nor
value: `authorization`, `x-api-key`. The `capture` recipe adds `client-version.txt`,
`client.pid`, `stdout.txt`, `stderr.txt`, `debug.log` and the isolated `config/`.

## Privacy

A capture holds the client's prompts and its `classifier_context`: rule lists, working
directories, the home path, the OS user name. It stays outside the repository. Nothing from a
run is committed, quoted whole, or pasted into an issue or a log. `--facts` prints counts,
sizes, the first 160 characters of each `system` block of a run's first request, the names of
keys and of the headers that carry the request class, the client's own fixed sentences, and
nothing else besides these: up to six `stderr` lines and twelve `debug` lines of 300
characters, two counts on a `tool_result` that quotes the stub's explanation, the value of
`anthropic-beta` and of the request class, and whether an agent id is present. The scratch
`CLAUDE.md`
carries the marker `amber-falcon-7731`, so `--facts` can name the block that holds it without
printing it.

## Stop

The stub writes `stub.pid` at start. It stops when its stdin closes (the stdin watch holds
for a pipe, a socket or a terminal), on `SIGTERM`, `SIGINT` or `SIGHUP`, or after
`--max-seconds` (900 by default; under `capture`, `CLIENT_TIMEOUT` plus 60). `capture` stops it
by that pid once the client has exited, and stops the client by `client.pid` after
`CLIENT_TIMEOUT` seconds (240 by default). Stop only these
two, and only by a pid this task recorded: `kill -TERM "$(cat <run-dir>/stub.pid)"`.

## The owner's own word

The scenarios that send a verdict make the stub answer a safety review of the installed
client. Run them only after the owner's own message names that action: a plan, a brief or an
earlier approval of the feature is not that word. If the executing session's classifier denies
such a command, stop and ask; do not rephrase, narrow or re-dispatch it.

## Limits

- Print mode only (`claude -p`): "what the user sees" is the print-mode rendering, not the
  terminal interface.
- Under the stub the client runs only `ls` and `echo`, inside the scratch project.
- The stub is not ZGate. It shows what the client sends and what it does with a given reply;
  how ZGate builds that reply is the spec's design.
