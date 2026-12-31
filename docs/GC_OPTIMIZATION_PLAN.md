# MufiZ garbage collector roadmap

The goal is to keep memory bounded when scripts discard objects, preserve live objects across interpreter sessions, and measure collection costs on native and WASI builds. Use Go's live-heap pacing as a model and evaluate cache-friendly marking and shorter pauses once measurements justify them.

Update this roadmap when each milestone lands. Record the revision, build flags, benchmark results, and outstanding issues.

| Milestone | Status | Completion criterion |
| --- | --- | --- |
| 1. Reliable tracing collector | Complete | Stress GC reclaims cycles and preserves live objects across CLI, LSP, and REPL sessions |
| 2. Accounting and benchmarks | Complete | Explain the gap between live object memory and process or WASI memory growth |
| 3. Live-heap pacing | Complete | Bound churn memory and keep throughput and pauses within measured budgets |
| 4. Small-object locality | Complete | Benchmark a batching candidate and decide whether to adopt it |
| 5. Bounded pauses | Complete | Measure interactive p95 and p99 and decide whether an incremental prototype is warranted |

## 1. Reliable tracing collector

- [x] Use one heap list and preserve the link when constructing ranges.
- [x] Trace the reachable graph before sweeping, including VM roots, module state, source metadata, and array-view owners.
- [x] Treat the intern table as weak and release string buffers through their owning allocators.
- [x] Request collection at VM safe points and exercise that path with `-Dstress_gc=true`.
- [x] Test heap links, unreachable cycles, weak interning, and array-view ownership.
- [x] Verify native library and integration tests, plus WASI CLI, LSP, and persistent REPL.

All 297 native integration tests and 35 library tests passed with stress GC enabled. A WASI REPL kept a closure and its array view alive across 22 evaluations.

Native ReleaseSafe results below are medians of three runs on the same Mac. The longer workloads scale the loop count in the existing benchmark scripts.

| Workload | Iterations | Before peak RSS | After peak RSS | Before time | After time |
| --- | ---: | ---: | ---: | ---: | ---: |
| Allocation churn | 25,000 | 21.6 MiB | 20.7 MiB | 22.9 ms | 19.2 ms |
| Allocation churn | 100,000 | 75.0 MiB | 67.0 MiB | 86.6 ms | 66.6 ms |
| Retained collections | 25,000 | 17.8 MiB | 15.4 MiB | 12.3 ms | 14.2 ms |
| Retained collections | 100,000 | 60.5 MiB | 51.7 MiB | 53.9 ms | 76.8 ms |

The longer churn workload reclaimed 393,717 objects across 41 collections in a separate traced run. Both churn sizes left 261–263 live objects after collection. Those measurements preceded the allocation-release fix in milestone 2 and serve as the comparison baseline.

## 2. Accounting and benchmarks

Use an opt-in JSON Lines profile for collection phases and allocator counters. Benchmark throughput and process RSS in separate runs with profiling disabled.

The first native profile isolated 38.9 MiB of tracked runtime allocations still held after shutdown in the 100,000-iteration churn case. The live GC object count had stayed flat. The free helper discarded fixed-size array pointers, so it skipped releases of GC object headers and linked-list nodes. It now passes both fixed-size buffers and slices to Zig's allocator. Every profiled native and WASI benchmark run returned tracked runtime and VM-arena allocations to zero at shutdown.

- [x] Record bytes allocated, bytes that survived collection, reclaimed bytes and objects, and the next collection target. Time root marking, tracing, and sweeping separately. Report collection count, total collector time, and pause median, p95, p99, and maximum where the sample count supports them.
- [x] Account for object headers and owned buffers, including strings, collection nodes and tables, bytecode, and nd-array storage. Attribute shared array storage once to its owner. Track arenas, collector metadata, and allocator overhead separately where measurable.
- [x] Reuse the churn, retained-collection, and deep-recursion benchmarks. Add temporary and retained large arrays, repeated REPL evaluations, and repeated LSP document checks. Verify outputs or checksums with each sample.
- [x] Measure native peak RSS separately from elapsed time. For WASI, record live bytes and linear-memory pages separately, then check whether later allocations reuse pages after collection.
- [x] Compare the same workloads at 25,000 and 100,000 iterations with matching builds and hardware. Keep stress runs and diagnostic logging separate from performance runs.

### Reproduce the measurements

```sh
python3 benchmark/gc_benchmark.py --json gc-native.json
zig build wasm -Doptimize=ReleaseSafe
python3 benchmark/gc_benchmark.py --wasm zig-out/wasm/mufiz.wasm --json gc-wasi.json
mufiz benchmark/workloads/allocation_churn.mufi --gc-stats churn.jsonl
```

Use a new path for each raw JSON Lines profile. The benchmark checks outputs, measures time and native peak RSS without profiling, then runs the same workloads with counters enabled. Profile times include diagnostic overhead. The recorded collection pause covers root marking, tracing, and sweeping. Heap snapshots, JSON serialization, and profile file I/O are outside that pause measurement.

Allocator counters count requested bytes routed through the VM allocator. The managed heap breakdown estimates hash-map storage and omits symbolic-expression backing allocations from its categories. Native RSS also includes allocator overhead and memory outside the VM allocator. WASI pages report the linear-memory high-water allocation available for reuse.

### Verified results

Native ReleaseSafe measurements on the same Mac use three warm-run samples per workload and three separate peak RSS samples. WASI uses Wasmtime and measures memory in 64 KiB linear-memory pages.

| Workload | Iterations | Native median time | Native peak RSS | Native tracked peak | WASI pages at end |
| --- | ---: | ---: | ---: | ---: | ---: |
| Allocation churn | 25,000 | 18.3 ms | 13.3 MiB | 2.57 MiB | 353 |
| Allocation churn | 100,000 | 57.8 ms | 19.2 MiB | 2.57 MiB | 353 |
| Retained collections | 100,000 | 58.6 ms | 41.5 MiB | 31.05 MiB | — |
| Temporary arrays | 32 | 3.2 ms | 5.1 MiB | 1.23 MiB | 320 |
| Temporary arrays | 128 | 4.7 ms | 5.1 MiB | 1.23 MiB | 320 |
| Retained arrays | 32 | 3.4 ms | 8.0 MiB | 4.11 MiB | 412 |
| Retained arrays | 128 | 5.2 ms | 20.0 MiB | 16.13 MiB | 796 |

The 100,000-iteration churn case fell from 67.0 MiB to 19.2 MiB peak RSS compared with milestone 1. Its tracked allocator peak stayed at 2.57 MiB as the workload grew from 25,000 to 100,000 iterations. Native RSS still grew between those sizes. The counters measure requested bytes, so they do not attribute the remaining resident pages to specific allocator or host costs.

The long native churn case recorded 41 collections per run, with 10.13 ms median total collector time and a 0.29 ms maximum pause across the three profiled runs. The long retained-list case recorded 17 collections per run, with 13.11 ms median total collector time and a 2.35 ms maximum pause. Use both cases when evaluating live-heap pacing. The benchmark also verified 128 evaluations in one REPL session and 128 edits in one language-server session on native and WASI.

**Exit criteria met.** The benchmark identifies the release bug, distinguishes managed bytes from RSS and linear-memory pages, and supplies throughput and pause baselines. A regression test verifies that an array and its view account for their shared buffer once. All 297 native stress integration tests, 36 stress library tests, and native and WASI LSP tests passed.

## 3. Live-heap pacing

- [x] Measure surviving object storage during sweeping, including owned nd-array buffers. Shared array views only contribute their own headers and metadata.
- [x] Set the next target to surviving bytes plus the larger of 1 MiB or a configurable percentage of the surviving bytes. Use saturating arithmetic and retain the minimum allowance for small heaps. Charge large backing allocations and resizes as they occur.
- [x] Profile the next allocation allowance and total heap target. Stress GC still requests collection at the next safe point after allocation.
- [x] Compare the previous policy and 25%, 50%, and 100% growth allowances using churn, retained, and mixed workloads. Compare regular and profiled runs separately.
- [ ] Revisit a soft memory budget for constrained hosts if tuning the percentage is insufficient. A soft limit would need a sustained-pressure policy to avoid spending all available time in collection.

### Default and benchmark decision

Use a **50% growth allowance**. It reduces collection frequency on retained data while limiting the mixed workload's extra memory compared with the 100% setting. Override it with `--gc-growth <percent>` (0–1000). A value of 0 uses the 1 MiB minimum allowance. Collection still occurs at a VM safe point, so the calculated heap target is a collection trigger.

```sh
mufiz script.mufi --gc-growth 25 --gc-stats tuned.jsonl
python3 benchmark/gc_benchmark.py --gc-growth 50 --json pacing-native.json
python3 benchmark/gc_benchmark.py --wasm zig-out/wasm/mufiz.wasm --gc-growth 50 --json pacing-wasi.json
```

Native ReleaseSafe results on the same Mac use three samples. Each workload cell shows median elapsed time, median peak RSS, and collection count.

| Policy | Churn, 100k | Retained lists, 100k | Retained arrays, 128 | Mixed arrays, 128 |
| --- | --- | --- | --- | --- |
| Previous object-count policy | 58.3 ms / 19.2 MiB / 41 | 60.5 ms / 41.5 MiB / 17 | 5.0 ms / 20.0 MiB / 16 | 6.2 ms / 13.1 MiB / 17 |
| 25% | 60.4 ms / 19.2 MiB / 41 | 59.2 ms / 42.0 MiB / 14 | 5.1 ms / 20.0 MiB / 9 | 6.1 ms / 14.2 MiB / 8 |
| **50%** | **59.5 ms / 19.2 MiB / 41** | **55.0 ms / 42.3 MiB / 10** | **5.1 ms / 20.1 MiB / 6** | **6.1 ms / 16.2 MiB / 4** |
| 100% | 63.6 ms / 19.2 MiB / 41 | 52.1 ms / 42.8 MiB / 6 | 4.8 ms / 20.1 MiB / 4 | 5.8 ms / 20.1 MiB / 2 |

At 50%, native total GC pause time for retained lists dropped from a median of 13.39 ms to 9.00 ms. The maximum observed single pause rose from 2.44 ms to 3.10 ms. The native churn median rose about 2% and peak RSS held steady. Mixed-array RSS rose by 3.1 MiB at 50% and by 7.0 MiB at 100%. The 25% setting is available for tighter memory budgets. Profiling added about 12 ms to the 55 ms retained-list median, so use unprofiled runs for throughput comparisons.

WASI used the same default. Churn and temporary arrays held at **353 and 320 pages**, respectively, with the same collection counts as before. Retained arrays held at 796 pages and went from 16 to 6 collections. Mixed arrays went from 17 to 4 collections and from 576 to 676 pages. End-to-end WASI timings include Wasmtime startup and compilation.

**Exit criteria.** Churn live bytes stayed bounded as iterations increased. REPL and LSP workload checksums and collection counts held steady. All benchmark profiles returned tracked runtime bytes to zero at shutdown. Tests verify the target against measured live bytes, including an array retained solely by its view. All 297 native stress integration tests and 38 stress library tests passed. Native and WASI language-server tests passed.
## 4. Small-object locality

- [x] Add a census to recorded collections. Count objects with allocations of at most 128 bytes separately from their backing storage and identify objects with no outgoing VM references. Gather the census after the timed collector phases.
- [x] Add a scattered-object workload that keeps every fourth record alive among temporary allocations. Check the retained count, each build's collection count, and post-collection live bytes.
- [x] Evaluate bounded page queues with native and WASI ReleaseSafe builds. Compare marking time, wall time, pause maxima, RSS or linear-memory pages, and build sizes.

The baseline spent about 28% of GC pause time tracing the native scattered workload, 23% tracing retained lists, and under 2% tracing allocation churn or mixed arrays. More than 99% of visits on both retained-list and scattered workloads were to objects of at most 128 bytes. Their references differ. On the native retained-list workload, 366,057 of 366,107 visits were to pointer-free objects, mostly strings. On the scattered workload, 198,371 visits were to small reference-bearing objects out of 400,539 total.

The prototype kept the existing allocation layout and grouped gray objects by 4 KiB address ranges. It used 64 fixed page queues, with collisions and larger objects handled by the original gray stack. Objects kept stable addresses and used the existing per-object mark flag. This tests whether grouping work helps with MufiZ's current allocator. It leaves size-class page allocation and mark bitmaps as separate design choices.

### Benchmark results

Each pair is gray stack / page batching. Native results use five runs and WASI results use three, both in ReleaseSafe on the same Mac. Trace time is the median sum of the tracing phase across each run. WASI wall time includes Wasmtime startup and compilation.

| Target and workload | Trace ms | Wall ms |
| --- | ---: | ---: |
| Native churn, 100k | 0.033 / 0.043 | 59.5 / 58.5 |
| Native retained lists, 100k | 1.925 / 2.493 | 55.1 / 56.8 |
| Native scattered objects, 100k | 5.088 / 5.145 | 61.1 / 59.2 |
| WASI retained lists, 100k | 2.969 / 3.206 | 328.3 / 344.3 |
| WASI scattered objects, 100k | 4.295 / 4.935 | 331.4 / 344.3 |

Native scattered-object RSS was 24.03 / 24.08 MiB. Both WASI builds ended that workload at 662 pages. Native peak pauses were 3.15 / 3.01 ms for scattered objects and 2.68 / 3.36 ms for retained lists. The prototype added 1,032 bytes of native VM storage and 520 bytes on WASI. On-disk binary sizes grew by 304 bytes native and 10,122 bytes WASI. Both builds used the same backing allocator and object layout, so this experiment measures peak memory and queue overhead. A different allocator would require its own fragmentation measurements.

**Decision.** Keep the gray stack as the production design. The batching prototype failed to improve measured trace time on either target. On the native scattered workload, it processed about 1.1 objects per batch and handled roughly half the traced objects through page queues. The native wall-time improvement on that workload did not carry over to WASI or retained lists. The census stays available through `--gc-stats`.

Both variants produced matching benchmark results, collection counts, and live-byte measurements through shutdown. The prototype passed all 297 native stress integration tests and native and WASI LSP tests. The production census passed the 39-test stress library suite.

The [prototype patch](../benchmark/experiments/gc_page_batching.patch) preserves the experiment. To reproduce it in a disposable copy, build and benchmark the regular native and WASI interpreters first. Apply the patch with `git apply benchmark/experiments/gc_page_batching.patch`, rebuild with the same flags, and rerun `benchmark/gc_benchmark.py` against the two builds. The patch adds batch and object counts to each profile.

## 5. Bounded pauses

- [x] Measure GC-only p95 and p99 in ordinary and retained-object REPL sessions and in a long LSP editing session.
- [x] Evaluate the prototype trigger against working thresholds of **4 ms p95** and **8 ms p99** on native and WASI. Require repeated threshold crossings before building an incremental collector.

### Benchmark results

Three ReleaseSafe sessions per workload and target on the same Mac. WASI runs used the CLI in Wasmtime. The retained REPL kept 25,000 small records alive while allocating temporary arrays. The LSP workload compiled 8,192 successive document edits and verified each diagnostic response. Every session recorded at least 100 collections. The table pools pauses across the three sessions and uses nearest-rank percentiles.

| Target and workload | Pauses | p95 | p99 | Max |
| --- | ---: | ---: | ---: | ---: |
| Native REPL, 1,024 evaluations | 3,072 | 0.032 ms | 0.037 ms | 0.076 ms |
| Native REPL, retained objects | 489 | 0.647 ms | 0.768 ms | 1.005 ms |
| Native LSP, 8,192 edits | 630 | 0.227 ms | 0.244 ms | 0.258 ms |
| WASI REPL, 1,024 evaluations | 3,072 | 0.019 ms | 0.024 ms | 0.033 ms |
| WASI REPL, retained objects | 696 | 1.193 ms | 1.378 ms | 2.604 ms |
| WASI LSP, 8,192 edits | 414 | 0.472 ms | 0.528 ms | 0.567 ms |

```sh
python3 benchmark/gc_benchmark.py --interactive --rss-runs 0 --json gc-interactive-native.json
zig build wasm -Doptimize=ReleaseSafe
python3 benchmark/gc_benchmark.py --interactive --wasm zig-out/wasm/mufiz.wasm --json gc-interactive-wasi.json
```

These timings cover the collector phases. They exclude profile I/O, editor rendering, and the rest of the edit or evaluation latency. The WASI measurements describe Wasmtime on this host. The benchmark is repeatable on additional targets when performance reports call for it.

**Decision.** Keep stop-the-world collection for this baseline. Every individual session stayed under both working thresholds, and the retained WASI REPL had the highest pooled p99 at 1.378 ms. Reopen the incremental experiment if repeated measurements cross the thresholds on representative workloads.

If reopened, prototype bounded marking at VM safe points and a final root check before sweeping. Specify barriers and allocation handling for mutations to globals, frames, captures, fields, collections, modules, and native-managed values. Require deterministic mutation and nested-import stress tests, then compare pause, throughput, and memory results with this baseline on native and WASI.

## Release checks

Completed on December 31, 2026 with Zig 0.17.1 and Wasmtime 52.0.1 on an Apple Silicon Mac.

- [x] Native ReleaseSafe passed 297 integration tests and 39 Zig tests with regular GC, and passed both suites again with `-Dstress_gc=true`.
- [x] WASI ReleaseSafe passed all 297 integration tests in Wasmtime. Native and WASI LSP session tests passed in both GC modes.
- [x] WASI stress-GC CLI profiling observed 146 collections and 102 reclaimed objects in a 20-iteration churn probe, with tracked runtime bytes returning to zero. The persistent REPL kept a closure and its array-view owner alive across 23 evaluations and a recoverable syntax error in both GC modes.
- [x] Replayed all 14 benchmark workloads on native and WASI, checked their outputs, and confirmed zero tracked runtime bytes at shutdown. Published the controlled timing and memory comparisons, trade-offs, and measurement limits in the [Hawk release notes](../releasenotes/v0.13.0.md#gc-benchmarks).

References: [Go's GC guide](https://go.dev/doc/gc-guide) and [Green Tea's marking design](https://go.dev/blog/greenteagc).
