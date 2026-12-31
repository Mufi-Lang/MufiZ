#!/usr/bin/env python3
"""Benchmark GC throughput, RSS, pause times, and managed heap size separately."""

import argparse
from dataclasses import dataclass
from io import BytesIO
import json
import math
from pathlib import Path
import platform
import re
import shutil
import statistics
import subprocess
import tempfile

from bytecode_benchmark import HAS_PEAK_RSS, ROOT, WORKLOAD_DIRECTORY, positive_int, sample, sample_peak_rss


@dataclass
class Workload:
    name: str
    operands: list[str]
    checksum: int
    stdin: bytes | None = None
    protocol: str = "script"


def packet(method, params=None, request_id=None):
    message = {"jsonrpc": "2.0", "method": method}
    if params is not None:
        message["params"] = params
    if request_id is not None:
        message["id"] = request_id
    body = json.dumps(message).encode()
    return f"Content-Length: {len(body)}\r\n\r\n".encode() + body


def editor_input(edits):
    document = {"uri": "file:///workspace/gc-editor.mufi"}
    messages = [
        packet("initialize", {"rootUri": "file:///workspace"}, 1),
        packet("initialized", {}),
        packet("textDocument/didOpen", {
            "textDocument": {**document, "version": 1, "languageId": "mufi", "text": 'print "initial";'},
        }),
    ]
    for version in range(2, edits + 2):
        text = "\n".join(f'fun helper{i}() {{ print "editor revision {version}, helper {i}"; }}' for i in range(96))
        messages.append(packet("textDocument/didChange", {
            "textDocument": {**document, "version": version},
            "contentChanges": [{"text": text + "\nhelper0();"}],
        }))
    messages.extend([packet("shutdown", request_id=2), packet("exit")])
    return b"".join(messages)


def repl_input(evaluations, retain=False):
    lines = [
        "import array as nd;",
        "var keep = nd.full({2, 2}, 42);",
        "var view = nd.row_view(keep, 1);",
        "fun churn() { for (var i = 0; i < 8; i = i + 1) { var a = nd.zeros({128, 128}); } }",
    ]
    if retain:
        lines.extend([
            "from collections import linked_list, push, len;",
            "var records = linked_list();",
            'for (var i = 0; i < 25000; i = i + 1) { var record = linked_list(); push(record, "retained-" + str(i)); push(records, record); }',
            "assert(len(records), 25000);",
        ])
    lines.extend("churn();" for _ in range(evaluations))
    if retain:
        lines.append("assert(len(records), 25000);")
    lines.extend(['print "GC_REPL_RESULT=" + str(view[0]);', "exit"])
    return ("\n".join(lines) + "\n").encode()


def array_source(iterations, retain):
    use = "col.push(arrays, a);" if retain else "checksum = checksum + nd.get(a, {127, 127});"
    result = "col.len(arrays)" if retain else "checksum"
    return (
        "import array as nd;\nimport collections as col;\n"
        "var arrays = col.linked_list();\nvar checksum = 0;\n"
        f"for (var i = 0; i < {iterations}; i = i + 1) {{ var a = nd.full({{128, 128}}, 1); {use} }}\n"
        f"print {result};\n"
    )


def workloads(directory):
    for filename, multiplier in (("allocation_churn", 2), ("retained_collections", 1)):
        source = (WORKLOAD_DIRECTORY / f"{filename}.mufi").read_text()
        for iterations in (25000, 100000):
            path = directory / f"{filename}_{iterations}.mufi"
            path.write_text(source.replace("25000", str(iterations)))
            yield Workload(path.stem, [str(path.relative_to(ROOT))], iterations * multiplier)
    yield Workload("deep_recursion", ["benchmark/workloads/deep_recursion.mufi"], 512000)
    for retain in (False, True):
        for iterations in (32, 128):
            name = f"{'retained' if retain else 'temporary'}_arrays_{iterations}"
            path = directory / f"{name}.mufi"
            path.write_text(array_source(iterations, retain))
            yield Workload(name, [str(path.relative_to(ROOT))], iterations)
    for iterations in (32, 128):
        name = f"mixed_arrays_{iterations}"
        path = directory / f"{name}.mufi"
        path.write_text(
            "import array as nd;\n"
            "var retained = nd.full({1024, 1024}, 42);\n"
            "var view = nd.row_view(retained, 0);\n"
            "var checksum = 0;\n"
            f"for (var i = 0; i < {iterations}; i = i + 1) {{ "
            "var temporary = nd.full({128, 128}, 1); checksum = checksum + temporary[127, 127]; }\n"
            "print checksum + view[0];\n"
        )
        yield Workload(name, [str(path.relative_to(ROOT))], iterations + 42)
    path = directory / "scattered_objects_100000.mufi"
    path.write_text(
        "from collections import linked_list, push, len;\n"
        "var retained = linked_list();\n"
        "for (var i = 0; i < 100000; i = i + 1) {\n"
        "    var record = linked_list();\n"
        '    push(record, "payload-" + str(i));\n'
        "    if (i % 4 == 0) push(retained, record);\n"
        "}\nprint len(retained);\n"
    )
    yield Workload(path.stem, [str(path.relative_to(ROOT))], 25000)
    yield Workload("repl_128_evaluations", ["repl"], 42, repl_input(128), "repl")
    yield Workload("lsp_128_edits", ["lsp"], 129, editor_input(128), "lsp")


def interactive_workloads():
    yield Workload("repl_1024_evaluations", ["repl"], 42, repl_input(1024), "repl")
    yield Workload("repl_retained_512_evaluations", ["repl"], 42, repl_input(512, retain=True), "repl")
    yield Workload("lsp_8192_edits", ["lsp"], 8193, editor_input(8192), "lsp")


def validate(workload, output):
    stdout, stderr = output
    if workload.protocol == "script":
        assert stdout.strip() == str(workload.checksum).encode(), (workload.name, stdout, stderr)
    elif workload.protocol == "repl":
        prompt = "(mufi) » ".encode()
        _, started, session = stderr.partition(prompt)
        diagnostics = (session.replace(prompt, b"") if started else stderr).strip()
        assert not diagnostics, (workload.name, diagnostics[-2000:])
        pattern = rb"(?m)^GC_REPL_RESULT=" + str(workload.checksum).encode() + rb"(?:\.0+)?\r?$"
        assert re.search(pattern, stdout), (workload.name, stdout[-2000:], stderr[-2000:])
    else:
        stream = BytesIO(stdout)
        replies = []
        while line := stream.readline():
            assert line.startswith(b"Content-Length:"), line
            length = int(line.split(b":", 1)[1])
            assert stream.readline() == b"\r\n"
            replies.append(json.loads(stream.read(length)))
        diagnostics = [item["params"] for item in replies if item.get("method") == "textDocument/publishDiagnostics"]
        assert [item["version"] for item in diagnostics] == list(range(1, workload.checksum + 1))
        assert all(not item["diagnostics"] for item in diagnostics)
        assert any(item.get("id") == 2 and item.get("result") is None for item in replies)


def read_profile(path):
    events = [json.loads(line) for line in path.read_text().splitlines()]
    assert events[0] == {"kind": "header", "schema_version": 1}
    assert events[-2]["kind"] == "summary" and events[-1]["kind"] == "allocator_after_shutdown"
    collections = events[1:-2]
    summary = events[-2]
    assert len(collections) == summary["collections"]
    return collections, summary, events[-1]


def pause_summary(samples):
    pauses = sorted(samples)
    timing = {
        "samples": len(pauses),
        "total_pause_ns": sum(pauses),
        "median_pause_ns": statistics.median(pauses) if pauses else None,
        "max_pause_ns": max(pauses, default=None),
    }
    for percentile, minimum in ((95, 20), (99, 100)):
        timing[f"p{percentile}_pause_ns"] = (
            pauses[math.ceil(len(pauses) * percentile / 100) - 1] if len(pauses) >= minimum else None
        )
    return timing


def profile_summary(profile):
    events, summary, teardown = profile
    timing = pause_summary(event["pause_ns"] for event in events)
    return {
        "collections": len(events),
        "timing": timing,
        "phase_ns": {phase: sum(event[f"{phase}_ns"] for event in events) for phase in ("root", "trace", "sweep")},
        "page_batching": {
            "batches": sum(event["page_batches"] for event in events),
            "objects": sum(event["page_batched_objects"] for event in events),
        } if events and "page_batches" in events[0] else None,
        "trace_counts": {
            key: sum(event.get("trace_counts", {}).get(key, 0) for event in events)
            for key in ("objects", "small_objects", "small_reference_objects", "pointer_free_objects")
        } if events and "trace_counts" in events[0] else None,
        "managed_live_min_bytes": min((e["heap_after"]["total_bytes"] for e in events), default=None),
        "managed_live_peak_bytes": max((e["heap_after"]["total_bytes"] for e in events), default=None),
        "managed_live_last_bytes": events[-1]["heap_after"]["total_bytes"] if events else None,
        "managed_reclaimed_bytes": sum(e["managed_reclaimed_bytes"] for e in events),
        "next_budget_bytes": summary.get("next_budget_bytes", events[-1]["next_budget_bytes"] if events else None),
        "next_heap_target_bytes": summary.get("next_heap_target_bytes"),
        "growth_percent": summary.get("growth_percent"),
        "objects_reclaimed": summary["objects_reclaimed"],
        "resident_heap": summary["resident_heap"],
        "vm_storage_bytes": summary["vm_storage_bytes"],
        "allocator_at_end": summary["memory"],
        "allocator_after_shutdown": teardown["memory"],
    }


def measure(prefix, workload, directory, args):
    tuning = [] if args.gc_growth is None else ["--gc-growth", str(args.gc_growth)]
    command = prefix + workload.operands + tuning
    for _ in range(args.warmups):
        validate(workload, sample(command, stdin=workload.stdin)[1])
    timings = []
    for _ in range(args.runs):
        elapsed, output = sample(command, stdin=workload.stdin)
        validate(workload, output)
        timings.append(elapsed * 1000)

    rss = []
    if HAS_PEAK_RSS and not args.wasm:
        for _ in range(args.rss_runs):
            peak, output = sample_peak_rss(command, stdin=workload.stdin)
            validate(workload, output)
            rss.append(peak)

    profile_path = directory / f"{workload.name}.jsonl"
    profiled_ms = []
    profiles = []
    pauses = []
    for _ in range(args.runs):
        profile_path.unlink(missing_ok=True)
        elapsed, output = sample(command + ["--gc-stats", str(profile_path.relative_to(ROOT))], stdin=workload.stdin)
        validate(workload, output)
        profiled_ms.append(elapsed * 1000)
        profile = read_profile(profile_path)
        pauses.extend(event["pause_ns"] for event in profile[0])
        profiles.append(profile_summary(profile))

    return {
        "workload": workload.name,
        "median_ms": statistics.median(timings),
        "median_peak_rss_mib": statistics.median(rss) if rss else None,
        "median_profiled_ms": statistics.median(profiled_ms),
        "profile_samples": profiles,
        "pooled_pauses": pause_summary(pauses),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    binary = parser.add_mutually_exclusive_group()
    binary.add_argument("--binary", type=Path, help="existing native interpreter")
    binary.add_argument("--wasm", type=Path, help="existing WASI interpreter, run with Wasmtime")
    parser.add_argument("--runs", type=positive_int, default=3)
    parser.add_argument("--warmups", type=int, default=1)
    parser.add_argument("--rss-runs", type=int, default=3)
    parser.add_argument("--gc-growth", type=int, help="live heap growth allowance in percent (0–1000)")
    parser.add_argument("--interactive", action="store_true", help="measure GC pauses in long REPL and LSP sessions")
    parser.add_argument("--json", type=Path, help="write the full report")
    args = parser.parse_args()
    if min(args.warmups, args.rss_runs) < 0:
        parser.error("warmups and RSS runs must be nonnegative")

    if args.gc_growth is not None and not 0 <= args.gc_growth <= 1000:
        parser.error("GC growth must be between 0 and 1000 percent")

    with tempfile.TemporaryDirectory(prefix=".gc-bench-", dir=ROOT) as scratch:
        directory = Path(scratch)
        if args.wasm:
            wasmtime = shutil.which("wasmtime")
            if not wasmtime:
                parser.error("--wasm requires wasmtime")
            prefix = [wasmtime, "run", "--dir", ".", str(args.wasm.resolve())]
        elif args.binary:
            prefix = [str(args.binary.resolve())]
        else:
            build = directory / "build"
            subprocess.run(["zig", "build", "-Doptimize=ReleaseSafe", "--prefix", str(build)], cwd=ROOT, check=True)
            prefix = [str(build / "bin" / ("mufiz.exe" if platform.system() == "Windows" else "mufiz"))]

        version = subprocess.run(prefix + ["--version"], cwd=ROOT, capture_output=True, check=True)
        report = {
            "target": "wasi" if args.wasm else "native",
            "host": platform.platform(),
            "version": (version.stdout + version.stderr).decode().strip(),
            "gc_growth_override": args.gc_growth,
            "interactive": args.interactive,
            "runs": args.runs,
            "warmups": args.warmups,
            "rss_runs": args.rss_runs if not args.wasm and HAS_PEAK_RSS else 0,
            "results": [],
        }
        print(f"{'Workload':<26} {'Time ms':>9} {'RSS MiB':>9} {'Live KiB':>9} {'GCs':>6}")
        selected = interactive_workloads() if args.interactive else workloads(directory)
        for workload in selected:
            result = measure(prefix, workload, directory, args)
            report["results"].append(result)
            profile = result["profile_samples"][0]
            live = profile["managed_live_last_bytes"]
            rss = result["median_peak_rss_mib"]
            rss_text = f"{rss:.1f}" if rss is not None else "n/a"
            live_text = f"{live / 1024:.1f}" if live is not None else "n/a"
            print(f"{workload.name:<26} {result['median_ms']:>9.1f} {rss_text:>9} {live_text:>9} {profile['collections']:>6}", flush=True)
            if args.interactive:
                pause = result["pooled_pauses"]
                def millis(ns):
                    return f"{ns / 1e6:.3f} ms" if ns is not None else "n/a"
                print(f"  {pause['samples']} pauses | p95 {millis(pause['p95_pause_ns'])} | "
                      f"p99 {millis(pause['p99_pause_ns'])} | max {millis(pause['max_pause_ns'])}", flush=True)
        if args.json:
            args.json.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
