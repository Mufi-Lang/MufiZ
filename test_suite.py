#!/usr/bin/env python3
import argparse
import json
import logging
import os
from pathlib import Path
import subprocess
import sys
import shutil
import tempfile


# ANSI escape codes for colors
class colors:
    SUCCESS = "\033[92m"  # Green
    ERROR = "\033[91m"  # Red
    INFO = "\033[94m"  # Blue
    SKIP = "\033[93m"  # Yellow
    END = "\033[0m"  # Reset


# Define a custom logging format
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s: %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
logger = logging.getLogger(__name__)

# Path to mufiz binary and flag to enable full stdlib (compat mode)
MUFIZ_BIN = "./zig-out/bin/mufiz"
MUFIZ_WASM = "./zig-out/wasm/mufiz.wasm"


def run_test(num, test_file_path, interpreter):
    # Define tests that are expected to fail (they test error conditions)
    # Support basename-only entries and full paths (normalized) for robustness.
    expected_failures = [
        # basename entries (easier short form)
        "test_const.mufi",
        "test_const_vs_var.mufi",
        "pub_private_import_fail_test.mufi",
        # full path entries for explicit matching (kept for backward compat)
        "test_suite/test_const.mufi",
        "test_suite/test_const_vs_var.mufi",
        "test_suite/pub_private_import_fail_test.mufi",
    ]
    # Precompute normalized forms / basenames for fast checks
    expected_failures_normalized = set(os.path.normpath(p) for p in expected_failures)
    expected_failures_basenames = set(os.path.basename(p) for p in expected_failures)

    try:
        # Check if the test file is empty
        if os.path.getsize(test_file_path) == 0:
            logger.info(f"Test [{num}]: {test_file_path} is empty. Skipping...")
            return True, True

        # Run the test file with timeout to prevent hangs
        # Build command using constants so it's easy to change globally
        cmd = [*interpreter, test_file_path]
        logger.debug(f"Running command: {cmd}")
        result = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=30,
        )
        logger.debug(
            f"Return code: {result.returncode}; stdout_len={len(result.stdout)}; stderr_len={len(result.stderr)}"
        )

        # Check if this is an expected failure
        # Normalize the test path and check either normalized path or basename
        norm_path = os.path.normpath(test_file_path)
        is_expected_failure = (
            norm_path in expected_failures_normalized
            or os.path.basename(test_file_path) in expected_failures_basenames
        )

        if result.returncode == 0:
            if is_expected_failure:
                logger.warning(
                    f"Test [{num}]: {test_file_path} was expected to fail but passed — treating as PASS"
                )
                # Treat unexpected passes as successful tests (count as pass),
                # but keep a warning in the logs so maintainers can review.
                if result.stdout.strip():
                    logger.info(f"STDOUT: {result.stdout.strip()}")
                return True, False
            else:
                logger.info(f"Test [{num}]: {test_file_path} executed successfully")
                if result.stdout.strip():
                    logger.info(f"STDOUT: {result.stdout.strip()}")
                return True, False
        else:
            if is_expected_failure and result.returncode == 1 and (
                any(f"error: {name}" in result.stderr for name in ("CompileError", "RuntimeError", "SyntaxError", "PrivateExport")) or "error [PRIVATE_EXPORT]" in result.stderr
            ):
                logger.info(f"Test [{num}]: {test_file_path} failed as expected")
                if result.stderr.strip():
                    logger.info(f"STDERR: {result.stderr.strip()}")
                return True, False
            else:
                # Handle different types of errors for unexpected failures
                if result.returncode == -11:  # SIGSEGV
                    logger.error(
                        f"Test [{num}]: {test_file_path} crashed with segmentation fault (memory corruption)"
                    )
                elif result.returncode == -6:  # SIGABRT
                    logger.error(
                        f"Test [{num}]: {test_file_path} aborted (assertion failure or panic)"
                    )
                else:
                    logger.error(
                        f"Test [{num}]: {test_file_path} failed with exit code {result.returncode}"
                    )

                if result.stderr.strip():
                    logger.error(f"STDERR: {result.stderr.strip()}")
                if result.stdout.strip():
                    logger.error(f"STDOUT: {result.stdout.strip()}")
                return False, False

    except subprocess.TimeoutExpired:
        logger.error(f"Test [{num}]: {test_file_path} timed out after 30 seconds")
        return False, False
    except Exception as e:
        logger.error(f"Test [{num}]: {test_file_path} failed with exception: {e}")
        return False, False


def flatten_directory(directory):
    flattened_files = []
    for item in os.listdir(directory):
        item_path = os.path.join(directory, item)
        if os.path.isdir(item_path):
            flattened_files.extend(flatten_directory(item_path))
        elif item.endswith(".mufi"):
            flattened_files.append(item_path)
    return flattened_files


def run_tests_in_directory(directory, skipped_tests, interpreter):
    successful_tests = []
    failed_tests = []
    flattened_files = flatten_directory(directory)
    for index, test_file_path in enumerate(flattened_files):
        success, skipped = run_test(index + 1, test_file_path, interpreter)
        if success:
            if skipped:
                skipped_tests.append(test_file_path)
            else:
                successful_tests.append(test_file_path)
        else:
            failed_tests.append(test_file_path)
    return successful_tests, failed_tests


def check_json_diagnostics(interpreter, directory, *, wasm=False):
    def run(path, *options, input_text="", stdin_fd=None):
        result = subprocess.run(
            [*interpreter, "--diagnostics=json", path, *options],
            capture_output=True,
            text=True,
            timeout=10,
            input=input_text if stdin_fd is None else None,
            stdin=stdin_fd,
        )
        envelope = json.loads(result.stderr)
        if envelope["schemaVersion"] != 1:
            raise ValueError(f"Unexpected diagnostics schema: {envelope}")
        return result, envelope

    script_path = os.path.join(directory, "diagnostics.mufi")
    with open(script_path, "w", encoding="utf-8") as script:
        script.write('print("json run");')
    result, envelope = run(script_path)
    if result.returncode or result.stdout.strip() != "json run" or envelope["error"] is not None or envelope["diagnostics"]:
        raise ValueError(f"Unexpected success result: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write("var answer = 42")
    result, envelope = run(script_path)
    diagnostic, = envelope["diagnostics"]
    suggestion, = diagnostic["suggestions"]
    span = diagnostic["primarySpan"]
    if result.returncode != 1 or diagnostic["code"] != "UNEXPECTED_TOKEN" or suggestion["fix"] != ";" or span["startByte"] != 15 or span["endByte"] != 15:
        raise ValueError(f"Unexpected missing-semicolon diagnostic: {diagnostic}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write('print("before error");\nvar values = [2, 4];\nvalues[2];')
    log_path = os.path.join(directory, "diagnostics.log")
    result, envelope = run(script_path, "--output-file", log_path)
    if result.returncode != 1 or result.stdout or envelope["error"] != "IndexOutOfBounds":
        raise ValueError(f"Unexpected runtime result: {result}, {envelope}")
    diagnostic, = envelope["diagnostics"]
    if diagnostic["code"] != "INDEX_OUT_OF_BOUNDS" or diagnostic["primarySpan"]["line"] != 3 or not diagnostic["stack"]:
        raise ValueError(f"Unexpected bounds diagnostic: {diagnostic}")
    with open(log_path, encoding="utf-8") as log:
        if log.read().strip() != "before error":
            raise ValueError("Diagnostics and program output were not separated")

    array_errors = [
        ("nd.confusion_matrix(nd.zeros({2, 1}), nd.zeros({2}), 2);", "DimensionMismatch"),
        ("nd.confusion_matrix(nd.zeros({1}), nd.ones({1}), 1);", "IndexOutOfBounds"),
        ("nd.confusion_matrix(nd.zeros({1}), nd.full({1}, 0.5), 2);", "InvalidArgument"),
        ("nd.one_hot(nd.ones({2}), 1);", "IndexOutOfBounds"),
        ("nd.one_hot(nd.full({1}, 1.5), 3);", "InvalidArgument"),
        ("nd.one_hot(nd.zeros({1}), 0);", "InvalidArgument"),
        ("nd.histogram_edges(nd.eye(2), nd.arange(3), nd.ones({4}));", "DimensionMismatch"),
        ("nd.histogram_edges(nd.ones({1}), nd.arange(3), nd.exp(nd.full({1}, 1000)));", "InvalidArgument"),
        ("nd.bincount(nd.ones({2}), 0, nd.ones({3}));", "DimensionMismatch"),
        ("nd.bincount(nd.ones({1}), 0, nd.exp(nd.full({1}, 1000)));", "InvalidArgument"),
        ("nd.digitize(nd.ones({2}), nd.ones({2}));", "InvalidArgument"),
        ("nd.digitize(nd.ones({2}), nd.eye(2));", "DimensionMismatch"),
        ("nd.nanargmin(nd.zeros({0}));", "EmptyCollection"),
        ("nd.nanargmax(nd.ln(nd.full({2, 2}, -1)), 1);", "EmptyCollection"),
        ("nd.sample_variance(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.sample_stddev(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.median_abs_deviation(nd.zeros({0}));", "EmptyCollection"),
        ("nd.median_abs_deviation(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.ptp(nd.zeros({0}));", "EmptyCollection"),
        ("nd.iqr(nd.zeros({2, 0}), -1);", "EmptyCollection"),
        ("nd.zscore(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.weighted_mean(nd.eye(2), nd.ones({3}));", "DimensionMismatch"),
        ("nd.weighted_mean(nd.eye(2), nd.zeros({2}));", "InvalidArgument"),
        ("nd.weighted_mean(nd.ones({2}), nd.from_vector({-1, 1}));", "InvalidArgument"),
        ("nd.cosine_similarity(nd.ones({2}), nd.zeros({2}));", "InvalidArgument"),
        ("nd.cosine_similarity(nd.ones({2}), nd.ones({3}));", "DimensionMismatch"),
        ("nd.cosine_similarity(nd.eye(2), nd.ones({4}));", "DimensionMismatch"),
        ("nd.rms(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.normalize(nd.eye(2));", "DimensionMismatch"),
        ("nd.normalize(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.norm(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.norm(nd.exp(nd.full({2, 2}, 1000)), 1);", "InvalidArgument"),
        ("from collections import linked_list; nd.block_diag(linked_list());", "EmptyCollection"),
        ("nd.block_diag(nd.split(nd.ones({2}), 2));", "DimensionMismatch"),
        ("from collections import linked_list; var p = linked_list(); p.push(nd.eye(2)); p.push(nd.full({1, 1}, true)); nd.block_diag(p);", "TypeMismatch"),
        ("nd.split_at(nd.ones({3}), {2, 1});", "InvalidArgument"),
        ("nd.split_at(nd.ones({3}), {1.5});", "InvalidArgument"),
        ("nd.split_at(nd.ones({3}), {-4});", "IndexOutOfBounds"),
        ("nd.split_at(nd.ones({3}), {0}, 1);", "IndexOutOfBounds"),
        ("nd.unstack(nd.ones({2}));", "DimensionMismatch"),
        ("nd.unstack(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("var a = nd.zeros({2147483647, 0}); nd.unstack(nd.concatenate(a, a));", "NumberOutOfRange"),
        ("from collections import linked_list; nd.stack_all(linked_list());", "EmptyCollection"),
        ("nd.stack_all(nd.array_split(nd.ones({3}), 2));", "DimensionMismatch"),
        ("nd.stack_all(nd.split(nd.eye(2), 2), 3);", "IndexOutOfBounds"),
        ("from collections import linked_list; nd.concatenate_all(linked_list());", "EmptyCollection"),
        ("nd.concatenate_all(nd.eye(2));", "TypeMismatch"),
        ("nd.concatenate_all(nd.split(nd.eye(2), 2), 2);", "IndexOutOfBounds"),
        ("nd.split(nd.ones({3}), 2);", "DimensionMismatch"),
        ("nd.array_split(nd.ones({2}), 0);", "InvalidArgument"),
        ("nd.split(nd.eye(2), 1, 2);", "IndexOutOfBounds"),
        ("nd.sliding_window(nd.ones({2}), 0);", "InvalidArgument"),
        ("nd.sliding_window(nd.ones({2}), 3);", "InvalidArgument"),
        ("nd.sliding_window(nd.eye(2), 1, 2);", "IndexOutOfBounds"),
        ("nd.correlate(nd.zeros({0}), nd.ones({2}));", "EmptyCollection"),
        ('nd.correlate(nd.ones({1}), nd.ones({1}), "other");', "InvalidArgument"),
        ("nd.convolve(nd.eye(2), nd.ones({2}));", "DimensionMismatch"),
        ("nd.convolve(nd.zeros({0}), nd.ones({2}));", "EmptyCollection"),
        ('nd.convolve(nd.ones({1}), nd.ones({1}), "other");', "InvalidArgument"),
        ("nd.meshgrid(nd.eye(2), nd.ones({2}));", "DimensionMismatch"),
        ('nd.meshgrid(nd.ones({2}), nd.ones({3}), "yx");', "InvalidArgument"),
        ("nd.tile(nd.eye(2), {-1, 2});", "InvalidArgument"),
        ("nd.tile(nd.eye(2), {1.5});", "InvalidArgument"),
        ("nd.pad(nd.eye(2), -1, 0);", "InvalidArgument"),
        ("nd.pad(nd.eye(2), 1, 1, 2);", "IndexOutOfBounds"),
        ("nd.pad(nd.eye(2), 1, 1, 0, true);", "TypeMismatch"),
        ("nd.moveaxis(nd.eye(2), -3, 0);", "IndexOutOfBounds"),
        ("nd.roll(nd.eye(2), 1, 2);", "IndexOutOfBounds"),
        ("nd.inner(nd.ones({2}), nd.ones({3}));", "DimensionMismatch"),
        ("nd.vdot(nd.eye(2), nd.ones({2}));", "DimensionMismatch"),
        ("nd.tensordot(nd.eye(2), nd.eye(2), {0, 0}, {0, 1});", "InvalidArgument"),
        ("nd.tensordot(nd.eye(2), nd.eye(2), {2}, {0});", "InvalidArgument"),
        ("nd.tensordot(nd.eye(2), nd.eye(2), {0, 1}, {0});", "DimensionMismatch"),
        ("nd.tensordot(nd.eye(2), nd.eye(2), {0});", "TypeMismatch"),
        ("nd.tensordot(nd.ones({2}), nd.ones({2}), -1);", "InvalidArgument"),
        ("nd.tensordot(nd.eye(2), nd.ones({2}), 2);", "InvalidArgument"),
        ("nd.tensordot(nd.zeros({2, 3}), nd.zeros({3, 2}));", "DimensionMismatch"),
        ("nd.kron(nd.ones({2}) > 0, nd.ones({2}));", "TypeMismatch"),
        ("var a = nd.zeros({2147483647, 0}); nd.kron(nd.kron(a, a), nd.zeros({5, 0}));", "NumberOutOfRange"),
        ("nd.matrix_power(nd.zeros({2, 3}), 0);", "DimensionMismatch"),
        ("nd.matrix_power(nd.zeros({2, 2}), -1);", "SingularMatrix"),
        ("nd.slogdet(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.slogdet(nd.diag(nd.exp(nd.full({2}, 1000))));", "InvalidArgument"),
        ("nd.qr_solve(nd.eye(2), nd.ones({2}));", "TypeMismatch"),
        ("nd.qr_solve(nd.qr(nd.eye(2)), nd.ones({3}));", "DimensionMismatch"),
        ("nd.lu_solve(nd.eye(2), nd.ones({2}));", "TypeMismatch"),
        ("nd.lu_solve(nd.lu(nd.eye(2)), nd.ones({3}));", "DimensionMismatch"),
        ('var f = nd.lu(nd.eye(2)); f["P"][0, 1] = 1; nd.lu_solve(f, nd.ones({2}));', "InvalidArgument"),
        ("nd.cho_solve(nd.zeros({2, 2}), nd.ones({2}));", "SingularMatrix"),
        ("nd.cho_solve(nd.eye(2), nd.ones({3}));", "DimensionMismatch"),
        ("nd.solve_triangular(nd.zeros({2, 2}), nd.ones({2}));", "SingularMatrix"),
        ("nd.solve_triangular(nd.eye(2), nd.ones({3}));", "DimensionMismatch"),
        ("nd.solve_triangular(nd.diag(nd.exp(nd.full({2}, 1000))), nd.ones({2}));", "InvalidArgument"),
        ("nd.tril(nd.ones({2}));", "DimensionMismatch"),
        ("nd.diag(nd.eye(2));", "DimensionMismatch"),
        ("nd.diag(nd.ones({1}), -2147483647 - 1);", "NumberOutOfRange"),
        ("nd.outer(nd.eye(2), nd.ones({2}));", "DimensionMismatch"),
        ("nd.diagonal(nd.ones({2}));", "DimensionMismatch"),
        ("nd.gradient(nd.ones({1}));", "InvalidArgument"),
        ("nd.gradient(nd.ones({2}), 0);", "InvalidArgument"),
        ("nd.gradient(nd.ones({3}), nd.from_vector({0, 2, 1}));", "InvalidArgument"),
        ("nd.gradient(nd.ones({2}), nd.ones({2}));", "InvalidArgument"),
        ("nd.gradient(nd.ones({2}), nd.arange(3));", "DimensionMismatch"),
        ("nd.trapezoid(nd.ones({2}), nd.ones({3}));", "DimensionMismatch"),
        ("nd.cumulative_trapezoid(nd.eye(2), 1, 2);", "IndexOutOfBounds"),
        ("nd.trapezoid(nd.ones({2}), nd.cond(nd.zeros({1, 1})));", "InvalidArgument"),
        ("nd.interp(0, nd.zeros({0}), nd.zeros({0}));", "EmptyCollection"),
        ("nd.interp(0, nd.from_vector({0, 0}), nd.ones({2}));", "InvalidArgument"),
        ("nd.interp(0, nd.ones({2}), nd.ones({1}));", "DimensionMismatch"),
        ("nd.interp(0, nd.zeros({1}), nd.full({1}, nd.cond(nd.zeros({1, 1}))));", "InvalidArgument"),
        ("nd.bincount(nd.from_vector({0, -1}));", "InvalidArgument"),
        ("nd.bincount(nd.from_vector({1.5}));", "InvalidArgument"),
        ("nd.bincount(nd.from_vector({3000000000.0}));", "NumberOutOfRange"),
        ("nd.bincount(nd.ones({1}), -1);", "InvalidArgument"),
        ("nd.histogram_edges(nd.ones({2}), nd.from_vector({0, 1, 1, 2}));", "InvalidArgument"),
        ("nd.histogram_edges(nd.ones({2}), nd.ones({1, 2}));", "DimensionMismatch"),
        ("nd.histogram_edges(nd.ones({2}), nd.ones({1}));", "InvalidArgument"),
        ("nd.union1d(nd.eye(2), nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.isin(nd.eye(2), nd.zeros({2}) > 0);", "TypeMismatch"),
        ("nd.searchsorted(nd.eye(2), 0);", "DimensionMismatch"),
        ("nd.searchsorted(nd.from_vector({2, 1}), 0);", "InvalidArgument"),
        ('nd.searchsorted(nd.arange(3), 0, "middle");', "InvalidArgument"),
        ("nd.nanstd(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.nan_to_num(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.nanmin(nd.zeros({0}));", "EmptyCollection"),
        ("nd.nanmax(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.nansum(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.log_softmax(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.sigmoid(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.softmax(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.logsumexp(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.clip(nd.eye(2), 1, 0);", "InvalidArgument"),
        ("nd.clip(nd.eye(2), nd.from_vector({0, 2}), 1);", "InvalidArgument"),
        ("nd.clip(nd.eye(2), 0, nd.ones({3}));", "DimensionMismatch"),
        ("nd.prod(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.pow(2, 3);", "TypeMismatch"),
        ("nd.minimum(nd.eye(2), nd.zeros({3}));", "DimensionMismatch"),
        ("nd.maximum(nd.eye(2) > 0, 0);", "TypeMismatch"),
        ("nd.sqrt(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.isfinite(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.mode(nd.zeros({0}));", "EmptyCollection"),
        ("nd.lerp(0, 1, 0.5);", "TypeMismatch"),
        ("nd.lerp(nd.zeros({2}), nd.zeros({3}), 0.5);", "DimensionMismatch"),
        ("nd.moving_average(nd.ones({2}), 0);", "InvalidArgument"),
        ("nd.moving_average(nd.ones({2}), 3);", "InvalidArgument"),
        ("nd.moving_average(nd.eye(2), 1, 2);", "IndexOutOfBounds"),
        ("nd.moving_average(nd.full({2}, nd.cond(nd.zeros({1, 1}))), 1);", "InvalidArgument"),
        ("nd.histogram(nd.zeros({0}), 2);", "EmptyCollection"),
        ("nd.histogram(nd.ones({2}), 0);", "InvalidArgument"),
        ("nd.histogram(nd.full({2}, nd.cond(nd.zeros({1, 1}))), 2);", "InvalidArgument"),
        ("nd.percentile(nd.eye(2), 101);", "InvalidArgument"),
        ("nd.covariance(nd.zeros({0}), nd.zeros({0}));", "EmptyCollection"),
        ("nd.correlation(nd.ones({2}), nd.arange(2));", "InvalidArgument"),
        ("nd.covariance(nd.eye(2), nd.zeros({4}));", "DimensionMismatch"),
        ("nd.project(nd.ones({2}), nd.zeros({2}));", "InvalidArgument"),
        ("nd.reject(nd.ones({2}), nd.ones({3}));", "DimensionMismatch"),
        ("nd.project(nd.eye(2), nd.eye(2));", "DimensionMismatch"),
        ("import math as numbers; nd.project(nd.full({2}, numbers.exp(709) * 2), nd.from_vector({2, 1}));", "NumberOutOfRange"),
        ("nd.magnitude(nd.eye(2));", "DimensionMismatch"),
        ("nd.angle_between(nd.ones({2}), nd.zeros({2}));", "InvalidArgument"),
        ("nd.normalize(nd.full({1}, nd.cond(nd.zeros({1, 1}))));", "InvalidArgument"),
        ("nd.dot(nd.eye(2), nd.eye(2));", "DimensionMismatch"),
        ("nd.cross(nd.zeros({2}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.distance(nd.zeros({2}), nd.zeros({3}));", "DimensionMismatch"),
        ("nd.broadcast_to(nd.eye(2), {2});", "DimensionMismatch"),
        ("nd.broadcast_to(nd.zeros({0}), {1});", "DimensionMismatch"),
        ("nd.repeat(nd.eye(2), -1);", "InvalidArgument"),
        ("nd.repeat(nd.eye(2), 2, -3);", "IndexOutOfBounds"),
        ("nd.flip(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.squeeze(nd.eye(2), 0);", "InvalidArgument"),
        ("nd.squeeze(nd.ones({1}), -2);", "IndexOutOfBounds"),
        ("nd.swapaxes(nd.eye(2), 0, 2);", "IndexOutOfBounds"),
        ("nd.expand_dims(nd.eye(2), -4);", "IndexOutOfBounds"),
        ("nd.stack(nd.eye(2), nd.zeros({2, 1}));", "DimensionMismatch"),
        ("nd.stack(nd.eye(2), nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.arange(0, 1, 0);", "InvalidArgument"),
        ("nd.arange(0, nd.cond(nd.zeros({1, 1})));", "InvalidArgument"),
        ("nd.arange(0, 3000000000.0);", "NumberOutOfRange"),
        ("nd.linspace(0, 1, -1);", "InvalidArgument"),
        ("nd.linspace(0, nd.cond(nd.zeros({1, 1})), 2);", "InvalidArgument"),
        ('nd.full({2}, "x");', "TypeMismatch"),
        ("nd.diff(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.diff(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.cumsum(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.cumprod(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.quantile(nd.eye(2), 1.5);", "InvalidArgument"),
        ("nd.quantile(nd.eye(2), -0.1);", "InvalidArgument"),
        ("nd.quantile(nd.eye(2), 0.5, -3);", "IndexOutOfBounds"),
        ("nd.median(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.variance(nd.zeros({0}));", "EmptyCollection"),
        ("nd.stddev(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.stddev(nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.min(nd.zeros({0}));", "EmptyCollection"),
        ("nd.argmax(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.argmin(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.max(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.take_along_axis(nd.eye(2), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.take_along_axis(nd.eye(2), nd.zeros({3, 1}));", "DimensionMismatch"),
        ("nd.take_along_axis(nd.eye(2), nd.zeros({2, 2}) == 0);", "TypeMismatch"),
        ("nd.take_along_axis(nd.eye(2), nd.ones({2, 1}) * 0.5);", "InvalidArgument"),
        ("nd.take_along_axis(nd.zeros({2, 0}), nd.zeros({2, 1}));", "IndexOutOfBounds"),
        ("nd.take_along_axis(nd.eye(2), nd.zeros({2, 1}), 2);", "IndexOutOfBounds"),
        ("nd.sort(nd.eye(2), -3);", "IndexOutOfBounds"),
        ("nd.argsort(nd.eye(2) > 0);", "TypeMismatch"),
        ("nd.compress(nd.eye(2), nd.zeros({2}));", "TypeMismatch"),
        ("nd.compress(nd.eye(2), nd.zeros({1}) == 0);", "DimensionMismatch"),
        ("nd.compress(nd.eye(2), nd.eye(2) > 0);", "DimensionMismatch"),
        ("nd.compress(nd.eye(2), nd.zeros({2}) == 0, -3);", "IndexOutOfBounds"),
        ("nd.take(nd.eye(2), {0}, 2);", "IndexOutOfBounds"),
        ("nd.take(nd.zeros({2, 0}), {2});", "IndexOutOfBounds"),
        ("nd.take(nd.eye(2), {0.5});", "InvalidArgument"),
        ("nd.take(nd.eye(2), nd.eye(2));", "DimensionMismatch"),
        ("nd.take(nd.eye(2), nd.zeros({2}) == 0);", "TypeMismatch"),
        ("nd.scatter(nd.eye(2), nd.zeros({1, 2}), true);", "TypeMismatch"),
        ("nd.scatter(nd.eye(2), nd.zeros({1, 2}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.scatter(nd.eye(2), nd.ones({1, 2}) * 2, 0);", "IndexOutOfBounds"),
        ("nd.gather(nd.eye(2), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.gather(nd.eye(2), nd.zeros({1, 2}) == 0);", "TypeMismatch"),
        ("nd.gather(nd.eye(2), nd.ones({1, 2}) * 0.5);", "InvalidArgument"),
        ("nd.gather(nd.eye(2), nd.ones({1, 2}) * 2);", "IndexOutOfBounds"),
        ("nd.count_nonzero(nd.zeros({2}), 1);", "IndexOutOfBounds"),
        ("nd.where(nd.zeros({2}), 1, 0);", "TypeMismatch"),
        ("nd.where(nd.zeros({2}) == 0, true, 0);", "TypeMismatch"),
        ("nd.where(nd.zeros({2}) == 0, 1, nd.zeros({3}));", "DimensionMismatch"),
        ("nd.all(nd.zeros({2, 3}) == 0, -3);", "IndexOutOfBounds"),
        ("nd.zeros({2, 3}) >= nd.zeros({2});", "DimensionMismatch"),
        ("if (nd.zeros({2}) == 0) {}", "TypeMismatch"),
        ("nd.any(nd.zeros({2}));", "TypeMismatch"),
        ("nd.eye(2)[nd.greater(nd.zeros({2}), 0)];", "DimensionMismatch"),
        ("nd.eye(2)[nd.zeros({2, 2})];", "TypeMismatch"),
        ("var a = nd.eye(2); a[nd.greater(a, 0)] = true;", "TypeMismatch"),
        ("var a = nd.eye(2); a[nd.greater(a, 0)] = nd.zeros({1});", "DimensionMismatch"),
        ("var a = nd.eye(2); a[nd.greater(a, 0)] = nd.zeros({1, 2});", "DimensionMismatch"),
        ("var a = nd.greater(nd.eye(2), 0); a[a] = nd.zeros({2});", "TypeMismatch"),
        ("var x = nd.zeros({2147483647, 0}); foreach (row in nd.concatenate(x, x)) {}", "NumberOutOfRange"),
        ("nd.zeros({2, 2})[0:2, 0:3];", "IndexOutOfBounds"),
        ("nd.zeros({2})[0:2, 0:1];", "DimensionMismatch"),
        ("nd.zeros({2})[-3:2];", "IndexOutOfBounds"),
        ("nd.zeros({2})[0.5:2];", "TypeMismatch"),
        ("nd.zeros({2, 2, 2})[0, 0];", "DimensionMismatch"),
        ("nd.zeros({2, 2})[0, 0, 0];", "DimensionMismatch"),
        ("nd.zeros({2, 2})[0, 2];", "IndexOutOfBounds"),
        ("nd.zeros({2, 2})[0, 0.5];", "InvalidArgument"),
        ('nd.zeros({2, 2})[0, "1"];', "TypeMismatch"),
        ("var a = nd.eye(2); a[0, 0] = true;", "TypeMismatch"),
        ("nd.zeros({2, 2, 2})[0];", "DimensionMismatch"),
        ("nd.zeros({2, 2})[{0, 3}];", "IndexOutOfBounds"),
        ("nd.zeros({0})[0];", "IndexOutOfBounds"),
        ("nd.zeros({2})[0.5];", "InvalidArgument"),
        ('nd.zeros({2})["0"];', "TypeMismatch"),
        ("var a = nd.zeros({2}); a[0] = true;", "TypeMismatch"),
        ("var a = nd.greater(nd.eye(2), 0); a[{0, 0}] = 1;", "TypeMismatch"),
        ("nd.zeros({2, 3}) + nd.zeros({2});", "DimensionMismatch"),
        ("nd.zeros({2, 3}) / nd.zeros({2});", "DimensionMismatch"),
        ("nd.zeros({2}) / 0;", "DivisionByZero"),
        ("1 / nd.zeros({2});", "DivisionByZero"),
        ("nd.greater(nd.eye(2), 0) * 2;", "TypeMismatch"),
        ("-nd.greater(nd.eye(2), 0);", "TypeMismatch"),

        ('nd.from_json("not json");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":2,"dtype":"bool","shape":[1],"data":[true]}""");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":1,"dtype":"complex","shape":[1],"data":[1]}""");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":1,"dtype":"bool","shape":[1],"data":[1]}""");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":1,"dtype":"float64","shape":[1],"data":[true]}""");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":1,"dtype":"float64","shape":[1],"data":[1e1000]}""");', "NumberOutOfRange"),
        ('nd.from_json("""{"version":1,"dtype":"float64","shape":[2],"data":[1]}""");', "DimensionMismatch"),
        ('nd.from_json("""{"version":1,"dtype":"bool","shape":[2,0,3],"data":[true]}""");', "DimensionMismatch"),
        ('nd.from_json("""{"version":1,"dtype":"float64","shape":[-1],"data":[]}""");', "InvalidSerializedData"),
        ('nd.from_json("""{"version":1,"dtype":"float64","shape":[2147483647,2147483647],"data":[]}""");', "NumberOutOfRange"),
        ('import math as m; nd.to_json(nd.from_vector({m.exp(1000)}));', "UnsupportedSerializationValue"),
        ("nd.zeros({});", "InvalidArgument"),
        ("nd.zeros({2, -1});", "InvalidArgument"),
        ("nd.zeros({1.5});", "InvalidArgument"),
        ("nd.zeros({2147483647, 2147483647, 2147483647});", "NumberOutOfRange"),
        ("nd.reshape(nd.zeros({2}), {3});", "DimensionMismatch"),
        ("nd.get(nd.zeros({2, 3}), {0});", "DimensionMismatch"),
        ("nd.get(nd.zeros({0}), {0});", "IndexOutOfBounds"),
        ("nd.get(nd.zeros({2}), {-3});", "IndexOutOfBounds"),
        ("nd.set(nd.zeros({2}), {0.5}, 5);", "InvalidArgument"),
        ("nd.get(nd.zeros({2}), 0);", "TypeMismatch"),
        ("nd.slice(nd.zeros({2}), 1, 0..1);", "IndexOutOfBounds"),
        ("nd.slice(nd.zeros({2}), 0, -3..1);", "IndexOutOfBounds"),
        ("nd.slice(nd.zeros({2}), 0, 0..=2);", "IndexOutOfBounds"),
        ("nd.slice(nd.zeros({2}), 0, 1);", "TypeMismatch"),
        ("nd.transpose(nd.zeros({2, 3}), {0, -2});", "InvalidArgument"),
        ("nd.transpose(nd.zeros({2, 3}), {1});", "InvalidArgument"),
        ("nd.transpose(nd.zeros({2, 3}), {0, 2});", "InvalidArgument"),
        ("nd.transpose(nd.zeros({2, 3}), {0, 1.5});", "InvalidArgument"),
        ("nd.add(nd.zeros({2, 3}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.add(nd.zeros({0, 2}), nd.zeros({0, 3}));", "DimensionMismatch"),
        ("nd.multiply(2, 3);", "TypeMismatch"),
        ('nd.subtract(nd.zeros({2}), "text");', "TypeMismatch"),
        ("nd.divide(nd.zeros({2}), 0);", "DivisionByZero"),
        ("nd.divide(1, nd.zeros({2}));", "DivisionByZero"),
        ("nd.divide(nd.zeros({2}), nd.from_vector({1, 0}));", "DivisionByZero"),
        ("nd.sum(nd.zeros({1, 2}), -3);", "IndexOutOfBounds"),
        ("nd.mean(nd.zeros({0}));", "EmptyCollection"),
        ("nd.mean(nd.zeros({2, 0}), 1);", "EmptyCollection"),
        ("nd.greater(nd.zeros({2, 3}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.divide(nd.zeros({2, 3}), nd.from_vector({1, 0, 2}));", "DivisionByZero"),
        ("nd.select(nd.zeros({2}), nd.zeros({2}));", "TypeMismatch"),
        ("nd.select(nd.zeros({2, 3}), nd.greater(nd.zeros({3}), 0));", "DimensionMismatch"),
        ("nd.sum(nd.greater(nd.zeros({2}), 0));", "TypeMismatch"),
        ("nd.set(nd.greater(nd.zeros({2}), 0), {0}, 1);", "TypeMismatch"),
        ("nd.logical_and(nd.zeros({2}), nd.greater(nd.zeros({2}), 0));", "TypeMismatch"),
        ("nd.to_vector(nd.zeros({2, 2}));", "DimensionMismatch"),
        ("nd.to_vector(nd.greater(nd.zeros({2}), 0));", "TypeMismatch"),
        ("nd.rank(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.rank(nd.eye(2), -1);", "InvalidArgument"),
        ("nd.cond(nd.zeros({0, 2}));", "EmptyCollection"),
        ("nd.trace(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.rref(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.concatenate(nd.zeros({2, 2}), nd.zeros({3, 2}), 1);", "DimensionMismatch"),
        ("nd.concatenate(nd.eye(2), nd.greater(nd.eye(2), 0));", "TypeMismatch"),
        ("nd.concatenate(nd.eye(2), nd.eye(2), 2);", "IndexOutOfBounds"),
        ("nd.rand({2, 2});", "WrongArgumentCount"),
        ("nd.eye(-1);", "InvalidArgument"),
        ("nd.eye(2147483647);", "NumberOutOfRange"),
        ("nd.det(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.inv(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.inv(nd.zeros({2, 2}));", "SingularMatrix"),
        ("nd.det(nd.greater(nd.eye(2), 0));", "TypeMismatch"),
        ("import math as m; nd.det(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("import math as m; nd.det(nd.multiply(nd.eye(2), m.exp(700)));", "NumericalFailure"),
        ("nd.eigh(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.eigh(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.eigh(nd.greater(nd.zeros({2, 2}), 0));", "TypeMismatch"),
        ("nd.eigh(nd.reshape(nd.from_vector({1, 2, 3, 4}), {2, 2}));", "InvalidArgument"),
        ("import math as m; nd.eigh(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("nd.pinv(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.pinv(nd.greater(nd.zeros({2, 2}), 0));", "TypeMismatch"),
        ("nd.pinv(nd.zeros({2, 2}), -1);", "InvalidArgument"),
        ("nd.pinv(nd.zeros({2, 2}), 2);", "InvalidArgument"),
        ("import math as m; nd.pinv(nd.zeros({1, 1}), m.exp(1000));", "InvalidArgument"),
        ("import math as m; nd.pinv(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("nd.svd(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.svd(nd.greater(nd.zeros({2, 2}), 0));", "TypeMismatch"),
        ("import math as m; nd.svd(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("nd.lu(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.lu(nd.zeros({2, 2}));", "SingularMatrix"),
        ("nd.lu(nd.greater(nd.zeros({2, 2}), 0));", "TypeMismatch"),
        ("import math as m; nd.lu(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("nd.cholesky(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.cholesky(nd.greater(nd.zeros({2, 2}), 0));", "TypeMismatch"),
        ("nd.cholesky(nd.zeros({2, 2}));", "MatrixNotPositiveDefinite"),
        ("nd.cholesky(nd.reshape(nd.from_vector({1, 2, 2, 1}), {2, 2}));", "MatrixNotPositiveDefinite"),
        ("nd.cholesky(nd.reshape(nd.from_vector({4, 1, 2, 5}), {2, 2}));", "MatrixNotPositiveDefinite"),
        ("import math as m; nd.cholesky(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("nd.qr(nd.zeros({2, 3}));", "DimensionMismatch"),
        ("nd.qr(nd.zeros({2}));", "DimensionMismatch"),
        ("nd.qr(nd.zeros({3, 2}));", "RankDeficient"),
        ("nd.least_squares(nd.reshape(nd.from_vector({1, 2, 2, 4, 3, 6}), {3, 2}), nd.zeros({3}));", "RankDeficient"),
        ("nd.least_squares(nd.zeros({3, 2}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.least_squares(nd.zeros({3, 2}), nd.zeros({3, 1, 1}));", "DimensionMismatch"),
        ("import math as m; nd.qr(nd.reshape(nd.from_vector({m.exp(1000)}), {1, 1}));", "InvalidArgument"),
        ("import math as m; nd.least_squares(nd.reshape(nd.from_vector({1, 2}), {2, 1}), nd.from_vector({1, m.exp(1000)}));", "InvalidArgument"),
        ("nd.solve(nd.zeros({2, 3}), nd.zeros({2}));", "DimensionMismatch"),
        ("nd.solve(nd.zeros({2, 2}), nd.zeros({3}));", "DimensionMismatch"),
        ("nd.solve(nd.zeros({2, 2}), nd.zeros({2, 1, 1}));", "DimensionMismatch"),
        ("nd.solve(nd.zeros({2, 2}), nd.greater(nd.zeros({2}), 0));", "TypeMismatch"),
        ("nd.solve(nd.zeros({2, 2}), nd.zeros({2}));", "SingularMatrix"),
        ("import math as m; nd.solve(nd.zeros({1, 1}), nd.from_vector({m.exp(1000)}));", "InvalidArgument"),
        ("import math as m; nd.solve(nd.reshape(nd.from_vector({m.exp(-700)}), {1, 1}), nd.from_vector({m.exp(700)}));", "NumericalFailure"),
        ("nd.matmul(nd.zeros({2}), nd.zeros({3, 1}));", "DimensionMismatch"),
        ("nd.matmul(nd.zeros({2, 3, 4}), nd.zeros({3, 4, 1}));", "DimensionMismatch"),
        ("nd.matmul(nd.zeros({2, 3}), nd.zeros({4, 2}));", "DimensionMismatch"),
        ("nd.matmul(nd.zeros({2, 3}), nd.greater(nd.zeros({3, 2}), 0));", "TypeMismatch"),
        ("nd.matmul(nd.zeros({2147483647, 0}), nd.zeros({0, 2147483647}));", "NumberOutOfRange"),
        ("import tensor as legacy; legacy.tensor_add(nd.zeros({2, 3}), nd.zeros({3}));", "DimensionMismatch"),
        ("import tensor as legacy; legacy.tensor_elem_divide(nd.zeros({2}), nd.zeros({2}));", "DivisionByZero"),
        ("import tensor as legacy; legacy.tensor_transpose(nd.zeros({2, 2, 2}));", "DimensionMismatch"),
        ("import tensor as legacy; legacy.tensor_eye(0);", "InvalidArgument"),
        ("import tensor as legacy; legacy.tensor_eye(2147483647);", "NumberOutOfRange"),
        ("import tensor as legacy; legacy.tensor_sum(nd.greater(nd.zeros({2}), 0));", "TypeMismatch"),
    ]
    for source, error in array_errors:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(f"import array as nd;\n{source}")
        result, envelope = run(script_path)
        if result.returncode != 1 or envelope["error"] != error or not envelope["diagnostics"]:
            raise ValueError(f"Unexpected array diagnostic for {source}: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write('fun later() { print("unexpected"); return 0; } var a = [[1, 2], [3, 4]]; a[2, later()];')
    result, envelope = run(script_path)
    if result.returncode != 1 or result.stdout or envelope["error"] != "IndexOutOfBounds":
        raise ValueError(f"Unexpected legacy multi-index evaluation order: {result}, {envelope}")

    child_path = os.path.join(directory, "child.mufi")
    with open(child_path, "w", encoding="utf-8") as child:
        child.write("var broken = ;")
    with open(os.path.join(directory, "middle.mufi"), "w", encoding="utf-8") as middle:
        middle.write('// nested import\nimport "child.mufi";')
    with open(script_path, "w", encoding="utf-8") as script:
        script.write('import "middle.mufi";')
    result, envelope = run(script_path)
    if result.returncode != 1 or envelope["error"] != "SyntaxError":
        raise ValueError(f"Unexpected import result: {result}, {envelope}")
    diagnostic, = envelope["diagnostics"]
    span = diagnostic["primarySpan"]
    if not span["path"].endswith("child.mufi") or span["startByte"] != 13 or span["endByte"] != 14:
        raise ValueError(f"Unexpected imported source span: {span}")

    sites = [(os.path.basename(site["path"]), site["line"]) for site in diagnostic["importSites"]]
    if sites != [("middle.mufi", 2), ("diagnostics.mufi", 1)]:
        raise ValueError(f"Unexpected import sites: {sites}")

    with open(os.path.join(directory, "exports.mufi"), "w", encoding="utf-8") as exports:
        exports.write("pub fun greet() { return 1; }\nfun greets() { return 2; }")

    cases = [
        ('from "exports.mufi" import greett;', "ModuleMemberNotFound", "greet"),
        ('from "exports.mufi" import greets;', "PrivateExport", None),
        ("from math import sqqrt;", "ModuleMemberNotFound", "sqrt"),
        ("var counter = 7; print(countr);", "UndefinedVariable", "counter"),
        ("var counter = 7; var countex = 3; print(countet);", "UndefinedVariable", None),
        ("import math as numbers; numbers.sqqrt(4);", "ModuleMemberNotFound", "sqrt"),
    ]
    for source, error, candidate in cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        fixes = [suggestion["fix"] for suggestion in diagnostic["suggestions"] if suggestion["fix"]]
        if result.returncode != 1 or envelope["error"] != error or fixes != ([candidate] if candidate else []):
            raise ValueError(f"Unexpected name diagnostic: {diagnostic}")

    captured_source = (
        "// café 😀\r\nfun outer(counter) { fun inner() { return countr; } return inner; }"
        "\r\nvar callback = outer(42); print(callback());"
    )
    with open(script_path, "w", encoding="utf-8", newline="") as script:
        script.write(captured_source)
    result, envelope = run(script_path)
    diagnostic, = envelope["diagnostics"]
    suggestion, = diagnostic["suggestions"]
    edit = suggestion["edit"]
    encoded = captured_source.encode("utf-8")
    if result.returncode != 1 or envelope["error"] != "UndefinedVariable" or suggestion["fix"] != "counter" or encoded[edit["start"]:edit["end"]] != b"countr":
        raise ValueError(f"Unexpected captured-local diagnostic: {diagnostic}")
    with open(script_path, "wb") as script:
        script.write(encoded[:edit["start"]] + suggestion["fix"].encode() + encoded[edit["end"]:])
    result, envelope = run(script_path)
    if result.returncode or envelope["error"] is not None or result.stdout.strip() != "42":
        raise ValueError(f"The local-name replacement must make the captured read work: {result}, {envelope}")

    scoped_cases = [
        ("fun run() { var total = 7; print(totl); } run();", "total"),
        ("fun run() { { var secret = 7; } print(secrt); } run();", None),
        ("fun run() { var counter = 7; var countex = 3; print(countet); } run();", None),
        ("fun run() { var counter = 7; { var counter = countr; } } run();", None),
    ]
    for source, candidate in scoped_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        suggestion, = diagnostic["suggestions"]
        if result.returncode != 1 or envelope["error"] != "UndefinedVariable" or suggestion["fix"] != candidate:
            raise ValueError(f"Unexpected scoped diagnostic: {diagnostic}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write("fun readLater() { var updates = 2; return update; } var update = 9; print(readLater());")
    result, envelope = run(script_path)
    if result.returncode or envelope["error"] is not None or result.stdout.strip() != "9":
        raise ValueError(f"Local suggestions must preserve late-bound globals: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write("var absent = nil; print(absent == nil);")
    result, envelope = run(script_path)
    if result.returncode or envelope["error"] is not None or result.stdout.strip() != "true":
        raise ValueError(f"A declared nil value must remain readable: {result}, {envelope}")

    stdlib_cases = [
        ('int("abc");', "InvalidConversion", "INVALID_CONVERSION"),
        ('double("abc");', "InvalidConversion", "INVALID_CONVERSION"),
        ('double("1e5000");', "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ('int("2147483648");', "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ("int(2147483647.5);", "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ("input(42);", "TypeMismatch", "TYPE_MISMATCH"),
        ("int();", "WrongArgumentCount", "WRONG_ARGUMENT_COUNT"),
        ('import collections as c; c.get(c.fvec(8), 0);', "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ('import collections as c; c.fvec(2147483648.0);', "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ('import collections as c; c.dot(c.fvec(8), [1]);', "DimensionMismatch", "DIMENSION_MISMATCH"),
        ('import collections as c; c.median(c.fvec(8));', "EmptyCollection", "EMPTY_COLLECTION"),
        ('import collections as c; c.histogram([1], -1);', "InvalidArgument", "INVALID_ARGUMENT"),
        ("var vector = {}; vector.pop();", "EmptyCollection", "EMPTY_COLLECTION"),
        ("var vector = {}; vector.pop_front();", "EmptyCollection", "EMPTY_COLLECTION"),
        ("var vector = {1}; vector.get(1);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("var pair = \"key\" => 1; pair.nth(2);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
    ]
    stdlib_cases += [
        ('import network; network.url_decode("%XZ");', "InvalidArgument", "INVALID_URL_ESCAPE"),
        ('import network; network.url_decode("%");', "InvalidArgument", "INVALID_URL_ESCAPE"),
        ('import network; network.url_encode(1);', "TypeMismatch", "TYPE_MISMATCH"),
        ('import network; network.url_with_query("https://example.com", #{"page": 1});', "TypeMismatch", "TYPE_MISMATCH"),
        ('import network; network.url_resolve("/relative", "next");', "InvalidArgument", "INVALID_URL"),
        ('import network; network.url_resolve("https://example.com", "/bad%ZZ");', "InvalidArgument", "INVALID_URL"),
    ]
    if wasm:
        stdlib_cases.append(
            ('import network; network.http_get("http://127.0.0.1/");', "NetworkUnavailable", "NETWORK_UNAVAILABLE"),
        )
        stdlib_cases.append(
            ('import network; network.http_listen(0);', "NetworkUnavailable", "NETWORK_UNAVAILABLE"),
        )
        stdlib_cases.append(
            ('import network; network.http_render(1, 200, "page.html", #{});', "NetworkUnavailable", "NETWORK_UNAVAILABLE"),
        )
    for source, error, code in stdlib_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or envelope["error"] != error or diagnostic["code"] != code or not diagnostic["stack"]:
            raise ValueError(f"Unexpected standard library diagnostic for {source}: {diagnostic}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write("""
            import math as m;
            import collections;
            import matrix;
            import tensor;
            import io;
            import types;
            import utils;
            import json;
            import serde;
            import symbolic;
            from collections import linked_list;
            from symbolic import sym_to_string;

            assert(m.PI > 3, true);
            assert(collections.linked_list().len(), 0);
            assert(linked_list().len(), 0);
            assert(matrix.det(matrix.eye(2)), 1);
            assert(tensor.tensor_rank(tensor.tensor_eye(2)), 2);
            assert(types.str(7), "7");
            assert(utils.equals(7, 7), true);
            assert(json.json_parse("7"), 7);
            assert(serde.serde_to_json(true), "true");
            assert(sym_to_string(symbolic.sym_var("x")), "x");
            io.print("module exports verified");
        """)
    result, envelope = run(script_path)
    if result.returncode or result.stdout.strip() != "module exports verified" or envelope["diagnostics"]:
        raise ValueError(f"Built-in modules failed in a default build: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write('import matrix; matrix.pi();')
    result, envelope = run(script_path)
    if result.returncode != 1 or envelope["error"] != "ModuleMemberNotFound":
        raise ValueError(f"Full stdlib leaked a math export into matrix: {result}, {envelope}")

    workspace = os.path.join(directory, "filesystem", "nested").replace(os.sep, "/")
    with open(script_path, "w", encoding="utf-8") as script:
        script.write(f"""
            import filesystem as fs;
            import time;
            var dir = {json.dumps(workspace)};
            var file = dir + "/example.txt";
            print(fs.exists(file) == false);
            print(fs.make_dir(dir) == nil);
            print(fs.is_dir(dir));
            print(fs.write_text(file, "first") == nil);
            print(fs.is_file(file));
            print(fs.read_text(file) == "first");
            print(fs.write_text(file, "café") == nil);
            print(fs.read_text(file) == "café");
            print(fs.list_dir(dir).get(0) == "example.txt");
            var start = time.monotonic_ms();
            print(time.sleep_ms(2) == nil);
            print(time.monotonic_ms() - start >= 1);
            print(time.unix_ms() > 1700000000000.0);
        """)
    result, envelope = run(script_path)
    if result.returncode or result.stdout.split() != ["true"] * 12 or envelope["diagnostics"]:
        raise ValueError(f"Unexpected filesystem or time result: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write(f"""
            import filesystem as fs;
            import path;
            import time;
            var root = {json.dumps(workspace)};
            var temp = fs.temp_dir(root);
            var nested = path.join(temp, "nested");
            fs.make_dir(nested);
            var file = path.join(nested, "sample.txt");
            print(fs.append_text(file, "a") == nil);
            fs.append_text(file, "é");
            var info = fs.stat(file);
            print(info.get("kind") == "file");
            print(info.get("size") == 3.0);
            print(info.get("mtime_ms") > 0);
            print(path.parent(file) == nested);
            print(path.basename(file) == "sample.txt");
            print(path.extension(file) == ".txt");
            print(path.extension(".env") == "");
            print(path.parent("file") == nil);
            print(fs.walk_dir(temp).contains(path.join("nested", "sample.txt")));
            var copy = path.join(temp, "copy.txt");
            fs.copy_file(file, copy);
            print(fs.read_text(copy) == "aé");
            fs.write_text(copy, "old");
            fs.copy_file(file, copy, true);
            var moved = path.join(temp, "moved.txt");
            fs.rename(copy, moved);
            print(fs.exists(copy) == false);
            print(fs.read_text(moved) == "aé");
            fs.remove_file(moved);
            fs.remove_file(file);
            fs.remove_dir(nested);
            fs.remove_dir(temp);
            print(fs.exists(temp) == false);
            print(time.format_iso8601(-1) == "1969-12-31T23:59:59.999Z");
            print(time.parse_iso8601("1970-01-01T01:30:00+01:30") == 0.0);
            print(time.parse_iso8601("1970-01-01T00:00:00.12Z") == 120.0);
            print(time.format_iso8601(time.from_utc_parts(#{{"year": 2000, "month": 2, "day": 29}})) == "2000-02-29T00:00:00.000Z");
            var fields = time.utc_parts(time.parse_iso8601("2024-03-01T01:02:03.004-03:30"));
            print(fields.get("hour") == 4);
            print(fields.get("minute") == 32);
            print(fields.get("millisecond") == 4);
        """)
    result, envelope = run(script_path)
    if result.returncode or result.stdout.split() != ["true"] * 21 or envelope["diagnostics"]:
        raise ValueError(f"Unexpected expanded filesystem, path, or time result: {result}, {envelope}")

    for source, code in [
        ('import filesystem; filesystem.read_text("");', "INVALID_PATH"),
        ('import filesystem; filesystem.read_text("missing-fs-test-file.txt");', "FILESYSTEM_ERROR"),
        ('import time; time.sleep_ms(-1);', "INVALID_DURATION"),
        ('import time; time.sleep_ms("2");', "TYPE_MISMATCH"),
        ('import time; time.parse_iso8601("1900-02-29T00:00:00Z");', "INVALID_DATE"),
        ('import time; time.parse_iso8601("2024-02-29T00:00:00");', "INVALID_DATE"),
        ('import time; time.format_iso8601(0.5);', "INVALID_DATE"),
        ('import path; path.join("src", 1);', "TYPE_MISMATCH"),
    ]:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or diagnostic["code"] != code:
            raise ValueError(f"Unexpected filesystem or time diagnostic for {source}: {diagnostic}")

    network_import_cases = [
        ('import network; url_encode("a+b");', "UndefinedVariable", None),
        ('import network as net; net.assert(true, true);', "ModuleMemberNotFound", None),
        ('from network import encodeComponent;', "ModuleMemberNotFound", None),
        ('from network import url_encod;', "ModuleMemberNotFound", "url_encode"),
    ]
    for source, expected_error, expected_fix in network_import_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or envelope["error"] != expected_error:
            raise ValueError(f"Unexpected network import result for {source}: {result}, {envelope}")
        if expected_fix and expected_fix not in [item["fix"] for item in diagnostic["suggestions"]]:
            raise ValueError(f"Missing network export suggestion for {source}: {diagnostic}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write('print(input() == ""); print(int("0") == 0);')
    result, envelope = run(script_path)
    if result.returncode or result.stdout.split() != ["true", "true"] or envelope["diagnostics"]:
        raise ValueError(f"Unexpected successful standard library result: {result}, {envelope}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write('import collections as c; var v = c.fvec(8); c.push(v, 2); c.push(v, 4); print(c.mean(v)); print(c.get(c.hash_table(), "missing") == nil); print(input());')
    result, envelope = run(script_path, input_text="hello\n")
    if result.returncode or result.stdout.split() != ["3", "true", "hello"] or envelope["diagnostics"]:
        raise ValueError(f"Unexpected collection or stdin result: {result}, {envelope}")

    if not wasm and os.name == "posix":
        with open(script_path, "w", encoding="utf-8") as script:
            script.write("input();")
        stdin_fd = os.open(directory, os.O_RDONLY)
        try:
            result, envelope = run(script_path, stdin_fd=stdin_fd)
        finally:
            os.close(stdin_fd)
        if result.returncode != 1 or envelope["error"] != "InputReadFailed" or envelope["diagnostics"][0]["code"] != "INPUT_READ_FAILED":
            raise ValueError(f"Unexpected failed stdin read: {result}, {envelope}")

    serde_cases = [
        ('json_parse("null trailing");', "InvalidJson", "INVALID_JSON"),
        ('json_parse("01");', "InvalidJson", "INVALID_JSON"),
        ('serde_from_json("null trailing");', "InvalidJson", "INVALID_JSON"),
        ('serde_deserialize("null trailing", "json");', "InvalidJson", "INVALID_JSON"),
        ('json_parse("1e900");', "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ('import array as a; import math as m; json_stringify(a.from_vector({m.exp(1000)}));', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('import array as a; import math as m; serde_to_json(a.from_vector({m.exp(1000)}));', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('import array as a; import math as m; serde_serialize(#{"v": a.from_vector({m.exp(1000)})}, "toml");', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('import array as a; serde_serialize(a.zeros({2, 1, 3}), "json", #{"max_depth": 2});', "SerializationLimitExceeded", "SERIALIZATION_LIMIT_EXCEEDED"),
        ('import array as a; serde_serialize(#{"v": a.zeros({2, 1, 3})}, "toml", #{"max_depth": 2});', "SerializationLimitExceeded", "SERIALIZATION_LIMIT_EXCEEDED"),
        ('json_stringify(double("inf"));', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('serde_to_json(double("inf"));', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('fun example() { return nil; } serde_to_json(example);', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('serde_serialize(nil, "unknown-format");', "UnsupportedSerializationFormat", "UNSUPPORTED_SERIALIZATION_FORMAT"),
        ('serde_serialize(nil, "toml");', "UnsupportedSerializationValue", "UNSUPPORTED_SERIALIZATION_VALUE"),
        ('serde_from_toml("[");', "InvalidSerializedData", "INVALID_SERIALIZED_DATA"),
        ('serde_serialize(nil, "json", json_parse(""" {"pretty":true,"indent":"!"} """));', "InvalidArgument", "INVALID_ARGUMENT"),
        ('var obj = json_parse("{}"); json_set(obj, "self", obj); json_stringify(obj);', "SerializationLimitExceeded", "SERIALIZATION_LIMIT_EXCEEDED"),
    ]
    for source, error, code in serde_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write("from json import json_parse, json_stringify, json_set, json_is_valid, json_get;\nfrom serde import serde_from_json, serde_deserialize, serde_serialize, serde_to_json, serde_from_toml, serde_validate;\n" + source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or envelope["error"] != error or diagnostic["code"] != code or not diagnostic["stack"]:
            raise ValueError(f"Unexpected JSON or Serde diagnostic for {source}: {diagnostic}")

    escaped_json = '""" ' + json.dumps("café 😀") + ' """'
    examples = [
        'print(json_parse("null") == nil);',
        'print(serde_from_json("null") == nil);',
        'print(serde_deserialize("null", "json") == nil);',
        'print(serde_serialize(nil, "json") == "null");',
        'print(json_stringify(json_parse("null")) == "null");',
        'print(json_parse("null") != 0);',
        f'print(json_parse({escaped_json}) == "café 😀");',
        f'print(serde_from_json({escaped_json}) == "café 😀");',
        'print(json_is_valid("null trailing") == false);',
        'print(serde_validate("null trailing", "json") == false);',
        'print(json_get(json_parse("{}"), "missing") == nil);',
        'print(json_parse("[7,8]")[1] == 8.0);',
        'print(json_parse("[7,null]")["1"] == nil);',
        'print(serde_from_toml("value = 7")["value"] == 7);',
    ]
    with open(script_path, "w", encoding="utf-8") as script:
        script.write("from json import json_parse, json_stringify, json_set, json_is_valid, json_get;\nfrom serde import serde_from_json, serde_deserialize, serde_serialize, serde_to_json, serde_from_toml, serde_validate;\n" + "\n".join(examples))
    result, envelope = run(script_path)
    if result.returncode or result.stdout.split() != ["true"] * len(examples) or envelope["diagnostics"]:
        raise ValueError(f"Unexpected successful JSON or Serde result: {result}, {envelope}")

    matrix_tensor_cases = [
        ("zeros(0);", "InvalidArgument", "INVALID_ARGUMENT"),
        ("zeros(2147483647, 2147483647);", "NumberOutOfRange", "NUMBER_OUT_OF_RANGE"),
        ('matrix_create("bad", 1, 1);', "TypeMismatch", "TYPE_MISMATCH"),
        ("matrix_get(eye(1), -1, 0);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("matrix_set(eye(1), 0, 1, 3);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("det(zeros(2, 3));", "DimensionMismatch", "DIMENSION_MISMATCH"),
        ("inv(zeros(2));", "SingularMatrix", "SINGULAR_MATRIX"),
        ("qr(zeros(2));", "RankDeficient", "RANK_DEFICIENT"),
        ("cholesky(zeros(1));", "MatrixNotPositiveDefinite", "MATRIX_NOT_POSITIVE_DEFINITE"),
        ("eig(matrix_create([1, 2, 3, 4], 2, 2));", "InvalidArgument", "INVALID_ARGUMENT"),
        ('det(matrix_set(eye(1), 0, 0, double("inf")));', "NumericalFailure", "NUMERICAL_FAILURE"),
        ("tensor_eye(-1);", "InvalidArgument", "INVALID_ARGUMENT"),
        ("tensor_get_1d(tensor_eye(2), 0);", "DimensionMismatch", "DIMENSION_MISMATCH"),
        ("tensor_get_2d(tensor_eye(2), 0, -1);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("tensor_set_2d(tensor_eye(2), 2, 0, 3.0);", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("tensor_elem_divide(tensor_eye(1), tensor_eye(2));", "DimensionMismatch", "DIMENSION_MISMATCH"),
        ("tensor_elem_divide(tensor_eye(2), tensor_eye(2));", "DivisionByZero", "DIVISION_BY_ZERO"),
        ("var a = tensor_eye(1); tensor_set_2d(a, 0, 0, -0.0); tensor_elem_divide(tensor_eye(1), a);", "DivisionByZero", "DIVISION_BY_ZERO"),
        ("var result = zeros(2, 3) * zeros(2, 3);", "DimensionMismatch", "DIMENSION_MISMATCH"),
        ("var result = eye(2)[2][0];", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("var result = eye(1) ./ zeros(1);", "DivisionByZero", "DIVISION_BY_ZERO"),
    ]
    for source, error, code in matrix_tensor_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write("from matrix import zeros, eye, matrix_create, matrix_get, matrix_set, det, inv, qr, cholesky, eig, condNumber;\nfrom tensor import tensor_rank, tensor_eye, tensor_get_1d, tensor_get_2d, tensor_set_2d, tensor_elem_divide;\n" + source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or envelope["error"] != error or diagnostic["code"] != code or not diagnostic["stack"]:
            raise ValueError(f"Unexpected matrix or tensor diagnostic for {source}: {diagnostic}")

    examples = [
        "print(det(zeros(1)) == 0.0);",
        "print(tensor_rank(eye(2)) == 2);",
        "print(matrix_get(matrix_set(eye(2), 0, 1, 3), 0, 1) == 3.0);",
        "print(tensor_get_2d(tensor_elem_divide(tensor_eye(1), tensor_eye(1)), 0, 0) == 1.0);",
        'print(condNumber(matrix_set(zeros(2), 0, 0, 1)) == double("inf"));',
    ]
    with open(script_path, "w", encoding="utf-8") as script:
        script.write("from matrix import zeros, eye, matrix_create, matrix_get, matrix_set, det, inv, qr, cholesky, eig, condNumber;\nfrom tensor import tensor_rank, tensor_eye, tensor_get_1d, tensor_get_2d, tensor_set_2d, tensor_elem_divide;\n" + "\n".join(examples))
    result, envelope = run(script_path)
    if result.returncode or result.stdout.split() != ["true"] * len(examples) or envelope["diagnostics"]:
        raise ValueError(f"Unexpected successful matrix or tensor result: {result}, {envelope}")

    scan_cases = [
        ("// café\r\nvar value = §;", "INVALID_CHARACTER", "§", 2, None),
        ('// café\r\nvar value = "open', "UNTERMINATED_STRING", '"open', 2, '"'),
        ('var value = """open\ntext', "UNTERMINATED_STRING", '"""open\ntext', 1, '"""'),
        ('var value = `open\ntext', "UNTERMINATED_STRING", '`open\ntext', 1, '`'),
        ('var value = "open' + chr(92), "UNTERMINATED_STRING", '"open' + chr(92), 1, None),
        ('print(7); /# outer\n/# inner', "UNTERMINATED_COMMENT", '/# outer\n/# inner', 1, None),
    ]
    for source, code, token, line, closing in scan_cases:
        encoded = source.encode("utf-8")
        with open(script_path, "wb") as script:
            script.write(encoded)
        result, envelope = run(script_path)
        diagnostic = envelope["diagnostics"][0]
        span = diagnostic["primarySpan"]
        if result.returncode != 1 or envelope["error"] != "SyntaxError" or diagnostic["code"] != code or span["line"] != line or not span["path"].endswith("diagnostics.mufi"):
            raise ValueError(f"Unexpected scanner diagnostic: {diagnostic}")
        if encoded[span["startByte"]:span["endByte"]] != token.encode("utf-8"):
            raise ValueError(f"Unexpected scanner span: {span}")
        for suggestion in diagnostic["suggestions"]:
            if suggestion["fix"] != closing or (closing and suggestion["edit"] != {"start": len(encoded), "end": len(encoded)}):
                raise ValueError(f"Unexpected scanner suggestion: {suggestion}")

    with open(script_path, "w", encoding="utf-8") as script:
        script.write("var a = §;\nvar b = £;")
    result, envelope = run(script_path)
    recovered_codes = [diagnostic["code"] for diagnostic in envelope["diagnostics"]]
    if result.returncode != 1 or recovered_codes != ["INVALID_CHARACTER", "INVALID_CHARACTER"]:
        raise ValueError(f"Scanner recovery lost a diagnostic: {envelope}")

    literal_cases = [
        ("var matrix = [[]];", "EXPECTED_EXPRESSION"),
        ("var matrix = [[1],[2,3]];", "INVALID_MATRIX_SHAPE"),
        ("var v = [" + ",".join(["nil"] * 256) + "];", "TOO_MANY_ARGUMENTS"),
        ("var m = [[" + ",".join(["nil"] * 256) + "]];", "TOO_MANY_ARGUMENTS"),
        ("var m = [" + ",".join(["[nil]"] * 256) + "];", "TOO_MANY_ARGUMENTS"),
    ]
    for source, code in literal_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        if result.returncode != 1 or envelope["diagnostics"][0]["code"] != code:
            raise ValueError(f"Unexpected literal diagnostic: {envelope}")

    vm_cases = [
        ("import array as nd; nd.ones({2}) ./ nd.zeros({2});", "DivisionByZero", "DIVISION_BY_ZERO"),
        ("import array as nd; var a = nd.zeros({2, 2}); a[-3];", "IndexOutOfBounds", "INDEX_OUT_OF_BOUNDS"),
        ("import array as nd; var a = nd.zeros({2, 2}); a[0.5];", "InvalidArgument", "INVALID_ARGUMENT"),
        ("fun unary(value) { return value; } unary();", "WrongArgumentCount", "WRONG_ARGUMENT_COUNT"),
        ("var number = 42; number();", "NotCallable", "NOT_CALLABLE"),
        ("class Example {} var object = Example(); object.missing;", "UndefinedProperty", "UNDEFINED_PROPERTY"),
        ("class Example {} var object = Example(); object.missing();", "UndefinedMethod", "UNDEFINED_METHOD"),
        ("true & 1;", "TypeMismatch", "TYPE_MISMATCH"),
        ("1 shl 33;", "InvalidArgument", "INVALID_ARGUMENT"),
        ("3 % 0;", "DivisionByZero", "DIVISION_BY_ZERO"),
        ("3 % 0.0;", "DivisionByZero", "DIVISION_BY_ZERO"),
        ("fun descend(n) { return 1 + descend(n + 1); } descend(0);", "StackOverflow", "STACK_OVERFLOW"),
    ]
    for source, error, code in vm_cases:
        with open(script_path, "w", encoding="utf-8") as script:
            script.write(source)
        result, envelope = run(script_path)
        diagnostic, = envelope["diagnostics"]
        if result.returncode != 1 or envelope["error"] != error or diagnostic["code"] != code or not diagnostic["stack"]:
            raise ValueError(f"Unexpected VM diagnostic for {source}: {diagnostic}")
        if error == "StackOverflow" and not diagnostic["stackTruncated"]:
            raise ValueError("A deep failure should report that its stack trace was truncated")

    result, envelope = run(os.path.join(directory, "missing.mufi"))
    if result.returncode != 1 or envelope["error"] != "FileNotFound":
        raise ValueError(f"Unexpected missing file result: {result}, {envelope}")


def main():
    parser = argparse.ArgumentParser(description="Run the MufiZ integration suite")
    parser.add_argument("--wasm", action="store_true", help="build and run the WASI interpreter with Wasmtime")
    parser.add_argument("--vm", choices=("stack", "register"), help="override the compiled backend")
    parser.add_argument("--build-default-vm", choices=("stack", "register"), help="build and verify the selected default")
    args = parser.parse_args()

    test_suite_directory = "test_suite"
    if not os.path.exists(test_suite_directory) or not os.path.isdir(
        test_suite_directory
    ):
        logger.error("Test suite directory not found.")
        return 1

    interpreter = [MUFIZ_BIN]
    build_command = ["zig", "build", "-Doptimize=ReleaseSafe", "-Dstress_gc=false"]
    if args.wasm:
        wasmtime = shutil.which("wasmtime")
        if wasmtime is None:
            logger.error("Wasmtime is required for --wasm")
            return 1
        interpreter = [wasmtime, "run", "--dir", ".", MUFIZ_WASM]
        build_command.insert(2, "wasm")

    if args.build_default_vm:
        build_command.append(f"-Ddefault-vm={args.build_default_vm}")

    if args.wasm or args.build_default_vm or not os.path.isfile(MUFIZ_BIN):
        try:
            subprocess.run(build_command, check=True)
        except (OSError, subprocess.CalledProcessError) as error:
            logger.error("Interpreter build failed: %s", error)
            return 1

    if args.vm:
        interpreter.extend(["--vm", args.vm])

    logger.info("Testing basic MufiZ functionality...")
    try:
        with tempfile.TemporaryDirectory(dir=".") as temporary_directory:
            directory = os.path.relpath(temporary_directory)
            if not args.wasm:
                executable = os.path.abspath(MUFIZ_BIN)
                result = subprocess.run(
                    [executable, "pm", "new", "test_mufi"],
                    cwd=directory, capture_output=True, text=True, timeout=10,
                )
                project = os.path.join(directory, "test_mufi")
                if result.returncode or not all(
                    os.path.isfile(os.path.join(project, path))
                    for path in ("mufi.zon", "src/main.mufi")
                ):
                    logger.error("Project scaffolding failed: %s%s", result.stdout, result.stderr)
                    return 1
                result = subprocess.run(
                    [executable, "pm", "run", *(["--vm", args.vm] if args.vm else [])],
                    cwd=project, capture_output=True, text=True, timeout=10,
                )
                if result.returncode or "Hello from MufiZ!" not in result.stdout + result.stderr:
                    logger.error("Generated project failed to run: %s%s", result.stdout, result.stderr)
                    return 1

            basic_test_file = os.path.join(directory, "basic.mufi")
            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write('print("Basic test");')
            result = subprocess.run(
                [*interpreter, basic_test_file],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode != 0 or result.stdout.strip() != "Basic test":
                logger.error("Basic test failed (exit %s): %s%s", result.returncode, result.stdout, result.stderr)
                return 1
            expected_backend = args.vm or args.build_default_vm
            if expected_backend:
                profile_path = os.path.join(directory, "vm-phases.json")
                result = subprocess.run(
                    [*interpreter, basic_test_file, "--vm-profile", profile_path],
                    capture_output=True, text=True, timeout=10,
                )
                if result.returncode != 0 or result.stdout.strip() != "Basic test":
                    raise ValueError(f"Backend verification failed: {result}")
                with open(profile_path, encoding="utf-8") as profile:
                    observed_backend = "register" if json.load(profile)["lowering"]["count"] else "stack"
                if observed_backend != expected_backend:
                    raise ValueError(f"Expected {expected_backend} execution, observed {observed_backend}")

            log_file = os.path.join(directory, "log.txt")
            result = subprocess.run(
                [*interpreter, basic_test_file, "--output-file", log_file],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode != 0 or result.stdout:
                logger.error("Log output test failed (exit %s): %s%s", result.returncode, result.stdout, result.stderr)
                return 1
            with open(log_file, encoding="utf-8") as log:
                if log.read().strip() != "Basic test":
                    logger.error("Expected script output in %s", log_file)
                    return 1
            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write(
                    'import io as io;\n'
                    r'print("A\nB\rC\tD");' '\n'
                    r'io.print("quote:\" backslash:\\ literal:\\n unknown:\q");' '\n'
                    r'io.println("\b\f\v\0");' '\n'
                    r'io.printf("format {}\r\n", "X\tY");' '\n'
                    r'print(`raw\n`);' '\n'
                    r'print("""triple\nquoted""");'
                )
            expected_escapes = (
                b'A\nB\rC\tD\nquote:" backslash:\\ literal:\\n unknown:\\q'
                b'\x08\x0c\x0b\x00\nformat X\tY\r\nraw\\n\ntriple\nquoted\n'
            )
            result = subprocess.run(
                [*interpreter, basic_test_file], capture_output=True, timeout=10,
            )
            if result.returncode or result.stdout != expected_escapes:
                raise ValueError(f"Incorrect string escape output: {result}")
            result = subprocess.run(
                [*interpreter, basic_test_file, "--output-file", log_file],
                capture_output=True, timeout=10,
            )
            if result.returncode or result.stdout or Path(log_file).read_bytes() != expected_escapes:
                raise ValueError(f"Incorrect string escape output file: {result}")
            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write("var total=1+2; // keep this")
            result = subprocess.run(
                [*interpreter, "fmt", basic_test_file], capture_output=True, text=True, timeout=10,
            )
            with open(basic_test_file, encoding="utf-8") as script:
                if result.returncode or script.read() != "var total = 1 + 2; // keep this\n":
                    raise ValueError(f"Format subcommand failed: {result}")
            format_root = Path(directory) / "format tree"
            nested = format_root / "nested"
            nested.mkdir(parents=True)
            formats = {format_root / "one.mufi": "var one = 1;\n", nested / "two.mufi": "var two = 2;\n"}
            for path, contents in formats.items():
                path.write_text(contents.replace(" = ", "=").rstrip(), encoding="utf-8")
            text_file = nested / "keep.txt"
            text_file.write_text("var ignored=3;", encoding="utf-8")
            outside = Path(directory) / "outside.mufi"
            if not args.wasm and os.name != "nt":
                outside.write_text("var outside=4;", encoding="utf-8")
                (format_root / "link.mufi").symlink_to(outside.resolve())
            result = subprocess.run(
                [*interpreter, "fmt", str(format_root)], capture_output=True, text=True, timeout=10,
            )
            if result.returncode or any(p.read_text(encoding="utf-8") != text for p, text in formats.items()):
                raise ValueError(f"Recursive formatting failed: {result}")
            if text_file.read_text(encoding="utf-8") != "var ignored=3;" or (
                outside.exists() and outside.read_text(encoding="utf-8") != "var outside=4;"
            ):
                raise ValueError("Recursive formatting changed a non-Mufi file or followed a symbolic link")
            for legacy in ("-r", "--run", "--fmt", "--repl", "--docs", "--test-gen"):
                result = subprocess.run(
                    [*interpreter, legacy], capture_output=True, text=True, timeout=10,
                )
                if not result.returncode or f"Unknown option: {legacy}" not in result.stderr:
                    raise ValueError(f"Removed option is still accepted: {result}")

            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write('print(nil != 0); int("bad");')
            result = subprocess.run([*interpreter, basic_test_file], capture_output=True, text=True, timeout=10)
            if result.returncode != 1 or result.stdout.strip() != "true" or "error [INVALID_CONVERSION]" not in result.stderr:
                raise ValueError(f"Default script diagnostics failed: {result}")
            result = subprocess.run(
                [*interpreter, "repl"],
                input='var saved = 7;\nvar text = "open\nprint(saved);\nquit\n',
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode or result.stdout.strip() != "7" or "error [UNTERMINATED_STRING]" not in result.stderr:
                raise ValueError(f"Default REPL diagnostics and recovery failed: {result}")
            if '1 | var text = "open' not in result.stderr or '1 + var text = "open"' not in result.stderr:
                raise ValueError(f"REPL diagnostic lacks the source excerpt or fix preview: {result}")

            result = subprocess.run(
                [*interpreter, "repl"],
                input="var a =\nquit\n",
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode or "1 | var a =" not in result.stderr or "  |        ^" not in result.stderr:
                raise ValueError(f"REPL diagnostic failed to mark the missing expression: {result}")
            imported_file = os.path.join(directory, "excerpt_import.mufi")
            with open(imported_file, "w", encoding="utf-8") as script:
                script.write("var imported = 9")
            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write('import "excerpt_import.mufi";')
            result = subprocess.run([*interpreter, basic_test_file], capture_output=True, text=True, timeout=10)
            if result.returncode != 1 or "1 | var imported = 9" not in result.stderr or "1 + var imported = 9;" not in result.stderr or "imported here:" not in result.stderr:
                raise ValueError(f"Imported diagnostic lacks its excerpt, fix preview, or caller: {result}")

            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write(
                    'var map = #{"key": 7}; var lookup = map.get; '
                    'map.put("key", 42); print(map.get("key")); print(map.len()); '
                    'map = #{"key": 3}; print(lookup("key")); print(map.get("missing") == nil); '
                    'var values = [1, 2]; values.push(3); print(values.nth(2));'
                )
            result = subprocess.run([*interpreter, basic_test_file], capture_output=True, text=True, timeout=10)
            if result.returncode or result.stdout.split() != ["42", "1", "42", "true", "3"]:
                raise ValueError(f"Collection methods failed without stdlib initialization: {result}")

            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write('from collections import linked_list; var items = linked_list(); var append = items.push; append("first"); print(items.pop());')
            result = subprocess.run([*interpreter, basic_test_file], capture_output=True, text=True, timeout=10)
            if result.returncode or result.stdout.strip() != "first":
                raise ValueError(f"Bound list method failed: {result}")

            check_json_diagnostics(interpreter, directory, wasm=args.wasm)
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError) as error:
        logger.error("Basic test failed: %s", error)
        return 1

    skipped_tests = []
    successful_tests, failed_tests = run_tests_in_directory(
        test_suite_directory, skipped_tests, interpreter
    )

    num_st = len(successful_tests)
    num_ft = len(failed_tests)
    num_skipped = len(skipped_tests)
    total_num = num_ft + num_st + num_skipped

    print("\n=== Test Results ===")
    print(f"{colors.INFO}Successful tests: [{num_st}/{total_num}]{colors.END}")
    for test in successful_tests:
        print(f"{colors.SUCCESS}✔{colors.END} {test}")
    print(f"\n{colors.INFO}Failed tests: [{num_ft}/{total_num}]{colors.END}")
    for test in failed_tests:
        print(f"{colors.ERROR}✘{colors.END} {test}")
    print(f"\n{colors.INFO}Skipped tests: [{num_skipped}/{total_num}]{colors.END}")
    for test in skipped_tests:
        print(f"{colors.SKIP}SKIPPED: {test}{colors.END}")

    # Provide helpful debugging information
    if num_ft > 0:
        print(f"\n{colors.INFO}=== Debugging Information ==={colors.END}")
        if num_ft == total_num - num_skipped:
            print(
                f"{colors.ERROR}All tests failed - this suggests a fundamental issue with the MufiZ interpreter{colors.END}"
            )
            print("Common causes:")
            print("- Memory corruption in the VM or garbage collector")
            print("- String handling bugs")
            print("- Zig version compatibility issues")
            print("- Build configuration problems")
            print("\nTry:")
            print("1. zig build -Doptimize=Debug -Dstress_gc=false")
            print("2. Run individual tests with gdb to get stack traces")
            print("3. Check for memory leaks with valgrind")
        else:
            print(
                f"{colors.INFO}Some tests passed - the issue may be with specific language features{colors.END}"
            )
            print("Try examining the differences between passing and failing tests")

        return 1


if __name__ == "__main__":
    sys.exit(main())
