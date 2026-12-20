"""Check the native compiler version and print the version to package."""

import re
import subprocess
from pathlib import Path


def main():
    manifest = Path("build.zig.zon").read_text(encoding="utf-8")
    match = re.search(r'^\s*\.version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"\s*,', manifest, re.MULTILINE)
    if match is None:
        raise SystemExit("Expected a release version in build.zig.zon")

    expected = match[1]
    result = subprocess.run(
        ["zig-out/bin/mufiz", "--version"],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=True,
    )
    reported = re.match(r"^MufiZ v(\S+)", result.stdout.strip())
    if reported is None or reported[1] != expected:
        raise SystemExit(f"Expected MufiZ v{expected}, got {result.stdout.strip()!r}")

    print(expected)


if __name__ == "__main__":
    main()
