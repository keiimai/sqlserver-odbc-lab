# --- イメージを選び、送り手の記録と中身を確かめる（対：tools/lab-image.R、../README.md「受け取るイメージ」）---
from __future__ import annotations

import json
import os
import re
import subprocess
import tarfile
from collections.abc import Sequence
from datetime import datetime
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

from lab_common import (
    LAB_LANGUAGE,
    lab_append_result,
    lab_message,
    lab_row,
    lab_sha256,
    lab_timezone,
    lab_write_csv,
)

#: イメージに要る Python のモジュールと、その配布物の名前（事前検査で確かめる。../README.md「イメージに要るもの」）。
LAB_MODULES = {
    "pyodbc": "pyodbc",
    "yaml": "pyyaml",
    "numpy": "numpy",
    "threadpoolctl": "threadpoolctl",
}

#: 事前検査 1 で有無を見る git（無ければ WARN。記録層が git_commit・git_dirty を何も言わずに空にするため）。
LAB_GIT_ITEM = "git（記録層がコードの版を残すのに使う）"

#: ノートブックを描くときに、さらに要る Python のモジュールと配布物の名前（Quarto は、差し込む一式を事前検査 2 で確かめる）。
LAB_RENDER_MODULES = {"nbformat": "nbformat", "nbclient": "nbclient", "ipykernel": "ipykernel"}

#: イメージに PATH が無いときの既定（Debian・Ubuntu）。
LAB_DEFAULT_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

#: 目次の項目のうち、イメージのマニフェストを指すものの種類。
LAB_MANIFEST_TYPES = (
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json",
)


# --- tar に含まれる JSON を読む（../README.md「イメージの置き方」）---
def lab_tar_json(archive: tarfile.TarFile, member: str) -> Any:
    try:
        handle = archive.extractfile(member)
    except KeyError:
        return None
    return json.load(handle) if handle is not None else None


# --- 目次またはイメージの設定からプラットフォームを読む（../README.md「イメージの置き方」）---
def lab_tar_platform(archive: tarfile.TarFile, entry: dict[str, Any]) -> str | None:
    platform = entry.get("platform")
    if not platform:
        # --- digest のブロブの場所（../README.md「イメージの置き方」）---
        def blob(digest: str) -> str:
            return "blobs/sha256/" + digest.removeprefix("sha256:")

        manifest = lab_tar_json(archive, blob(entry["digest"])) or {}
        config_digest = (manifest.get("config") or {}).get("digest")
        platform = (lab_tar_json(archive, blob(config_digest)) if config_digest else None) or {}
    os_name, arch = platform.get("os"), platform.get("architecture")
    if not os_name or not arch or arch == "unknown":
        return None
    return f"{os_name}/{arch}"


# --- tar の中の目次から、タグ・プラットフォーム・マニフェストの digest を読む（../README.md「イメージの置き方」）---
def lab_tar_info(tar: Path) -> dict[str, Any]:
    with tarfile.open(tar) as archive:
        index = lab_tar_json(archive, "index.json")
        if index is None:
            raise RuntimeError(
                f"{tar.name} に index.json がありません（docker save で作った tar を置いてください）。"
            )
        entries = [
            e for e in index.get("manifests", []) if e.get("mediaType") in LAB_MANIFEST_TYPES
        ]
        found = [(e, p) for e in entries if (p := lab_tar_platform(archive, e)) is not None]
        if len(found) != 1:
            raise RuntimeError(
                f"{tar.name} には、プラットフォームが 1 つのイメージを入れてください"
                "（docker save --platform で作る）。"
            )
        entry, platform = found[0]
        tag = (entry.get("annotations") or {}).get("io.containerd.image.name")
        if not tag:
            repo_tags = ((lab_tar_json(archive, "manifest.json") or [{}])[0]).get("RepoTags") or []
            tag = repo_tags[0] if repo_tags else None
    if not tag:
        raise RuntimeError(f"{tar.name} にタグがありません。")
    return {
        "tar": tar,
        "tag": re.sub(r"^docker\.io/library/", "", tag),
        "platform": platform,
        "digest": entry["digest"],
    }


# --- 手元にあるイメージの ID を調べる（../README.md「イメージの置き方」）---
def lab_image_id(tag: str, platform: str) -> str | None:
    found = subprocess.run(
        ["docker", "image", "inspect", "--platform", platform, "--format", "{{.Id}}", tag],
        capture_output=True,
        text=True,
        check=False,
    )
    return found.stdout.strip() if found.returncode == 0 else None


# --- イメージの PATH（ドライバー一式の道具を前に足すため。無ければ Debian/Ubuntu の既定）（../README.md「差し込むもの」）---
def lab_image_path(image: dict[str, Any]) -> str:
    found = subprocess.run(
        [
            "docker",
            "image",
            "inspect",
            "--platform",
            image["platform"],
            "--format",
            "{{range .Config.Env}}{{println .}}{{end}}",
            image["tag"],
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    paths = [line[5:] for line in found.stdout.splitlines() if line.startswith("PATH=")]
    return paths[0] if found.returncode == 0 and paths and paths[0] else LAB_DEFAULT_PATH


# --- イメージの中で sh を走らせ、出力の行を返す（extra は docker run に足す引数）（../README.md「イメージに要るもの」）---
def lab_image_sh(image: dict[str, Any], script: str, extra: Sequence[str] = ()) -> list[str]:
    found = subprocess.run(
        [
            "docker",
            "run",
            "--rm",
            "--platform",
            image["platform"],
            *extra,
            "--entrypoint",
            "sh",
            image["tag"],
            "-c",
            script,
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if found.returncode != 0:
        raise RuntimeError(f"{image['tag']} の中を調べられませんでした。")
    return found.stdout.splitlines()


# --- イメージの言語（Rscript があれば r、無くて python3 があれば python）（../README.md「イメージの置き方」）---
def lab_image_language(image: dict[str, Any]) -> str:
    lines = lab_image_sh(
        image,
        "if command -v Rscript >/dev/null 2>&1; then echo r; "
        "elif command -v python3 >/dev/null 2>&1; then echo python; else echo none; fi",
    )
    return lines[-1] if lines else "none"


# --- 送り手の記録（TSV の path・sha256 と、監査の result-summary.json）を読む（../README.md「送り手の記録」）---
def lab_records(directory: Path) -> dict[str, Any]:
    hashes: dict[str, list[tuple[str, str]]] = {}
    for file in sorted(directory.glob("*.tsv")):
        try:
            lines = file.read_text(encoding="utf-8").splitlines()
        except (OSError, UnicodeDecodeError):
            continue
        header = lines[0].split("\t") if lines else []
        if "path" not in header or "sha256" not in header:
            continue
        for line in lines[1:]:
            values = dict(zip(header, line.split("\t"), strict=False))
            if values.get("path") and values.get("sha256"):
                key = Path(values["path"]).name
                hashes.setdefault(key, []).append((values["sha256"], file.name))
    audits = []
    for file in sorted(directory.glob("*.json")):
        try:
            record = json.loads(file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(record, dict):
            continue
        operation = record.get("operation")
        if record.get("schema_version") != "1.0" or not str(operation or "").startswith("audit-"):
            continue
        audits.append(
            {**{k: record.get(k) for k in ("image", "platform", "status")}, "file": file.name}
        )
    return {"hashes": hashes, "audits": audits}


# --- tar（と同じ名前の SIF）を、読み込む前に送り手の記録と照合する（PASS・WARN・FAIL と補足）（../README.md「送り手の記録」）---
def lab_record_check(image: dict[str, Any], records: dict[str, Any], sha: str) -> dict[str, str]:
    name = image["tar"].name
    notes: list[str] = []
    status = "PASS"
    recorded = records["hashes"].get(name)
    if not recorded:
        status = "FAIL" if os.environ.get("LAB_REQUIRE_RECORD") == "1" else "WARN"
        notes.append("SHA-256 の記録が無い")
    elif all(value == sha for value, _ in recorded):
        files = "・".join(dict.fromkeys(file for _, file in recorded))
        notes.append(f"SHA-256 一致（{files}）")
    else:
        status = "FAIL"
        notes.append("SHA-256 が送り手の記録と違う")
    sif = image["tar"].with_suffix(".sif")
    if sif.is_file() and records["hashes"].get(sif.name):
        sif_sha = lab_sha256(sif)
        if all(value == sif_sha for value, _ in records["hashes"][sif.name]):
            notes.append("SIF も一致")
        else:
            status = "FAIL"
            notes.append("SIF の SHA-256 が送り手の記録と違う")
    audits = [
        audit
        for audit in records["audits"]
        if audit["image"] == image["tag"] and audit["platform"] == image["platform"]
    ]
    if audits:
        statuses = [str(audit["status"]) for audit in audits]
        if all(value == "PASS" for value in statuses):
            notes.append("監査 PASS")
        else:
            status = "FAIL"
            failed = "・".join(dict.fromkeys(value for value in statuses if value != "PASS"))
            notes.append(f"監査が {failed}")
    else:
        notes.append("監査の記録が無い")
    return {"status": status, "detail": "・".join(notes)}


# --- tar を照合・取り込みし、解析用のイメージを選ぶ（../README.md「受け取るイメージ」）---
def lab_images(language: str = LAB_LANGUAGE) -> dict[str, Any]:
    directory = Path(os.environ.get("LAB_IMAGES_DIR", Path("..") / "images"))
    tars = sorted(directory.glob("*.tar"))
    if not tars:
        raise RuntimeError(f"{directory} に tar がありません。")
    records = lab_records(directory.parent / "image-records")
    found = []
    for tar in tars:
        image = lab_tar_info(tar)
        image["sha256"] = lab_sha256(tar)
        image["record"] = lab_record_check(image, records, image["sha256"])
        if image["record"]["status"] == "FAIL":
            raise RuntimeError(
                f"{tar.name} を送り手の記録と照合できません（{image['record']['detail']}）。読み込みません。"
            )
        if lab_image_id(image["tag"], image["platform"]) != image["digest"]:
            lab_message(f"[lab] {tar.name} を読み込みます（数分かかることがあります）。")
            if subprocess.run(["docker", "load", "-i", str(tar)], check=False).returncode != 0:
                raise RuntimeError(f"{tar.name} を読み込めませんでした。")
            if lab_image_id(image["tag"], image["platform"]) != image["digest"]:
                raise RuntimeError(f"読み込んだ {image['tag']} が、{tar.name} の中身と違います。")
        if lab_image_language(image) == language:
            found.append(image)
    if len(found) != 1:
        names = "・".join(image["tar"].name for image in found)
        raise RuntimeError(
            f"{directory} に {language} のイメージが {len(found)} 個あります"
            + (f"（{names}）" if found else "")
            + "。1 個だけ置いてください。"
        )
    image = found[0]
    if operation_dir := os.environ.get("LAB_OPERATION_DIR"):
        record = {
            "tar": image["tar"].name,
            "sha256": image["sha256"],
            "image_id": image["digest"],
            "platform": image["platform"],
            "sender_record": image["record"]["status"],
        }
        (Path(operation_dir) / "image.json").write_text(
            json.dumps(record, indent=2) + "\n", encoding="utf-8"
        )
    os.environ["LAB_IMAGE"] = image["tag"]
    os.environ["LAB_PLATFORM"] = image["platform"]
    os.environ["LAB_IMAGE_RECORD"] = image["record"]["status"]
    return image


#: 事前検査の結果の表の列（段・項目・PASS/FAIL・補足）。
LAB_PREFLIGHT_COLUMNS = ("stage", "item", "status", "detail")


# --- イメージ内に実行に必要な部品があるか確かめる（../README.md「イメージに要るもの」）---
def lab_preflight_rows(
    image: dict[str, Any], *, server: bool = False, render: bool = False
) -> list[tuple[str, ...]]:
    wanted = {**LAB_MODULES, **(LAB_RENDER_MODULES if render else {})}
    modules = json.dumps(wanted)
    items = [
        "unixODBC の実行ライブラリ（libodbc.so.2）",
        *(f"Python: {name}" for name in wanted.values()),
        *(["JupyterLab"] if server else []),
    ]
    script = (
        "ldconfig -p 2>/dev/null | grep -q 'libodbc[.]so[.]2 ' || "
        "ls /usr/lib/*/libodbc.so.2 /usr/lib/libodbc.so.2 /usr/local/lib/libodbc.so.2 "
        ">/dev/null 2>&1 || echo 'unixODBC の実行ライブラリ（libodbc.so.2）'; "
        "python3 -c 'import importlib.util, json, sys; "
        '[print("Python:", n) for m, n in json.loads(sys.argv[1]).items() '
        f"if importlib.util.find_spec(m) is None]' '{modules}'"
        + ("; command -v jupyter >/dev/null 2>&1 || echo 'JupyterLab'" if server else "")
        + f"; command -v git >/dev/null 2>&1 || echo '{LAB_GIT_ITEM}'"
    )
    lines = [line.strip() for line in lab_image_sh(image, script)]
    missing = list(dict.fromkeys(line for line in lines if line))
    detail = "・".join(
        part
        for part in (
            image["tar"].name if image.get("tar") else "",
            image["platform"],
            image.get("digest", ""),
        )
        if part
    )
    record = image.get("record")
    return [
        lab_row("image", "イメージ", "PASS", detail),
        *([lab_row("image", "送り手の記録", record["status"], record["detail"])] if record else []),
        *(lab_row("image", item, "FAIL" if item in missing else "PASS") for item in items),
        lab_row(
            "image",
            LAB_GIT_ITEM,
            "WARN" if LAB_GIT_ITEM in missing else "PASS",
            "無いので、記録の git_commit・git_dirty が空になる" if LAB_GIT_ITEM in missing else "",
        ),
        *(
            lab_row("image", item, "FAIL")
            for item in missing
            if item not in items and item != LAB_GIT_ITEM
        ),
    ]


# --- 事前検査の結果を操作の実行 ID のフォルダに書く（README.md「結果の確認」）---
def lab_write_preflight(rows: Sequence[Sequence[str]]) -> Path:
    run_id = os.environ.get("LAB_RUN_ID")
    if run_id:
        directory = Path("outputs") / "tables" / run_id
        filename = "preflight.csv"
    else:
        directory = Path(
            os.environ.get("LAB_PREFLIGHT_DIR", Path("outputs") / "tables" / "preflight")
        )
        stamp = datetime.now(ZoneInfo(lab_timezone())).strftime("%Y%m%d_%H%M%S")
        filename = f"{stamp}_preflight.csv"
    directory.mkdir(parents=True, exist_ok=True)
    path = lab_write_csv(LAB_PREFLIGHT_COLUMNS, rows, directory / filename)
    lab_append_result("preflight", [row[2] for row in rows], [row[1] for row in rows], path)
    os.environ["LAB_PREFLIGHT_FILE"] = str(path)
    lab_message(f"[lab] 事前検査の結果: {path}")
    return path
