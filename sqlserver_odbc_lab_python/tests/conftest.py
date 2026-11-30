# --- ラボのテストに共通する準備（対：tests/testthat/helper-lab.R、README.md「テスト」）---
from __future__ import annotations

import csv
import sys
from collections.abc import Callable
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))


# --- BOM 付き UTF-8 の CSV を、列名で値を読める行のリストにする（README.md「テスト」）---
@pytest.fixture
def read_csv() -> Callable[[Path], list[dict[str, str]]]:
    # --- BOM 付きの CSV を列名で読める行にする（README.md「テスト」）---
    def read(path: Path) -> list[dict[str, str]]:
        with path.open(encoding="utf-8-sig", newline="") as source:
            return list(csv.DictReader(source))

    return read


# --- 検査 CSV と結果の一覧の一時の出力先を用意し、テストが終われば戻す（README.md「テスト」）---
@pytest.fixture
def checks_dir(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Path:
    directory = tmp_path / "checks"
    monkeypatch.setenv("LAB_CHECKS_DIR", str(directory))
    monkeypatch.setenv("LAB_RESULTS_FILE", str(tmp_path / "lab-results.csv"))
    return directory
