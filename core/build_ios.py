"""Build the Rust core for the iPhone app: ios/DiaryKit/DiabetesCore.xcframework (device, simulator and the Mac,
where the package tests run). Not tracked; run it again after a change in core/.

    python3 core/build_ios.py

Needs Xcode and a Rust toolchain (rustup.rs) with the targets below.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

CORE = Path(__file__).resolve().parent
HEADERS = CORE / "diabetes-core-ffi" / "include"
TARGET = CORE.parent / "ios" / "DiaryKit" / "DiabetesCore.xcframework"
TRIPLES = ("aarch64-apple-ios", "aarch64-apple-ios-sim", "aarch64-apple-darwin")
# The app's and the package's minimum versions (ios/project.yml, Package.swift).
MINIMUM = {"IPHONEOS_DEPLOYMENT_TARGET": "26.0", "MACOSX_DEPLOYMENT_TARGET": "26.0"}


def main() -> None:
    env = {"DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer", **os.environ, **MINIMUM}
    subprocess.run(["rustup", "target", "add", *TRIPLES], cwd=CORE, check=True)
    targets = [part for triple in TRIPLES for part in ("--target", triple)]
    subprocess.run(
        ["cargo", "build", "--release", "--locked", "-p", "diabetes-core-ffi", *targets], cwd=CORE, env=env, check=True
    )
    libraries = [
        part
        for triple in TRIPLES
        for part in (
            "-library",
            str(CORE / "target" / triple / "release" / "libdiabetes_core_ffi.a"),
            "-headers",
            str(HEADERS),
        )
    ]
    shutil.rmtree(TARGET, ignore_errors=True)
    subprocess.run(["xcodebuild", "-create-xcframework", *libraries, "-output", str(TARGET)], env=env, check=True)
    print(f"{TARGET.relative_to(CORE.parent)} built")


if __name__ == "__main__":
    main()
