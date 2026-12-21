"""Every check CI runs, in parallel, with one line per check and the output of the failed ones only.

    uv run python scripts/check.py                 # everything
    uv run python scripts/check.py python web      # only these groups: python, rust, web, e2e

Builds what a check needs first (the Rust core for the server, the page), so it also works in a fresh clone.
CI calls the same groups (.github/workflows/tests.yml); a new check belongs here.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import time
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CARGO = ["--locked", "--manifest-path", "core/Cargo.toml"]
GROUPS = ("python", "rust", "web", "e2e")
TAIL = 60  # lines shown of a failed check


def rust_tests() -> list[str]:
    """With the coverage floor where cargo-llvm-cov is installed (CI), else the plain tests."""
    if shutil.which("cargo-llvm-cov"):
        return ["cargo", "llvm-cov", *CARGO, "-p", "diabetes-core", "--summary-only", "--fail-under-lines", "80"]
    return ["cargo", "test", "--quiet", *CARGO, "-p", "diabetes-core"]


def steps(groups: set[str]) -> tuple[list[tuple[str, list[str]]], list[tuple[str, list[str]]]]:
    """What is built first, and the checks that can then run side by side."""
    python = sys.executable
    build: list[tuple[str, list[str]]] = []
    checks: list[tuple[str, list[str]]] = []
    if groups & {"python", "e2e"}:
        build.append(("build the core", [python, "core/build.py"]))
    if groups & {"python", "web", "e2e"}:
        build.append(("build the page", ["pnpm", "build"]))
    if "python" in groups:
        checks += [
            ("ruff check", ["ruff", "check", "."]),
            ("ruff format", ["ruff", "format", "--check", "."]),
            ("ty", ["ty", "check"]),
        ]
        # The slowest first, so the last ones to finish are short.
        for file in sorted((ROOT / "tests").glob("test_*.py"), key=lambda path: -path.stat().st_size):
            checks.append(
                (f"tests/{file.name}", [python, "-m", "unittest", "discover", "-s", "tests", "-p", file.name])
            )
    if "rust" in groups:
        checks += [
            ("cargo fmt", ["cargo", "fmt", "--manifest-path", "core/Cargo.toml", "--all", "--check"]),
            ("clippy", ["cargo", "clippy", *CARGO, "--workspace", "--all-targets", "--", "-D", "warnings"]),
            ("rust tests", rust_tests()),
        ]
    if "web" in groups:
        checks += [
            ("pnpm check", ["pnpm", "check"]),
            ("web types from the core", [python, "core/typegen.py", "--check"]),
            ("vitest", ["pnpm", "test"]),
        ]
    return build, checks


def run(name: str, command: list[str]) -> bool:
    started = time.monotonic()
    done = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    failed = done.returncode != 0
    text = f"{'FAILED' if failed else 'ok':6} {time.monotonic() - started:5.1f} s  {name}"
    if failed:
        text += "\n    " + "\n    ".join(done.stdout.strip().splitlines()[-TAIL:])
        text += f"\n    again: {' '.join(command)}"
    print(text, flush=True)
    return not failed


def side_by_side(commands: list[tuple[str, list[str]]]) -> bool:
    with ThreadPoolExecutor(max_workers=os.cpu_count() or 2) as pool:
        results: list[Future[bool]] = [pool.submit(run, name, command) for name, command in commands]
    return all(result.result() for result in results)


def main(arguments: list[str]) -> int:
    unknown = set(arguments) - set(GROUPS)
    if unknown:
        print(__doc__)
        return 2
    groups = set(arguments or GROUPS)
    build, checks = steps(groups)
    ok = side_by_side(build) and side_by_side(checks)
    # The click tests are timed against a real browser: alone, after the rest.
    if ok and "e2e" in groups:
        trace = "retain-on-failure" if os.environ.get("CI") else "off"
        ok = run("click tests", ["pnpm", "exec", "playwright", "test", "--trace", trace])
    print("All checks passed" if ok else "Failed, see above")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
