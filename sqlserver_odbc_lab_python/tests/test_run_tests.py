# --- 単体テストの実行と結果の分類のテスト（対：tests/testthat/test-run-tests.R、README.md「テスト」）---
from __future__ import annotations

import csv
import importlib.util
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

#: リポジトリのルート（このファイルは <root>/tests/ にある）。
ROOT = Path(__file__).resolve().parents[1]


# --- テストを走らせて結果を書く入口を読む（README.md「テスト」）---
@pytest.fixture
def run_tests():
    spec = importlib.util.spec_from_file_location("run_tests", ROOT / "tools/run_tests.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.lab_run_tests


# --- 一時フォルダに、通る・飛ばす・通らない・止まるテストを置く（ファイル名はフォルダごとに変え、読み込みが重ならないようにする）（README.md「テスト」）---
def write_tests(directory: Path, *, fail: bool = False) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    lines = [
        "import pytest",
        "def test_pass():",
        "    assert True",
        "def test_skip():",
        "    pytest.skip('\\u3000理由\\u3000')",
    ]
    if fail:
        lines += [
            "def test_fail():",
            "    assert 1 == 2",
            "@pytest.fixture",
            "def broken():",
            "    raise RuntimeError('こわれた\\n2 行目')",
            "def test_error(broken):",
            "    pass",
            "def test_body_error():",
            "    raise RuntimeError('本体が停止\\n2 行目')",
            "def test_explicit_failure():",
            "    pytest.fail('期待と違う')",
        ]
    (directory / f"test_{directory.name}.py").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return directory


# --- テストごとの結果を CSV に書き、結果の一覧に 1 行足し、通らなければ 0 以外を返す（README.md「テスト」）---
def test_results_are_written_per_test(
    read_csv,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
    run_tests,
) -> None:
    out = tmp_path / "out"
    monkeypatch.setenv("LAB_TESTS_DIR", str(out))
    monkeypatch.setenv("LAB_RESULTS_FILE", str(out / "lab-results.csv"))
    assert run_tests(write_tests(tmp_path / "ok")) == 0
    (written,) = out.glob("*_tests.csv")
    rows = read_csv(written)
    assert list(rows[0]) == ["file", "test", "result", "detail"]
    assert [(row["test"], row["result"]) for row in rows] == [
        ("test_pass", "PASS"),
        ("test_skip", "SKIP"),
    ]
    assert [row["detail"] for row in rows] == ["", "理由"]
    failed_out = out / "failed"
    monkeypatch.setenv("LAB_TESTS_DIR", str(failed_out))
    capsys.readouterr()
    assert run_tests(write_tests(tmp_path / "bad", fail=True)) == 1
    stderr = capsys.readouterr().err
    (latest,) = failed_out.glob("*_tests.csv")
    assert f"Error: 通らなかったテストがあります（{latest}）。" in stderr.splitlines()
    bad = read_csv(latest)
    assert [row["result"] for row in bad] == ["PASS", "SKIP", "FAIL", "ERROR", "ERROR", "FAIL"]
    assert bad[2]["detail"] != ""
    assert bad[3]["detail"].endswith("こわれた")
    assert bad[4]["test"] == "test_body_error" and bad[4]["detail"].endswith("本体が停止")
    assert bad[5]["detail"].endswith("期待と違う")
    results = read_csv(out / "lab-results.csv")
    assert [row["kind"] for row in results] == ["tests", "tests"]
    assert [row["result"] for row in results] == ["PASS", "FAIL"]
    assert results[1]["failed"] == (
        "test_bad.py: test_fail・test_bad.py: test_error・test_bad.py: test_body_error"
        "・test_bad.py: test_explicit_failure"
    )


# --- 読めないテストと対象なしは ERROR とし、一緒に置いた正常なテストの結果も残す（README.md「テスト」）---
@pytest.mark.parametrize(
    "case", ["syntax", "unreadable", "missing_import", "helper", "empty", "mixed"]
)
def test_collection_errors_and_empty_directory(
    read_csv, case: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, run_tests
) -> None:
    directory = tmp_path / "tests"
    directory.mkdir()
    out = tmp_path / "out"
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("LAB_TESTS_DIR", "./out/")
    monkeypatch.setenv("LAB_RESULTS_FILE", str(out / "lab-results.csv"))
    broken = directory / f"test_{case}.py"
    if case in ("syntax", "mixed"):
        broken.write_text("def test_broken(:\n", encoding="utf-8")
    elif case == "missing_import":
        broken.write_text("import missing_lab_test_module\n", encoding="utf-8")
    elif case == "helper":
        broken.write_text("def test_pass(): pass\n", encoding="utf-8")
        broken = directory / "conftest.py"
        broken.write_text(
            'with open("counter", "a") as counter:\n    print("loaded", file=counter)\n'
            'raise RuntimeError("準備失敗")\n',
            encoding="utf-8",
        )
    elif case == "unreadable":
        broken.write_text("def test_unreadable(): pass\n", encoding="utf-8")
        read_bytes = Path.read_bytes

        # --- 指定したテストファイルの読み取りを拒む（README.md「テスト」）---
        def deny_read(path: Path) -> bytes:
            if path == broken:
                raise PermissionError(broken.name)
            return read_bytes(path)

        monkeypatch.setattr(Path, "read_bytes", deny_read)
    if case == "mixed":
        for file in ("test_a.py", "test_z.py"):
            (directory / file).write_text("def test_good(): pass\n", encoding="utf-8")
    if case == "unreadable":
        assert run_tests(directory) != 0
    else:
        for folder, file in (("tools", "run_tests.py"), ("src", "odbc_output.py")):
            (tmp_path / folder).mkdir()
            shutil.copyfile(ROOT / folder / file, tmp_path / folder / file)
        completed = subprocess.run(
            [sys.executable, "tools/run_tests.py"], cwd=tmp_path, capture_output=True, check=False
        )
        assert completed.returncode == 1, completed.stderr.decode()
    (written,) = out.glob("*_tests.csv")
    if case == "helper":
        assert (tmp_path / "counter").read_text().splitlines() == ["loaded"]
        assert (
            f"Error: 通らなかったテストがあります（out/{written.name}）。"
            in completed.stderr.decode()
        )
    with written.open(encoding="utf-8-sig", newline="") as source:
        header, *rows = csv.reader(source)
    assert header == ["file", "test", "result", "detail"]
    expected = (
        ["", "対象なし", "ERROR", "テストがありません。"]
        if case == "empty"
        else [broken.name, "読み込み", "ERROR", "テストファイルを読み込めませんでした。"]
    )
    assert rows == [expected] + (
        [[name, "test_good", "PASS", ""] for name in ("test_a.py", "test_z.py")]
        if case == "mixed"
        else []
    )
    (result,) = read_csv(out / "lab-results.csv")
    assert result["kind"] == "tests" and result["result"] == "FAIL"
    assert result["file"] == f"out/{written.name}"
    assert result["failed"] == ("対象なし" if case == "empty" else f"{broken.name}: 読み込み")
