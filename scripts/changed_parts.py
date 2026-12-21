"""Which parts a CI run must check: prints server=… and ios=… (true or false) for $GITHUB_OUTPUT.

    python3 scripts/changed_parts.py <base commit>

Compares HEAD with the base. On main that is the last commit whose run succeeded, so a change whose run failed or
was cancelled by the next push is still checked and deployed. Without a usable base everything runs.
"""

from __future__ import annotations

import re
import subprocess
import sys

# Neither runs in the server nor in its tests.
NOT_SERVER = re.compile(r"^ios/|^docs/|^LICENSE$|\.md$|^core/build_ios\.py$")
# The app, its core, and the server whose answers its tests decode.
IOS = re.compile(r"^ios/(?!README)|^core/|^app/|^tests/e2e/server\.py$|^\.github/|^rust-toolchain\.toml$")


def parts(files: list[str]) -> dict[str, bool]:
    return {
        "server": any(not NOT_SERVER.search(file) for file in files),
        "ios": any(IOS.search(file) and not file.endswith(".md") for file in files),
    }


def changed_files(base: str) -> list[str] | None:
    """The files changed since the base, or None when it is no ancestor of HEAD."""
    if not base or subprocess.run(["git", "merge-base", "--is-ancestor", base, "HEAD"], check=False).returncode:
        return None
    # Without rename detection a file moved out of a part still counts for it.
    listed = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", base, "HEAD"], capture_output=True, text=True, check=True
    )
    return listed.stdout.splitlines()


if __name__ == "__main__":
    files = changed_files(sys.argv[1] if len(sys.argv) > 1 else "")
    found = {"server": True, "ios": True} if files is None else parts(files)
    for name, needed in found.items():
        print(f"{name}={str(needed).lower()}")
