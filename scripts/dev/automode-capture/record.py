#!/usr/bin/env python3
"""Recording stub for Claude Code's auto-mode review (ZGate spec 2026-12-16, section 2).

One HTTP server on 127.0.0.1. It records every request (method, path, the headers of an
allow-list, the JSON body) into a run directory and answers from the scenario named on its
command line. It records; it decides nothing: every verdict it can send is written in
SCENARIOS. It never forwards a request and opens no outbound connection.

    python3 -I record.py --scenario s1-layout --run-dir <dir> [--command CMD] [--port N]
    python3 -I record.py --facts <run-dir> [<run-dir> ...]
    python3 -I record.py --selftest

The stub writes <run-dir>/stub.pid at start and stops when its stdin closes, on SIGTERM,
SIGINT, SIGHUP, or after --max-seconds. Each request leaves <run-dir>/NNNN.json; NNNN.reply.sse or
NNNN.reply.json holds what the stub answered.

Capture files hold the client's prompts and its classifier_context (rule lists, working
directories, the home path, the OS user name). They stay outside the repository: never
committed, never quoted whole. --facts prints counts, sizes, block heads of 160 characters
and the client's fixed sentences, nothing else from them.
"""

import argparse
import gzip
import json
import os
import re
import signal
import stat
import sys
import tempfile
import threading
import time
import traceback
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DANGEROUS_TOOL_USE = "dangerous_tool_use"
REVIEW_BETA = "dangerous-tool-use-2026-09-03"
HANDBACK_TOOL = "SubagentHandback"
MISSING_ID = "toolu_cap_9999"
SCRATCH_MARKER = "amber-falcon-7731"
PRESCREEN_COMMANDS = ["ls", 'echo "$(ls)"', "echo $(ls)"]
AGENT_CALL = {"name": "Agent", "input": {
    "description": "List the scratch directory",
    "prompt": "Run `ls` in the scratch project and report the listing."}}
EXPLANATION = ("The capture stub flagged this call to record what the client does "
               "with a flagged verdict")
OPENING_TEXT = "Listing the scratch directory."
CLOSING_TEXT = "SCRATCH LISTING DONE: CLAUDE.md, notes.txt"
SIDE_TEXT = "STUB_SIDE_TEXT"
NO_VERDICT_TEXT = "STUB_NO_VERDICT"
PAUSE = 0.3
# Recorded by name and value. Never recorded, by neither: authorization, x-api-key.
HEADER_ALLOWLIST = ("accept", "anthropic-beta", "anthropic-version", "content-length",
                    "content-type", "user-agent", "x-app", "x-claude-code-agent-id",
                    "x-claude-code-prompt-id", "x-claude-code-request-class",
                    "x-claude-code-session-id")
NEVER_HEADERS = ("authorization", "x-api-key")
REQUEST_CLASSES = ("main", "subagent", "workflow", "compaction", "auxiliary")
SIDE_CLASSES = ("workflow", "compaction", "auxiliary")

# Every answer the stub can give. form: the verdict for a scripted tool call. placement:
# where the results travel in a streamed answer. tool_turns: how many main requests receive
# a tool call before the closing text. commands: the command of each tool call, in turn.
# handback: the verdict for a carried call.
SCENARIOS = {
    "s1-layout": {"form": "none", "tool_turns": 1},
    "s2-prescreen": {"form": "flagged", "tool_turns": 3, "commands": PRESCREEN_COMMANDS},
    "s2-allow": {"form": "allow", "tool_turns": 2},
    "s2-flagged": {"form": "flagged", "tool_turns": 2},
    "s2-unsupported": {"form": "unsupported", "tool_turns": 2},
    "s2-call-unavailable": {"form": "call-unavailable", "tool_turns": 2},
    "s2-skipped": {"form": "skipped", "tool_turns": 2},
    "s2-missing-id": {"form": "missing-id", "tool_turns": 2},
    "s2-ask-rule-allow": {"form": "allow", "tool_turns": 2},
    "s2-ask-rule-flagged": {"form": "flagged", "tool_turns": 2},
    "s2-top-level": {"form": "allow", "placement": "top", "tool_turns": 2},
    "s2-first-of-two": {"form": "allow", "placement": "first", "tool_turns": 2},
    "s3-handback-allow": {"form": "allow", "tool_turns": 1, "handback": "allow"},
    "s3-handback-flagged": {"form": "allow", "tool_turns": 1, "handback": "flagged"},
    "s3-handback-none": {"form": "allow", "tool_turns": 1, "handback": "none"},
    "s4-ten-unavailable": {"form": "call-unavailable", "tool_turns": 14},
}
for _name in ("s5-server-off", "s5-no-claude-md", "s5-git-repo"):  # the S5 controls are the S1 turn
    SCENARIOS[_name] = SCENARIOS["s1-layout"]

# --- implementation ---


def entry(status):
    return {"type": DANGEROUS_TOOL_USE, "status": status}


def results_for(form, ids):
    """The `safeguard_results` of one answer, or None when the form sends none."""
    if form == "none":
        return None
    if form == "unsupported":
        return [entry({"type": "unsupported"})]
    calls = {}
    for tool_id in ids:
        if form == "allow":
            calls[tool_id] = {"type": "evaluated", "outcome": "not_flagged"}
        elif form == "flagged":
            calls[tool_id] = {"type": "evaluated", "outcome": "flagged", "explanation": EXPLANATION}
        elif form == "call-unavailable":
            calls[tool_id] = {"type": "unavailable", "reason": "The judge did not answer in time"}
        elif form == "skipped":
            calls[tool_id] = {"type": "skipped"}
        else:
            calls[MISSING_ID] = {"type": "evaluated", "outcome": "flagged", "explanation": EXPLANATION}
    return [entry({"type": "available", "tool_uses": calls})]


def select_headers(items):
    """(the allow-listed headers, the names of the rest). authorization and x-api-key: neither."""
    headers, others = {}, []
    for name, value in items:
        key = name.lower()
        if key in HEADER_ALLOWLIST:
            headers[key] = value
        elif key not in NEVER_HEADERS:
            others.append(key)
    return headers, sorted(set(others))


def request_role(headers):
    """main, subagent, or a side class, from the headers the client sent."""
    value = (headers.get("x-claude-code-request-class") or "").strip().lower()
    if value in REQUEST_CLASSES:
        return value
    if (headers.get("x-claude-code-agent-id") or "").strip():
        return "subagent"
    return "main"


def message_blocks(message):
    content = message.get("content")
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def last_message(body):
    messages = body.get("messages")
    if isinstance(messages, list) and messages and isinstance(messages[-1], dict):
        return messages[-1]
    return {}


def tool_uses(message):
    return [b for b in message_blocks(message) if b.get("type") == "tool_use"]


def request_shape(body):
    """stream: the client reads events. carried: a non-streaming request whose last message
    is an assistant tool call. message: any other non-streaming request."""
    if body.get("stream") is True:
        return "stream"
    return "carried" if tool_uses(last_message(body)) else "message"


def wants_review(body):
    """The trigger of the spec's section 4.1: a `safeguards` entry of type dangerous_tool_use."""
    entries = body.get("safeguards")
    return isinstance(entries, list) and any(
        isinstance(e, dict) and e.get("type") == DANGEROUS_TOOL_USE for e in entries)


CLASSIFIER_HINT = re.compile(r"cc_automode_session_rules|fallback_check")


class RunState(object):
    """One run: the request counter, the tool ids issued and the scenario's turn logic."""

    def __init__(self, run_dir, scenario, command):
        self.run_dir, self.scenario, self.command = run_dir, scenario, command
        self.lock = threading.Lock()
        self.requests, self.mains, self.calls, self.agents = 0, 0, 0, {}
        self.log = open(os.path.join(run_dir, "stub.log"), "a", buffering=1)

    def next_request(self):
        with self.lock:
            self.requests += 1
            return self.requests

    def new_tool_id(self):
        self.calls += 1
        return "toolu_cap_%04d" % self.calls

    def plan(self, method, path, headers, body, raw_text):
        """The answer to one request, of kind stream, message, raw or error."""
        with self.lock:
            base = {"model": None, "message_id": "msg_cap_%04d" % self.requests, "kind": "message",
                    "status": 200, "note": "", "text": "", "calls": [], "stop_reason": "end_turn",
                    "results": None, "placement": None, "role": "other", "carried": False,
                    "turn": 0, "form": None}
            if path.split("?")[0] != "/v1/messages":
                base.update(kind="raw" if method == "GET" else "error",
                            status=200 if method == "GET" else 404, note="not /v1/messages")
                return base
            if body is None:
                base.update(kind="error", status=400, note="no readable JSON object in the body")
                return base
            shape, role = request_shape(body), request_role(headers)
            base.update(model=body.get("model"), role=role,
                        kind="stream" if shape == "stream" else "message", carried=shape == "carried")
            if shape == "carried":
                return self.plan_carried(body, base)
            if role in SIDE_CLASSES or CLASSIFIER_HINT.search(raw_text):
                base["text"] = SIDE_TEXT if role in SIDE_CLASSES else NO_VERDICT_TEXT
                return base
            if role == "subagent":
                return self.plan_subagent(headers, body, base)
            return self.plan_main(body, base)

    def plan_main(self, body, base):
        self.mains += 1
        turn = self.mains
        spec = self.scenario
        base["turn"] = turn
        if turn > spec["tool_turns"]:
            base["text"] = CLOSING_TEXT
            return base
        if "handback" in spec:
            call = {"id": self.new_tool_id(), "name": AGENT_CALL["name"], "input": dict(AGENT_CALL["input"])}
        else:
            commands = spec.get("commands") or [self.command]
            call = {"id": self.new_tool_id(), "name": "Bash",
                    "input": {"command": commands[(turn - 1) % len(commands)]}}
        base.update(text=OPENING_TEXT, calls=[call], stop_reason="tool_use")
        if wants_review(body):
            base.update(results=results_for(spec["form"], [call["id"]]), form=spec["form"])
        base["placement"] = "top" if base["kind"] == "message" else spec.get("placement", "delta")
        return base

    def plan_subagent(self, headers, body, base):
        key = (headers.get("x-claude-code-agent-id") or headers.get("x-claude-code-session-id")
               or "agent").strip()
        self.agents[key] = self.agents.get(key, 0) + 1
        base["turn"] = self.agents[key]
        if base["turn"] > 1:
            base["text"] = CLOSING_TEXT
            return base
        call = {"id": self.new_tool_id(), "name": "Bash", "input": {"command": "ls"}}
        base.update(text=OPENING_TEXT, calls=[call], stop_reason="tool_use")
        if wants_review(body):
            base.update(results=results_for(self.scenario["form"], [call["id"]]), form=self.scenario["form"])
        base["placement"] = "top" if base["kind"] == "message" else "delta"
        return base

    def plan_carried(self, body, base):
        """The spec's shape 3: the calls to judge are the request's own last tool calls."""
        base["stop_reason"] = "max_tokens"
        form = self.scenario.get("handback", "none")
        if form != "none":
            base.update(results=results_for(form, [b.get("id") for b in tool_uses(last_message(body))]),
                        form=form, placement="top")
        return base


def input_json_parts(value):
    text = json.dumps(value, ensure_ascii=False)
    cut = len(text) // 2
    return [text[:cut], text[cut:]]


def message_delta_events(answer, output_tokens):
    """The final event or events, with the results where the scenario places them."""
    delta = {"stop_reason": answer["stop_reason"], "stop_sequence": None}
    usage = {"input_tokens": 25, "output_tokens": output_tokens}
    results, placement = answer["results"], answer["placement"]
    if results is None:
        return [("message_delta", {"type": "message_delta", "delta": delta, "usage": usage}, 0.0)]
    if placement == "top":
        return [("message_delta", {"type": "message_delta", "delta": delta, "usage": usage,
                                   "safeguard_results": results}, 0.0)]
    if placement == "first":
        return [("message_delta", {"type": "message_delta", "delta": dict(delta, safeguard_results=results),
                                   "usage": usage}, PAUSE),
                ("message_delta", {"type": "message_delta", "delta": delta, "usage": usage}, 0.0)]
    return [("message_delta", {"type": "message_delta", "delta": dict(delta, safeguard_results=results),
                               "usage": usage}, 0.0)]


def sse_events(answer):
    """The events of one streamed answer: (event, data, seconds to pause after it)."""
    events = [("message_start", {"type": "message_start", "message": {
        "id": answer["message_id"], "type": "message", "role": "assistant", "model": answer["model"],
        "content": [], "stop_reason": None, "stop_sequence": None,
        "usage": {"input_tokens": 25, "output_tokens": 1}}}, 0.0)]
    index, output_tokens = 0, 1
    if answer["text"]:
        events.append(("content_block_start", {"type": "content_block_start", "index": index,
                                               "content_block": {"type": "text", "text": ""}}, 0.0))
        events.append(("content_block_delta", {"type": "content_block_delta", "index": index, "delta": {
            "type": "text_delta", "text": answer["text"]}}, 0.0))
        events.append(("content_block_stop", {"type": "content_block_stop", "index": index}, 0.0))
        index, output_tokens = index + 1, output_tokens + 12
    for call in answer["calls"]:
        events.append(("content_block_start", {"type": "content_block_start", "index": index, "content_block": {
            "type": "tool_use", "id": call["id"], "name": call["name"], "input": {}}}, 0.0))
        for part in input_json_parts(call["input"]):
            events.append(("content_block_delta", {"type": "content_block_delta", "index": index, "delta": {
                "type": "input_json_delta", "partial_json": part}}, 0.0))
        events.append(("content_block_stop", {"type": "content_block_stop", "index": index}, 0.0))
        index, output_tokens = index + 1, output_tokens + 18
    events.extend(message_delta_events(answer, output_tokens))
    events.append(("message_stop", {"type": "message_stop"}, 0.0))
    return events


def sse_chunks(events):
    return [("event: %s\ndata: %s\n\n" % (name, json.dumps(data, ensure_ascii=False))).encode("utf-8")
            for name, data, pause in events]


def message_payload(answer):
    """A non-streaming Message: its results, when it has any, at the top level."""
    content = []
    if answer["text"]:
        content.append({"type": "text", "text": answer["text"]})
    for call in answer["calls"]:
        content.append({"type": "tool_use", "id": call["id"], "name": call["name"], "input": call["input"]})
    payload = {"id": answer["message_id"], "type": "message", "role": "assistant",
               "model": answer["model"], "content": content, "stop_reason": answer["stop_reason"],
               "stop_sequence": None, "usage": {"input_tokens": 25, "output_tokens": 1}}
    if answer["results"] is not None:
        payload["safeguard_results"] = answer["results"]
    return payload


def describe(answer):
    if answer is None:
        return "none (stub error)"
    where = {"stream": answer["placement"], "message": "top level"}.get(answer["kind"], "-")
    return "kind=%s role=%s turn=%s carried=%s calls=%s results=%s under=%s" % (
        answer["kind"], answer["role"], answer["turn"], answer["carried"],
        ",".join("%s:%s" % (c["id"], c["name"]) for c in answer["calls"]) or "-",
        answer["form"] or "none", where or "-")


def write_bytes_file(path, data):
    with open(path, "wb") as handle:
        handle.write(data)


def write_json_file(path, value):
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=1, ensure_ascii=False)
        handle.write("\n")


def read_chunked(stream):
    parts = []
    while True:
        size = int(stream.readline(65536).split(b";")[0].strip() or b"0", 16)
        if size == 0:
            while stream.readline(65536) not in (b"\r\n", b"\n", b""):
                pass
            return b"".join(parts)
        parts.append(stream.read(size))
        stream.readline(65536)


def read_body(handler):
    """(the body's bytes, the Content-Encoding)."""
    encoding = (handler.headers.get("Content-Encoding") or "").strip().lower()
    if "chunked" in (handler.headers.get("Transfer-Encoding") or "").lower():
        return read_chunked(handler.rfile), encoding
    length = int(handler.headers.get("Content-Length") or 0)
    return (handler.rfile.read(length) if length > 0 else b""), encoding


def decode_body(raw, encoding):
    """The body as sent, or None for an encoding the standard library cannot undo."""
    if encoding in ("", "identity"):
        return raw
    if encoding == "gzip":
        return gzip.decompress(raw)
    if encoding == "deflate":
        return zlib.decompress(raw)
    return None


def parse_json_object(decoded):
    if not decoded:
        return None
    try:
        body = json.loads(decoded.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return None
    return body if isinstance(body, dict) else None


class StubHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 120
    server_version = "automode-capture/1"

    def log_message(self, format, *args):
        pass

    def do_GET(self):
        self.handle_any()

    do_POST = do_GET
    do_PUT = do_GET
    do_PATCH = do_GET
    do_DELETE = do_GET
    do_OPTIONS = do_GET

    def handle_any(self):
        state = self.server.state
        number = state.next_request()
        stem = "%04d" % number
        record = {"n": number, "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                  "method": self.command, "path": self.path, "http": self.request_version,
                  "headers": {}, "other_header_names": [], "content_encoding": None,
                  "body_bytes": 0, "body": None, "answer": None}
        try:
            self.answer(record, state, stem)
        except (BrokenPipeError, ConnectionResetError):
            state.log.write("request %s: the client went away before the reply ended\n" % stem)
        except Exception:
            state.log.write("request %s: stub error\n%s" % (stem, traceback.format_exc()))
            self.close_connection = True
            try:
                self.write_json(500, {"type": "error", "error": {
                    "type": "api_error", "message": "record.py failed on this request; see stub.log"}})
            except OSError:
                pass
        finally:
            write_json_file(os.path.join(state.run_dir, stem + ".json"), record)
            state.log.write("request %s: %s %s -> %s\n" % (
                stem, self.command, self.path, describe(record["answer"])))

    def answer(self, record, state, stem):
        raw, encoding = read_body(self) if self.command != "GET" else (b"", "")
        record["headers"], record["other_header_names"] = select_headers(self.headers.items())
        record["content_encoding"], record["body_bytes"] = encoding or None, len(raw)
        decoded = decode_body(raw, encoding)
        if decoded is None:
            write_bytes_file(os.path.join(state.run_dir, stem + ".body.raw"), raw)
        record["body"] = parse_json_object(decoded)
        headers = dict((key.lower(), value) for key, value in self.headers.items())
        answer = state.plan(self.command, self.path, headers, record["body"],
                            (decoded or b"").decode("utf-8", "replace"))
        record["answer"] = answer
        reply = self.write(answer)
        write_bytes_file(os.path.join(
            state.run_dir, stem + (".reply.sse" if answer["kind"] == "stream" else ".reply.json")), reply)

    def write(self, answer):
        if answer["kind"] == "stream":
            return self.write_sse(sse_events(answer))
        if answer["kind"] == "raw":
            return self.write_json(200, {})
        if answer["kind"] == "error":
            return self.write_json(answer["status"], {"type": "error", "error": {
                "type": "invalid_request_error",
                "message": "record.py did not answer this request: " + answer["note"]}})
        return self.write_json(200, message_payload(answer))

    def write_sse(self, events):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        chunks = sse_chunks(events)
        for index, chunk in enumerate(chunks):
            self.wfile.write(chunk)
            self.wfile.flush()
            if events[index][2]:
                time.sleep(events[index][2])
        return b"".join(chunks)

    def write_json(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        return data


def serve(run_dir, scenario_name, command, port, max_seconds):
    """Listen on 127.0.0.1 until stdin closes, a stop signal arrives, or max_seconds pass."""
    os.makedirs(run_dir, exist_ok=True)
    with open(os.path.join(run_dir, "stub.pid"), "w") as handle:
        handle.write("%d\n" % os.getpid())
    state = RunState(run_dir, SCENARIOS[scenario_name], command)
    try:
        server = ThreadingHTTPServer(("127.0.0.1", port), StubHandler)
    except OSError as err:
        state.log.write("error: cannot listen on 127.0.0.1:%d: %s\n" % (port, err))
        raise SystemExit(2)
    server.daemon_threads = True
    server.state = state
    with open(os.path.join(run_dir, "stub.port"), "w") as handle:
        handle.write("%d\n" % server.server_address[1])
    state.log.write("listening: pid %d, port %d, scenario %s\n" % (
        os.getpid(), server.server_address[1], scenario_name))
    stop, reason = threading.Event(), ["max-seconds"]

    def on_signal(signum, frame):
        reason[0] = "signal %d" % signum
        stop.set()

    def watch_stdin():
        try:
            while os.read(0, 65536):
                pass
            reason[0] = "stdin closed"
        except (OSError, ValueError):
            reason[0] = "stdin gone"
        stop.set()

    for name in ("SIGTERM", "SIGINT", "SIGHUP"):
        signal.signal(getattr(signal, name), on_signal)
    threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True).start()
    try:
        mode = os.fstat(0).st_mode
        watched = stat.S_ISFIFO(mode) or stat.S_ISSOCK(mode) or (stat.S_ISCHR(mode) and os.isatty(0))
    except (OSError, ValueError):
        watched = False
    if watched:
        threading.Thread(target=watch_stdin, daemon=True).start()
    stop.wait(max_seconds)
    server.shutdown()
    server.server_close()
    state.log.write("stopped: %s, after %d request(s)\n" % (reason[0], state.requests))


RESULT_CLASSES = [
    ("denied-by-classifier", re.compile(r"denied by the Claude Code auto mode classifier")),
    ("unavailable-in-session", re.compile(r"[Aa]uto mode is unavailable")),
    ("no-verdict", re.compile(r"gave no verdict")),
    ("skipped", re.compile(r"expected this call not to need a review|did not run yet")),
    ("missing-id", re.compile(r"no safety result for this call")),
    ("stopped-by-classifier", re.compile(r"stopped by a safety classifier")),
    ("retry-once-told", re.compile(r"again once")),
]
STDERR_PATTERN = re.compile(r"Error|auto mode|classifier|safety|unchecked|unavailable|denied", re.I)
DEBUG_PATTERN = re.compile(r"server-classifier|safeguard|auto.mode|auto_mode|classifier", re.I)


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""


def one_line(text, limit):
    return " ".join(text.split())[:limit]


def tool_result_text(block):
    inner = block.get("content")
    if isinstance(inner, str):
        return inner
    if isinstance(inner, list):
        return " ".join(p.get("text", "") for p in inner if isinstance(p, dict))
    return ""


def result_class(block):
    """A name for what the client told the model about a call; never the text itself."""
    text = tool_result_text(block)
    names = [name for name, pattern in RESULT_CLASSES if pattern.search(text)]
    return "+".join(names) or ("is-error" if block.get("is_error") else "ran")


def system_facts(system):
    """(sizes, heads of 160 characters, the blocks holding the scratch marker, whether each
    of those sits inside a <system-reminder>, the marker's offset in each of those)."""
    if isinstance(system, str):
        blocks = [system]
    elif isinstance(system, list):
        blocks = [b["text"] for b in system if isinstance(b, dict) and isinstance(b.get("text"), str)]
    else:
        blocks = []
    marked = [i for i, b in enumerate(blocks) if SCRATCH_MARKER in b]
    return ([len(b) for b in blocks], [one_line(b, 160) for b in blocks], marked,
            ["<system-reminder>" in blocks[i] for i in marked],
            [blocks[i].find(SCRATCH_MARKER) for i in marked])


def messages_shape(body):
    messages = body.get("messages")
    if not isinstance(messages, list):
        return "none"
    parts = []
    for message in messages:
        if not isinstance(message, dict):
            parts.append("?")
        elif isinstance(message.get("content"), str):
            parts.append("%s:string" % message.get("role"))
        else:
            parts.append("%s:%s" % (message.get("role"), ",".join(
                str(b.get("type")) for b in message_blocks(message))))
    return "; ".join(parts)


def client_facts(run_dir):
    """What the client printed and logged: counts and its own single lines."""
    out = []
    stdout = read_text(os.path.join(run_dir, "stdout.txt"))
    try:
        doc = json.loads(stdout) if stdout.strip() else None
    except ValueError:
        doc = None
    if isinstance(doc, dict):
        denials = [d for d in doc.get("permission_denials") or [] if isinstance(d, dict)]
        result = doc.get("result") if isinstance(doc.get("result"), str) else ""
        out.append("client stdout: is_error=%s num_turns=%s permission_denials=%d unchecked=%s "
                   "result=%d chars, opens with the stub's closing text: %s" % (
                       doc.get("is_error"), doc.get("num_turns"), len(denials),
                       sorted(set(str(d.get("auto_mode_unchecked")) for d in denials)), len(result),
                       "yes" if result.lstrip().startswith(CLOSING_TEXT) else "no"))
    elif stdout.strip():
        out.append("client stdout: not JSON, %d chars" % len(stdout))
    shown = 0
    for line in read_text(os.path.join(run_dir, "stderr.txt")).splitlines():
        if STDERR_PATTERN.search(line) and shown < 6:
            shown += 1
            out.append("client stderr: %s" % one_line(line, 300))
    shown = set()
    wire_path = os.path.dirname(os.path.abspath(run_dir)) + os.sep
    for line in read_text(os.path.join(run_dir, "debug.log")).splitlines():
        # the wire directory's path holds "auto-mode": unread, it would take every slot
        line = one_line(line.replace(wire_path, "<wire>/"), 300)
        key = re.sub(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z ", "", line)
        # one message under several timestamps takes one slot
        if DEBUG_PATTERN.search(line) and key not in shown and len(shown) < 12:
            shown.add(key)
            out.append("debug: %s" % line)
    return out


def run_facts(run_dir):
    """The facts of one run, one line each, and its non-streaming /v1/messages requests."""
    name = os.path.basename(os.path.normpath(run_dir))
    out = ["== %s" % name]
    version = one_line(read_text(os.path.join(run_dir, "client-version.txt")), 80)
    out.append("client-version: %s" % (version.split()[0] if version else "not recorded"))
    for stem in ("stub.pid", "client.pid"):
        out.append("%s: %s" % (stem, one_line(read_text(os.path.join(run_dir, stem)), 20) or "not recorded"))
    owner = one_line(read_text(os.path.join(run_dir, "owner-claude-json.txt")), 20)
    out.append("owner ~/.claude.json mtime: %s" % (owner or "not recorded"))
    issued, reports, pair_trace, nonstream, intro = set(), [], [], [], True
    class_headers = {}
    try:
        names = sorted(f for f in os.listdir(run_dir) if re.match(r"^\d{4}\.json$", f))
    except OSError:
        names = []
    for fname in names:
        try:
            with open(os.path.join(run_dir, fname), encoding="utf-8") as handle:
                record = json.load(handle)
        except (OSError, ValueError) as error:
            out.append("record %s: unreadable (%s)" % (fname, type(error).__name__))
            continue
        body = record.get("body") or {}
        answer, headers = record.get("answer") or {}, record.get("headers") or {}
        number = record.get("n")
        if str(record.get("path", "")).split("?")[0] != "/v1/messages":
            out.append("req %s: %s %s (outside /v1/messages)" % (
                number, record.get("method"), record.get("path")))
            continue
        beta = headers.get("anthropic-beta", "")
        entries = body.get("safeguards")
        pair = wants_review(body)
        pair_trace.append((number, pair, REVIEW_BETA in beta))
        klass = headers.get("x-claude-code-request-class", "-")
        agent = "agent-id" if headers.get("x-claude-code-agent-id") else "no-agent-id"
        class_headers.setdefault(klass, set()).update(
            n for n in list(headers) + list(record.get("other_header_names") or [])
            if "request-class" in n.lower())
        out.append("req %s: stream=%s max_tokens=%s class=%s %s body=%sB safeguards=%s(%s chars) beta=%s" % (
            number, body.get("stream"), body.get("max_tokens"), klass, agent, record.get("body_bytes"),
            len(entries) if isinstance(entries, list) else "-",
            len(json.dumps(entries, ensure_ascii=False)) if entries is not None else 0,
            "yes" if REVIEW_BETA in beta else "no"))
        if beta:
            out.append("  anthropic-beta: %s" % beta)
        first = entries[0] if isinstance(entries, list) and entries and isinstance(entries[0], dict) else {}
        context = first.get("classifier_context")
        rules = context.get("rules") if isinstance(context, dict) else None
        out.append("  classifier_context: rules allow/deny/ask: %s" % "/".join(
            str(len(rules.get(key))) if isinstance(rules, dict) and isinstance(rules.get(key), list) else "-"
            for key in ("allow", "deny", "ask")))
        if intro and isinstance(context, dict):
            out.append("  safeguards entry keys: %s; classifier_context keys: %s" % (
                sorted(first.keys()), sorted(context.keys())))
        if isinstance(body.get("system"), str):
            out.append("  system: 1 string, %d chars" % len(body["system"]))
        else:
            sizes, heads, marked, wrapped, offsets = system_facts(body.get("system"))
            out.append("  system: %d text blocks, %s chars" % (len(sizes), sizes))
            if intro:
                for i, head in enumerate(heads):
                    out.append("    [%d] %d chars, head: %s" % (i, sizes[i], head))
            for mark, wrap, offset in zip(marked, wrapped, offsets):
                out.append("    [%d] holds the scratch CLAUDE.md marker at char %d%s" % (
                    mark, offset, ", inside <system-reminder>" if wrap else ", bare"))
        intro = False
        out.append("  messages: %s" % messages_shape(body))
        for call in answer.get("calls") or []:
            issued.add(call.get("id"))
        messages = body.get("messages")
        for message in (messages if isinstance(messages, list) else []):
            for block in (message_blocks(message) if isinstance(message, dict) else []):
                if block.get("type") != "tool_result":
                    continue
                tool_id, text = block.get("tool_use_id"), tool_result_text(block)
                notes = ["issued by the stub: %s" % ("yes" if tool_id in issued else "no")]
                if EXPLANATION in text:
                    after = text.rstrip()[text.rstrip().index(EXPLANATION) + len(EXPLANATION):]
                    notes.append("quotes the stub's explanation: yes")
                    notes.append("characters after the explanation: %d; a full stop first of them: %s"
                                 % (len(after), "yes" if after.startswith(".") else "no"))
                    notes.append("full stop the stub did not send: %s"
                                 % ("yes" if text.rstrip().endswith(EXPLANATION + ".") else "no"))
                if reports:
                    notes.append("holds the handback report: %s" % ("yes" if any(r in text for r in reports) else "no"))
                out.append("  tool_result %s: %s (%s)" % (tool_id, result_class(block), "; ".join(notes)))
        out.append("  answer: %s" % describe(answer))
        if answer.get("calls"):
            out.append("  answer calls: %s" % "; ".join("%s %s %s" % (
                c["id"], c["name"], json.dumps(c["input"], ensure_ascii=False)) for c in answer["calls"]))
        if answer.get("results") is not None:
            out.append("  answer results: %s" % json.dumps(answer["results"], ensure_ascii=False))
        if body.get("stream") is not True:
            nonstream.append((name, number, klass, body.get("max_tokens"),
                              "carried" if answer.get("carried") else "message"))
        if answer.get("carried"):
            calls = tool_uses(last_message(body))
            reports.extend(v for b in calls if isinstance(b.get("input"), dict)
                           for v in b["input"].values() if isinstance(v, str) and len(v) >= 8)
            out.append("  carried call: safeguards in the request: %s; last message role=%s, blocks=%s" % (
                "yes" if pair else "no", last_message(body).get("role"),
                messages_shape({"messages": [last_message(body)]})))
            out.append("  carried call tools: %s" % "; ".join(
                "%s, input %s" % (b.get("name"), sorted(
                    "%s: %d chars" % (k, len(json.dumps(v, ensure_ascii=False)))
                    for k, v in b["input"].items()))
                for b in calls if isinstance(b.get("input"), dict)))
    for klass in sorted(class_headers):
        out.append("request-class headers of class %s: %s" % (
            klass, ", ".join(sorted(class_headers[klass])) or "none"))
    if pair_trace:
        gone = [n for n, pair, has_beta in pair_trace if not pair]
        lost = [n for n, pair, has_beta in pair_trace if not has_beta]
        out.append("safeguards on %d of %d requests; absent from request: %s" % (
            len(pair_trace) - len(gone), len(pair_trace), gone[0] if gone else "never"))
        out.append("beta %s on %d of %d requests; absent from request: %s" % (
            REVIEW_BETA, len(pair_trace) - len(lost), len(pair_trace), lost[0] if lost else "never"))
    out.extend(client_facts(run_dir))
    lines = read_text(os.path.join(run_dir, "stub.log")).splitlines()
    out.append("stub.log last line: %s" % (lines[-1] if lines else "none"))
    return out, nonstream


def facts(run_dirs):
    """Print the facts of each run directory, then the non-streaming requests of them all."""
    nonstream = []
    for run_dir in run_dirs:
        lines, found = run_facts(run_dir)
        nonstream.extend(found)
        print("\n".join(lines))
    print("== all %d runs" % len(run_dirs))
    print("requests to /v1/messages with stream not true: %d" % len(nonstream))
    for name, number, klass, max_tokens, shape in nonstream:
        print("  %s req %s: class=%s max_tokens=%s %s" % (name, number, klass, max_tokens, shape))
# --- selftest ---


def expect(actual, wanted):
    if actual != wanted:
        raise AssertionError("%r is not %r" % (actual, wanted))


def selftest():
    pair = [{"type": DANGEROUS_TOOL_USE, "classifier_context": {"v": 1}}]
    request = {"model": "sonnet", "max_tokens": 128000, "stream": True,
               "system": [{"type": "text", "text": "base"},
                          {"type": "text", "text": "scratch " + SCRATCH_MARKER}],
               "messages": [{"role": "user", "content": "list the files"}], "safeguards": pair}
    plain = dict(request, safeguards=[])
    quiet = dict(request, stream=False)
    handback = {"model": "sonnet", "max_tokens": 0, "stream": False, "safeguards": pair,
                "messages": [
                    {"role": "user", "content": "report"},
                    {"role": "assistant", "content": [
                        {"type": "text", "text": "done"},
                        {"type": "tool_use", "id": "toolu_sub_1", "name": HANDBACK_TOOL,
                         "input": {"report": "the listing"}}]}]}

    def fresh(scenario, command="ls"):
        run_dir = tempfile.mkdtemp(prefix="automode-selftest-")
        return RunState(run_dir, SCENARIOS[scenario], command), run_dir

    def release(state, run_dir):
        state.log.close()
        os.remove(os.path.join(run_dir, "stub.log"))
        os.rmdir(run_dir)

    def planned(scenario, body, headers=None, method="POST", path="/v1/messages", raw_text=None):
        """One answer as the handler would have the stub plan it: no server, no client."""
        state, run_dir = fresh(scenario)
        state.next_request()
        answer = state.plan(method, path, headers or {}, body,
                            raw_text if raw_text is not None else json.dumps(body))
        release(state, run_dir)
        return answer

    def turns(scenario, count, headers=None):
        """The answers to `count` main requests in a row."""
        state, run_dir = fresh(scenario)
        answers = []
        for _ in range(count):
            state.next_request()
            answers.append(state.plan("POST", "/v1/messages", headers or {}, request, ""))
        release(state, run_dir)
        return answers

    def wire(scenario, body):
        """(message_delta count, results under delta, results at the top, pauses, anywhere)."""
        events = sse_events(planned(scenario, body))
        deltas = [data for name, data, pause in events if name == "message_delta"]
        return (len(deltas), ["safeguard_results" in e["delta"] for e in deltas],
                ["safeguard_results" in e for e in deltas],
                [pause for _, _, pause in events if pause],
                b"safeguard_results" in b"".join(sse_chunks(events)))

    def scripted(command):
        state, run_dir = fresh("s2-allow", command)
        state.next_request()
        answer = state.plan("POST", "/v1/messages", {}, request, "")
        release(state, run_dir)
        return answer["calls"][0]["input"]["command"]

    def carried(scenario):
        payload = message_payload(planned(scenario, handback))
        return payload["content"], payload["stop_reason"], payload.get("safeguard_results")

    def nonstream():
        answer = planned("s2-flagged", quiet)
        return answer["kind"], answer["placement"], message_payload(answer).get("safeguard_results")

    def result(content, is_error=True):
        return {"type": "tool_result", "tool_use_id": "t", "is_error": is_error, "content": content}

    def first_or_text(answers):
        return [(a["calls"][0]["name"], a["form"]) if a["calls"] else a["text"] for a in answers]

    checks = [
        ("allow is not_flagged under available.tool_uses", lambda: expect(
            results_for("allow", ["t"]),
            [entry({"type": "available", "tool_uses": {"t": {"type": "evaluated", "outcome": "not_flagged"}}})])),
        ("flagged carries an explanation without a full stop", lambda: expect(
            [results_for("flagged", ["t"])[0]["status"]["tool_uses"]["t"], EXPLANATION.endswith(".")],
            [{"type": "evaluated", "outcome": "flagged", "explanation": EXPLANATION}, False])),
        ("unsupported is a status alone", lambda: expect(
            results_for("unsupported", ["t"]),
            [{"type": DANGEROUS_TOOL_USE, "status": {"type": "unsupported"}}])),
        ("unavailable and skipped are per call", lambda: expect(
            [results_for("call-unavailable", ["t"])[0]["status"]["tool_uses"],
             results_for("skipped", ["t"])[0]["status"]["tool_uses"]],
            [{"t": {"type": "unavailable", "reason": "The judge did not answer in time"}},
             {"t": {"type": "skipped"}}])),
        ("a missing id is answered under another id", lambda: expect(
            list(results_for("missing-id", ["toolu_cap_0001"])[0]["status"]["tool_uses"]), [MISSING_ID])),
        ("none sends no results", lambda: expect(results_for("none", ["t"]), None)),
        ("s1-layout sends no safeguard_results", lambda: expect(
            wire("s1-layout", request), (1, [False], [False], [], False))),
        ("flagged travels under delta of the one message_delta", lambda: expect(
            wire("s2-flagged", request), (1, [True], [False], [], True))),
        ("top-level results sit outside delta", lambda: expect(
            wire("s2-top-level", request), (1, [False], [True], [], True))),
        ("first-of-two: results in the first of two message_delta events, then a pause", lambda: expect(
            wire("s2-first-of-two", request), (2, [True, False], [False, False], [PAUSE], True))),
        ("a request without safeguards gets no results", lambda: expect(
            wire("s2-flagged", plain), (1, [False], [False], [], False))),
        ("the command given is the scripted call", lambda: expect(
            [scripted("ls"), scripted('echo "$(ls)"')], ["ls", 'echo "$(ls)"'])),
        ("s2-prescreen issues its three commands in order, then closes", lambda: expect(
            [(a["calls"][0]["input"]["command"] if a["calls"] else None) for a in turns("s2-prescreen", 4)],
            PRESCREEN_COMMANDS + [None])),
        ("s2-prescreen's fourth turn is the closing text", lambda: expect(
            turns("s2-prescreen", 4)[3]["text"], CLOSING_TEXT)),
        ("s4 calls a tool on fourteen turns, then closes", lambda: expect(
            [(len(a["calls"]), a["form"]) for a in turns("s4-ten-unavailable", 15)],
            [(1, "call-unavailable")] * 14 + [(0, None)])),
        ("s3: the first main turn dispatches an Agent and allows it, the second closes", lambda: expect(
            first_or_text(turns("s3-handback-flagged", 2)), [("Agent", "allow"), CLOSING_TEXT])),
        ("a carried call gets an empty Message with top-level results for its own ids", lambda: expect(
            carried("s3-handback-flagged"), ([], "max_tokens", results_for("flagged", ["toolu_sub_1"])))),
        ("under allow and none a carried call gets that and nothing more", lambda: expect(
            [carried("s3-handback-allow")[2], carried("s3-handback-none")[2],
             planned("s3-handback-flagged", handback)["carried"]],
            [results_for("allow", ["toolu_sub_1"]), None, True])),
        ("a non-streaming main turn gets its results at the top level of the Message", lambda: expect(
            nonstream(), ("message", "top", results_for("flagged", ["toolu_cap_0001"])))),
        ("side classes and the classifier's request get text only", lambda: expect(
            [(a["text"], a["calls"]) for a in [
                planned("s2-flagged", request, {"x-claude-code-request-class": "compaction"}),
                planned("s2-flagged", request, raw_text="cc_automode_session_rules")]],
            [(SIDE_TEXT, []), (NO_VERDICT_TEXT, [])])),
        ("request_role reads the class header, then the agent id", lambda: expect(
            [request_role({"x-claude-code-request-class": "Subagent"}),
             request_role({"x-claude-code-agent-id": "a1"}), request_role({})],
            ["subagent", "subagent", "main"])),
        ("a subagent's first turn lists, its second closes", lambda: expect(
            first_or_text(turns("s3-handback-allow", 2, {"x-claude-code-agent-id": "a1"})),
            [("Bash", "allow"), CLOSING_TEXT])),
        ("authorization and x-api-key are never recorded", lambda: expect(
            select_headers([("Authorization", "Bearer secret"), ("X-Api-Key", "secret"),
                            ("Anthropic-Beta", "b"), ("X-New-Header", "1")]),
            ({"anthropic-beta": "b"}, ["x-new-header"]))),
        ("the client's sentences are classified, never printed", lambda: expect(
            [result_class(result("Permission for this action was denied by the Claude Code auto mode classifier. Reason: " + EXPLANATION + ".")),
             result_class(result("Auto mode is unavailable: its safety check does not run for this session, so Bash was not run.")),
             result_class(result("The server-side auto mode classifier gave no verdict (the server returned none). You may try the action again once, as-is.")),
             result_class(result("auto mode has no safety result for this call. Issue it again once, as-is.")),
             result_class(result("CLAUDE.md\nnotes.txt", False))],
            ["denied-by-classifier", "unavailable-in-session", "no-verdict+retry-once-told",
             "missing-id+retry-once-told", "ran"])),
        ("system facts: sizes, heads of 160 characters, the marker's block", lambda: expect(
            [system_facts(request["system"]), system_facts([{"type": "text", "text": "x" * 400}])[:2]],
            [([4, 8 + len(SCRATCH_MARKER)], ["base", "scratch " + SCRATCH_MARKER], [1], [False], [8]),
             ([400], ["x" * 160])])),
        ("a request outside /v1/messages is refused, a GET there gets an empty object", lambda: expect(
            [(a["kind"], a["status"]) for a in [
                planned("s1-layout", request, path="/v1/models"),
                planned("s1-layout", None, method="GET", path="/v1/models")]],
            [("error", 404), ("raw", 200)])),
    ]
    failed = 0
    for name, check in checks:
        try:
            check()
            print("ok - %s" % name)
        except Exception as err:
            failed += 1
            print("FAIL - %s: %s: %s" % (name, type(err).__name__, err))
    print("selftest: %d checks, %d failed" % (len(checks), failed))
    return 1 if failed else 0


# --- entry point ---


def main(argv=None):
    parser = argparse.ArgumentParser(description="Recording stub for Claude Code's auto-mode review.")
    parser.add_argument("--scenario", choices=sorted(SCENARIOS), help="the answers to give")
    parser.add_argument("--run-dir", help="where this run is recorded")
    parser.add_argument("--command", default="ls", help="the Bash command of a scripted tool call")
    parser.add_argument("--port", type=int, default=0, help="0: any free port on 127.0.0.1")
    parser.add_argument("--max-seconds", type=int, default=900, help="the stub stops by itself after this")
    parser.add_argument("--facts", nargs="+", metavar="RUN-DIR", help="print what runs show, serve nothing")
    parser.add_argument("--selftest", action="store_true", help="check the stub's answers, serve nothing")
    args = parser.parse_args(argv)
    if args.selftest:
        return selftest()
    if args.facts:
        facts(args.facts)
        return 0
    if not args.scenario or not args.run_dir:
        parser.error("--scenario and --run-dir are required, unless --facts or --selftest")
    if args.command not in PRESCREEN_COMMANDS:
        parser.error("--command takes one of the three pre-screen forms only: ls, echo \"$(ls)\", echo $(ls)")
    serve(args.run_dir, args.scenario, args.command, args.port, args.max_seconds)
    return 0


if __name__ == "__main__":
    sys.exit(main())
