#!/usr/bin/env python3
"""load_loop.py <base-url> --log <file> [--prompt-tokens 2000] [--decode-tokens 256]

The conversation that runs beside the bake-off on the same engine: a 2,000-token prompt and 256 decoded
tokens, back to back, through the request helper of /Volumes/ssd/ai/bench/scripts/benchlib.py, until the
process is stopped (SIGTERM: it prints its tally and exits). The local candidates' latency is the figure
measured while it runs. python3 -I.
"""
import argparse
import json
import signal
import statistics
import sys
from pathlib import Path

sys.path.insert(0, "/Volumes/ssd/ai/bench/scripts")
import benchlib as L  # noqa: E402

SENTENCE = ("The release notes describe a small change to the proxy: requests are routed by alias, responses "
            "are relayed as they arrive, and the traffic log keeps a short ring of recent calls. ")
running = True


def build_prompt(base, tokens):
    """Filler text whose token count, by the engine's own /tokenize, is the largest that fits in `tokens`."""
    if not L.tokenize(base, SENTENCE):
        raise SystemExit("the engine refuses /tokenize: the prompt cannot be sized")
    low, high = 0, tokens
    while low < high:
        middle = (low + high + 1) // 2
        if len(L.tokenize(base, SENTENCE * middle)) <= tokens:
            low = middle
        else:
            high = middle - 1
    return SENTENCE * low


def tally(latencies, errors):
    middle = f", median {statistics.median(latencies):.2f} s" if latencies else ""
    return f"load loop stopped: {len(latencies) + errors} requests, {errors} errors{middle}"


def main(argv=None):
    parser = argparse.ArgumentParser(description="A conversation that loads the engine while the bake-off runs.")
    parser.add_argument("base", nargs="?", help="the engine's base URL, http://127.0.0.1:<port>")
    parser.add_argument("--log", help="one JSON line per request")
    parser.add_argument("--prompt-tokens", type=int, default=2000)
    parser.add_argument("--decode-tokens", type=int, default=256)
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args(argv)
    if args.selftest:
        return selftest()
    if not args.base or not args.log:
        raise SystemExit("load_loop.py <base-url> --log <file> is required")
    prompt = build_prompt(args.base, args.prompt_tokens)
    size = len(L.tokenize(args.base, prompt) or [])
    print(f"load loop on {args.base}: prompt {size} tokens, {args.decode_tokens} decoded tokens per request", flush=True)

    def stop(*_):
        global running
        running = False

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    latencies, errors = [], 0
    with open(args.log, "a", encoding="utf-8") as log:
        while running:
            reply = L.chat(args.base, [{"role": "user", "content": prompt}], timeout=900,
                           max_tokens=args.decode_tokens)
            usage = reply["usage"] or {}
            log.write(json.dumps({"t": L.now_iso(), "latency_s": reply["latency_s"], "error": reply["error"],
                                  "prompt_tokens": usage.get("prompt_tokens"),
                                  "decode_tokens": usage.get("completion_tokens")}) + "\n")
            log.flush()
            if reply["error"]:
                errors += 1
            else:
                latencies.append(reply["latency_s"])
    print(tally(latencies, errors), flush=True)
    return 0


def selftest():
    checks = 0

    def check(name, condition):
        nonlocal checks
        checks += 1
        if not condition:
            raise SystemExit(f"selftest FAILED at check {checks}: {name}")

    real, L.tokenize = L.tokenize, (lambda base, text: list(range(len(text) // 5)))
    prompt = build_prompt("http://127.0.0.1:1", 2000)
    L.tokenize = real
    size = len(prompt) // 5
    check("at most 2,000 tokens", size <= 2000)
    check("within one sentence of 2,000", size > 2000 - len(SENTENCE) // 5)
    check("filler only", prompt == SENTENCE * prompt.count(SENTENCE))
    check("tally with answers", tally([1.0, 3.0], 1) == "load loop stopped: 3 requests, 1 errors, median 2.00 s")
    check("tally without answers", tally([], 2) == "load loop stopped: 2 requests, 2 errors")
    print(f"selftest ok: {checks} checks")
    return 0


if __name__ == "__main__":
    sys.exit(main())
