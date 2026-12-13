#!/usr/bin/env python3
"""Decide whether an `xcrun altool --upload-app` attempt delivered a build.

The upload step used to treat any altool line matching ``ERROR:`` as failure.
Run 49163855874 printed App Store Connect HTTP 500 lines and then
``UPLOAD SUCCEEDED``. The workflow retried, and the retries were
``Redundant Binary Upload`` for build 346, so the Watch build catalog was
never attached.

This predicate is the only copy of that decision. ``testflight.yml`` calls
``check``. ``self-test`` locks the cases above.
"""

from __future__ import annotations

import argparse
import re
import sys

# altool prints these when it did not deliver, including when it exits 0.
_ERROR_MARKERS = re.compile(
    r"ERROR:|Failed to determine the Apple ID|product-errors",
    re.IGNORECASE,
)
_REDUNDANT = re.compile(r"redundant binary upload", re.IGNORECASE)
_BUILD_NUMBER = re.compile(r"build number\D{0,16}(\d+)", re.IGNORECASE)


def redundant_same_build(output: str, build_number: str) -> bool:
    """True when altool says this exact build number is already uploaded."""
    if not _REDUNDANT.search(output):
        return False
    numbers = _BUILD_NUMBER.findall(output)
    return build_number in numbers


def delivered(output: str, exit_code: int, build_number: str) -> bool:
    """True when this attempt's IPA is the build App Store Connect has.

    ``UPLOAD SUCCEEDED`` wins over earlier ``ERROR:`` lines. A redundant
    upload of ``build_number`` on a retry is the same success. A quiet
    exit 0 with no error marker stays success. Anything else is not.
    """
    if "UPLOAD SUCCEEDED" in output:
        return True
    if redundant_same_build(output, build_number):
        return True
    if exit_code != 0:
        return False
    if _ERROR_MARKERS.search(output):
        return False
    return True


def self_test() -> int:
    build = "346"
    succeeded_after_500 = "\n".join(
        [
            "ERROR: Server returned HTTP status 500",
            "ERROR: The request could not be completed",
            "UPLOAD SUCCEEDED with no errors",
        ]
    )
    redundant = (
        "ERROR: [altool] Redundant Binary Upload. You've already uploaded a "
        "build with build number '346' for version number '1.2.3'."
    )
    redundant_other = (
        "ERROR: Redundant Binary Upload. You've already uploaded a build "
        "with build number '347' for version number '1.2.3'."
    )
    apple_id = "ERROR: Failed to determine the Apple ID from Bundle ID."
    cases = [
        ("succeeded after HTTP 500", succeeded_after_500, 0, True),
        ("succeeded after HTTP 500, nonzero exit", succeeded_after_500, 1, True),
        ("redundant same build", redundant, 1, True),
        ("redundant other build", redundant_other, 1, False),
        ("apple id lookup, exit 0", apple_id, 0, False),
        ("generic error", "ERROR: something else broke", 1, False),
        ("quiet exit 0", "No errors uploading archive", 0, True),
        ("product-errors, exit 0", "product-errors: validation failed", 0, False),
    ]
    failed = 0
    for name, output, code, expect in cases:
        got = delivered(output, code, build)
        if got != expect:
            print(f"FAIL {name}: got {got}, expected {expect}", file=sys.stderr)
            failed += 1
    if failed:
        print(f"{failed} altool delivery check(s) failed", file=sys.stderr)
        return 1
    print(f"{len(cases)} altool delivery checks passed")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) >= 2 and argv[1] == "self-test":
        return self_test()

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["check"])
    parser.add_argument("--build", required=True)
    parser.add_argument("--exit-code", required=True, type=int)
    parser.add_argument("--log", required=True)
    args = parser.parse_args(argv[1:])
    output = open(args.log, encoding="utf-8", errors="replace").read()
    if delivered(output, args.exit_code, args.build):
        print("altool delivery accepted")
        return 0
    print("altool delivery not accepted", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
