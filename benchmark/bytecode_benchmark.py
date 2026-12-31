#!/usr/bin/env python3
"""Compare compiler constant folding off and on."""

import argparse
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]

WORKLOAD_DIRECTORY = ROOT / "benchmark" / "workloads"
WORKLOADS = (
    ("startup", "startup.mufi", b"42"),
    ("large source", "large_source.mufi", b"2265"),
    ("arithmetic loop", "arithmetic_loop.mufi", b"996532"),
    ("constant expressions", "constant_expressions.mufi", b"9300000"),
    ("straight-line calls", "straight_line_calls.mufi", b"7699977"),
    ("branching calls", "branching_calls.mufi", b"1252029"),
    ("allocation churn", "allocation_churn.mufi", b"50000"),
    ("retained collections", "retained_collections.mufi", b"25000"),
    ("deep recursion", "deep_recursion.mufi", b"512000"),
)
TIMEOUT = 30
HAS_PEAK_RSS = sys.platform in {"darwin", "linux"} and hasattr(os, "wait4")



def positive_int(value):
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("must be positive")
    return number


def build(destination, folding):
    subprocess.run(
        [
            "zig", "build", "-Doptimize=ReleaseSafe",
            f"-Dconstant-folding={str(folding).lower()}",
            "--prefix", str(destination),
        ],
        cwd=ROOT,
        check=True,
    )
    suffix = ".exe" if sys.platform == "win32" else ""
    return destination / "bin" / f"mufiz{suffix}"


def check_output(command, code, stdout, stderr):
    if code:
        detail = stderr.decode(errors="replace").strip()
        raise RuntimeError(f"{command[0]} failed on {command[-1]} (exit {code})\n{detail}")
    return stdout, stderr


def sample(command, *, stdin=None):
    start = time.perf_counter()
    result = subprocess.run(command, cwd=ROOT, input=stdin, capture_output=True, timeout=TIMEOUT)
    elapsed = time.perf_counter() - start
    return elapsed, check_output(command, result.returncode, result.stdout, result.stderr)


def sample_peak_rss(command, *, stdin=None):
    # Separate the RSS runs from timing. File-backed streams allow the child
    # to complete while wait4 collects its per-process resource usage.
    with tempfile.TemporaryFile() as source, tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        if stdin is not None:
            source.write(stdin)
            source.seek(0)
        with subprocess.Popen(command, cwd=ROOT, stdin=source if stdin is not None else None, stdout=stdout, stderr=stderr) as process:
            deadline = time.monotonic() + TIMEOUT
            while True:
                pid, status, usage = os.wait4(process.pid, os.WNOHANG)
                if pid:
                    process.returncode = os.waitstatus_to_exitcode(status)
                    break
                if time.monotonic() >= deadline:
                    process.kill()
                    process.wait()
                    raise subprocess.TimeoutExpired(command, TIMEOUT)
                time.sleep(0.005)
        stdout.seek(0)
        stderr.seek(0)
        output = check_output(command, process.returncode, stdout.read(), stderr.read())

    rss_unit = 1 if sys.platform == "darwin" else 1024
    return usage.ru_maxrss * rss_unit / (1024 ** 2), output


def compare(binaries, script, checksum, runs, warmups, memory_runs):
    commands = [[str(binary), str(script)] for binary in binaries]
    times = [[], []]
    peak_memory = [[], []]
    expected = None

    for iteration in range(warmups + runs):
        for variant in (iteration % 2, 1 - iteration % 2):
            elapsed, output = sample(commands[variant])
            if expected is None:
                expected = output
                if checksum is not None and output[0].strip() != checksum:
                    raise RuntimeError(f"Expected {checksum!r} from {script}, got {output[0]!r}")
            elif output != expected:
                raise RuntimeError(f"Output differs across runs or builds for {script}")
            if iteration >= warmups:
                times[variant].append(elapsed)

    if HAS_PEAK_RSS:
        for iteration in range(memory_runs):
            for variant in (iteration % 2, 1 - iteration % 2):
                peak_rss, output = sample_peak_rss(commands[variant])
                if output != expected:
                    raise RuntimeError(f"Output differs during peak RSS measurement for {script}")
                peak_memory[variant].append(peak_rss)

    return (
        [statistics.median(values) * 1000 for values in times],
        [f"{statistics.median(values):.2f}" if values else "n/a" for values in peak_memory],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=positive_int, default=9)
    parser.add_argument("--warmups", type=positive_int, default=2)
    parser.add_argument("--memory-runs", type=positive_int, default=3, help="peak RSS samples per build on macOS and Linux")
    parser.add_argument("--script", type=Path, action="append", default=[], help="add a deterministic Mufi script")
    args = parser.parse_args()
    workloads = [(name, WORKLOAD_DIRECTORY / filename, checksum) for name, filename, checksum in WORKLOADS]
    workloads.extend((str(path), path.resolve(), None) for path in args.script)
    try:
        with tempfile.TemporaryDirectory(prefix="mufiz-bytecode-") as directory:
            directory = Path(directory)
            binaries = [
                build(directory / "off", False),
                build(directory / "on", True),
            ]
            print("Comparing constant folding off and on")
            print(f"Median end-to-end time over {args.runs} runs per build")
            if HAS_PEAK_RSS:
                print(f"Median peak RSS over {args.memory_runs} separate runs per build")
            else:
                print("Peak RSS is available on macOS and Linux")
            print(f"{'Workload':<24} {'Off ms':>9} {'On ms':>10} {'Time %':>8} {'Off MiB':>10} {'On MiB':>11}")
            for name, script, checksum in workloads:
                (off, on), (off_rss, on_rss) = compare(
                    binaries, script, checksum, args.runs, args.warmups, args.memory_runs
                )
                change = (on / off - 1) * 100
                print(f"{name:<24} {off:>9.2f} {on:>10.2f} {change:>+7.1f}% {off_rss:>10} {on_rss:>11}")
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
