# --- SQL Server の接続先を確かめ、起動・登録・停止を行う（対：tools/lab-sqlserver.R、README.md「確認」）---
from __future__ import annotations

import contextlib
import os
import secrets
import subprocess
from collections.abc import Callable
from typing import Any

from lab_common import (
    LAB_NETWORK,
    lab_compose,
    lab_eula_check,
    lab_existing_server,
    lab_run_stages,
    lab_runner_check,
    lab_trusted,
)

#: ラボの SQL Server で readonly-check に使う、読み取り専用の利用者（../sqlserver/sql/readonly-login.sql）。
LAB_READONLY_USER = "lab_reader"


# --- SQL Server と解析環境の外部ネットワークを用意する（README.md「使い方」）---
def lab_network() -> None:
    lab_runner_check()
    found = subprocess.run(
        ["docker", "network", "inspect", LAB_NETWORK], capture_output=True, check=False
    )
    created = found.returncode == 0 or (
        subprocess.run(["docker", "network", "create", LAB_NETWORK], check=False).returncode == 0
    )
    if not created:
        raise RuntimeError(f"docker network create {LAB_NETWORK} が失敗しました。")


# --- ラボの SQL Server を起こす（../sqlserver/README.md）---
def lab_db_start() -> None:
    lab_eula_check()
    if not os.environ.get("LAB_SQL_PASSWORD"):
        raise RuntimeError(
            "LAB_SQL_PASSWORD を設定してください（SQL Server の sa のパスワードになる）。"
        )
    lab_network()
    lab_compose(["up", "-d", "--wait", "--wait-timeout", "300"], db=True)


# --- ラボの SQL Server に自作データを登録する（../sqlserver/README.md）---
def lab_db_load_fixture() -> None:
    lab_compose(["exec", "-T", "sqlserver", "lab-load-fixture"], db=True)


# --- ラボの SQL Server を止める（../sqlserver/README.md「データを残す」）---
def lab_db_stop() -> None:
    lab_compose(["down"], db=True)


# --- 読み取り専用の利用者を作り、接続に使う（../sqlserver/README.md）---
def lab_readonly_login() -> None:
    os.environ["LAB_SQL_READONLY_PASSWORD"] = lab_random_password()
    lab_compose(
        ["exec", "-T", "-e", "LAB_SQL_READONLY_PASSWORD", "sqlserver", "lab-readonly-login"],
        db=True,
    )
    os.environ["LAB_SQL_USER"] = LAB_READONLY_USER
    os.environ["LAB_SQL_PASSWORD"] = os.environ["LAB_SQL_READONLY_PASSWORD"]


# --- SQL Server 用の一時パスワードを作る（README.md「確認」）---
def lab_random_password() -> str:
    return "Aa1!" + secrets.token_hex(16)


# --- パスワードが指定されていなければ用意する（README.md「確認」）---
def lab_password() -> None:
    if not os.environ.get("LAB_SQL_PASSWORD"):
        os.environ["LAB_SQL_PASSWORD"] = lab_random_password()


# --- 起動済みのラボの SQL Server から接続用のパスワードを引き継ぐ（README.md「使い方」）---
def lab_reuse_sql_password() -> None:
    if lab_existing_server() or os.environ.get("LAB_SQL_PASSWORD"):
        return
    try:
        output = lab_compose(
            ["exec", "-T", "sqlserver", "printenv", "MSSQL_SA_PASSWORD"], db=True, capture=True
        )
    except RuntimeError:
        return
    password = (output or "").rstrip("\n")
    if password:
        os.environ["LAB_SQL_PASSWORD"] = password


# --- SQL Server の接続に必要な設定を確かめる（README.md「確認」）---
def lab_server_check(*, keep: bool = False) -> bool:
    existing = lab_existing_server()
    if not existing:
        lab_eula_check()
        if (keep or os.environ.get("LAB_SQL_STORAGE") == "persistent") and not os.environ.get(
            "LAB_SQL_PASSWORD"
        ):
            raise RuntimeError(
                "データを残す設定（LAB_SQL_STORAGE=persistent）か --keep で、ラボの SQL Server を使うときは、"
                "LAB_SQL_PASSWORD を設定してください。"
            )
    if existing and not lab_trusted() and not os.environ.get("LAB_SQL_PASSWORD"):
        raise RuntimeError("既にある SQL Server に繋ぐので、LAB_SQL_PASSWORD を設定してください。")
    os.environ["LAB_SQL_KIND"] = "existing" if existing else "lab"
    return existing


# --- 接続先に応じて SQL Server の準備手順を組む（README.md「確認」）---
def lab_server_stages(
    existing: bool, started: Callable[[], None]
) -> list[tuple[str, Callable[[], Any]]]:
    if existing:
        return [("network", lab_network)]

    # --- ラボの SQL Server を起こす（起こしかけたことを先に知らせる）（README.md「確認」）---
    def db_start() -> None:
        started()
        lab_db_start()

    return [
        ("password", lab_password),
        ("db-start", db_start),
        ("db-load-fixture", lab_db_load_fixture),
    ]


# --- SQL Server を用意して処理を走らせ、必要に応じて停止する（README.md「確認」）---
def lab_run_with_server(
    kind: str, existing: bool, container: Callable[[], Any], keep: bool
) -> None:
    started = False

    # --- ラボの SQL Server を起こしかけたことを覚える（README.md「確認」）---
    def mark() -> None:
        nonlocal started
        started = True

    stages = [*lab_server_stages(existing, mark), ("container", container)]
    try:
        lab_run_stages(kind, stages)
    finally:
        if started and not keep:
            with contextlib.suppress(Exception):
                lab_db_stop()
