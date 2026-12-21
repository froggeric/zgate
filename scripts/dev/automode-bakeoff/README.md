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
