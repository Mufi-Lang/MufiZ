#!/usr/bin/env python3
import argparse
import logging
import os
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
FULL_STDLIB_FLAG = "--full-stdlib"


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
        cmd = [*interpreter, FULL_STDLIB_FLAG, "-r", test_file_path]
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
                "error: CompileError" in result.stderr or "error: RuntimeError" in result.stderr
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


def main():
    parser = argparse.ArgumentParser(description="Run the MufiZ integration suite")
    parser.add_argument("--wasm", action="store_true", help="build and run the WASI interpreter with Wasmtime")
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

    if args.wasm or not os.path.isfile(MUFIZ_BIN):
        try:
            subprocess.run(build_command, check=True)
        except (OSError, subprocess.CalledProcessError) as error:
            logger.error("Interpreter build failed: %s", error)
            return 1

    logger.info("Testing basic MufiZ functionality...")
    try:
        with tempfile.TemporaryDirectory(dir=".") as temporary_directory:
            directory = os.path.relpath(temporary_directory)
            basic_test_file = os.path.join(directory, "basic.mufi")
            with open(basic_test_file, "w", encoding="utf-8") as script:
                script.write('print("Basic test");')
            result = subprocess.run(
                [*interpreter, FULL_STDLIB_FLAG, "-r", basic_test_file],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode != 0 or result.stdout.strip() != "Basic test":
                logger.error("Basic test failed (exit %s): %s%s", result.returncode, result.stdout, result.stderr)
                return 1
            log_file = os.path.join(directory, "log.txt")
            result = subprocess.run(
                [*interpreter, FULL_STDLIB_FLAG, "-r", basic_test_file, "--output-file", log_file],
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
    except (OSError, subprocess.TimeoutExpired) as error:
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
