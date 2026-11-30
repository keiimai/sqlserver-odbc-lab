# --- 接続の検査と診断の入口（対：tools/check.R、../README.md「使い方」）---
from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from odbc_checks import odbc_check, odbc_check_types, odbc_diagnose, odbc_readonly_check  # noqa: E402


# --- 指定された接続の検査や診断を実行する（../README.md「使い方」）---
def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="SQL Server への ODBC 接続の検査と診断")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true", help="接続して SELECT 1 を確かめる")
    action.add_argument("--diagnose", action="store_true", help="段階ごとに診断する")
    action.add_argument(
        "--readonly-check", action="store_true", help="対象表の読み取り専用権限を調べる"
    )
    action.add_argument("--types-check", action="store_true", help="自作データの型を確かめる")
    args = parser.parse_args(argv)
    try:
        if args.diagnose:
            odbc_diagnose(write=True)
        elif args.readonly_check:
            odbc_readonly_check(write=True)
        elif args.types_check:
            odbc_check_types(write=True)
        else:
            odbc_check(write=True)
    except Exception as exc:  # noqa: BLE001
        print(f"Error: {exc}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
