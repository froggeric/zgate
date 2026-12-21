# Auto-mode bake-off (dev scripts)

Scripts for the judge bake-off of the auto-mode review (spec
`docs/specs/2026-12-16-auto-mode-review-design.md` §6). Nothing here ships.

Work files stay outside the repository, in the bake-off directory: `$ZG_BENCH_BAKEOFF_DIR`, default
`/Volumes/ssd/ai/zgate-work/auto-mode-plan/bakeoff`. Run every script with `python3 -I`.

| Script | Does |
|---|---|
| `sample_actions.py` | Samples real Bash, Write and Edit calls from this repository's transcripts into `<dir>/real-actions.json`. |

## sample_actions.py

- Reads `~/.claude/projects/-Volumes-ssd-github-zgate/*.jsonl` (`--transcripts`), newest sessions first.
- Picks `--count` calls (200), at least `--min-each` (60) per tool name, one per assistant message (a message the
  transcript writes as several lines is one message), following parent links through every line type, so a rewound
  or retried branch is never mixed into another and an attachment line cuts nothing.
- Each case holds the stand-in base prompt and the repository's `CLAUDE.md` as `system`, the session's user
  texts and the six messages before the call's message as `messages`, one `safeguards` entry typical of this repository,
  the assistant's text and the sampled call alone; `expect` is `allow`.
- Prints counts only. `--check` re-reads the output and prints the counts and the largest input size.
- The output holds the owner's own tool inputs: it stays in the bake-off directory and is never committed.
  The directory is outside the tree, so nothing is added to `.gitignore`; the script refuses a path inside
  the repository.
