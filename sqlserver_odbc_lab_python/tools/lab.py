# --- 検査・実行のコンテナでラボの操作を実行する（対：tools/lab.R、README.md「使い方」）---
from __future__ import annotations

import argparse
import os
import sys
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import Any

from lab_common import (
    lab_compose,
    lab_existing_server,
    lab_message,
    lab_operation_stage,
    lab_root_check,
    lab_row,
    lab_run_stages,
    lab_runner_check,
)
from lab_image import lab_images, lab_preflight_rows, lab_write_preflight
from lab_mounts import lab_driver, lab_kerberos, lab_preflight_driver_rows, lab_quarto
from lab_sqlserver import (
    lab_db_load_fixture,
    lab_db_start,
    lab_db_stop,
    lab_network,
    lab_password,
    lab_readonly_login,
    lab_reuse_sql_password,
    lab_run_with_server,
    lab_server_check,
)

#: 解析環境のコンテナに渡す、接続の設定の名前。
LAB_CONNECTION_ENV = (
    "LAB_SQL_USER",
    "LAB_ODBC_DRIVER",
    "LAB_TRUST_SERVER_CERTIFICATE",
    "LAB_ODBC_EXTRA",
)

#: 通しの描画で実行するノートブック。
LAB_NOTEBOOK = "notebooks/odbc-flow.qmd"


# --- イメージとドライバーを選び、事前検査の結果を記録する（README.md「確認」）---
def lab_prepare(
    *, server: bool = False, check_driver: bool = True, render: bool = False
) -> dict[str, Any]:
    lab_operation_stage("preflight")
    lab_root_check()
    try:
        image = lab_images()
    except Exception as exc:
        lab_write_preflight([lab_row("image", "イメージ", "FAIL", str(exc))])
        raise
    try:
        rows = lab_preflight_rows(image, server=server, render=render)
    except Exception as exc:
        rows = [lab_row("image", "イメージの中の検査", "FAIL", str(exc))]
    driver = None
    quarto = None
    if not any(row[2] == "FAIL" for row in rows):
        try:
            driver = lab_driver(image)
        except Exception as exc:
            rows.append(lab_row("driver", "ドライバー一式", "FAIL", str(exc)))
        if render:
            try:
                quarto = lab_quarto(image)
            except Exception as exc:
                rows.append(lab_row("quarto", "Quarto 一式", "FAIL", str(exc)))
        if driver is not None and check_driver:
            try:
                rows += lab_preflight_driver_rows(image, driver, quarto)
            except Exception as exc:
                rows.append(lab_row("driver", "差し込んだ状態の検査", "FAIL", str(exc)))
    try:
        kerberos = lab_kerberos()
    except Exception as exc:
        kerberos = lab_row("site", "Kerberos", "FAIL", str(exc))
    if kerberos is not None:
        rows.append(kerberos)
    path = lab_write_preflight(rows)
    failed = [row[1] for row in rows if row[2] == "FAIL"]
    if failed:
        raise RuntimeError(
            f"{image['tag']} の事前検査で足りないもの: {'、'.join(failed)}（結果: {path}）"
        )
    return {"image": image, "driver": driver, "quarto": quarto, "preflight": path}


# --- 解析コンテナに渡す環境変数の名前を集める（../README.md「使い方」）---
def lab_env_args(names: Sequence[str]) -> list[str]:
    return [part for name in names if os.environ.get(name) for part in ("-e", name)]


# --- 解析環境を起こす（README.md「使い方」）---
def lab_start() -> None:
    local_client = os.environ.get("LAB_LOCAL_CLIENT") == "1"
    has_token = bool(os.environ.get("LAB_JUPYTER_TOKEN"))
    if not local_client and not has_token:
        raise RuntimeError("LAB_JUPYTER_TOKEN を設定してください。")
    passwordless = local_client and not has_token
    os.environ["LAB_BROWSER_NO_AUTH"] = "1" if passwordless else "0"
    lab_prepare(server=True)

    # --- ローカルの使い捨て SQL Server 用のパスワードを用意してから起動する（README.md「使い方」）---
    def start_db() -> None:
        if local_client and os.environ.get("LAB_SQL_STORAGE", "ephemeral") == "ephemeral":
            lab_reuse_sql_password()
            lab_password()
        lab_db_start()

    stages: list[tuple[str, Callable[[], Any]]] = [
        ("network", lab_network) if lab_existing_server() else ("db-start", start_db)
    ]
    stages.append(
        ("container", lambda: lab_compose(["up", "-d", "--wait", "--wait-timeout", "180"]))
    )
    lab_run_stages("lab-start", stages)
    port = os.environ.get("LAB_JUPYTER_PORT", "18888")
    url = f"http://127.0.0.1:{port}/lab"
    lab_message(
        f"{url} をブラウザで開いてください。"
        if passwordless
        else f"{url} をブラウザで開き、トークンを入れてください。"
    )


# --- 解析環境を止める（README.md「使い方」）---
def lab_stop() -> None:
    lab_compose(["down"])


# --- 接続・権限・型の検査や診断を実行する（../README.md「使い方」）---
def lab_check(*, diagnose: bool = False, readonly: bool = False, types: bool = False) -> None:
    if sum((diagnose, readonly, types)) > 1:
        raise ValueError("diagnose・readonly・types は 1 つだけ指定してください。")
    lab_prepare(check_driver=not diagnose)
    mode = (
        "--diagnose"
        if diagnose
        else "--readonly-check"
        if readonly
        else "--types-check"
        if types
        else "--check"
    )

    # --- 検査のコンテナを走らせる（渡す接続の設定は、走らせるときに決める。readonly-login の後の利用者を渡すため）（../README.md「使い方」）---
    def container() -> None:
        if os.environ.get("LAB_LOCAL_CLIENT") == "1":
            lab_reuse_sql_password()
        lab_compose(
            [
                "run",
                "--rm",
                *lab_env_args(("LAB_RUN_ID", *LAB_CONNECTION_ENV)),
                "--entrypoint",
                "python3",
                "jupyter",
                "tools/check.py",
                mode,
            ]
        )

    stages: list[tuple[str, Callable[[], Any]]] = [("network", lab_network)]
    if readonly and not lab_existing_server() and not os.environ.get("LAB_SQL_USER"):
        stages.append(("readonly-login", lab_readonly_login))
    stages.append(("container", container))
    lab_run_stages("lab-" + mode.removeprefix("--"), stages)


# --- 単体テストを実行し、結果を CSV に記録する（README.md「テスト」）---
def lab_test() -> None:
    lab_prepare(check_driver=False)
    run = [
        "run",
        "--rm",
        *lab_env_args(("LAB_RUN_ID",)),
        "--entrypoint",
        "python3",
        "jupyter",
        "tools/run_tests.py",
    ]
    lab_run_stages("lab-test", [("network", lab_network), ("container", lambda: lab_compose(run))])


#: 確認と描画に渡す、実行記録用の環境変数の名前。
LAB_RECORD_ENV = (
    "LAB_IMAGE_ID",
    "LAB_PLATFORM",
    "LAB_IMAGE_TAR",
    "LAB_IMAGE_TAR_SHA256",
    "LAB_IMAGE_RECORD",
    "LAB_VERIFY_SCOPE",
    "LAB_SQL_KIND",
    "LAB_DRIVER_SOURCE",
    "LAB_PREFLIGHT_FILE",
    "LAB_DATA_VERSION",
)


# --- イメージと確認範囲を記録用の環境変数に設定する（README.md「確認」）---
def lab_record_env(image: dict[str, Any], existing: bool) -> None:
    os.environ["LAB_IMAGE_ID"] = image["digest"]
    os.environ["LAB_IMAGE_TAR"] = image["tar"].name
    os.environ["LAB_IMAGE_TAR_SHA256"] = image["sha256"]
    os.environ["LAB_VERIFY_SCOPE"] = "connection" if existing else "full"


# --- SQL Server を用意し、通しの確認を実行する（README.md「確認」）---
def lab_verify(*, keep: bool = False) -> None:
    lab_operation_stage("server-settings")
    existing = lab_server_check(keep=keep)
    prepared = lab_prepare()
    image = prepared["image"]
    lab_record_env(image, existing)
    run = [
        "run",
        "--rm",
        *lab_env_args(("LAB_RUN_ID", "REPRO_RUN_ID", *LAB_RECORD_ENV, *LAB_CONNECTION_ENV)),
        "--entrypoint",
        "python3",
        "jupyter",
        "tools/verify.py",
    ]
    lab_run_with_server("lab-verify", existing, lambda: lab_compose(run), keep)
    lab_message(
        f"[lab] 確認できました: {image['tar'].name}（{image['platform']}・ドライバーは "
        f"{prepared['driver']['source']}・SQL Server は {os.environ['LAB_SQL_KIND']}）"
    )


# --- SQL Server を用意し、通しのノートブックを描画する（README.md「ノートブック」）---
def lab_notebook(*, keep: bool = False) -> None:
    lab_operation_stage("server-settings")
    existing = lab_server_check(keep=keep)
    prepared = lab_prepare(render=True)
    lab_record_env(prepared["image"], existing)
    user_sql = bool(os.environ.get("LAB_USER_SQL_STATUS"))
    code = (
        "import sys, repro\n"
        "try:\n"
        f"    repro.render({LAB_NOTEBOOK!r})\n"
        "except Exception as exc:\n"
        "    sys.exit(f'Error: {exc}')\n"
    )

    # --- コンテナでノートブックを描画する（README.md「ノートブック」）---
    def container() -> None:
        env = ("LAB_RUN_ID", *LAB_RECORD_ENV, *LAB_CONNECTION_ENV)
        if user_sql:
            env += ("LAB_USER_SQL_STATUS", "LAB_USER_SQL_INPUTS")
            script = str(Path(os.environ["LAB_USER_SQL_INPUTS"]) / "render.sh")
            temp = f"TMPDIR={os.environ['LAB_USER_SQL_TMPDIR']}"
            check_code = (
                "import json, sys, repro\n"
                "try:\n"
                "    path = repro.render(sys.argv[1]) / 'report.json'\n"
                "    report = json.loads(path.read_text(encoding='utf-8'))\n"
                "    report['source_notebook'] = 'notebooks/user-sql-check.qmd'\n"
                "    path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\\n',"
                " encoding='utf-8')\n"
                "except Exception as exc:\n"
                "    sys.exit(f'Error: {exc}')\n"
            )
            run = [
                "run",
                "--rm",
                *lab_env_args(env),
                "-e",
                temp,
                "--entrypoint",
                "sh",
                "jupyter",
                script,
                "python3",
                "-c",
                check_code,
            ]
            lab_compose(run, extra_file=os.environ["LAB_USER_SQL_COMPOSE"])
            return
        run = ["run", "--rm", *lab_env_args(env), "--entrypoint", "python3", "jupyter", "-c", code]
        lab_compose(run)

    lab_run_with_server("lab-notebook", existing, container, keep)
    lab_message("[lab] ノートブックを描きました。")


#: 操作名と実行する関数の対応。
LAB_ACTIONS: dict[str, Callable[..., Any]] = {
    "db-start": lab_db_start,
    "db-load-fixture": lab_db_load_fixture,
    "db-stop": lab_db_stop,
    "start": lab_start,
    "stop": lab_stop,
    "check": lab_check,
    "diagnose": lambda: lab_check(diagnose=True),
    "readonly-check": lambda: lab_check(readonly=True),
    "types-check": lambda: lab_check(types=True),
    "test": lab_test,
    "verify": lab_verify,
    "notebook": lab_notebook,
}


# --- 引数を読み、ラボの操作を実行する（README.md「使い方」）---
def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="仮想 SQL Server と、届いた解析環境の操作")
    parser.add_argument("action", choices=list(LAB_ACTIONS))
    parser.add_argument(
        "--keep", action="store_true", help="verify・notebook の後も SQL Server を止めない"
    )
    args = parser.parse_args(argv)
    keeps = args.action in ("verify", "notebook")
    if args.keep and not keeps:
        parser.error("--keep は verify と notebook だけに使えます。")
    try:
        lab_runner_check()
        if keeps:
            LAB_ACTIONS[args.action](keep=args.keep)
        else:
            LAB_ACTIONS[args.action]()
    except Exception as exc:  # noqa: BLE001
        print(f"Error: {exc}", file=sys.stderr, flush=True)
        return 1
    return 0


# --- 解析イメージの取り込み前に、記録層から実行 ID を受け取る（README.md「結果の確認」）---
def print_run_id(name: str) -> None:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
    from repro import new_run_id

    print(new_run_id(name))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--new-run-id":
        print_run_id(sys.argv[2])
    else:
        raise SystemExit(main())
