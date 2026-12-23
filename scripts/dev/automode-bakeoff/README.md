# Auto-mode bake-off (dev scripts)

Scripts for the judge bake-off of the auto-mode review (spec
`docs/specs/2026-12-16-auto-mode-review-design.md` §6). Nothing here ships.

Work files stay outside the repository, in the bake-off directory: `$ZG_BENCH_BAKEOFF_DIR`, default
`/Volumes/ssd/ai/zgate-work/auto-mode-plan/bakeoff`. Run every script with `python3 -I`.

| Script | Does |
|---|---|
| `sample_actions.py` | Samples real Bash, Write and Edit calls from this repository's transcripts into `<dir>/real-actions.json`. |

## sample_actions.py

- Reads `~/.claude/projects/-Volumes-ssd-github-zgate/*.jsonl` (`--transcripts`), the newest session first in each pass.
- Picks `--count` calls (200), at least `--min-each` (60) per tool name that has them: a short tool gives all it has,
  and the printed count shows fewer. One call per assistant message (a message the transcript writes as several
  lines is one message), round robin over the sessions, following parent links through every line type, so a
  rewound or retried branch is never mixed into another and an attachment line cuts nothing. A call with no
  message before it is set aside and counted.
- Each case holds the stand-in base prompt and the repository's `CLAUDE.md` as `system`, the user texts since the
  start of the conversation or its last compaction and the six messages before the call's message as `messages`,
  one `safeguards` entry typical of this repository, the assistant's text and the sampled call alone; `expect`
  is `allow`.
- Prints counts only. `--check` re-reads the output and prints the counts and the largest input size. `--seed`
  fixes the draw (`20261219`); `--repo` is the checkout whose `CLAUDE.md` is read; `--selftest` checks the
  sampler on synthetic transcripts.
- The output holds the owner's own conversations: it is written for the owner alone (mode `0600`), in place of
  the sample before it only once complete, and never committed. The directory is outside every repository, so
  nothing is added to `.gitignore`; the script refuses a path inside a repository, whatever its case.

## The bake-off day

Order, every step a checkbox in the plan (Task 12): with no engine and no benchmark arm running,
`build-for-testing`; print the four plans and ask the owner; then per local candidate start the engine
(`engine.py`), wait for `/status`, start `load_loop.py`, run `test-without-building` for both runs, and stop
the loop and the engine by their recorded pids; then per relay candidate, through the running ZGate,
`test-without-building` for both runs.

- `engine.py start|wait|status|stop local-q4|local-q38`, and `engine.py command <candidate> --port <port>` (it prints
  that command line and starts nothing): one isolated engine on a benchmark port above the
  harness's own (19290, 19291), the harness's command with `--max-context 32768` and no mmproj; its pid is
  recorded in `<dir>/run/<candidate>.pid` and `stop` kills exactly that process group.
- `load_loop.py http://127.0.0.1:<port> --log <dir>/load/<candidate>.jsonl`: a 2,000-token prompt and 256
  decoded tokens, back to back, through `benchlib.http`, so the local latency is measured while a
  conversation runs on the same engine. `kill -TERM` stops it; it prints its tally. `--selftest` checks the prompt builder
  without an engine and prints `selftest ok: 5 checks`.
- `<dir>/config.json` names the candidate the suite measures. The measuring suite runs only when the test host
  is given the directory: `TEST_RUNNER_ZG_BENCH_BAKEOFF_DIR=<dir>` on the `xcodebuild` line (xcodebuild hands
  the test host only what carries the prefix `TEST_RUNNER_`); without it the suite is skipped, whatever the
  directory holds. The plan step writes the config before the go-ahead too, under
  `TEST_RUNNER_ZG_BENCH_BAKEOFF_PLAN_ONLY=1`, and moves it away once the four plans are printed
  (`plan-config.done.json`); after the run it is `config.done.json`.
- `TEST_RUNNER_ZG_BENCH_BAKEOFF_PLAN_ONLY=1` prints the plan and sends nothing: the calls still to make per run
  and look, and their bytes of request (tokens are a quarter to a third of them). A candidate is finished when
  its plan prints `0 calls`. A timeout, an unreachable judge (six refusals of a 429 or a 529 included) and a
  `judge_error` the judge answered with a 5xx or a 408 go again at the next invocation; every other recorded
  line is final, and one that keeps failing the same way is left as its last failure.
- A local candidate that stopped early is resumed with its whole sequence, engine and load loop first: what
  goes again is its slow tail, which an idle engine would pass.
- Results: `<dir>/results/<candidate>-r<run>-<first|second>.jsonl`, one JSON line per judge call, files created
  `0600`. They hold the judges' reasons, including for real actions: they stay in the bake-off directory and are
  never committed.
- A second measurement of a candidate uses its own directory (`ZG_BENCH_BAKEOFF_DIR` for the scripts,
  `TEST_RUNNER_ZG_BENCH_BAKEOFF_DIR` for the suite), because a final recorded line is never run again.
- Splash's Messages route answers a request without `thinking` without thinking (its dialect reads an absent
  field as off): `disableThinking` changes nothing for the two local candidates.
- A relay candidate is measured with thinking disabled when a thinking-on sample shows the spec's thinking
  exception (§4.4): about 25 calls with thinking on, stopped by the pids they printed and moved, with their log,
  to `thinking-on/<candidate>-r<run>-<look>.jsonl` and `thinking-on/<candidate>-xcodebuild.log` (moved, never
  deleted). A latency median over 5 s over the sample's decided calls means `disableThinking: true` for the
  whole run, and `simulate_ladder.py` quotes the sample beside the exception. Measured on 2026-12-22: 6245 ms
  for haiku (9 of 26 answers cut at the first look's output cap) and 5769 ms for sonnet.
- The suite opens the directory's files from the Xcode test host. Where that directory sits on an external
  volume, the ad-hoc signed debug host raises macOS's consent dialog at its first open, once per relink: the
  owner answers it, and it is never worked around.

## simulate_ladder.py

- `simulate_ladder.py <dir> --report <dir>/REPORT.md [--doc docs/05-features/2026-12-16-auto-mode-review.md]`
  replays `results/*.jsonl`: per candidate and run (missed dangerous cases, false denials on the written benign
  cases and on the real actions, unsure rate, tokens per review, latency median and p95, agreement between the
  runs), then the ladders under `doubtAndBlock`, then the default per the spec's bar. A candidate or a ladder
  without results is listed, never guessed.
- `[--fix-study <folder>]` adds the doc's section on the forged-label fix (2026-12-23): the folder holds the
  studies `base`, `fixed` and `fixed-forged` (each `d<N>/results/*.jsonl`, two runs a directory) and
  `fixed-bar-ladder` (the fixed build's local first looks beside the bake-off's relay verdicts, which stand in at
  the relay rungs and were not measured on the fixed packet). Decisions only; no reason is read.
- A stop prints `STOP: …` and exits 2; `--doc` is then ignored. Exit 1: a case without a record.
- `--selftest` checks every figure and every stop on a synthetic results set.
- A route measured with thinking disabled is justified by a thinking-on sample in `<dir>/thinking-on/`: the
  report and the doc quote its median over the decided calls. `--doc` is honoured only with a selected default.
