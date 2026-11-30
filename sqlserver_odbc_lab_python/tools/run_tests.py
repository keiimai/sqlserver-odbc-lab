# --- 単体テストを実行し、結果を CSV に記録する（対：tools/run-tests.R、README.md「テスト」）---
from __future__ import annotations

import os
import sys
from collections.abc import Generator
from pathlib import Path
from typing import Any

import pytest
from _pytest.config import ConftestImportFailure

#: リポジトリのルート（このファイルは <root>/tools/ にある）。
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from odbc_output import contract_write_csv, odbc_append_result, odbc_now  # noqa: E402

#: テストの結果の表の列（R の tools/run-tests.R と同じ）。
TEST_COLUMNS = ["file", "test", "result", "detail"]


# --- テストの補足を最初の1行・200文字までに整える（README.md「テスト」）---
def lab_test_detail(message: str) -> str:
    lines = message.removeprefix("Skipped: ").split("\n")
    return lines[0].strip()[:200]


# --- 読み込みの失敗を含めてテスト結果を集める（README.md「テスト」）---
class ResultCollector:
    # --- テストの名前ごとの行を持つ（README.md「テスト」）---
    def __init__(self) -> None:
        self.rows: dict[str, list[str]] = {}

    # --- 読み込めなかったファイルを結果の1行にする（README.md「テスト」）---
    def record_load_error(self, path: str) -> None:
        self.rows[path] = [
            Path(path).name,
            "読み込み",
            "ERROR",
            "テストファイルを読み込めませんでした。",
        ]

    # --- 読み込めない準備ファイルのパスを取り出す（README.md「テスト」）---
    @pytest.hookimpl(wrapper=True)
    def pytest_load_initial_conftests(self) -> Generator[None, Any, Any]:
        try:
            return (yield)
        except ConftestImportFailure as error:
            self.record_load_error(str(error.path))
            raise

    # --- ファイルを読み込めなかったときも、そのファイルの結果を1行残す（README.md「テスト」）---
    def pytest_collectreport(self, report: Any) -> None:
        if report.failed:
            self.record_load_error(report.nodeid)

    # --- pytest が持つ実際の例外型で、本体のエラーと期待値の不一致を区別する（README.md「テスト」）---
    @pytest.hookimpl(wrapper=True)
    def pytest_runtest_makereport(self, call: pytest.CallInfo[Any]) -> Generator[None, Any, Any]:
        report = yield
        if call.when == "call" and call.excinfo is not None:
            report.lab_call_error = not isinstance(
                call.excinfo.value, (AssertionError, pytest.fail.Exception)
            )
        return report

    # --- テストの各段の結果を集め、後片付けのエラーを優先する（README.md「テスト」）---
    def pytest_runtest_logreport(self, report: Any) -> None:
        if report.when == "setup" and report.outcome != "passed":
            result = "SKIP" if report.skipped else "ERROR"
        elif report.when == "call":
            result = {"passed": "PASS", "failed": "FAIL", "skipped": "SKIP"}[report.outcome]
            if report.failed and getattr(report, "lab_call_error", False):
                result = "ERROR"
        elif report.when == "teardown" and report.failed:
            result = "ERROR"
        else:
            return
        if report.skipped and isinstance(report.longrepr, tuple):
            detail = lab_test_detail(str(report.longrepr[2]))
        elif report.failed:
            crash = getattr(report.longrepr, "reprcrash", None)
            message = getattr(crash, "message", None)
            if message is None:
                message = (report.longreprtext.strip().splitlines() or [""])[-1]
            detail = lab_test_detail(message)
        else:
            detail = ""
        file, _, name = report.nodeid.partition("::")
        self.rows[report.nodeid] = [Path(file).name, name, result, detail]


# --- テストを実行し、成否を CSV と終了値に残す（README.md「テスト」）---
def lab_run_tests(directory: Path = ROOT / "tests", run_id: str = "") -> int:
    collector = ResultCollector()
    code = pytest.main(
        ["-q", "-p", "no:cacheprovider", "--continue-on-collection-errors", str(directory)],
        plugins=[collector],
    )
    rows = list(collector.rows.values())
    if not rows:
        rows.append(["", "対象なし", "ERROR", "テストがありません。"])
    if run_id:
        out = Path("outputs") / "tables" / run_id
        filename = "tests.csv"
    else:
        out = Path(os.environ.get("LAB_TESTS_DIR", Path("outputs") / "tables" / "tests"))
        filename = f"{odbc_now('%Y%m%d_%H%M%S')}_tests.csv"
    out.mkdir(parents=True, exist_ok=True)
    path = contract_write_csv(out / filename, TEST_COLUMNS, rows)
    statuses = ["FAIL" if row[2] == "ERROR" else row[2] for row in rows]
    names = [f"{file}: {test}" if file else test for file, test, _, _ in rows]
    odbc_append_result("tests", statuses, names, path, run_id)
    counts = {
        name: sum(row[2] == name for row in rows) for name in ("PASS", "FAIL", "ERROR", "SKIP")
    }
    summary = "・".join(f"{name} {count}" for name, count in counts.items())
    print(f"[test] 結果: {path}（{summary}）", file=sys.stderr, flush=True)
    if counts["FAIL"] or counts["ERROR"]:
        print(f"Error: 通らなかったテストがあります（{path}）。", file=sys.stderr, flush=True)
        return 1
    return int(code)


if __name__ == "__main__":
    raise SystemExit(lab_run_tests(run_id=os.environ.pop("LAB_RUN_ID", "")))
