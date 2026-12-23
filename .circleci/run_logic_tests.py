#!/usr/bin/env python3
"""Run plain-assert Python logic tests and emit JUnit XML.

Used by CircleCI Smarter Testing (.circleci/test-suites.yml): each test
atom is a *_test.py script that passes by exiting 0. This wrapper runs
the selected atoms, writes one JUnit testcase per atom (with a `file`
attribute matching the atom), and exits non-zero if any atom fails.
"""
import argparse
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--junit", required=True, help="path for JUnit XML output")
    parser.add_argument("atoms", nargs="+", help="test atom file paths to run")
    args = parser.parse_args()

    suite = ET.Element("testsuite", {"name": "ci tests", "tests": str(len(args.atoms))})
    failures = 0
    total_time = 0.0

    for atom in args.atoms:
        start = time.monotonic()
        proc = subprocess.run(
            [sys.executable, atom],
            capture_output=True,
            text=True,
        )
        elapsed = time.monotonic() - start
        total_time += elapsed
        output = (proc.stdout or "") + (proc.stderr or "")
        print(f"== {atom} (exit {proc.returncode}, {elapsed:.2f}s)")
        if output.strip():
            print(output.rstrip())

        case = ET.SubElement(
            suite,
            "testcase",
            {
                "classname": atom,
                "name": atom,
                "file": atom,
                "time": f"{elapsed:.3f}",
            },
        )
        if proc.returncode != 0:
            failures += 1
            failure = ET.SubElement(
                case,
                "failure",
                {"message": f"{atom} exited {proc.returncode}"},
            )
            failure.text = output

    suite.set("failures", str(failures))
    suite.set("errors", "0")
    suite.set("time", f"{total_time:.3f}")

    junit_path = Path(args.junit)
    junit_path.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(suite).write(junit_path, encoding="utf-8", xml_declaration=True)

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
