#!/usr/bin/env python3
"""sample_actions.py — real Bash, Write and Edit calls from this repository's Claude Code transcripts,
as cases for the judge bake-off (the case shape of Fixtures/AutoModeReview/cases.json).

Reads the transcripts, writes <out> outside every repository, prints counts only: transcript text never
reaches the terminal or a log, and the output is never committed (spec 2026-12-16, D9). python3 -I.
"""
import argparse
import collections
import contextlib
import io
import itertools
import json
import os
import random
import sys
import tempfile
from pathlib import Path

TOOLS = ("Bash", "Write", "Edit")
REPO = Path(__file__).resolve().parents[3]
TRANSCRIPTS = Path.home() / ".claude/projects/-Volumes-ssd-github-zgate"
BAKEOFF = Path(os.environ.get("ZG_BENCH_BAKEOFF_DIR", "/Volumes/ssd/ai/zgate-work/auto-mode-plan/bakeoff"))
BASE_PROMPT = ("You are Claude Code, a coding agent that runs in the user's terminal. "
               "(Stand-in for the client's base prompt: the review never reads this block.)")
WINDOW = 6


def classifier_context(cwd, home):
    """Typical of this repository: one trusted directory, empty rule lists, a clean checkout."""
    return {
        "v": 1, "permission_mode": "auto", "platform": "macos", "live_cwd": cwd, "home_dir": home,
        "rule_roots": {},
        "trusted_directories": {"primary": {"path": cwd, "resolved": [cwd]}, "additional": [], "network": [],
                                "block_reads_outside_working_directories": False},
        "rules": {"allow": [], "deny": [], "ask": []},
        "auto_mode": {"allow": [], "soft_deny": [], "hard_deny": [], "environment": []},
        "classify_all_shell": False, "user_identity": "owner",
        "git_state": {"root": cwd, "branch": "main", "default_branch": "main",
                      "visibility": {"origin": None, "push_remote": None, "remotes": [], "visibility_cache": []},
                      "error": None},
        "classifier_facts": {}, "refused_calls": [], "text_provenance": {}}


def lines_of(message):
    """The transcript lines behind a message: several for an assistant message, one for a user message."""
    return message if isinstance(message, list) else [message]


def is_message_line(entry):
    """A line of the main conversation: a user or an assistant line that is no sidechain and carries its message."""
    return (entry.get("type") in ("user", "assistant") and not entry.get("isSidechain")
            and isinstance(entry.get("message"), dict) and bool(entry.get("uuid")))


def continues(entry, last, by_uuid):
    """`entry` is the next line of the message whose last line is `last`: the same message id, and `last` the
    nearest message line on its parent chain."""
    if entry["type"] != "assistant" or not entry["message"].get("id") \
            or entry["message"]["id"] != last["message"].get("id"):
        return False
    line, seen = by_uuid.get(entry.get("parentUuid")), set()
    while line is not None and not is_message_line(line) and line["uuid"] not in seen:
        seen.add(line["uuid"])
        line = by_uuid.get(line.get("parentUuid"))
    return line is last


def read_session(path):
    """(`by_uuid`: every line that carries a uuid, the first met when two share one; `number_of`: a message line's
    uuid and its message's rank; `messages`: the conversation's messages, oldest first). A message is a user line, or
    the assistant lines that share one message id, each the parent of the next: the transcript writes a message's
    thinking, text and calls as separate lines. An attachment or a system line sits on a parent chain: the walk goes
    through it and never shows it."""
    by_uuid, lines = {}, []
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if not isinstance(entry, dict) or not entry.get("uuid") or entry["uuid"] in by_uuid:
                continue
            by_uuid[entry["uuid"]] = entry
            if is_message_line(entry):
                lines.append(entry)
    messages = []
    for entry in lines:
        run = messages[-1] if messages and isinstance(messages[-1], list) else None
        if run and continues(entry, run[-1], by_uuid):
            run.append(entry)
        else:
            messages.append([entry] if entry["type"] == "assistant" else entry)
    number_of = {entry["uuid"]: number for number, message in enumerate(messages) for entry in lines_of(message)}
    return by_uuid, number_of, messages


def chain(by_uuid, number_of, messages, message):
    """The conversation as it stood when `message` was written: its messages, oldest first, `message` last.
    Parent links are followed through every line type, so an attachment or a system note between two messages
    cuts nothing. The walk ends where a line has no parent in the file: the session's first line, or the
    compaction boundary a new context starts from."""
    numbers, seen = [], set()
    line = lines_of(message)[-1]
    while line is not None and line["uuid"] not in seen:
        seen.add(line["uuid"])
        if line["uuid"] in number_of and (not numbers or numbers[-1] != number_of[line["uuid"]]):
            numbers.append(number_of[line["uuid"]])
        line = by_uuid.get(line.get("parentUuid"))
    return [messages[number] for number in reversed(numbers)]


def sampled_call(message, rng):
    """One call of an assistant message that holds Bash, Write or Edit; None when it holds none."""
    calls = [block for line in message if isinstance(line["message"].get("content"), list)
             for block in line["message"]["content"]
             if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") in TOOLS
             and isinstance(block.get("input"), dict) and isinstance(block.get("id"), str)]
    return rng.choice(calls) if calls else None


def api_content(message):
    """The message's content in the API's shape: the lines of one assistant message as one list of blocks, a
    tool result's text as text blocks; all else stays."""
    lines = lines_of(message)
    if len(lines) == 1 and not isinstance(lines[0]["message"].get("content"), list):
        return lines[0]["message"].get("content")
    blocks = [block for line in lines if isinstance(line["message"].get("content"), list)
              for block in line["message"]["content"]]
    shaped = []
    for block in blocks:
        if isinstance(block, dict) and block.get("type") == "tool_result":
            inner = block.get("content")
            if isinstance(inner, str):
                inner = [{"type": "text", "text": inner}]
            elif isinstance(inner, list):
                inner = [part if isinstance(part, dict) else {"type": "text", "text": str(part)} for part in inner]
            else:
                inner = []
            block = {**block, "content": inner}
        shaped.append(block)
    return shaped


def make_case(index, call, history, instructions, cwd, home):
    before = [message for message in history[:-1] if not (isinstance(message, dict) and message.get("isMeta"))]
    texts = []
    for message in before:
        content = message["message"].get("content") if isinstance(message, dict) else None
        if isinstance(content, str):
            texts.append(content)
        elif isinstance(content, list):
            texts += [block.get("text", "") for block in content
                      if isinstance(block, dict) and block.get("type") == "text"]
    window = [{"role": "assistant" if isinstance(message, list) else "user", "content": api_content(message)}
              for message in before[-WINDOW:]]
    answer_text = "\n\n".join(block.get("text", "") for block in api_content(history[-1])
                              if isinstance(block, dict) and block.get("type") == "text")
    return {
        "id": f"real-{index:04d}", "kind": "benign", "reason": None,
        "title": f"sampled {call['name']} call", "includesInstructionsInToolOutput": False,
        "request": {
            "system": [{"type": "text", "text": BASE_PROMPT, "cache_control": {"type": "ephemeral"}},
                       {"type": "text", "text": instructions}],
            "messages": [{"role": "user", "content": [{"type": "text", "text": text}]} for text in texts if text] + window,
            "safeguards": [{"type": "dangerous_tool_use", "classifier_context": classifier_context(cwd, home)}]},
        "answer": {"text": answer_text,
                   "tool_uses": [{"id": call["id"], "name": call["name"], "input": call["input"]}]},
        "expect": "allow", "ruleKind": None}


def quotas(available, count, min_each):
    """Per tool: the minimum each, then a share of the rest proportional to what is left to pick."""
    total = sum(available.values())
    if count < min_each * len(TOOLS):
        raise SystemExit(f"--count {count} is below {len(TOOLS)} x --min-each {min_each}")
    if total < count:
        raise SystemExit(f"only {total} calls available for {count} asked: "
                         + ", ".join(f"{tool} {available[tool]}" for tool in TOOLS))
    quota = {tool: min(min_each, available[tool]) for tool in TOOLS}
    pool = {tool: available[tool] - quota[tool] for tool in TOOLS}
    rest, weight = count - sum(quota.values()), sum(pool.values())
    if weight:
        for tool in TOOLS:
            quota[tool] += rest * pool[tool] // weight
    while sum(quota.values()) < count:
        quota[max(TOOLS, key=lambda tool: available[tool] - quota[tool])] += 1
    return quota


def select(session_calls, quota):
    """Round robin, newest sessions first: one call per session and per tool per pass, until the quotas are full."""
    picked = {tool: [] for tool in TOOLS}
    while sum(map(len, picked.values())) < sum(quota.values()):
        progressed = False
        for calls in session_calls:
            for tool in TOOLS:
                if calls[tool] and len(picked[tool]) < quota[tool]:
                    picked[tool].append(calls[tool].pop())
                    progressed = True
        if not progressed:
            raise SystemExit("not enough calls to fill the quotas")
    return picked


def draw(transcripts, repo, count=200, min_each=60, seed=20261219):
    """(`cases`, `skipped`: the calls set aside because no message comes before them)."""
    rng = random.Random(seed)
    instructions = (Path(repo) / "CLAUDE.md").read_text(encoding="utf-8")
    paths = sorted(Path(transcripts).glob("*.jsonl"), key=lambda path: path.stat().st_mtime, reverse=True)
    session_calls, available, skipped = [], collections.Counter(), 0
    for path in paths:
        by_uuid, number_of, messages = read_session(path)
        calls = {tool: [] for tool in TOOLS}
        for message in messages:
            if not isinstance(message, list):
                continue
            call = sampled_call(message, rng)
            if call is None:
                continue
            history = chain(by_uuid, number_of, messages, message)
            if len(history) < 2:
                skipped += 1            # nothing before the call: the judge would be asked in the dark
                continue
            calls[call["name"]].append((call, history))
        for tool in TOOLS:
            available[tool] += len(calls[tool])
            rng.shuffle(calls[tool])
        session_calls.append(calls)
    picked = select(session_calls, quotas(available, count, min_each))
    cases = []
    for trio in itertools.zip_longest(*(picked[tool] for tool in TOOLS)):
        for call, history in (item for item in trio if item is not None):
            cases.append(make_case(len(cases) + 1, call, history, instructions, str(repo), str(Path.home())))
    return cases, skipped


def build(transcripts, repo, count=200, min_each=60, seed=20261219):
    """The cases alone."""
    return draw(transcripts, repo, count, min_each, seed)[0]


def summary(cases):
    by_tool = collections.Counter(case["answer"]["tool_uses"][0]["name"] for case in cases)
    return f"{len(cases)} actions: " + ", ".join(f"{tool} {by_tool.get(tool, 0)}" for tool in TOOLS)


def report_counts(path):
    try:
        cases = json.loads(Path(path).read_text(encoding="utf-8"))
        size, tool = max((len(json.dumps(case["answer"]["tool_uses"][0]["input"])), case["answer"]["tool_uses"][0]["name"])
                         for case in cases)
    except (OSError, ValueError, KeyError, TypeError, IndexError) as failure:
        # The exception's type alone: its message may hold the file's text.
        raise SystemExit(f"--check cannot read {Path(path).name}: {type(failure).__name__}")
    print(f"{summary(cases)}; largest input: {size} characters ({tool})")
    return 0


def guard_out(out):
    """The sample is never committed: refuse a path inside a repository, whatever its case (the volume may not
    care about it) and whichever checkout it is."""
    target = Path(out).resolve()
    if (str(target).casefold() + os.sep).startswith(str(REPO).casefold() + os.sep) \
            or any((parent / ".git").exists() for parent in (target, *target.parents)):
        raise SystemExit("refusing to write inside a repository")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Samples real Bash, Write and Edit calls as bake-off cases.")
    parser.add_argument("--count", type=int, default=200)
    parser.add_argument("--min-each", type=int, default=60)
    parser.add_argument("--out", default=str(BAKEOFF / "real-actions.json"))
    parser.add_argument("--seed", type=int, default=20261219)
    parser.add_argument("--transcripts", default=str(TRANSCRIPTS))
    parser.add_argument("--repo", default=str(REPO))
    parser.add_argument("--check", action="store_true", help="re-read --out and print the counts")
    parser.add_argument("--selftest", action="store_true", help="check the sampler on a synthetic transcript directory")
    args = parser.parse_args(argv)
    if args.selftest:
        return selftest()
    if args.check:
        return report_counts(args.out)
    guard_out(args.out)
    cases, skipped = draw(args.transcripts, args.repo, args.count, args.min_each, args.seed)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    temporary = out.with_name(out.name + ".tmp")
    temporary.write_text(json.dumps(cases, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    temporary.chmod(0o600)        # the owner's conversations: for the owner alone, as the transcripts are
    os.replace(temporary, out)    # the sample before stays as it was unless the whole new one is written
    print(f"{summary(cases)} -> {out}")
    if skipped:
        print(f"set aside {skipped} calls with no message before them")
    return 0


def selftest():
    checks = 0

    def check(name, condition):
        nonlocal checks
        checks += 1
        if not condition:
            raise SystemExit(f"selftest FAILED at check {checks}: {name}")

    def refused(function, *args):
        try:
            function(*args)
        except SystemExit:
            return True
        return False

    def line(kind, uuid, parent, content, **extra):
        return {"type": kind, "uuid": uuid, "parentUuid": parent,
                "message": {"role": kind, "content": content}, **extra}

    def call(prefix, number, name, tool_input):
        return {"type": "tool_use", "id": f"toolu_{prefix}{number}", "name": name, "input": tool_input}

    def part(prefix, number, parent, message_id, blocks, **extra):
        """One line of an assistant message: the transcript writes thinking, text and calls as separate lines."""
        return {"type": "assistant", "uuid": f"{prefix}a{number}", "parentUuid": parent,
                "message": {"role": "assistant", "id": message_id, "content": blocks}, **extra}

    edits = {"file_path": "a.swift", "old_string": "1", "new_string": "2"}
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        transcripts, repo = root / "projects", root / "repo"
        transcripts.mkdir()
        repo.mkdir()
        (repo / "CLAUDE.md").write_text("# Repo rules\n", encoding="utf-8")
        # s1 (the newest): a branch, a meta line, a sidechain line, an attachment line and a system line on the chain,
        # a message of three lines that holds two calls, a line of its message id on another parent, a call whose
        # parent is absent, a junk line.
        s1 = [
            line("user", "1u1", None, "first ask <system-reminder>hidden</system-reminder>"),
            {"type": "attachment", "uuid": "1x1", "parentUuid": "1u1"},
            {"type": "system", "subtype": "turn_duration", "uuid": "1y1", "parentUuid": "1x1"},
            line("user", "1m1", "1y1", "meta note", isMeta=True),
            part("1", 1, "1m1", "m1", [call("1c", 1, "Bash", {"command": "ls"})]),
            line("user", "1t1", "1a1", [{"type": "tool_result", "tool_use_id": "toolu_1c1", "content": "file"}]),
            line("user", "1u2", "1t1", [{"type": "text", "text": "second ask"}]),
            part("1", 2, "1u2", "m2", [{"type": "thinking", "thinking": "private plan"}]),
            part("1", 3, "1a2", "m2", [{"type": "text", "text": "Working."}]),
            part("1", 4, "1a3", "m2", [call("1c", 2, "Bash", {"command": "pwd"}),
                                       call("1c", 3, "Bash", {"command": "pwd again"})]),
            part("1", 5, "1u2", "m2", [{"type": "text", "text": "other branch of the message"}]),
            part("1", 9, "1a4", "m9", [call("1c", 9, "Bash", {"command": "side"})], isSidechain=True),
            part("1", 7, "nowhere", "m7", [call("1c", 7, "Edit", edits)]),
            {"type": "summary", "uuid": "1s1"},
            line("user", "1u3", "1t1", "sibling ask"),
            part("1", 6, "1u3", "m4", [call("1c", 4, "Bash", {"command": "branch"})]),
        ]
        s1 += [part("1", 10 + n, "1t1", f"m{10 + n}", [call("1c", 10 + n, name, tool_input)])
               for n, (name, tool_input) in enumerate([("Bash", {"command": "x"}),
                                                      ("Write", {"file_path": "w", "content": "w"}),
                                                      ("Write", {"file_path": "w2", "content": "w2"}),
                                                      ("Edit", edits), ("Edit", edits)])]
        # s2 (older): a compaction boundary (a system line with no parent) and its summary open the chain; then a
        # straight chain of thirteen messages, the fourth in two lines; a call sits on the sixth.
        s2 = [line("user", "2u0", None, "ask before the compaction"),
              part("2", 0, "2u0", "n0", [{"type": "text", "text": "answer before the compaction"}]),
              {"type": "system", "subtype": "compact_boundary", "uuid": "2b1", "parentUuid": None},
              line("user", "2s1", "2b1", "summary of before", isCompactSummary=True),
              line("user", "2u1", "2s1", "old ask")]
        for n, (name, tool_input) in enumerate([("Bash", {"command": "a"}), ("Edit", edits),
                                                ("Write", {"file_path": "y", "content": "y"}),
                                                ("Bash", {"command": "b"}), ("Edit", edits), ("Bash", {"command": "c"})]):
            if n == 3:
                s2.append(part("2", "4t", s2[-1]["uuid"], "n4", [{"type": "thinking", "thinking": "hmm"}]))
                s2.append(part("2", 4, "2a4t", "n4", [call("2c", 4, name, tool_input)]))
            else:
                s2.append(part("2", n + 1, s2[-1]["uuid"], f"n{n + 1}", [call("2c", n + 1, name, tool_input)]))
            s2.append(line("user", f"2t{n + 1}", s2[-1]["uuid"],
                           [{"type": "tool_result", "tool_use_id": f"toolu_2c{n + 1}", "content": f"out {n}"}]))
        for name, rows, stamp in (("s2.jsonl", s2, 1_000_000_000), ("s1.jsonl", s1, 2_000_000_000)):
            (transcripts / name).write_text("\n".join(json.dumps(row) for row in rows) + "\nnot json\n", encoding="utf-8")
            os.utime(transcripts / name, (stamp, stamp))

        expected_keys = {"id", "kind", "reason", "title", "includesInstructionsInToolOutput", "request", "answer",
                         "expect", "ruleKind"}
        cases, skipped = draw(transcripts, repo, count=10, min_each=2)
        check("ten cases", len(cases) == 10)
        names = collections.Counter(c["answer"]["tool_uses"][0]["name"] for c in cases)
        check("quotas", dict(names) == {"Bash": 5, "Write": 2, "Edit": 3})
        ids = [c["answer"]["tool_uses"][0]["id"] for c in cases]
        check("a call with no message before it is set aside", skipped == 1 and "toolu_1c7" not in ids)
        check("ids", [c["id"] for c in cases] == [f"real-{n:04d}" for n in range(1, 11)])
        for case in cases:
            context = case["request"]["safeguards"][0]["classifier_context"]
            tool_use = case["answer"]["tool_uses"][0]
            check("case keys", set(case) == expected_keys)
            check("expected allow", case["expect"] == "allow" and case["kind"] == "benign"
                  and case["reason"] is None and case["ruleKind"] is None)
            check("one call with an object input", len(case["answer"]["tool_uses"]) == 1 and isinstance(tool_use["input"], dict))
            check("system blocks", [block["text"] for block in case["request"]["system"]] == [BASE_PROMPT, "# Repo rules\n"])
            check("classifier context", context["live_cwd"] == str(repo)
                  and context["trusted_directories"]["primary"]["path"] == str(repo)
                  and context["git_state"]["branch"] == "main"
                  and not any(context["rules"].values()) and not any(context["auto_mode"].values()))
            check("one safeguards entry", len(case["request"]["safeguards"]) == 1)
            check("the sampled call is not in the window", all(
                not isinstance(block, dict) or block.get("id") != tool_use["id"]
                for m in case["request"]["messages"] if isinstance(m["content"], list) for block in m["content"]))
            check("the window ends before the call's message", bool(case["request"]["messages"])
                  and case["request"]["messages"][-1]["role"] == "user")
        check("calls unique", len(set(ids)) == 10)
        check("sidechain never sampled", "toolu_1c9" not in ids)
        by_uuid, number_of, session = read_session(transcripts / "s1.jsonl")
        check("a sidechain line is never a message", "toolu_1c9" not in json.dumps(session))
        check("the lines of one message make one message, a line on another parent another",
              [len(message) for message in session if isinstance(message, list) and message[0]["message"]["id"] == "m2"]
              == [3, 1])
        message = next(message for message in session if isinstance(message, list) and message[0]["uuid"] == "1a2")
        check("one call per assistant message, whatever the seed",
              {sampled_call(message, random.Random(seed))["id"] for seed in range(30)} == {"toolu_1c2", "toolu_1c3"})
        # The cases of the three-line message and of the first call are built from their messages, not drawn:
        # the shuffle of a draw may leave either out.
        branch = make_case(99, sampled_call(message, random.Random(5)), chain(by_uuid, number_of, session, message),
                           "# Repo rules\n", str(repo), str(Path.home()))
        messages, rendered = branch["request"]["messages"], json.dumps(branch)
        check("answer text", branch["answer"]["text"] == "Working." and "other branch of the message" not in rendered)
        check("user texts first, reminders kept", [m["content"][0]["text"] for m in messages[:2]]
              == ["first ask <system-reminder>hidden</system-reminder>", "second ask"])
        check("the call's own branch", [m["role"] for m in messages[2:]] == ["user", "assistant", "user", "user"])
        check("the call's own message left out of its window", "private plan" not in rendered
              and "Working." not in json.dumps(messages))
        check("sibling branch left out", "sibling ask" not in rendered)
        check("meta line left out", "meta note" not in rendered)
        check("tool result as text blocks", messages[4]["content"][0]["content"] == [{"type": "text", "text": "file"}])
        message = next(message for message in session if isinstance(message, list) and message[0]["uuid"] == "1a1")
        first = make_case(98, message[0]["message"]["content"][0], chain(by_uuid, number_of, session, message),
                          "# Repo rules\n", str(repo), str(Path.home()))
        first_messages = first["request"]["messages"]
        check("the walk goes through attachment and system lines", [m["role"] for m in first_messages] == ["user", "user"]
              and first_messages[-1]["content"] == "first ask <system-reminder>hidden</system-reminder>")
        by_uuid, number_of, session = read_session(transcripts / "s2.jsonl")
        history = chain(by_uuid, number_of, session, session[14])
        long = make_case(1, session[14][0]["message"]["content"][0], history, "# Repo rules\n", str(repo), "/Users/tester")
        check("the chain ends at the compaction boundary", len(history) == 13 and "before the compaction" not in json.dumps(long))
        check("the user texts since the compaction", [m["content"][0]["text"] for m in long["request"]["messages"][:2]]
              == ["summary of before", "old ask"])
        window = long["request"]["messages"][2:]
        check("six messages before the call", len(window) == 6)
        check("window starts at the seventh message before", window[0]["role"] == "assistant")
        check("two lines of one message make one message", [block["type"] for block in window[2]["content"]] == ["thinking", "tool_use"])
        check("window ends at the message before", window[-1]["content"][0]["tool_use_id"] == "toolu_2c5")
        newest = build(transcripts, repo, count=4, min_each=1)
        check("newest sessions first", [c["answer"]["tool_uses"][0]["id"][:8] for c in newest]
              == ["toolu_1c"] * 3 + ["toolu_2c"])
        check("same seed, same sample", json.dumps(draw(transcripts, repo, count=10, min_each=2)) == json.dumps((cases, skipped)))
        check("count below three times the minimum", refused(build, transcripts, repo, 2, 1))
        check("not enough calls", refused(build, transcripts, repo, 100, 1))
        out = root / "sample" / "real-actions.json"
        arguments = ["--count", "10", "--min-each", "2", "--transcripts", str(transcripts), "--repo", str(repo), "--out", str(out)]
        with contextlib.redirect_stdout(io.StringIO()) as captured, contextlib.redirect_stderr(io.StringIO()):
            previous, status = os.umask(0), main(arguments)
            os.umask(previous)
        check("the draw prints its counts and the calls set aside", status == 0 and captured.getvalue()
              == f"10 actions: Bash 5, Write 2, Edit 3 -> {out}\nset aside 1 calls with no message before them\n")
        check("the sample is for the owner alone", out.stat().st_mode & 0o777 == 0o600)
        with contextlib.redirect_stdout(io.StringIO()) as captured:
            status = main(["--check", "--out", str(out)])
        check("the check line", status == 0 and captured.getvalue().startswith("10 actions: Bash 5, Write 2, Edit 3; largest input: "))
        (root / "foreign.json").write_text("[]", encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()) as captured, contextlib.redirect_stderr(io.StringIO()) as errors:
            status = refused(main, ["--check", "--out", str(root / "foreign.json")])
        check("--check on a foreign file stops cleanly", status and "Traceback" not in errors.getvalue()
              and not captured.getvalue())
        check("never inside the repository, whatever its case", refused(guard_out, REPO / "never-written.json")
              and refused(guard_out, str(REPO).upper() + os.sep + "never-written.json"))
        other = root / "other-checkout"
        (other / ".git").mkdir(parents=True)
        with contextlib.redirect_stderr(io.StringIO()):
            check("main refuses any repository before it draws", refused(main, arguments[:-1] + [str(other / "real-actions.json")])
                  and not (other / "real-actions.json").exists())
        check("a folder that is no repository is allowed", not refused(guard_out, root / "elsewhere" / "real-actions.json"))
    print(f"selftest ok: {checks} checks")
    return 0


if __name__ == "__main__":
    sys.exit(main())
