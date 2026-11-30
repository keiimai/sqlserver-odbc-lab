# --- 通しの確認とノートブックの記録のテスト（対：tests/testthat/test-odbc-verify.R、README.md「テスト」）---
from __future__ import annotations

import ast
import hashlib
import importlib.util
import json
import re
import shutil
import sys
from decimal import Decimal
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import Mock

import pytest
import yaml

#: リポジトリのルート（このファイルは <root>/tests/ にある）。
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

import odbc_output  # noqa: E402
import odbc_stages  # noqa: E402
import odbc_verify  # noqa: E402
from fixture import fixture_expected  # noqa: E402

#: 通しの確認に使う Quarto 文書。
FLOW_DOCUMENT = ROOT / "notebooks/odbc-flow.qmd"

#: 通しの確認の入口（tools/verify.py）。中で読む odbc_verify は上と同じものなので、差し替えが効く。
_spec = importlib.util.spec_from_file_location("verify_entry", ROOT / "tools" / "verify.py")
assert _spec is not None and _spec.loader is not None
verify_entry = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(verify_entry)

#: 自作データと同じ 3 行の列名（../sqlserver/sql/setup-fixture.sql）。
COLUMNS = ["fixture_id", "category", "score"]


# --- Quarto 文書から Python のコードブロックを読む（README.md「テスト」）---
def flow_code_blocks() -> list[str]:
    return re.findall(
        r"^```\{python\}[ \t]*\n(.*?)^```[ \t]*$",
        FLOW_DOCUMENT.read_text(encoding="utf-8"),
        re.MULTILINE | re.DOTALL,
    )


# --- 自作データと同じ 3 行（score を変えられる）（../sqlserver/sql/setup-fixture.sql）---
def fixture_rows(scores: tuple[int, int, int] = (3, 8, 4)) -> list[tuple[Any, ...]]:
    return [(1, "alpha", scores[0]), (2, "beta", scores[1]), (3, "alpha", scores[2])]


# --- 一時フォルダに、確認の設定を持つプロジェクトと約束事を作り、そこへ移る（README.md「テスト」）---
@pytest.fixture
def project(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    root = tmp_path / "project"
    (root / "configs").mkdir(parents=True)
    (root / "src").mkdir()
    (root / "src" / "repro.py").touch()
    shutil.copy(ROOT / "configs" / "verify.yaml", root / "configs" / "verify.yaml")
    shutil.copytree(ROOT.parent / "contract", tmp_path / "contract")
    versions = tmp_path / "audit-pylock.toml"
    versions.write_text('lock-version = "1.0"\n', encoding="utf-8")
    (tmp_path / "driver.json").write_text('{"version": "18.7.1.1-1"}', encoding="utf-8")
    (tmp_path / "preflight.csv").write_text('"stage","item","status","detail"\n', encoding="utf-8")
    monkeypatch.chdir(root)
    for name, value in {
        "REPRO_ROOT": str(root),
        "LAB_CONTRACT_DIR": str(tmp_path / "contract"),
        "LAB_IMAGE_ID": "sha256:x",
        "LAB_PLATFORM": "linux/arm64",
        "LAB_IMAGE_TAR": "py.tar",
        "LAB_IMAGE_TAR_SHA256": "abc",
        "LAB_IMAGE_VERSIONS_FILE": str(versions),
        "PYTHONHASHSEED": "42",
        "LAB_DRIVER_INFO": str(tmp_path / "driver.json"),
        "LAB_DRIVER_SOURCE": "lab",
        "LAB_SQL_KIND": "lab",
        "LAB_PREFLIGHT_FILE": str(tmp_path / "preflight.csv"),
    }.items():
        monkeypatch.setenv(name, value)
    for name in ("REPRO_RUN_ID", "LAB_VERIFY_SCOPE", "LAB_ODBC_EXTRA"):
        monkeypatch.delenv(name, raising=False)
    return root


# --- 通る接続の検査の代わり（確認は自分の CSV に残すので、検査の CSV は書かせない）（README.md「テスト」）---
def passing_check(*, write: bool) -> bool:
    assert write is False
    return True


# --- 接続の検査と取得を差し替える（README.md「テスト」）---
def stub(monkeypatch: pytest.MonkeyPatch, check: Any, query: Any) -> tuple[Mock, Mock, Mock]:
    check_call = Mock(side_effect=check)
    query_call = Mock(side_effect=query)
    version_call = Mock(return_value={"sql_server_version": "", "sql_server_edition": ""})
    monkeypatch.setattr(odbc_stages, "odbc_check", check_call)
    monkeypatch.setattr(odbc_stages, "odbc_query", query_call)
    monkeypatch.setattr(odbc_stages, "odbc_server_version", version_call)
    return check_call, query_call, version_call


# --- 記録を読む（README.md「テスト」）---
def read_record(root: Path) -> dict[str, Any]:
    (path,) = root.glob("outputs/repro/*/*_run.json")
    return json.loads(path.read_text(encoding="utf-8"))


# --- 取得・検証・集計が通れば PASS を記録し、イメージの素性を残す（README.md「テスト」）---
def test_verify_records_pass_and_image_identity(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # --- 通る接続の検査の代わり（中で出す文は、R と同じく確認の出力に出さない）（README.md「テスト」）---
    def noisy_check(*, write: bool) -> bool:
        print("SQL SERVER ODBC OK")
        return passing_check(write=write)

    calls = stub(monkeypatch, noisy_check, lambda *a, **k: (COLUMNS, fixture_rows()))
    assert verify_entry.main() == 0
    assert tuple(call.call_count for call in calls) == (1, 1, 1)
    out = capsys.readouterr().out
    assert "LAB VERIFY PASS" in out
    assert "SQL SERVER ODBC OK" not in out
    ledger = read_record(project)["ledger"]
    assert ledger["result"] == "PASS"
    assert (ledger["image_id"], ledger["image_tar_sha256"]) == ("sha256:x", "abc")
    assert len(ledger["image_versions_sha256"]) == 64
    assert ledger["n_rows"] == 3
    assert (ledger["driver_source"], ledger["driver_version"], ledger["sql_server"]) == (
        "lab",
        "18.7.1.1-1",
        "lab",
    )
    assert (ledger["auth"], len(ledger["driver_info_sha256"])) == ("password", 64)
    record = read_record(project)
    out = project / "outputs" / "tables" / record["run_id"]
    assert (out / "verify-checks.csv").read_text(encoding="utf-8-sig").splitlines() == [
        '"check","status","detail"',
        '"connection","PASS",""',
        '"extract","PASS","rows=3"',
        '"validation","PASS",""',
        '"summary","PASS",""',
    ]
    lines = (out / "validation-checks.csv").read_text(encoding="utf-8-sig").splitlines()
    assert lines[0] == '"check","column","status","violations"'
    assert all('"PASS"' in line for line in lines[1:])
    expected = project.parent / "contract" / "tests" / "fixture-summary.csv"
    assert (out / "summary.csv").read_bytes() == expected.read_bytes()
    assert (out / "preflight.csv").is_file()
    paths = {entry["path"] for entry in record["artifacts"]}
    assert {
        f"outputs/tables/{record['run_id']}/{name}"
        for name in ("verify-checks.csv", "validation-checks.csv", "summary.csv", "preflight.csv")
    } <= paths
    (result,) = read_csv(project / "outputs" / "tables" / "lab-results.csv")
    assert (result["kind"], result["result"]) == ("verify", "PASS")
    assert result["run_id"] == record["run_id"]
    assert {"image_record", "sql_server_version", "kerberos"} <= set(ledger)


# --- 版の記録には通常ファイルのパスと内容のハッシュだけを載せる（README.md「テスト」）---
def test_image_versions_regular_file(project: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    file = project / "versions with space"
    file.write_bytes(b"abc")
    for path in (file, project, project / "missing"):
        monkeypatch.setenv("LAB_IMAGE_VERSIONS_FILE", str(path))
        ledger = odbc_verify.odbc_image_ledger()
        assert ledger["image_versions_file"] == (str(file) if path == file else "")
        digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        assert ledger["image_versions_sha256"] == (digest if path == file else "")


# --- ドライバー情報は通常ファイルのハッシュと完全一致の版を記録する（README.md「テスト」）---
def test_driver_info_reads_regular_files_and_exact_version(
    project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = project / "driver-info.json"
    for absent in (project, path):
        monkeypatch.setenv("LAB_DRIVER_INFO", str(absent))
        ledger = odbc_verify.odbc_site_ledger()
        assert (ledger["driver_version"], ledger["driver_info_sha256"]) == ("", "")
    monkeypatch.setenv("LAB_DRIVER_INFO", str(path))
    for content, expected in (
        ('{"version":null}', ""),
        ('{"version_old":"18"}', ""),
        ("[1]", ""),
        ("null", ""),
        ('{"version":0}', 0),
        ('{"version":false}', False),
        ('{"version":"18"}', "18"),
    ):
        path.write_text(content, encoding="utf-8")
        ledger = odbc_verify.odbc_site_ledger()
        assert json.dumps(ledger["driver_version"]) == json.dumps(expected)
        assert ledger["driver_info_sha256"] == hashlib.sha256(path.read_bytes()).hexdigest()
    path.write_text("{", encoding="utf-8")
    with pytest.raises(json.JSONDecodeError):
        odbc_verify.odbc_site_ledger()


# --- 事前検査はコピーに成功したファイルだけを成果物に含める（README.md「テスト」）---
def test_preflight_copy_is_recorded_on_success(
    project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = project.parent / "preflight.csv"
    for path in (source, project, project / "missing"):
        monkeypatch.setenv("LAB_PREFLIGHT_FILE", str(path))
        paths = odbc_verify.odbc_verify_outputs(
            project, "probe", {"connection": "PASS"}, {"connection": ""}
        )
        assert ("preflight.csv" in [p.name for p in paths]) == (path == source)
        if path == source:
            assert paths[1].read_bytes() == source.read_bytes()
    monkeypatch.setenv("LAB_PREFLIGHT_FILE", str(source))
    monkeypatch.setenv("REPRO_RUN_ID", "copy_failed")
    (project / "outputs" / "tables" / "copy_failed" / "preflight.csv").mkdir(parents=True)
    stub(monkeypatch, passing_check, lambda *a, **k: (COLUMNS, fixture_rows()))
    assert verify_entry.main() == 1
    assert read_record(project)["status"] == "failed"


# --- params の配列を束縛し、省略と null を0件として扱う（README.md「テスト」）---
@pytest.mark.parametrize(
    ("form", "expected"),
    [
        (None, []),
        ("null", []),
        ("[]", []),
        ("[1]", [1]),
        ("\n    - 1", [1]),
        ("[1, 2]", [1, 2]),
        ("1", None),
        ("{}", None),
        ("{a: 1}", None),
    ],
)
def test_verify_binds_arrays_and_treats_missing_params_as_empty(
    project: Path, monkeypatch: pytest.MonkeyPatch, form: str | None, expected: list[int] | None
) -> None:
    path = project / "configs" / "verify.yaml"
    lines = path.read_text(encoding="utf-8").splitlines()
    config = []
    for line in lines:
        if line.startswith("  params:"):
            if form is not None:
                config.append(f"  params: {form}")
        elif line.startswith("  query:"):
            config.append("  query: params.sql")
        else:
            config.append(line)
    path.write_text("\n".join(config), encoding="utf-8")
    sql = "SELECT " + (", ".join("?" for _ in expected) if expected else "1")
    (project / "params.sql").write_text(sql, encoding="utf-8")
    _, query, _ = stub(
        monkeypatch, passing_check, lambda *args, **kwargs: (COLUMNS, fixture_rows())
    )
    if expected is None:
        assert verify_entry.main() == 1
        query.assert_not_called()
        ledger = read_record(project)["ledger"]
        assert (ledger["check_extract"], ledger["check_validation"]) == ("FAIL", "SKIP")
    else:
        assert verify_entry.main() == 0
        query.assert_called_once_with(sql, params=expected, batch_size=1000)


# --- 実行記録を無効にしても params の配列を束縛する（README.md「テスト」）---
def test_verify_binds_array_when_run_record_is_disabled(
    project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = project / "configs" / "verify.yaml"
    config = yaml.safe_load(path.read_text(encoding="utf-8"))
    config["repro"]["enabled"] = False
    path.write_text(yaml.safe_dump(config), encoding="utf-8")
    _, query, _ = stub(monkeypatch, passing_check, lambda *a, **kw: (COLUMNS, fixture_rows()))
    with pytest.warns(RuntimeWarning, match="repro.enabled=false"):
        assert verify_entry.main() == 0
    assert query.call_args.kwargs["params"] == [0]


# --- 既にある SQL Server では接続だけを確かめ、ほかの段は SKIP と記録する（README.md「テスト」）---
def test_verify_existing_server_checks_connection_only(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_VERIFY_SCOPE", "connection")
    monkeypatch.setenv("LAB_SQL_KIND", "existing")
    monkeypatch.setenv("LAB_ODBC_EXTRA", "Trusted_Connection=yes")
    calls = stub(monkeypatch, passing_check, lambda *a, **k: pytest.fail("呼ばれないはず"))
    assert verify_entry.main() == 0
    assert tuple(call.call_count for call in calls) == (1, 0, 1)
    ledger = read_record(project)["ledger"]
    assert [ledger[f"check_{n}"] for n in ("connection", "extract", "validation", "summary")] == [
        "PASS",
        "SKIP",
        "SKIP",
        "SKIP",
    ]
    assert (ledger["result"], ledger["sql_server"], ledger["auth"]) == (
        "PASS",
        "existing",
        "trusted",
    )
    assert ledger["extra_keys"] == "Trusted_Connection"
    out = project / "outputs" / "tables" / read_record(project)["run_id"]
    rows = read_csv(out / "verify-checks.csv")
    assert [row["detail"] for row in rows[1:]] == [odbc_verify.ODBC_VERIFY_SKIPPED] * 3
    assert not (out / "validation-checks.csv").exists()
    assert not (out / "summary.csv").exists()
    cfg = odbc_verify.repro.config_load(project / "configs" / "verify.yaml")
    del cfg["extract"]
    state = odbc_verify.repro.run(cfg)
    assert odbc_verify.odbc_verify(state, cfg) == ""
    written = read_csv(project / "outputs" / "tables" / state.run_id / "verify-checks.csv")
    assert [row["status"] for row in written] == ["PASS", "SKIP", "SKIP", "SKIP"]
    odbc_verify.repro.finish(state)


# --- 接続限定の入口は設定にある入力ファイルだけを記録する（README.md「テスト」）---
@pytest.mark.parametrize("keys", [(), ("query",), ("validation",), ("query", "validation")])
def test_connection_verify_records_only_configured_inputs(
    keys: tuple[str, ...], project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_VERIFY_SCOPE", "connection")
    calls = stub(monkeypatch, passing_check, None)
    config = "configs/verify.yaml"
    (project / "query.txt").write_text("SELECT 1\n", encoding="utf-8")
    (project / "validation.txt").write_text("{}\n", encoding="utf-8")
    files = {key: f"{key}.txt" for key in keys}
    cfg = {"seed": 42, "extract": files} if keys else {"seed": 42}
    (project / config).write_text(yaml.safe_dump(cfg), encoding="utf-8")
    assert verify_entry.main() == 0
    record = read_record(project)
    assert record["status"] == "success"
    inputs = [config, *files.values()]
    assert [entry["path"] for entry in record["inputs"]] == inputs
    assert [entry["sha256"] for entry in record["inputs"]] == [
        hashlib.sha256((project / name).read_bytes()).hexdigest() for name in inputs
    ]
    stages = ("connection", "extract", "validation", "summary")
    statuses = [record["ledger"][f"check_{stage}"] for stage in stages]
    assert statuses == ["PASS", "SKIP", "SKIP", "SKIP"]
    assert tuple(call.call_count for call in calls) == (1, 0, 1)


# --- 全段の確認では、設定が欠けた段を実行記録と CSV に残す（README.md「テスト」）---
@pytest.mark.parametrize(
    "key", ["extract", "query", "validation", "extract_backup", "query_backup", "validation_backup"]
)
def test_full_verify_records_missing_extract_settings(
    key: str, read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    stub(monkeypatch, passing_check, lambda *a, **k: (COLUMNS, fixture_rows()))
    config = Path("configs/verify.yaml")
    cfg = yaml.safe_load(config.read_text(encoding="utf-8"))
    missing = key.removesuffix("_backup")
    target = cfg if missing == "extract" else cfg["extract"]
    removed = target.pop(missing)
    if key != missing:
        target[key] = removed
    config.write_text(yaml.safe_dump(cfg), encoding="utf-8")
    assert verify_entry.main() == 1
    record = read_record(project)
    assert record["status"] == "failed"
    extract = cfg.get("extract", {})
    paths = [str(config), *(extract[key] for key in ("query", "validation") if key in extract)]
    assert [entry["path"] for entry in record["inputs"]] == paths
    expected = (
        ["PASS", "PASS", "FAIL", "SKIP"]
        if missing == "validation"
        else ["PASS", "FAIL", "SKIP", "SKIP"]
    )
    stages = ["connection", "extract", "validation", "summary"]
    assert [record["ledger"][f"check_{stage}"] for stage in stages] == expected
    rows = read_csv(project / "outputs" / "tables" / record["run_id"] / "verify-checks.csv")
    assert [row["check"] for row in rows] == stages
    assert [row["status"] for row in rows] == expected


# --- 値が検証条件と期待値に合わなければ、failed を記録して止める（README.md「テスト」）---
def test_verify_records_failure_on_wrong_values(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    calls = stub(monkeypatch, passing_check, lambda *a, **k: (COLUMNS, fixture_rows((3, 9, 4))))
    assert verify_entry.main() == 1
    assert tuple(call.call_count for call in calls) == (1, 1, 1)
    assert "Error: 確認に失敗しました（validation,summary）" in capsys.readouterr().err
    record = read_record(project)
    assert record["status"] == "failed"
    assert (record["ledger"]["check_extract"], record["ledger"]["result"]) == ("PASS", "FAIL")
    out = project / "outputs" / "tables" / record["run_id"]
    rows = read_csv(out / "verify-checks.csv")
    assert [row["detail"] for row in rows] == ["", "rows=3", "score:max", "期待値と違う"]
    summary = (out / "summary.csv").read_text(encoding="utf-8-sig").splitlines()
    assert summary[1:] == ['"alpha",2,7', '"beta",1,9']
    (result,) = read_csv(project / "outputs" / "tables" / "lab-results.csv")
    assert (result["result"], result["failed"]) == ("FAIL", "validation・summary")


# --- 検証・集計の段で止まれば、その段に理由を書き、接続の誤りとは分ける（README.md「テスト」）---
def test_verify_separates_input_errors_from_connection_errors(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    rows = [(1, "alpha", 3), (2, "beta", 8.5), (3, "alpha", 4)]
    calls = stub(monkeypatch, passing_check, lambda *a, **k: (COLUMNS, rows))
    assert verify_entry.main() == 1
    assert tuple(call.call_count for call in calls) == (1, 1, 1)
    assert odbc_verify.ODBC_VERIFY_INPUT_ERROR in capsys.readouterr().err
    out = project / "outputs" / "tables" / read_record(project)["run_id"]
    written = read_csv(out / "verify-checks.csv")
    assert [row["status"] for row in written] == ["PASS", "PASS", "FAIL", "FAIL"]
    assert written[3]["detail"] == odbc_verify.ODBC_VERIFY_INPUT_ERROR
    assert (out / "validation-checks.csv").is_file()
    assert not (out / "summary.csv").exists()


# --- 繋がらなければ、生のメッセージを出さずに分類して止める（README.md「テスト」）---
def test_verify_classifies_connection_errors(
    project: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # --- ログインに失敗する接続の検査の代わり（README.md「テスト」）---
    def refuse(*, write: bool) -> None:
        raise RuntimeError("Login failed for user 'secret-host'")

    calls = stub(monkeypatch, refuse, lambda *a, **k: pytest.fail("呼ばれないはず"))
    assert verify_entry.main() == 1
    assert tuple(call.call_count for call in calls) == (1, 0, 0)
    message = capsys.readouterr().err
    assert read_record(project)["status"] == "failed"
    assert "確認に失敗しました（connection）" in message
    assert "認証情報または利用者権限を確認" in message
    assert "secret-host" not in message
    (written,) = project.glob("outputs/tables/*/verify-checks.csv")
    lines = written.read_text(encoding="utf-8-sig").splitlines()
    assert lines[1] == '"connection","FAIL","認証情報または利用者権限を確認"'
    assert lines[2:] == [
        f'"{stage}","SKIP","connection で停止"' for stage in ("extract", "validation", "summary")
    ]
    assert not any("secret-host" in line for line in lines)


# --- 段ごとの判定は <名前>-checks.csv に書き、止まった段の補足は入力の誤りと接続の誤りに分ける（README.md「テスト」）---
def test_stages_are_written_and_stage_errors_are_classified(project: Path) -> None:
    path = odbc_verify.odbc_write_stages(
        project,
        "run_1",
        "notebook",
        {"extract": "PASS", "validation": "FAIL"},
        {"validation": "score:max", "extract": "rows=3"},
    )
    assert path == project / "outputs" / "tables" / "run_1" / "notebook-checks.csv"
    assert path.read_text(encoding="utf-8-sig").splitlines() == [
        '"check","status","detail"',
        '"extract","PASS","rows=3"',
        '"validation","FAIL","score:max"',
    ]
    path = odbc_verify.odbc_write_stages(
        project, "run_1", "notebook", {"a": "PASS", "b": "FAIL"}, {"b": "detail"}
    )
    expected = '"check","status","detail"\n"a","PASS",""\n"b","FAIL","detail"\n'
    assert path.read_bytes() == expected.encode("utf-8-sig")
    for details, expected_row in (({}, '"a","PASS",""'), ({"a": None}, '"a","PASS",')):
        path = odbc_verify.odbc_write_stages(project, "run_1", "notebook", {"a": "PASS"}, details)
        assert path.read_text(encoding="utf-8-sig").splitlines()[1] == expected_row
    stage_error = odbc_verify.odbc_stage_error
    assert (
        stage_error("summary", "Login failed for user 'x'") == odbc_verify.ODBC_VERIFY_INPUT_ERROR
    )
    assert stage_error("validation", "anything") == odbc_verify.ODBC_VERIFY_INPUT_ERROR
    assert stage_error("extract", "Login failed for user 'x'") == "認証情報または利用者権限を確認"
    assert stage_error("describe", "SSL error") == "証明書または暗号化設定を確認"
    checks = {"extract": "PASS", "validation": "FAIL"}
    details = {"extract": "", "validation": ""}
    with pytest.raises(ValueError, match="unknown"):
        odbc_verify.odbc_skip_after(checks, details, "unknown")
    odbc_verify.odbc_skip_after(checks, details, "validation")
    assert checks == {"extract": "PASS", "validation": "FAIL"} and details["validation"] == ""
    odbc_verify.odbc_skip_after(checks, details, "extract")
    assert checks == {"extract": "PASS", "validation": "SKIP"}


# --- ノートブックの段は前の段で止まれば走らせず、止まった理由は分類して書き、表は記録に載せる印を付ける（README.md「テスト」）---
def test_notebook_steps_record_and_stop_after_failure(project: Path) -> None:
    state = SimpleNamespace(root=project, run_id="run_1")
    flow = odbc_verify.odbc_notebook_flow(state, ["extract", "validation", "summary"])
    assert list(flow.checks.values()) == ["FAIL"] * 3

    # --- 表を 1 つ書いて通る段（README.md「テスト」）---
    def extract() -> dict[str, Any]:
        rows = fixture_expected()
        odbc_verify.odbc_notebook_table(
            flow, "summary.csv", ["category", "row_count", "total_score"], rows
        )
        return {"status": "PASS", "detail": "rows=3", "value": 3}

    # --- 繋がらずに止まる段（README.md「テスト」）---
    def broken() -> dict[str, Any]:
        raise RuntimeError("Login failed for 'x'")

    # --- 走らないはずの段（README.md「テスト」）---
    def unreachable() -> dict[str, Any]:
        raise AssertionError("呼ばれないはず")

    assert odbc_verify.odbc_notebook_step(flow, "extract", extract) == 3
    assert flow.artifacts == [project / "outputs" / "tables" / "run_1" / "summary.csv"]
    assert flow.artifacts[0].is_file()
    assert odbc_verify.odbc_notebook_step(flow, "validation", broken) is None
    assert flow.details["validation"] == odbc_verify.ODBC_VERIFY_INPUT_ERROR
    assert odbc_verify.odbc_notebook_step(flow, "summary", unreachable) is None
    assert list(flow.checks.values()) == ["PASS", "FAIL", "SKIP"]
    assert list(flow.details.values()) == [
        "rows=3",
        odbc_verify.ODBC_VERIFY_INPUT_ERROR,
        "validation で停止",
    ]
    with pytest.raises(ValueError, match="段の名前"):
        odbc_verify.odbc_notebook_step(flow, "other", unreachable)


# --- ノートブックの段で補足が無ければ空文字を記録する（README.md「テスト」）---
def test_notebook_step_records_missing_detail_as_empty(tmp_path: Path) -> None:
    flow = odbc_verify.odbc_notebook_flow(
        SimpleNamespace(root=tmp_path, run_id="run_1"), ["extract"]
    )

    # --- 1段を実行して記録された補足を返す（README.md「テスト」）---
    def step(result):
        flow.details["extract"] = "previous"
        odbc_verify.odbc_notebook_step(flow, "extract", lambda: result)
        return flow.details["extract"]

    assert step({"status": "PASS"}) == ""
    for value in (None, "", False, 0):
        assert step({"status": "PASS", "detail": value}) == ""
    assert step({"status": "PASS", "detail": "rows=3"}) == "rows=3"
    nan = float("nan")
    assert step({"status": "PASS", "detail": nan}) is nan


# --- 空のノートブックは段の表の見出しを書いて停止する（README.md「テスト」）---
def test_empty_notebook_stops_after_writing_stage_header(project: Path) -> None:
    state = odbc_verify.repro.run(
        odbc_verify.repro.config_load(project / "configs" / "verify.yaml")
    )
    flow = odbc_verify.odbc_notebook_flow(state, [])
    with pytest.raises(ValueError):
        odbc_verify.odbc_notebook_result(state, "empty", flow)
    output = project / "outputs" / "tables"
    path = output / state.run_id / "notebook-checks.csv"
    assert path.read_text(encoding="utf-8-sig").splitlines() == ['"check","status","detail"']
    assert not (output / "lab-results.csv").exists()
    assert "result" not in state.ledger


# --- ノートブックの段ごとの判定は、通っても止まっても notebook-checks.csv と結果の一覧に残す（README.md「テスト」）---
def test_notebook_stages_are_written_whether_they_pass_or_fail(read_csv, project: Path) -> None:
    cfg = odbc_verify.repro.config_load(project / "configs" / "verify.yaml")
    state = odbc_verify.repro.run(cfg)
    state.ledger.update(result="old", check_summary="old", source="before", note=None)
    flow = odbc_verify.odbc_notebook_flow(state, ["extract", "validation", "summary"])

    # --- 台帳の値と表を 1 つ残して通る段（README.md「テスト」）---
    def extract() -> dict[str, Any]:
        flow.ledger.update(n_rows=3, source="after", result="pending")
        rows = fixture_expected()
        odbc_verify.odbc_notebook_table(
            flow, "summary.csv", ["category", "row_count", "total_score"], rows
        )
        return {"status": "PASS", "detail": "rows=3"}

    odbc_verify.odbc_notebook_step(flow, "extract", extract)
    for stage in ("validation", "summary"):
        odbc_verify.odbc_notebook_step(flow, stage, lambda: {"status": "PASS", "detail": ""})
    assert odbc_verify.odbc_notebook_result(state, "odbc-flow", flow) == ""
    assert read_record(project)["status"] == "running"
    odbc_verify.repro.finish(state)
    record = read_record(project)
    assert record["status"] == "success"
    ledger = record["ledger"]
    assert ledger["source"] == "after" and ledger["note"] is None
    assert (ledger["n_rows"], ledger["check_summary"], ledger["result"]) == (3, "PASS", "PASS")
    path = f"outputs/tables/{state.run_id}/notebook-checks.csv"
    artifacts = {entry["path"] for entry in record["artifacts"]}
    assert {path, f"outputs/tables/{state.run_id}/summary.csv"} <= artifacts
    lines = (project / path).read_text(encoding="utf-8-sig").splitlines()
    assert lines[1] == '"extract","PASS","rows=3"'
    state = odbc_verify.repro.run(cfg)
    flow = odbc_verify.odbc_notebook_flow(state, ["extract", "validation", "summary"])
    odbc_verify.odbc_notebook_step(flow, "extract", lambda: {"status": "PASS", "detail": "rows=3"})
    odbc_verify.odbc_notebook_step(
        flow, "validation", lambda: {"status": "FAIL", "detail": "score:max"}
    )
    reason = odbc_verify.odbc_notebook_result(state, "odbc-flow", flow)
    assert reason.startswith("ノートブックの段が通りませんでした（validation）")
    assert json.loads(state.meta_path.read_text(encoding="utf-8"))["status"] == "running"
    odbc_verify.repro.fail(state, reason)
    (failed_record,) = (
        json.loads(p.read_text(encoding="utf-8"))
        for p in project.glob(f"outputs/repro/{state.run_id}/*_run.json")
    )
    assert failed_record["status"] == "failed"
    assert "notebook-checks.csv" in failed_record["error"]
    failed = f"outputs/tables/{state.run_id}/notebook-checks.csv"
    assert (project / failed).read_text(encoding="utf-8-sig").splitlines()[2:4] == [
        '"validation","FAIL","score:max"',
        '"summary","SKIP","validation で停止"',
    ]
    results = read_csv(project / "outputs" / "tables" / "lab-results.csv")
    assert [row["kind"] for row in results] == ["notebook:odbc-flow"] * 2
    assert [row["result"] for row in results] == ["PASS", "FAIL"]
    assert [row["failed"] for row in results] == ["", "validation"]
    assert [row["file"] for row in results] == [path, failed]
    assert results[1]["run_id"] == state.run_id


# --- 描画の失敗時は実在する途中成果物を実行記録と一覧に載せる（README.md「テスト」）---
def test_failed_lab_render_records_the_partial_file(project, monkeypatch, read_csv):
    operation = "20261201_120000_python-notebook_0001"
    run_id = "20261201_120000_odbc-flow_0002"
    (project / "outputs/repro" / operation).mkdir(parents=True)
    monkeypatch.setenv("LAB_RUN_ID", operation)
    monkeypatch.setenv("REPRO_RUN_ID", run_id)
    repro = odbc_verify.repro
    state = repro.run(repro.config_load(project / "configs/verify.yaml"))
    flow = odbc_verify.odbc_notebook_flow(state, ["validation"])
    reason = odbc_verify.odbc_notebook_result(state, "odbc-flow", flow)
    repro.fail(state, reason)
    partial = f"outputs/repro/{run_id}/partial/tables/{run_id}/notebook-checks.csv"
    assert (project / partial).is_file()
    assert not (project / "outputs/tables" / run_id).exists()
    assert read_record(project)["artifacts"][0]["path"] == partial
    assert read_csv(project / "outputs/tables/lab-results.csv")[0]["file"] == partial


# --- 確認の入口と実際の最後のセルで、記録と一覧の結果を確かめる（README.md「テスト」）---
@pytest.mark.parametrize("entry", ["verify", "notebook"])
@pytest.mark.parametrize("outcome", ["success", "stage", "write"])
def test_entry_closes_record(project, monkeypatch, read_csv, entry, outcome):
    check = RuntimeError("login failed") if outcome == "stage" else passing_check
    stub(monkeypatch, check, lambda *args, **kwargs: (COLUMNS, fixture_rows()))
    if outcome == "write":
        monkeypatch.setenv("LAB_RESULTS_FILE", str(project))
    if entry == "verify":
        assert verify_entry.main() == (0 if outcome == "success" else 1)
    else:
        (finish,) = [
            block for block in flow_code_blocks() if block.startswith("#| label: finish\n")
        ]
        code = compile(finish, f"{FLOW_DOCUMENT.name}:finish", "exec")
        repro = odbc_verify.repro
        state = repro.run(repro.config_load(project / "configs/verify.yaml"))
        flow = odbc_verify.odbc_notebook_flow(state, ["connection"])
        odbc_verify.odbc_notebook_step(flow, "connection", odbc_stages.odbc_stage_connection)
        scope = {
            "root": project,
            "state": state,
            "flow": flow,
            "repro": repro,
            "odbc_notebook_result": odbc_verify.odbc_notebook_result,
            "odbc_check_row": odbc_output.odbc_check_row,
            "CHECK_COLUMNS": odbc_output.CHECK_COLUMNS,
            "show_table": lambda *args: None,
        }
        if outcome == "success":
            exec(code, scope)
        else:
            with pytest.raises(IsADirectoryError if outcome == "write" else RuntimeError):
                exec(code, scope)
    record = read_record(project)
    assert record["status"] == ("success" if outcome == "success" else "failed")
    index = project / "outputs/tables/lab-results.csv"
    if outcome == "write":
        assert not index.exists()
        assert record["error"]
    else:
        assert [row["result"] for row in read_csv(index)] == [
            "PASS" if outcome == "success" else "FAIL"
        ]


# --- 2 本のノートブックがあり、付属データの確認の設定と段がそろっている（README.md「テスト」）---
def test_notebooks_include_fixture_flow_and_user_sql_check() -> None:
    notebooks = sorted(
        path.name
        for path in (ROOT / "notebooks").iterdir()
        if path.suffix in (".ipynb", ".qmd", ".Rmd")
    )
    assert notebooks == [FLOW_DOCUMENT.name, "user-sql-check.qmd"]
    text = "\n".join(flow_code_blocks())
    assert "configs/odbc-flow.yaml" in text
    assert FLOW_DOCUMENT.relative_to(ROOT).as_posix() in text
    for call in (
        'reason = odbc_notebook_result(state, "odbc-flow", flow)',
        "repro.fail(state, reason)",
        "repro.finish(state)",
        "flow.ledger.update({**odbc_image_ledger(), **odbc_site_ledger()})",
    ):
        assert call in text
    for stage in ("connection", "types", "describe", "extract", "validation", "summary", "chunk"):
        assert f'odbc_notebook_step(flow, "{stage}"' in text
    cfg = yaml.safe_load((ROOT / "configs" / "odbc-flow.yaml").read_text(encoding="utf-8"))
    for key in ("query", "validation", "metadata_sql"):
        assert (ROOT / cfg["extract"][key]).is_file(), key
    assert cfg["chunk"]["batch_size"] >= 1


# --- ノートブックの表は、R の knitr::kable() と同じく、None を空にし、数の列を右寄せ、ほかを左寄せにする（README.md「テスト」）---
def test_notebook_tables_align_like_kable() -> None:
    (setup,) = [block for block in flow_code_blocks() if block.startswith("#| label: setup\n")]
    (function,) = [
        node
        for node in ast.parse(setup).body
        if isinstance(node, ast.FunctionDef) and node.name == "show_table"
    ]
    shown: list[str] = []
    namespace = {"Decimal": Decimal, "Markdown": lambda text: text, "display": shown.append}
    exec(compile(ast.Module([function], []), "show_table", "exec"), namespace)
    namespace["show_table"](["name", "n", "flag"], [("a", 1, True), ("b", None, None)])
    assert shown == ["| name | n | flag |\n|:---|---:|:---|\n| a | 1 | TRUE |\n| b |  |  |"]


# --- LAB_ODBC_EXTRA の形が誤っていても、記録の素性は止めずに auth を unknown にする（README.md「テスト」）---
def test_site_ledger_tolerates_malformed_extra(
    project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_ODBC_EXTRA", "形の誤り")
    ledger = odbc_verify.odbc_site_ledger()
    assert (ledger["auth"], ledger["extra_keys"]) == ("unknown", "")


# --- 接続の検査が通れば版を返し、止まれば理由をそのまま呼ぶ側に渡す（README.md「テスト」）---
def test_stage_connection(monkeypatch: pytest.MonkeyPatch) -> None:
    check = Mock(return_value=True)
    version = {"sql_server_version": "16", "sql_server_edition": "Developer"}
    read_version = Mock(return_value=version)
    monkeypatch.setattr(odbc_stages, "odbc_check", check)
    monkeypatch.setattr(odbc_stages, "odbc_server_version", read_version)
    assert odbc_stages.odbc_stage_connection() == {"status": "PASS", "detail": "", "value": version}
    check.assert_called_once_with(write=False)
    check.side_effect = RuntimeError("接続できません")
    with pytest.raises(RuntimeError, match="接続できません"):
        odbc_stages.odbc_stage_connection()
    read_version.assert_called_once_with()


# --- 型の段は、通らなかった項目の名前を元の順に並べる（README.md「テスト」）---
def test_stage_types(monkeypatch: pytest.MonkeyPatch) -> None:
    query = Mock(return_value=(["test"], [(1,)], {"test": int}))
    rows = [("a", "PASS", ""), ("b", "PASS", "")]
    checks = Mock(return_value=rows)
    monkeypatch.setattr(odbc_stages, "_query_with_types", query)
    monkeypatch.setattr(odbc_stages, "odbc_type_checks", checks)
    assert odbc_stages.odbc_stage_types() == {"status": "PASS", "detail": "", "value": rows}
    query.assert_called_once_with(odbc_stages.ODBC_TYPES_SQL)
    checks.assert_called_once_with(["test"], [(1,)], {"test": int})
    failed = [("a", "FAIL", ""), ("b", "FAIL", "")]
    checks.return_value = failed
    assert odbc_stages.odbc_stage_types() == {"status": "FAIL", "detail": "a,b", "value": failed}


# --- 列を調べる段は、列数と型の表を返す（README.md「テスト」）---
def test_stage_describe(monkeypatch: pytest.MonkeyPatch) -> None:
    cols = odbc_stages.ODBC_SCHEMA_COLUMNS
    row = (1, "score", "int", "int", False)
    describe = Mock(return_value=[dict(zip(cols, row, strict=True))])
    monkeypatch.setattr(odbc_stages, "odbc_describe", describe)
    result = odbc_stages.odbc_stage_describe("sql", [0], "metadata", "@x int")
    assert result == {"status": "PASS", "detail": "columns=1", "value": [row]}
    describe.assert_called_once_with(
        "sql", params=[0], metadata_sql="metadata", metadata_params="@x int"
    )


# --- 取得の段は、指定した条件で読んだ全行と行数を返す（README.md「テスト」）---
def test_stage_extract(monkeypatch: pytest.MonkeyPatch) -> None:
    data = (COLUMNS, fixture_rows())
    query = Mock(return_value=data)
    monkeypatch.setattr(odbc_stages, "odbc_query", query)
    assert odbc_stages.odbc_stage_extract("sql", [0], 2) == {
        "status": "PASS",
        "detail": "rows=3",
        "value": data,
    }
    query.assert_called_once_with("sql", params=[0], batch_size=2)


# --- 検証の段は、判定と通らなかった検査の名前と表を返す（README.md「テスト」）---
def test_stage_validation(project: Path) -> None:
    path = project.parent / "contract" / "fixture-validation.json"
    result = odbc_stages.odbc_stage_validation(COLUMNS, fixture_rows(), path)
    assert (result["status"], result["detail"]) == ("PASS", "")
    assert result["value"]["validation"]["ok"]
    text = odbc_stages.odbc_stage_validation(COLUMNS, fixture_rows(), str(path))
    assert (text["status"], text["detail"]) == ("PASS", "")
    assert all(row[2] == "PASS" for row in result["value"]["table"][1])
    result = odbc_stages.odbc_stage_validation(COLUMNS, fixture_rows((3, 9, 4)), path)
    assert (result["status"], result["detail"]) == ("FAIL", "score:max")
    assert not result["value"]["validation"]["ok"]
    assert ("max", "score", "FAIL", 1) in result["value"]["table"][1]


# --- 集計の段は期待値と比べ、期待値を読めないときも先に集計を渡す（README.md「テスト」）---
def test_stage_summary(project: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    result = odbc_stages.odbc_stage_summary(COLUMNS, fixture_rows())
    assert (result["status"], result["detail"], result["value"]) == ("PASS", "", fixture_expected())
    result = odbc_stages.odbc_stage_summary(COLUMNS, fixture_rows((3, 9, 4)))
    assert (result["status"], result["detail"]) == ("FAIL", "期待値と違う")
    empty = Mock()
    with pytest.raises(KeyError) as error:
        odbc_stages.odbc_stage_summary(["id"], [], empty)
    assert error.value.args == ("列がありません: category・score",)
    empty.assert_not_called()
    result = odbc_stages.odbc_stage_summary(COLUMNS, [], empty)
    empty.assert_called_once_with([])
    assert (result["status"], result["value"]) == ("FAIL", [])
    read_expected = Mock(side_effect=ValueError("期待値を読めません"))
    monkeypatch.setattr(odbc_stages, "fixture_expected", read_expected)
    record = Mock()
    with pytest.raises(ValueError, match="期待値を読めません"):
        odbc_stages.odbc_stage_summary(COLUMNS, fixture_rows(), record)
    record.assert_called_once_with(fixture_expected())


# --- 必須列が足りない空の取得結果は、verify の集計 CSV を書く前に止める（README.md「テスト」）---
def test_verify_empty_result_without_summary_columns(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    stub(monkeypatch, passing_check, lambda *a, **k: (["id"], []))
    assert verify_entry.main() == 1
    out = project / "outputs" / "tables" / read_record(project)["run_id"]
    checks = read_csv(out / "verify-checks.csv")
    assert (checks[-1]["status"], checks[-1]["detail"]) == (
        "FAIL",
        odbc_verify.ODBC_VERIFY_INPUT_ERROR,
    )
    assert not (out / "summary.csv").exists()


# --- 分けて読む段は、途中の集計と表を返し、まとめて読んだ行数と比べる（README.md「テスト」）---
def test_stage_chunk(monkeypatch: pytest.MonkeyPatch) -> None:
    # --- 分割取得で見本を2回に分けて渡す（README.md「テスト」）---
    def chunks(sql: str, handler: Any, *, params: list, batch_size: int) -> None:
        assert (sql, params, batch_size) == ("sql", [0], 2)
        handler(COLUMNS, fixture_rows()[:2])
        handler(COLUMNS, fixture_rows()[2:])

    monkeypatch.setattr(odbc_stages, "odbc_each_chunk", chunks)
    result = odbc_stages.odbc_stage_chunk("sql", [0], 2, 3)
    assert (result["status"], result["detail"]) == ("PASS", "rows=3")
    assert result["value"]["running"]["n_rows"] == 3
    assert result["value"]["table"][1] == [(3, 0, 3, 8)]
    result = odbc_stages.odbc_stage_chunk("sql", [0], 2, 4)
    assert (result["status"], result["detail"]) == ("FAIL", "行数がまとめて読んだときと違う")


# --- 通しの確認は検証で違反が返れば集計を続け、例外で止まれば以後を SKIP にする（README.md「テスト」）---
def test_verify_marks_only_unrun_stages_as_skipped(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    stages = ("connection", "extract", "validation", "summary")
    cases = {
        "connection": ["FAIL", "SKIP", "SKIP", "SKIP"],
        "extract": ["PASS", "FAIL", "SKIP", "SKIP"],
        "invalid": ["PASS", "PASS", "FAIL", "PASS"],
        "validation": ["PASS", "PASS", "FAIL", "SKIP"],
        "summary": ["PASS", "PASS", "PASS", "FAIL"],
    }
    for case, expected in cases.items():
        rows = fixture_rows((3, 8, 5)) if case == "summary" else fixture_rows()
        if case == "invalid":
            rows[1] = (1, "beta", 8)
        check = RuntimeError("login failed") if case == "connection" else passing_check
        _, query, _ = stub(monkeypatch, check, None)
        query.return_value = (COLUMNS, rows)
        if case == "extract":
            query.side_effect = RuntimeError("取得できません")
        cfg = odbc_verify.repro.config_load(project / "configs" / "verify.yaml")
        if case == "validation":
            (project / "broken.json").write_text("{", encoding="utf-8")
            cfg["extract"]["validation"] = "broken.json"
        state = odbc_verify.repro.run(cfg)
        reason = odbc_verify.odbc_verify(state, cfg)
        odbc_verify.repro.fail(state, reason)
        record = json.loads(state.meta_path.read_text(encoding="utf-8"))
        out = project / "outputs" / "tables" / state.run_id
        written = read_csv(out / "verify-checks.csv")
        failed = stages[expected.index("FAIL")]
        detail = {
            "connection": "認証情報または利用者権限を確認",
            "extract": "接続先・ドライバー・データベース設定を確認",
            "validation": "検証条件または集計の入力を確認",
            "invalid": "fixture_id:unique",
            "summary": "期待値と違う",
        }[case]
        details = ["", "rows=3", "", ""]
        for i, status in enumerate(expected):
            if status == "FAIL":
                details[i] = detail
            if status == "SKIP":
                details[i] = f"{failed} で停止"
        assert [row["check"] for row in written] == list(stages)
        assert [row["status"] for row in written] == expected
        assert [row["detail"] for row in written] == details
        assert [record["ledger"][f"check_{stage}"] for stage in stages] == expected
        expected_reason = f"確認に失敗しました（{failed}）"
        if case in ("connection", "extract", "validation"):
            expected_reason += f"。{detail}"
        assert reason == record["error"] == expected_reason
        index = read_csv(out.parent / "lab-results.csv")[-1]
        assert (index["result"], index["failed"]) == ("FAIL", failed)
        assert (out / "summary.csv").is_file() == (case in ("invalid", "summary"))


# --- 接続後の版取得が止まった場合、通しの確認と接続限定で従来の全体判定を保つ（README.md「テスト」）---
def test_verify_preserves_result_on_version_exception(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _, _, version = stub(monkeypatch, passing_check, None)
    version.side_effect = RuntimeError("版を取得できません")
    cfg = odbc_verify.repro.config_load(project / "configs" / "verify.yaml")
    for scope in ("full", "connection"):
        monkeypatch.setenv("LAB_VERIFY_SCOPE", scope)
        state = SimpleNamespace(root=project, run_id=scope, artifacts=[])
        reason = odbc_verify.odbc_verify(state, cfg)
        written = read_csv(project / "outputs" / "tables" / scope / "verify-checks.csv")
        full = scope == "full"
        assert [r["status"] for r in written] == [
            "FAIL" if full else "PASS",
            "SKIP",
            "SKIP",
            "SKIP",
        ]
        detail = "connection で停止" if full else odbc_verify.ODBC_VERIFY_SKIPPED
        assert [r["detail"] for r in written[1:]] == [detail] * 3
        assert bool(reason) == full
        assert state.ledger["result"] == ("FAIL" if full else "PASS")


# --- ノートブックの7段は既存の接続先でも順に進み、例外または判定違反の後は実行しない（README.md「テスト」）---
def test_notebook_records_which_of_seven_stages_stopped(
    read_csv, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_VERIFY_SCOPE", "connection")
    stages = ["connection", "types", "describe", "extract", "validation", "summary", "chunk"]
    for case in ("success", "connection", "extract", "validation", "invalid", "summary"):
        failed = "validation" if case == "invalid" else case
        state = odbc_verify.repro.run(
            odbc_verify.repro.config_load(project / "configs/verify.yaml")
        )
        flow = odbc_verify.odbc_notebook_flow(state, stages)
        called = []
        for stage in stages:
            # --- 段の実行順を控え、指定した段で失敗させる（README.md「テスト」）---
            def run(stage=stage, failed=failed, case=case, called=called):
                called.append(stage)
                if stage != failed:
                    return {"status": "PASS"}
                if case in ("invalid", "summary"):
                    return {"status": "FAIL", "detail": "違反"}
                raise RuntimeError("段の実行に失敗")

            odbc_verify.odbc_notebook_step(flow, stage, run)
        end = len(stages) if case == "success" else stages.index(failed) + 1
        assert called == stages[:end]
        expected = ["PASS"] * end + ["SKIP"] * (len(stages) - end)
        details = [""] * end + [f"{failed} で停止"] * (len(stages) - end)
        if case == "success":
            expected_reason = ""
            failed = ""
        else:
            expected[end - 1] = "FAIL"
            details[end - 1] = {
                "invalid": "違反",
                "summary": "違反",
                "validation": "検証条件または集計の入力を確認",
            }.get(case, "接続先・ドライバー・データベース設定を確認")
            expected_reason = (
                f"ノートブックの段が通りませんでした（{failed}）。"
                "notebook-checks.csv の補足を見てください。"
            )
        reason = odbc_verify.odbc_notebook_result(state, "odbc-flow", flow)
        assert reason == expected_reason
        if reason:
            odbc_verify.repro.fail(state, reason)
        else:
            odbc_verify.repro.finish(state)
        record = json.loads(state.meta_path.read_text(encoding="utf-8"))
        assert [record["ledger"][f"check_{stage}"] for stage in stages] == expected
        if reason:
            assert record["error"] == expected_reason
        out = project / "outputs/tables"
        written = read_csv(out / state.run_id / "notebook-checks.csv")
        assert [row["check"] for row in written] == stages
        assert [row["status"] for row in written] == expected
        assert [row["detail"] for row in written] == details
        index = read_csv(out / "lab-results.csv")[-1]
        assert index["failed"] == failed
        assert index["result"] == ("FAIL" if reason else "PASS")


# --- 接続限定の取得設定では null を許し、誤った型であれば接続の前に止める（README.md「テスト」）---
@pytest.mark.parametrize("value", [False, 0, "", None], ids=["false", "zero", "empty", "null"])
def test_connection_verify_extract_type(
    value: object, project: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_VERIFY_SCOPE", "connection")
    calls = stub(monkeypatch, passing_check, None)
    config = "configs/verify.yaml"
    (project / config).write_text(yaml.safe_dump({"seed": 42, "extract": value}), encoding="utf-8")
    if value is None:
        assert verify_entry.main() == 0
        record = read_record(project)
        assert record["status"] == "success"
        assert [entry["path"] for entry in record["inputs"]] == [config]
    else:
        assert verify_entry.main() == 1
        assert not list(project.glob("outputs/repro/*/*_run.json"))
        assert all(call.call_count == 0 for call in calls)
