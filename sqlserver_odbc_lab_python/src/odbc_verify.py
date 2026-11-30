# --- SQL Server からの取得・検証・集計を通して確かめる（対：R/odbc-verify.R、../README.md「確認」）---
from __future__ import annotations

import hashlib
import json
import os
import shutil
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import repro
from fixture import FIXTURE_SUMMARY_COLUMNS
from odbc import odbc_extra, odbc_settings, odbc_trusted
from odbc_checks import odbc_classify_error
from odbc_output import odbc_append_result, odbc_write_stages, odbc_write_table
from odbc_stages import (
    odbc_stage_connection,
    odbc_stage_extract,
    odbc_stage_summary,
    odbc_stage_validation,
)
from odbc_validation import odbc_validation_table

#: 差し込んだドライバー一式の説明（../README.md「差し込むもの」。無ければ空。LAB_DRIVER_INFO で変えられる）。
ODBC_DRIVER_INFO = "/opt/lab-odbc/driver.json"

#: 既にある SQL Server で、取得・検証・集計を確かめないときの補足（自作データが無いため）。
ODBC_VERIFY_SKIPPED = "既にある SQL Server では確かめない（自作データが無い）"

#: 検証・集計の段で止まったときの補足（接続の誤りと分ける。元のメッセージは出さない）。
ODBC_VERIFY_INPUT_ERROR = "検証条件または集計の入力を確認"


# --- 段で止まったときの補足（検証・集計の段は入力の誤り、ほかは接続の誤りに分類。元のメッセージは出さない）（README.md「確認」）---
def odbc_stage_error(stage: str, message: str) -> str:
    if stage in ("validation", "summary"):
        return ODBC_VERIFY_INPUT_ERROR
    return odbc_classify_error(message)


# --- 止まった段より後に予定していた段に、未実行の判定と理由を書く（README.md「確認」）---
def odbc_skip_after(checks: dict[str, str], details: dict[str, str], stage: str) -> None:
    stages = list(checks)
    for later in stages[stages.index(stage) + 1 :]:
        checks[later] = "SKIP"
        details[later] = f"{stage} で停止"


# --- ノートブックの段の判定・補足・書いた表・台帳の値を入れる入れ物（R では環境。段はすべて FAIL、補足は空から始める）（README.md「確認」）---
@dataclass
class OdbcNotebookFlow:
    root: Path
    run_id: str
    checks: dict[str, str]
    details: dict[str, str]
    artifacts: list[Path] = field(default_factory=list)
    ledger: dict[str, Any] = field(default_factory=dict)
    stopped: bool = False


# --- ノートブックの段の入れ物を作る（README.md「確認」）---
def odbc_notebook_flow(state: repro.RunState, stages: Sequence[str]) -> OdbcNotebookFlow:
    if operation_id := os.environ.get("LAB_RUN_ID"):
        directory = state.root / "outputs" / "repro" / operation_id
        (directory / "notebook-run-id.txt").write_text(state.run_id + "\n", encoding="utf-8")
    checks = dict.fromkeys(stages, "FAIL")
    return OdbcNotebookFlow(state.root, state.run_id, checks, dict.fromkeys(stages, ""))


# --- ノートブックの段を実行し、判定と補足を記録する（失敗時は分類した理由を記録）（../README.md「ノートブック」）---
def odbc_notebook_step(
    flow: OdbcNotebookFlow, stage: str, run: Callable[[], dict[str, Any]]
) -> Any:
    if stage not in flow.checks:
        raise ValueError(f"段の名前が違います: {stage}")
    if flow.stopped:
        return None
    try:
        result = run()
    except Exception as exc:  # noqa: BLE001 - 生のメッセージは出さず、分類だけを補足に書く
        result = {"status": "FAIL", "detail": odbc_stage_error(stage, str(exc))}
    flow.checks[stage] = result["status"]
    flow.details[stage] = result.get("detail") or ""
    if result["status"] != "PASS":
        flow.stopped = True
        odbc_skip_after(flow.checks, flow.details, stage)
    return result.get("value")


# --- 表を outputs/tables/<run_id>/<file> に書き、記録の成果物に載せる印を付ける（README.md「確認」）---
def odbc_notebook_table(
    flow: OdbcNotebookFlow, file: str, columns: Sequence[str], rows: Iterable[Sequence[Any]]
) -> Path:
    path = odbc_write_table(flow.root, flow.run_id, file, columns, rows)
    flow.artifacts.append(path)
    return path


# --- ノートブックの判定を保存し、失敗時は理由を返す（記録はノートブックで閉じる）（../README.md「結果の確認」）---
def odbc_notebook_result(state: repro.RunState, name: str, flow: OdbcNotebookFlow) -> str:
    path = odbc_write_stages(flow.root, flow.run_id, "notebook", flow.checks, flow.details)
    if not flow.checks:
        raise ValueError("ノートブックの段が通りませんでした。")
    failed = [stage for stage, status in flow.checks.items() if status == "FAIL"]
    artifacts = [*flow.artifacts, path]
    lab_render = (
        bool(os.environ.get("LAB_RUN_ID")) and os.environ.get("REPRO_RUN_ID") == flow.run_id
    )
    if failed and lab_render:
        partial = flow.root / "outputs" / "repro" / flow.run_id / "partial" / "tables" / flow.run_id
        partial.parent.mkdir(parents=True, exist_ok=True)
        path.parent.rename(partial)
        artifacts = [partial / artifact.name for artifact in artifacts]
        path = partial / path.name
    state.artifacts.extend(artifacts)
    state.ledger = {
        **state.ledger,
        **flow.ledger,
        **{f"check_{stage}": status for stage, status in flow.checks.items()},
        "result": "FAIL" if failed else "PASS",
    }
    relative = path.relative_to(state.root)
    statuses = list(flow.checks.values())
    odbc_append_result(f"notebook:{name}", statuses, list(flow.checks), relative, state.run_id)
    if not failed:
        return ""
    return (
        f"ノートブックの段が通りませんでした（{','.join(failed)}）。"
        "notebook-checks.csv の補足を見てください。"
    )


# --- イメージの中の版の記録の場所（docker_container_audit が残す。環境変数で変えられる）（README.md「確認」）---
def odbc_image_versions_file() -> Path:
    return Path(os.environ.get("LAB_IMAGE_VERSIONS_FILE", "/opt/python/audit-pylock.toml"))


# --- イメージ内の任意の版記録の SHA-256 を返す（無ければ空）（../README.md「確認」）---
def odbc_file_sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else ""


# --- 確認の記録に残す、イメージの素性（ID・プラットフォーム・tar とその SHA-256・中の版の記録の SHA-256）（README.md「確認」）---
def odbc_image_ledger() -> dict[str, Any]:
    versions = odbc_image_versions_file()
    return {
        "image_id": os.environ.get("LAB_IMAGE_ID", ""),
        "image_platform": os.environ.get("LAB_PLATFORM", ""),
        "image_tar": os.environ.get("LAB_IMAGE_TAR", ""),
        "image_tar_sha256": os.environ.get("LAB_IMAGE_TAR_SHA256", ""),
        "image_record": os.environ.get("LAB_IMAGE_RECORD", ""),
        "image_versions_file": str(versions) if versions.is_file() else "",
        "image_versions_sha256": odbc_file_sha256(versions),
    }


# --- 検査環境を記録する（接続設定が不正なら認証方式は unknown。資格情報は含めない）（../README.md「結果の確認」）---
def odbc_site_ledger() -> dict[str, Any]:
    info_path = Path(os.environ.get("LAB_DRIVER_INFO", ODBC_DRIVER_INFO))
    info = json.loads(info_path.read_text(encoding="utf-8")) if info_path.is_file() else {}
    if info is None or isinstance(info, list):
        info = {}
    version = info.get("version")
    try:
        extra: dict[str, str] | None = odbc_extra()
    except ValueError:
        extra = None
    auth = "unknown" if extra is None else ("trusted" if odbc_trusted(extra) else "password")
    return {
        "driver_source": os.environ.get("LAB_DRIVER_SOURCE", ""),
        "driver_name": odbc_settings()["driver"],
        "driver_version": "" if version is None else version,
        "driver_info_sha256": odbc_file_sha256(info_path),
        "sql_server": os.environ.get("LAB_SQL_KIND", ""),
        "auth": auth,
        "kerberos": "yes" if os.environ.get("KRB5CCNAME") else "no",
        "extra_keys": ",".join(extra or {}),
    }


# --- 確認の結果を outputs/tables/<run_id>/ の CSV に書き、書いたファイルを返す（記録の成果物に載せる）（README.md「確認」）---
def odbc_verify_outputs(
    root: Path,
    run_id: str,
    checks: dict[str, str],
    details: dict[str, str],
    validation: dict | None = None,
    totals: list[tuple[str, int, int]] | None = None,
) -> list[Path]:
    paths = [odbc_write_stages(root, run_id, "verify", checks, details)]
    directory = paths[0].parent
    if validation is not None:
        table = odbc_validation_table(validation)
        paths.append(odbc_write_table(root, run_id, "validation-checks.csv", *table))
    if totals is not None:
        paths.append(odbc_write_table(root, run_id, "summary.csv", FIXTURE_SUMMARY_COLUMNS, totals))
    preflight = os.environ.get("LAB_PREFLIGHT_FILE", "")
    if preflight and (root / preflight).is_file():
        source = root / preflight
        destination = directory / "preflight.csv"
        if source.resolve() != destination.resolve():
            shutil.copyfile(source, destination)
        paths.append(destination)
    return paths


# --- 接続から集計までを確かめ、判定を保存する（記録は tools/verify.py で始めて閉じる）（../README.md「確認」）---
def odbc_verify(state: repro.RunState, cfg: dict[str, Any]) -> str:
    root = state.root
    full = os.environ.get("LAB_VERIFY_SCOPE", "full") != "connection"
    checks = dict.fromkeys(("connection", "extract", "validation", "summary"), "FAIL")
    details = dict.fromkeys(checks, "")
    if not full:
        checks.update(dict.fromkeys(("extract", "validation", "summary"), "SKIP"))
        details.update(dict.fromkeys(("extract", "validation", "summary"), ODBC_VERIFY_SKIPPED))
    n_rows = None
    validation = None
    totals = None
    server = {"sql_server_version": "", "sql_server_edition": ""}
    error = None
    stage = "connection"

    # --- 期待値を読めないときも、既に出た集計を CSV に残す（README.md「確認」）---
    def keep_totals(value: list[tuple[str, int, int]]) -> None:
        nonlocal totals
        totals = value

    try:
        result = odbc_stage_connection(lambda status: checks.update(connection=status))
        server = result["value"]
        if full:
            stage = "extract"
            extract = cfg["extract"]
            sql = (root / extract["query"]).read_text(encoding="utf-8")
            params = extract.get("params")
            if params is not None and not isinstance(params, (list, tuple)):
                raise ValueError("params はリストにしてください。")
            result = odbc_stage_extract(
                sql, [] if params is None else params, extract["batch_size"]
            )
            checks[stage], details[stage] = result["status"], result["detail"]
            columns, rows = result["value"]
            n_rows = len(rows)
            stage = "validation"
            result = odbc_stage_validation(columns, rows, root / extract["validation"])
            checks[stage], details[stage] = result["status"], result["detail"]
            validation = result["value"]["validation"]
            stage = "summary"
            result = odbc_stage_summary(columns, rows, keep_totals)
            checks[stage], details[stage] = result["status"], result["detail"]
    except Exception as exc:  # noqa: BLE001 - 生のメッセージは出さず、分類だけを記録する
        error = odbc_stage_error(stage, str(exc))
        details[stage] = error
        if full:
            checks[stage] = "FAIL"
            odbc_skip_after(checks, details, stage)
    failed = [name for name, value in checks.items() if value == "FAIL"]
    outputs = odbc_verify_outputs(root, state.run_id, checks, details, validation, totals)
    state.artifacts.extend(outputs)
    odbc_append_result(
        "verify", list(checks.values()), list(checks), outputs[0].relative_to(root), state.run_id
    )
    state.ledger = {
        **odbc_image_ledger(),
        **odbc_site_ledger(),
        **server,
        **{f"check_{name}": value for name, value in checks.items()},
        "n_rows": n_rows,
        "database": odbc_settings()["database"],
        "result": "FAIL" if failed else "PASS",
    }
    if not failed:
        return ""
    return f"確認に失敗しました（{','.join(failed)}）" + (f"。{error}" if error else "")
