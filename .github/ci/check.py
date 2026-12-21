#!/usr/bin/env python3
"""CI's Linux checks, run the same way by hand: .github/ci/check.py [--secrets].

The app is Swift for iOS and its packages import CryptoKit and Security, so their tests run on macOS (ci.yml's swift
job, or tools/test.sh on a Mac). What Linux can check:

- The scripts: bash -n and shellcheck on build.sh and tools/*.sh, with no baseline (.shellcheckrc says the one rule
  left out and why): they are clean and stay so.
- The Python tools: each tools/*.py parses (ast, nothing written beside it, nothing imported or run).
- The data files: every tracked .json parses, and every .plist, .entitlements and .xcprivacy is a property list.
- --secrets: gitleaks over every commit of the history (CI checks out all of it), with .gitleaks.toml.

Exits 1 when any check fails; each failure's output is printed.
"""
import argparse
import ast
import os
import json
import plistlib
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def run(cmd):
    """(ok, output) of cmd run in the repo."""
    try:
        r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=600)
    except FileNotFoundError:
        return False, f"{cmd[0]}: not found"
    except subprocess.TimeoutExpired:
        return False, "timed out"
    return r.returncode == 0, r.stdout + r.stderr


def tracked(*patterns):
    """The tracked files matching git pathspecs, so a build/ or a .env in the checkout is never read."""
    ok, out = run(["git", "ls-files", "-z", "--", *patterns])
    if not ok:
        sys.exit(f"git ls-files failed: {out}")
    return sorted(f for f in out.split("\0") if f)


def report(what, name, ok, out=""):
    print(f"{what}: {name}: {'ok' if ok else 'FAILED'}")
    if not ok and out:
        print(out)
    return 0 if ok else 1


def scripts():
    failed = 0
    for s in tracked("*.sh"):
        for cmd in (["bash", "-n", s], ["shellcheck", s]):
            ok, out = run(cmd)
            failed += report(cmd[0], s, ok, out)
    return failed


def python_tools():
    failed = 0
    for f in tracked("tools/*.py", ".github/ci/*.py"):
        try:
            with open(os.path.join(ROOT, f), encoding="utf-8") as fh:
                ast.parse(fh.read(), f)
            failed += report("python", f, True)
        except (SyntaxError, UnicodeDecodeError) as e:
            failed += report("python", f, False, str(e))
    return failed


def data_files():
    failed = 0
    for f in tracked("*.json", "*.resolved"):
        try:
            with open(os.path.join(ROOT, f), encoding="utf-8") as fh:
                json.load(fh)
        except (ValueError, UnicodeDecodeError) as e:
            failed += report("json", f, False, str(e))
    for f in tracked("*.plist", "*.entitlements", "*.xcprivacy"):
        try:
            with open(os.path.join(ROOT, f), "rb") as fh:
                plistlib.load(fh)
        except Exception as e:  # plistlib raises several kinds (InvalidFileException, ExpatError, ValueError)
            failed += report("plist", f, False, f"{type(e).__name__}: {e}")
    print(f"data files: {'ok' if not failed else f'{failed} FAILED'}")
    return failed


def secrets():
    ok, out = run(["gitleaks", "git", "--no-banner", "--redact", "--exit-code", "1", "."])
    return report("gitleaks", "the whole history", ok, out)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--secrets", action="store_true", help="scan the whole history with gitleaks too")
    a = p.parse_args()
    failed = scripts() + python_tools() + data_files()
    if a.secrets:
        failed += secrets()
    print("all checks passed" if not failed else f"{failed} check(s) failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
