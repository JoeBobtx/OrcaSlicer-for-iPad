#!/usr/bin/env python3
"""The status of one core test run (Scripts/run-core-tests.sh): prints a RESULT line and exits
0 when every test passed, 1 when any failed (or none ran), 3 when the results file is missing or unreadable.

    core-results-status.py build/core-tests/core-results.json
"""
import json, sys

try:
    with open(sys.argv[1]) as f:
        results = json.load(f)
except (OSError, ValueError, IndexError) as e:
    print(f"RESULT: no results ({e.__class__.__name__}): the test app crashed or timed out")
    sys.exit(3)
tests = results.get("tests", [])
failed = [t.get("name", "?") for t in tests if not t.get("pass")]
passed, total = results.get("passed"), results.get("total")
print(f"RESULT: {passed}/{total} passed" + (f"; failed: {', '.join(failed)}" if failed else ""))
sys.exit(1 if failed or not tests or passed != total else 0)
