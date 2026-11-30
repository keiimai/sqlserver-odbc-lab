# --- ドライバー・Quarto・Kerberos を用意して検査する（対：tools/lab-mounts.R、../README.md「差し込むもの」）---
from __future__ import annotations

import csv
import json
import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any

from lab_common import lab_append_result, lab_eula_check, lab_message, lab_row
from lab_image import lab_image_path, lab_image_sh

#: ドライバー一式を差し込む、コンテナの中の場所（../README.md「差し込むもの」）。
LAB_ODBC_HOME = "/opt/lab-odbc"

#: Quarto 一式を差し込む、コンテナの中の場所（../README.md「Quarto 一式」）。
LAB_QUARTO_HOME = "/opt/lab-quarto"


# --- ドライバーと Quarto を差し込む引数を組み立てる（../README.md「差し込むもの」）---
def lab_driver_args(driver: dict[str, Any], quarto: dict[str, Any] | None = None) -> list[str]:
    return [
        "-v",
        f"{driver['dir'] / 'opt' / 'microsoft'}:/opt/microsoft:ro",
        "-v",
        f"{driver['dir']}:{LAB_ODBC_HOME}:ro",
        *(["-v", f"{quarto['dir']}:{LAB_QUARTO_HOME}:ro"] if quarto else []),
        "-e",
        f"ODBCSYSINI={LAB_ODBC_HOME}/etc",
        "-e",
        f"LD_LIBRARY_PATH={LAB_ODBC_HOME}/lib",
        "-e",
        f"PATH={f'{LAB_QUARTO_HOME}/bin:' if quarto else ''}{LAB_ODBC_HOME}/bin:{driver['path']}",
    ]


# --- 一式を作る際の検査結果を一覧に追記する（../README.md「一式をラボで作る」）---
def lab_record_build(directory: Path, kind: str = "driver-build") -> None:
    checks = directory / "build-checks.csv"
    if run_id := os.environ.get("LAB_RUN_ID"):
        tables = Path("outputs") / "tables" / run_id
        records = Path("outputs") / "repro" / run_id
        tables.mkdir(parents=True, exist_ok=True)
        records.mkdir(parents=True, exist_ok=True)
        info = directory / f"{kind.removesuffix('-build')}.json"
        if info.is_file():
            shutil.copyfile(info, records / info.name)
        if checks.is_file():
            checks = Path(shutil.copyfile(checks, tables / f"{kind}.csv"))
    if checks.is_file():
        with checks.open(encoding="utf-8-sig", newline="") as source:
            rows = list(csv.DictReader(source))
        lab_append_result(kind, [r["status"] for r in rows], [r["check"] for r in rows], checks)
    else:
        lab_append_result(kind, ["PASS"], ["build"], directory)


# --- 差し込み一式を作り、実行 ID でたどれるログを残す（README.md「結果の確認」）---
def lab_run_build(script: Path, platform: str, dest: Path, kind: str) -> bool:
    args = ["bash", str(script), platform, str(dest)]
    path: str | Path = ""
    if directory := os.environ.get("LAB_OPERATION_DIR"):
        log = Path(directory) / f"{kind}.log"
        with log.open("wb") as output:
            built = subprocess.run(args, stdout=output, stderr=subprocess.STDOUT, check=False)
        lab_message(log.read_text(encoding="utf-8", errors="replace").rstrip("\n"))
        path = Path("outputs") / "repro" / os.environ["LAB_RUN_ID"] / log.name
    else:
        built = subprocess.run(args, check=False)
    if built.returncode == 0:
        return True
    lab_append_result(kind, ["FAIL"], [script.name], path)
    return False


# --- サイトのドライバー一式を使うか、ラボで用意する（../README.md「差し込むもの」）---
def lab_driver(image: dict[str, Any]) -> dict[str, Any]:
    given = os.environ.get("LAB_ODBC_DRIVER_DIR", "")
    source = "site" if given else "lab"
    if given:
        directory = Path(given)
    else:
        mounts = Path(os.environ.get("LAB_MOUNTS_DIR", Path("_tmp") / "mounts"))
        directory = mounts / "odbc-driver" / image["platform"].replace("/", "-")
        if not (directory / "driver.json").is_file():
            lab_eula_check()
            lab_message(
                f"[lab] {image['platform']} の ODBC ドライバー一式を作ります（サイトの代わり）。"
            )
            scripts = Path(os.environ.get("LAB_MOUNTS_DIR", Path("..") / "mounts"))
            script = scripts / "build-odbc-driver.sh"
            directory.parent.mkdir(parents=True, exist_ok=True)
            if not lab_run_build(script, image["platform"], directory.resolve(), "driver-build"):
                raise RuntimeError("ODBC ドライバー一式を作れませんでした。")
            lab_record_build(directory)
    if not (
        (directory / "etc" / "odbcinst.ini").is_file()
        and (directory / "opt" / "microsoft").is_dir()
    ):
        raise RuntimeError(
            f"{directory} はドライバー一式の形ではありません"
            "（etc/odbcinst.ini と opt/microsoft/ が要る。→ ../README.md「差し込むもの」）。"
        )
    driver = {"dir": directory.resolve(), "source": source, "path": lab_image_path(image)}
    os.environ["LAB_ODBC_DRIVER_MOUNT"] = str(driver["dir"])
    os.environ["LAB_IMAGE_PATH"] = driver["path"]
    os.environ["LAB_DRIVER_SOURCE"] = source
    return driver


# --- サイトの Quarto 一式を使うか、ラボで用意する（../README.md「Quarto 一式」）---
def lab_quarto(image: dict[str, Any]) -> dict[str, Any]:
    given = os.environ.get("LAB_QUARTO_DIR", "")
    source = "site" if given else "lab"
    if given:
        directory = Path(given)
    else:
        mounts = Path(os.environ.get("LAB_MOUNTS_DIR", Path("_tmp") / "mounts"))
        directory = mounts / "quarto" / image["platform"].replace("/", "-")
        if not (directory / "quarto.json").is_file():
            lab_message(
                f"[lab] {image['platform']} の Quarto 一式を用意します（公式の配布物から）。"
            )
            directory.parent.mkdir(parents=True, exist_ok=True)
            scripts = Path(os.environ.get("LAB_MOUNTS_DIR", Path("..") / "mounts"))
            script = scripts / "build-quarto.sh"
            if not lab_run_build(script, image["platform"], directory.resolve(), "quarto-build"):
                raise RuntimeError("Quarto 一式を用意できませんでした。")
            lab_record_build(directory, "quarto-build")
    if not (directory / "bin" / "quarto").is_file():
        raise RuntimeError(
            f"{directory} は Quarto 一式の形ではありません（bin/quarto が要る。→ ../README.md「差し込むもの」）。"
        )
    info = directory / "quarto.json"
    version = (
        json.loads(info.read_text(encoding="utf-8")).get("version") if info.is_file() else None
    )
    quarto = {"dir": directory.resolve(), "source": source, "version": version}
    os.environ["LAB_QUARTO_MOUNT"] = str(quarto["dir"])
    return quarto


# --- 差し込んだドライバーと Quarto が動くか確かめる（../README.md「差し込むもの」）---
def lab_preflight_driver_rows(
    image: dict[str, Any], driver: dict[str, Any], quarto: dict[str, Any] | None = None
) -> list[tuple[str, ...]]:
    ini = (driver["dir"] / "etc" / "odbcinst.ini").read_text(encoding="utf-8").splitlines()
    names = [line[1:-1] for line in ini if line.startswith("[") and line.endswith("]")]
    files = [line.split("=", 1)[1].strip() for line in ini if re.match(r"^Driver\s*=", line)]
    wanted = os.environ.get("LAB_ODBC_DRIVER") or (names[0] if names else "")
    ssl = "共有ライブラリ: libssl.so.3（ドライバーが暗号化に使う）"
    registered = f"ODBC ドライバーの登録: {wanted}"
    runs = "Quarto（差し込んだ一式が動くか）"
    script = "".join(
        f"ldd '{path}' 2>&1 | awk '/not found/{{print \"共有ライブラリ:\", $1}}'; "
        for path in files
    ) + (
        f"ls {LAB_ODBC_HOME}/lib/libssl.so.3 >/dev/null 2>&1 || ldconfig -p 2>/dev/null | "
        f"grep -q 'libssl[.]so[.]3 ' || echo '{ssl}'; "
        "python3 -c 'import sys, pyodbc; "
        'sys.argv[1] in pyodbc.drivers() or print("ODBC ドライバーの登録:", sys.argv[1])\' '
        f"'{wanted}'"
        + (
            f"; {LAB_QUARTO_HOME}/bin/quarto --version >/dev/null 2>&1 || echo '{runs}'"
            if quarto
            else ""
        )
    )
    lines = [line.strip() for line in lab_image_sh(image, script, lab_driver_args(driver, quarto))]
    missing = list(dict.fromkeys(line for line in lines if line))
    info = driver["dir"] / "driver.json"
    version = (
        json.loads(info.read_text(encoding="utf-8")).get("version") if info.is_file() else None
    )
    libraries = [line for line in missing if line not in (ssl, registered, runs)]
    return [
        lab_row(
            "driver",
            "ドライバー一式",
            "PASS",
            "・".join(p for p in (driver["source"], version) if p),
        ),
        *(
            [lab_row("driver", line, "FAIL") for line in libraries]
            or [lab_row("driver", "共有ライブラリ（ldd）", "PASS", "・".join(files))]
        ),
        *(
            lab_row("driver", item, "FAIL" if item in missing else "PASS")
            for item in (ssl, registered)
        ),
        *(
            [
                lab_row(
                    "quarto",
                    runs,
                    "FAIL" if runs in missing else "PASS",
                    "・".join(p for p in (quarto["source"], quarto["version"]) if p),
                )
            ]
            if quarto
            else []
        ),
    ]


# --- Kerberos の設定とチケットの差し込みを用意する（../README.md「Windows 認証」）---
def lab_kerberos() -> tuple[str, str, str, str] | None:
    conf = os.environ.get("LAB_KRB5_CONF", "")
    cache = os.environ.get("LAB_KRB5_CCACHE", "")
    if not conf and not cache:
        os.environ.pop("LAB_KRB5_CONF_MOUNT", None)
        os.environ.pop("LAB_KRB5_CCACHE_MOUNT", None)
        return None
    if not conf or not cache:
        raise RuntimeError("LAB_KRB5_CONF と LAB_KRB5_CCACHE は両方を設定してください。")
    missing = [path for path in (conf, cache) if not Path(path).is_file()]
    if missing:
        raise RuntimeError(f"Kerberos のファイルがありません: {'・'.join(missing)}")
    os.environ["LAB_KRB5_CONF_MOUNT"] = str(Path(conf).resolve())
    os.environ["LAB_KRB5_CCACHE_MOUNT"] = str(Path(cache).resolve())
    return lab_row("site", "Kerberos", "PASS", "krb5.conf・チケット")
