#!/usr/bin/env python3
"""Fail when the Designer takes clearly more processor time to draw a frame than at the commit BASE.

    designer_frame_times.py BASE

Both sides run the working tree's tests/designer, built against each commit's sources, in turns. A software Vulkan
driver makes the time include the drawing. Needs a Wayland display; BAZEL names the Bazel program to use.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BAZEL = os.environ.get("BAZEL", "bazel")
PACKAGE = "tests/designer"
TEST = "designer_window_test"


def git(*arguments):
    subprocess.run(["git", *arguments], cwd=ROOT, check=True)


def build(tree, options):
    options = ["--config=release", *options]
    if tree != ROOT:
        shutil.rmtree(tree / PACKAGE, ignore_errors=True)
        shutil.copytree(ROOT / PACKAGE, tree / PACKAGE)
        options.append("--symlink_prefix=/")  # No bazel-* links into Bazel's shared files.
    subprocess.run([BAZEL, "build", *options, f"//{PACKAGE}:{TEST}"], cwd=tree, check=True)
    directory = subprocess.run([BAZEL, "info", *options, "bazel-bin"], cwd=tree, check=True, text=True,
                               stdout=subprocess.PIPE).stdout.strip()
    return Path(directory) / PACKAGE / TEST


def times(program):
    runfiles = Path(f"{program}.runfiles")
    with tempfile.TemporaryDirectory() as scratch:
        result = subprocess.run([str(program)], cwd=runfiles / "_main", text=True, stdout=subprocess.PIPE,
                                env={**os.environ, "BLUELAVA_FRAME_TIMES": "1", "RUNFILES_DIR": str(runfiles),
                                     "TEST_SRCDIR": str(runfiles), "TEST_TMPDIR": scratch})
    found = {name: float(value) for name, value in re.findall(r"^designer (\w+)_ms=([\d.]+)", result.stdout, re.M)}
    if result.returncode != 0 or not found:
        raise SystemExit(f"{program} failed with status {result.returncode}:\n{result.stdout}")
    return found


def measure(programs, rounds, best):
    """Lower each side's best times over some alternating runs."""
    for index in range(rounds):
        for side in (0, 1) if index % 2 == 0 else (1, 0):
            for name, value in times(programs[side]).items():
                best[side][name] = min(value, best[side].get(name, value))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("base")
    parser.add_argument("--limit", type=float, default=1.3)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--bazel-option", action="append", default=[])
    arguments = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="bluelava-designer-") as scratch:
        tree = Path(scratch) / "tree"
        git("worktree", "add", "--detach", str(tree), arguments.base)
        try:
            programs = [build(tree, arguments.bazel_option), build(ROOT, arguments.bazel_option)]
            best = ({}, {})
            measure(programs, arguments.rounds, best)
            if any(best[1][name] > arguments.limit * value for name, value in best[0].items()):
                # Machine noise only ever adds time, so more runs clear a false alarm but not a real slowdown.
                measure(programs, 2 * arguments.rounds, best)
        finally:
            subprocess.run([BAZEL, "shutdown"], cwd=tree, check=False)
            git("worktree", "remove", "--force", str(tree))
    slower = [name for name, value in best[0].items() if best[1][name] > arguments.limit * value]
    lines = ["| Frame | Base | This change | Ratio |", "| --- | ---: | ---: | ---: |"]
    for name, value in best[0].items():
        note = " **slower**" if name in slower else ""
        lines.append(f"| {name} | {value:.2f} ms | {best[1][name]:.2f} ms | {best[1][name] / value:.2f}{note} |")
    print("\n".join(lines))
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write("## Designer processor time per frame\n\n" + "\n".join(lines) + "\n")
    if slower:
        raise SystemExit(f"{', '.join(slower)} took more than {arguments.limit} times the base's time")


if __name__ == "__main__":
    main()
