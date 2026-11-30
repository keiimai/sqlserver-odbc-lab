# --- ラボの操作とコンテナに渡す設定のテスト（対：tests/testthat/test-lab.R、README.md「テスト」）---
from __future__ import annotations

import csv
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
from itertools import product
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
import yaml

#: リポジトリのルート（このファイルは <root>/tests/ にある）。
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))

import lab_image  # noqa: E402
import lab_sqlserver  # noqa: E402


# --- docker save の形を小さくした tar（目次・マニフェスト・設定だけ）を作る（README.md「テスト」）---
def write_tar(
    directory: Path,
    name: str,
    tag: str,
    digest: str,
    platforms: tuple[tuple[str, str], ...] = (("linux", "arm64"),),
    *,
    annotate: bool = True,
    in_index: bool = True,
) -> Path:
    manifests = []
    blobs: dict[str, Any] = {}
    for number, (os_name, arch) in enumerate(platforms, 1):
        entry_digest = digest if number == 1 else f"{digest}{number}"
        blobs[f"config{number}"] = {"os": os_name, "architecture": arch}
        blobs[entry_digest.removeprefix("sha256:")] = {
            "config": {"digest": f"sha256:config{number}"}
        }
        entry: dict[str, Any] = {
            "mediaType": "application/vnd.oci.image.manifest.v1+json",
            "digest": entry_digest,
        }
        if in_index:
            entry["platform"] = {"os": os_name, "architecture": arch}
        if annotate:
            entry["annotations"] = {"io.containerd.image.name": f"docker.io/library/{tag}"}
        manifests.append(entry)
    path = directory / name
    with tarfile.open(path, "w") as archive:
        for member, content in (
            ("index.json", {"manifests": manifests}),
            ("manifest.json", [{"RepoTags": [tag]}]),
            *((f"blobs/sha256/{blob}", value) for blob, value in blobs.items()),
        ):
            data = json.dumps(content).encode()
            info = tarfile.TarInfo(member)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
    return path


# --- ドライバー一式の形（etc/odbcinst.ini・opt/microsoft/・driver.json）を作る（README.md「テスト」）---
def write_driver(directory: Path) -> Path:
    (directory / "etc").mkdir(parents=True)
    (directory / "opt" / "microsoft").mkdir(parents=True)
    (directory / "etc" / "odbcinst.ini").write_text(
        "[ODBC Driver 18 for SQL Server]\nDriver=/opt/microsoft/msodbcsql18/lib.so\n",
        encoding="utf-8",
    )
    (directory / "driver.json").write_text('{"version": "18"}', encoding="utf-8")
    return directory


# --- Quarto 一式の形（bin/quarto・quarto.json）を作る（README.md「テスト」）---
def write_quarto(directory: Path) -> Path:
    (directory / "bin").mkdir(parents=True)
    (directory / "bin" / "quarto").write_text("#!/bin/sh\n", encoding="utf-8")
    (directory / "quarto.json").write_text('{"version": "1.9.36"}', encoding="utf-8")
    return directory


# --- docker の代わり（呼び出しを記録し、ID・言語・足りないものを決めた値で返す）（README.md「テスト」）---
class FakeDocker:
    # --- 呼び出しの記録と、決めた ID・言語・足りないものを持つ（README.md「テスト」）---
    def __init__(
        self,
        ids: dict[str, str] | None = None,
        languages: dict[str, str] | None = None,
        missing: str = "",
        driver_missing: str = "",
        loads: dict[str, dict[str, str]] | None = None,
        build: Any = None,
    ) -> None:
        self.ids = dict(ids or {})
        self.languages = languages or {"r-image:local": "r", "py-image:local": "python"}
        self.missing = missing
        self.driver_missing = driver_missing
        self.loads = loads or {}
        self.build = build
        self.calls: list[list[str]] = []

    # --- subprocess.run() の代わり（README.md「テスト」）---
    def __call__(self, args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
        self.calls.append(list(args))
        if args[0] == "bash":
            if self.build is not None:
                self.build(Path(args[-1]))
            return subprocess.CompletedProcess(args, 0)
        if args[1:3] == ["image", "inspect"]:
            found = self.ids.get(args[-1])
            return subprocess.CompletedProcess(args, 0 if found else 1, stdout=found or "")
        if args[1] == "load":
            self.ids.update(self.loads.get(Path(args[-1]).name, {}))
        if args[1] == "run":
            script = args[-1]
            tag = args[args.index("--entrypoint") + 2]
            if "command -v Rscript" in script:
                out = self.languages[tag]
            elif "ldd" in script:
                out = self.driver_missing
            else:
                out = self.missing
            return subprocess.CompletedProcess(args, 0, stdout=out)
        return subprocess.CompletedProcess(args, 0, stdout="")


#: 読み込み済みのイメージと ID の見本。
LOADED = {"r-image:local": "sha256:r", "py-image:local": "sha256:py"}


# --- tools/lab.py を読み、受け取り口とラボのドライバー一式の置き場を一時フォルダに作る（README.md「テスト」）---
@pytest.fixture
def lab(monkeypatch: pytest.MonkeyPatch, tmp_path: Path):
    spec = importlib.util.spec_from_file_location("lab", ROOT / "tools/lab.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    images = tmp_path / "images"
    images.mkdir()
    write_tar(images, "r.tar", "r-image:local", "sha256:r")
    write_tar(images, "py.tar", "py-image:local", "sha256:py")
    write_driver(tmp_path / "mounts" / "odbc-driver" / "linux-arm64")
    write_quarto(tmp_path / "mounts" / "quarto" / "linux-arm64")
    monkeypatch.chdir(ROOT)
    monkeypatch.setenv("LAB_RUNNER", "1")
    monkeypatch.setenv("LAB_IMAGES_DIR", str(images))
    monkeypatch.setenv("LAB_MOUNTS_DIR", str(tmp_path / "mounts"))
    monkeypatch.setenv("LAB_PREFLIGHT_DIR", str(tmp_path / "preflight"))
    monkeypatch.setenv("LAB_RESULTS_FILE", str(tmp_path / "lab-results.csv"))
    for name in (
        "LAB_QUARTO_DIR",
        "LAB_QUARTO_MOUNT",
        "LAB_SQL_USER",
        "LAB_SQL_READONLY_PASSWORD",
        "LAB_REQUIRE_RECORD",
        "LAB_KRB5_CONF",
        "LAB_KRB5_CCACHE",
        "LAB_KRB5_CONF_MOUNT",
        "LAB_KRB5_CCACHE_MOUNT",
        "LAB_PREFLIGHT_FILE",
        "LAB_SQL_STORAGE",
        "LAB_SQLSERVER_DIR",
        "LAB_IMAGE",
        "LAB_PLATFORM",
        "LAB_SQL_PASSWORD",
        "LAB_ACCEPT_EULA",
        "LAB_IMAGE_ID",
        "LAB_IMAGE_TAR",
        "LAB_IMAGE_TAR_SHA256",
        "LAB_IMAGE_RECORD",
        "LAB_ODBC_DRIVER_DIR",
        "LAB_ODBC_DRIVER_MOUNT",
        "LAB_IMAGE_PATH",
        "LAB_SQL_SERVER",
        "LAB_ODBC_EXTRA",
        "LAB_ODBC_DRIVER",
        "LAB_VERIFY_SCOPE",
        "LAB_SQL_KIND",
        "LAB_DRIVER_SOURCE",
        "LAB_DATA_VERSION",
    ):
        monkeypatch.setenv(name, "")
        monkeypatch.delenv(name)
    module.images = images
    module.tmp = tmp_path
    return module


# --- docker の代わりを差し込む（README.md「テスト」）---
def use(monkeypatch: pytest.MonkeyPatch, fake: FakeDocker) -> FakeDocker:
    monkeypatch.setattr(subprocess, "run", fake)
    return fake


# --- 検査・実行のコンテナが追加の接続設定を共通の見本どおりに判定する（README.md「テスト」）---
def test_runner_extra_settings_match_contract(monkeypatch: pytest.MonkeyPatch) -> None:
    from lab_common import lab_trusted

    path = ROOT.parent / "contract/tests/odbc-extra-cases.json"
    for case in json.loads(path.read_text(encoding="utf-8"))["cases"]:
        monkeypatch.setenv("LAB_ODBC_EXTRA", case["input"])
        if "error" in case:
            with pytest.raises(ValueError) as caught:
                lab_trusted()
            assert str(caught.value) == case["error"]
        else:
            assert lab_trusted() == (case["auth"] == "trusted")


# --- 記録の環境変数の名を共通の見本と照合し、設定した名前だけを確認と描画に渡す（README.md「テスト」）---
def test_record_env_names_and_compose_arguments(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    names = json.loads((ROOT.parent / "contract/tests/lab-record-env.json").read_text())
    assert len(set(names)) == len(lab.LAB_RECORD_ENV) == 10
    assert sorted(lab.LAB_RECORD_ENV) == sorted(names)
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.delenv("LAB_TRUST_SERVER_CERTIFICATE", raising=False)
    record = lab.lab_record_env

    # --- イメージの記録項目を省いて確認を実行する（README.md「テスト」）---
    def run_with_missing(action, missing):
        monkeypatch.setenv("LAB_DATA_VERSION", "test")

        # --- 確認に渡す環境変数から指定した項目を除く（README.md「テスト」）---
        def record_env(image, existing):
            record(image, existing)
            for name in missing:
                monkeypatch.delenv(name, raising=False)
            if "LAB_SQL_KIND" in missing:
                monkeypatch.setenv("LAB_SQL_KIND", "")

        monkeypatch.setattr(lab, "lab_record_env", record_env)
        fake = use(monkeypatch, FakeDocker(LOADED))
        action()
        (run,) = [args for args in fake.calls if args[1] == "compose" and "run" in args]
        options = run[: run.index("--entrypoint")]
        passed = [options[i + 1] for i, arg in enumerate(options) if arg == "-e"]
        assert sorted(passed) == sorted(set(names) - set(missing))

    for action in (lab.lab_verify, lab.lab_notebook):
        run_with_missing(action, [])
        run_with_missing(action, names[1::2])
        run_with_missing(action, names[::2])


# --- 解析環境は届いたイメージにドライバー一式を差し込み、SQL Server は無ければ作る（README.md「テスト」）---
def test_compose_mounts_driver_and_builds_sqlserver() -> None:
    own = yaml.safe_load((ROOT / "compose.yaml").read_text(encoding="utf-8"))["services"]["jupyter"]
    assert "build" not in own
    assert own["pull_policy"] == "never"
    assert own["image"] == "${LAB_IMAGE:-lab-image-not-selected}"
    assert own["platform"] == "${LAB_PLATFORM:-linux/arm64}"
    targets = {volume["target"] for volume in own["volumes"] if isinstance(volume, dict)}
    assert {"/opt/microsoft", "/opt/lab-odbc"} <= targets
    assert own["environment"]["ODBCSYSINI"] == "/opt/lab-odbc/etc"
    assert own["environment"]["LD_LIBRARY_PATH"] == "/opt/lab-odbc/lib"
    assert own["environment"]["PATH"].startswith("/opt/lab-odbc/bin:")
    spec = importlib.util.spec_from_file_location("lab_constants", ROOT / "tools/lab.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    connection = module.LAB_CONNECTION_ENV
    assert all(own["environment"].get(name, "missing") is None for name in connection)
    assert "LAB_DATA_VERSION" in module.LAB_RECORD_ENV
    assert own["ports"] == ["${LAB_PUBLISH_ADDRESS:-127.0.0.1}:${LAB_JUPYTER_PORT:-18888}:8888"]
    quarto = yaml.safe_load((ROOT / "compose.quarto.yaml").read_text(encoding="utf-8"))
    quarto = quarto["services"]["jupyter"]
    assert [volume["target"] for volume in quarto["volumes"]] == ["/opt/lab-quarto"]
    assert all(volume["read_only"] for volume in quarto["volumes"])
    assert quarto["environment"]["PATH"] == "/opt/lab-quarto/bin:" + own["environment"]["PATH"]
    db_compose = ROOT.parent / "sqlserver" / "compose.yaml"
    if not db_compose.is_file():
        pytest.skip("../sqlserver が見えない（プロジェクトだけを別の場所で動かしたときなど）")
    db = yaml.safe_load(db_compose.read_text(encoding="utf-8"))["services"]["sqlserver"]
    assert db["build"]["context"] == "."
    assert db["image"] == "sqlserver-odbc-lab-sqlserver:local"
    assert db["pull_policy"] == "never"


# --- tar の目次からタグ・プラットフォーム・digest を読み、読めない tar では止める（README.md「テスト」）---
def test_tar_info_reads_index_and_rejects_bad_tars(lab, tmp_path: Path) -> None:
    info = lab_image.lab_tar_info(write_tar(tmp_path, "a.tar", "a:local", "sha256:a"))
    assert (info["tag"], info["platform"], info["digest"]) == ("a:local", "linux/arm64", "sha256:a")
    info = lab_image.lab_tar_info(
        write_tar(tmp_path, "b.tar", "b:local", "sha256:b", annotate=False)
    )
    assert info["tag"] == "b:local"
    plain = write_tar(
        tmp_path, "e.tar", "e:local", "sha256:e", (("linux", "amd64"),), in_index=False
    )
    info = lab_image.lab_tar_info(plain)
    assert (info["platform"], info["digest"]) == ("linux/amd64", "sha256:e")
    two = write_tar(
        tmp_path, "c.tar", "c:local", "sha256:c", (("linux", "arm64"), ("linux", "amd64"))
    )
    with pytest.raises(RuntimeError, match="プラットフォームが 1 つ"):
        lab_image.lab_tar_info(two)
    plain = tmp_path / "d.tar"
    with tarfile.open(plain, "w") as archive:
        archive.addfile(tarfile.TarInfo("plain.txt"), io.BytesIO(b""))
    with pytest.raises(RuntimeError, match="index.json がありません"):
        lab_image.lab_tar_info(plain)


# --- 同じ digest があれば読み込まず、無ければ読み込み、Python のイメージを選ぶ（README.md「テスト」）---
def test_images_load_only_when_missing_and_pick_python(
    lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    fake = use(
        monkeypatch,
        FakeDocker(
            ids={"r-image:local": "sha256:r"}, loads={"py.tar": {"py-image:local": "sha256:py"}}
        ),
    )
    image = lab.lab_images()
    assert image["tag"] == "py-image:local"
    assert (lab.os.environ["LAB_IMAGE"], lab.os.environ["LAB_PLATFORM"]) == (
        "py-image:local",
        "linux/arm64",
    )
    loaded = [call for call in fake.calls if call[1] == "load"]
    assert len(loaded) == 1 and loaded[0][-1].endswith("py.tar")


# --- 読み込んだ中身が tar と違うか、Python のイメージが 1 個でなければ止める（README.md「テスト」）---
def test_images_stop_on_wrong_content_or_count(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    use(monkeypatch, FakeDocker(loads={"py.tar": {"py-image:local": "sha256:other"}}))
    with pytest.raises(RuntimeError, match="中身と違います"):
        lab.lab_images()
    write_tar(lab.images, "py2.tar", "py2:local", "sha256:py2")
    ids = {**LOADED, "py2:local": "sha256:py2"}
    languages = {"r-image:local": "r", "py-image:local": "python", "py2:local": "python"}
    use(monkeypatch, FakeDocker(ids, languages))
    with pytest.raises(RuntimeError, match="python のイメージが 2 個あります（py.tar・py2.tar）"):
        lab.lab_images()
    use(monkeypatch, FakeDocker(ids, dict.fromkeys(languages, "r")))
    with pytest.raises(RuntimeError, match="python のイメージが 0 個あります。"):
        lab.lab_images()
    for tar in lab.images.glob("*.tar"):
        tar.unlink()
    with pytest.raises(RuntimeError, match="tar がありません"):
        lab.lab_images()


# --- 事前検査 1 は、ODBC の受け口とモジュールだけを見て、足りないものを FAIL の行にする（README.md「テスト」）---
def test_preflight_checks_odbc_entry_and_modules_only(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    image = {"tag": "py-image:local", "platform": "linux/arm64"}
    use(
        monkeypatch,
        FakeDocker(missing="unixODBC の実行ライブラリ（libodbc.so.2）\nPython: pyodbc \n\n"),
    )
    rows = lab.lab_preflight_rows(image)
    assert [row[1] for row in rows if row[2] == "FAIL"] == [
        "unixODBC の実行ライブラリ（libodbc.so.2）",
        "Python: pyodbc",
    ]
    use(monkeypatch, FakeDocker(missing=lab_image.LAB_GIT_ITEM + "\n"))
    rows = lab.lab_preflight_rows(image)
    (git,) = [row for row in rows if row[1] == lab_image.LAB_GIT_ITEM]
    assert git[2] == "WARN" and "git_commit" in git[3]
    assert not any(row[2] == "FAIL" for row in rows)
    fake = use(monkeypatch, FakeDocker())
    rows = lab.lab_preflight_rows(image)
    assert all(row[2] == "PASS" for row in rows)
    assert [row[2] for row in rows if row[1] == lab_image.LAB_GIT_ITEM] == ["PASS"]
    assert "command -v git" in fake.calls[0][-1]
    assert not {"Quarto", "Python: nbformat"} & {row[1] for row in rows}
    script = fake.calls[0][-1]
    assert "libodbc" in script and '"pyodbc": "pyodbc"' in script
    assert "ODBC Driver 18" not in script
    rows = lab.lab_preflight_rows(image, render=True)
    names = {row[1] for row in rows}
    assert {"Python: nbformat", "Python: nbclient", "Python: ipykernel"} <= names
    assert "Quarto" not in names
    assert "quarto" not in fake.calls[1][-1]


# --- ドライバー一式はサイトのものを使い、無ければ同意を確かめてラボが作る（README.md「テスト」）---
def test_driver_uses_site_bundle_or_builds_one(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    image = {"tag": "py-image:local", "platform": "linux/arm64"}
    use(monkeypatch, FakeDocker(ids={"py-image:local": "PATH=/x/bin"}))
    driver = lab.lab_driver(image)
    assert driver["source"] == "lab"
    assert driver["dir"] == (lab.tmp / "mounts" / "odbc-driver" / "linux-arm64").resolve()
    assert driver["path"] == "/x/bin"
    assert lab.os.environ["LAB_ODBC_DRIVER_MOUNT"] == str(driver["dir"])
    monkeypatch.setenv("LAB_ODBC_DRIVER_DIR", str(write_driver(lab.tmp / "elsewhere")))
    assert lab.lab_driver(image)["source"] == "site"
    monkeypatch.setenv("LAB_ODBC_DRIVER_DIR", str(lab.images))
    with pytest.raises(RuntimeError, match="ドライバー一式の形ではありません"):
        lab.lab_driver(image)
    monkeypatch.delenv("LAB_ODBC_DRIVER_DIR")
    amd = {"tag": "py-image:local", "platform": "linux/amd64"}
    with pytest.raises(RuntimeError, match="LAB_ACCEPT_EULA"):
        lab.lab_driver(amd)
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    fake = use(monkeypatch, FakeDocker(build=write_driver))
    built = lab.lab_driver(amd)
    assert built["dir"].name == "linux-amd64"
    assert any("build-odbc-driver.sh" in " ".join(call) for call in fake.calls)
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1] == '"driver-build"'


# --- 事前検査 2 は、ドライバー一式を差し込んで、読み込みと登録を確かめる（足りないものは FAIL の行）（README.md「テスト」）---
def test_driver_preflight_mounts_bundle_and_lists_missing(
    lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    image = {"tag": "py-image:local", "platform": "linux/arm64"}
    driver = {
        "dir": lab.tmp / "mounts" / "odbc-driver" / "linux-arm64",
        "source": "lab",
        "path": "/usr/bin:/bin",
    }
    fake = use(monkeypatch, FakeDocker())
    assert all(row[2] == "PASS" for row in lab.lab_preflight_driver_rows(image, driver))
    args = fake.calls[0]
    assert f"{driver['dir']}:/opt/lab-odbc:ro" in args
    assert "PATH=/opt/lab-odbc/bin:/usr/bin:/bin" in args
    assert "/opt/microsoft/msodbcsql18/lib.so" in args[-1]
    assert "ODBC Driver 18 for SQL Server" in args[-1]
    missing = "共有ライブラリ: libkrb5.so.3\n\n共有ライブラリ: libkrb5.so.3\n"
    use(monkeypatch, FakeDocker(driver_missing=missing))
    rows = lab.lab_preflight_driver_rows(image, driver)
    assert [row[1] for row in rows if row[2] == "FAIL"] == ["共有ライブラリ: libkrb5.so.3"]


# --- 同じ SIF の送り手の記録が二つあっても1回だけ計り、両方と照合する（README.md「テスト」）---
def test_sif_hash_read_once_for_two_records(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from unittest.mock import Mock

    image = {"tar": tmp_path / "py.tar", "tag": "py:local", "platform": "linux/arm64"}
    sif = tmp_path / "py.sif"
    sif.touch()
    hash_file = Mock(return_value="sif-hash")
    monkeypatch.setattr(lab_image, "lab_sha256", hash_file)
    for second, status in (("sif-hash", "PASS"), ("other", "FAIL")):
        hash_file.reset_mock()
        hashes = {
            "py.tar": [("tar-hash", "tar.tsv")],
            "py.sif": [("sif-hash", "a.tsv"), (second, "b.tsv")],
        }
        record = lab_image.lab_record_check(image, {"hashes": hashes, "audits": []}, "tar-hash")
        assert record["status"] == status
        hash_file.assert_called_once_with(sif)


# --- tar は送り手の記録と照合し、違えば読み込まず、無ければ WARN（LAB_REQUIRE_RECORD=1 なら止める）（README.md「テスト」）---
def test_tars_are_checked_against_sender_records(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    import hashlib

    sha = {
        n: hashlib.sha256((lab.images / n).read_bytes()).hexdigest() for n in ("r.tar", "py.tar")
    }
    (lab.images / "py.sif").touch()
    use(monkeypatch, FakeDocker(LOADED))
    image = lab.lab_images()
    assert image["record"]["status"] == "WARN"
    assert "SHA-256 の記録が無い" in image["record"]["detail"]
    monkeypatch.setenv("LAB_REQUIRE_RECORD", "1")
    with pytest.raises(RuntimeError, match="照合できません"):
        lab.lab_images()
    records_dir = lab.tmp / "image-records"
    records_dir.mkdir()
    (records_dir / "archive.tsv").write_text(
        f"path\tsha256\nimages/r.tar\t{sha['r.tar']}\nimages/py.tar\t{sha['py.tar']}\n",
        encoding="utf-8",
    )
    audit = {
        "schema_version": "1.0",
        "operation": "audit-python",
        "status": "PASS",
        "image": "py-image:local",
        "platform": "linux/arm64",
    }
    (records_dir / "audit.json").write_text(json.dumps(audit), encoding="utf-8")
    image = lab.lab_images()
    assert image["record"]["status"] == "PASS"
    assert "SHA-256 一致（archive.tsv）・監査 PASS" in image["record"]["detail"]
    assert lab.os.environ["LAB_IMAGE_RECORD"] == "PASS"
    (records_dir / "audit.json").write_text(
        json.dumps({**audit, "status": "REVIEW"}), encoding="utf-8"
    )
    with pytest.raises(RuntimeError, match="監査が REVIEW"):
        lab.lab_images()
    (records_dir / "archive.tsv").write_text(
        f"path\tsha256\nimages/r.tar\t{sha['r.tar']}\nimages/py.tar\tother\n", encoding="utf-8"
    )
    fake = use(monkeypatch, FakeDocker())
    with pytest.raises(RuntimeError, match="SHA-256 が送り手の記録と違う"):
        lab.lab_images()
    assert not any(call[1] == "load" for call in fake.calls)


# --- 事前検査のたびに、結果を lab-results.csv に 1 行足す（README.md「テスト」）---
def test_preflight_appends_to_results_file(read_csv, lab, monkeypatch: pytest.MonkeyPatch) -> None:
    use(monkeypatch, FakeDocker(LOADED))
    lab.lab_prepare()
    use(monkeypatch, FakeDocker(LOADED, missing="Python: pyodbc"))
    with pytest.raises(RuntimeError):
        lab.lab_prepare()
    rows = read_csv(lab.tmp / "lab-results.csv")
    assert list(rows[0]) == ["time", "kind", "result", "failed", "run_id", "file"]
    assert [row["kind"] for row in rows] == ["preflight", "preflight"]
    assert [row["result"] for row in rows] == ["WARN", "FAIL"]
    assert rows[0]["failed"] == "送り手の記録"
    assert "Python: pyodbc" in rows[1]["failed"]


# --- 事前検査の出力と一覧に操作の実行 ID が付く（README.md「テスト」）---
def test_preflight_uses_the_operation_run_id(
    read_csv, lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(lab.tmp)
    ids = ["20261201_120000_python-check_0001", "20261201_120000_python-check_0002"]
    for run_id in ids:
        monkeypatch.setenv("LAB_RUN_ID", run_id)
        lab.lab_write_preflight([lab.lab_row("image", "イメージ", "PASS")])
    rows = read_csv(lab.tmp / "lab-results.csv")
    assert [row["run_id"] for row in rows] == ids
    assert [row["file"] for row in rows] == [
        f"outputs/tables/{run_id}/preflight.csv" for run_id in ids
    ]
    assert all(Path(row["file"]).is_file() for row in rows)


# --- Kerberos は両方のファイルがあれば重ね、片方だけなら事前検査で止める（README.md「テスト」）---
def test_kerberos_overlay_needs_both_files(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = use(monkeypatch, FakeDocker(LOADED))
    conf, cache = lab.tmp / "krb5.conf", lab.tmp / "ccache"
    conf.write_text("[libdefaults]\n", encoding="utf-8")
    cache.write_text("x", encoding="utf-8")
    monkeypatch.setenv("LAB_KRB5_CONF", str(conf))
    with pytest.raises(RuntimeError, match="Kerberos"):
        lab.lab_check()
    monkeypatch.setenv("LAB_KRB5_CCACHE", str(cache))
    lab.lab_check()
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert "compose.kerberos.yaml" in compose[-1]
    assert lab.os.environ["LAB_KRB5_CCACHE_MOUNT"] == str(cache.resolve())
    overlay = yaml.safe_load((ROOT / "compose.kerberos.yaml").read_text(encoding="utf-8"))
    assert (
        overlay["services"]["jupyter"]["environment"]["KRB5CCNAME"] == "FILE:/opt/lab-krb5/ccache"
    )


# --- 事前検査の結果は、通っても止まっても CSV に残す（README.md「テスト」）---
def test_preflight_results_are_written_to_csv(
    read_csv, lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    from datetime import datetime
    from unittest.mock import Mock

    clock = Mock(wraps=datetime)
    clock.now.side_effect = [datetime(2026, 1, 1, 12), datetime(2026, 1, 1, 12, 0, 1)]
    monkeypatch.setattr(lab_image, "datetime", clock)

    use(monkeypatch, FakeDocker(LOADED))
    prepared = lab.lab_prepare()
    assert lab.os.environ["LAB_PREFLIGHT_FILE"] == str(prepared["preflight"])
    rows = read_csv(prepared["preflight"])
    assert list(rows[0]) == ["stage", "item", "status", "detail"]
    assert all(row["status"] == "PASS" for row in rows if row["item"] != "送り手の記録")
    assert [row["status"] for row in rows if row["item"] == "送り手の記録"] == ["WARN"]
    assert {"image", "driver"} <= {row["stage"] for row in rows}
    assert "Python: pyodbc" in {row["item"] for row in rows}
    assert "py.tar・linux/arm64・sha256:py" in [
        r["detail"] for r in rows if r["item"] == "イメージ"
    ]
    use(monkeypatch, FakeDocker(LOADED, missing="Python: pyodbc"))
    with pytest.raises(RuntimeError, match="事前検査で足りないもの: Python: pyodbc（結果: "):
        lab.lab_prepare()
    failed = read_csv(Path(lab.os.environ["LAB_PREFLIGHT_FILE"]))
    assert [r["status"] for r in failed if r["item"] == "Python: pyodbc"] == ["FAIL"]
    assert "driver" not in {row["stage"] for row in failed}
    assert len(list((lab.tmp / "preflight").glob("*.csv"))) == 2


# --- イメージの中を調べられなくても、事前検査の結果を FAIL として CSV に残す（README.md「テスト」）---
def test_preflight_errors_are_written_as_failures(
    read_csv, lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    fake = FakeDocker(LOADED)

    # --- 指定の文字を含む検査のスクリプトだけが失敗する docker の代わり（README.md「テスト」）---
    def failing(word: str) -> Any:
        # --- subprocess.run() の代わり（README.md「テスト」）---
        def run(args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
            if args[1] == "run" and word in args[-1]:
                return subprocess.CompletedProcess(args, 125, stdout="")
            return fake(args, **kwargs)

        return run

    # --- 事前検査の CSV を読む（README.md「テスト」）---
    def written() -> list[dict[str, str]]:
        path = Path(lab.os.environ["LAB_PREFLIGHT_FILE"])
        return read_csv(path)

    monkeypatch.setattr(subprocess, "run", failing("find_spec"))
    with pytest.raises(RuntimeError, match="事前検査で足りないもの: イメージの中の検査"):
        lab.lab_prepare()
    rows = [row for row in written() if row["item"] == "イメージの中の検査"]
    assert [row["status"] for row in rows] == ["FAIL"]
    assert "調べられませんでした" in rows[0]["detail"]
    monkeypatch.setattr(subprocess, "run", failing("ldd"))
    with pytest.raises(RuntimeError, match="差し込んだ状態の検査"):
        lab.lab_prepare()
    assert [r["status"] for r in written() if r["item"] == "差し込んだ状態の検査"] == ["FAIL"]


# --- 検査とテストは、外側の段（ネットワーク・コンテナ）の成否も lab-<操作> として一覧に残す（README.md「テスト」）---
def test_check_and_test_record_outer_stages(read_csv, lab, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = FakeDocker(LOADED)

    # --- 型の検査のコンテナだけが失敗する docker の代わり（README.md「テスト」）---
    def failing(args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
        result = fake(args, **kwargs)
        if args[-1] == "--types-check":
            return subprocess.CompletedProcess(args, 1)
        return result

    monkeypatch.setattr(subprocess, "run", failing)
    lab.lab_check()
    with pytest.raises(RuntimeError, match="docker compose が失敗しました（exit 1）"):
        lab.lab_check(types=True)
    lab.lab_check(diagnose=True)
    lab.lab_test()
    outer = [row for row in read_csv(lab.tmp / "lab-results.csv") if row["kind"].startswith("lab-")]
    assert [row["kind"] for row in outer] == [
        "lab-check",
        "lab-types-check",
        "lab-diagnose",
        "lab-test",
    ]
    assert [row["result"] for row in outer] == ["PASS", "FAIL", "PASS", "PASS"]
    assert outer[1]["failed"] == "container"
    assert all(row["file"].endswith("_preflight.csv") for row in outer)


# --- verify はラボの SQL Server で、同意を求め、パスワードを出さず、確かめてから止める（README.md「テスト」）---
def test_verify_with_lab_sqlserver(
    lab, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    fake = use(monkeypatch, FakeDocker(LOADED))
    with pytest.raises(RuntimeError, match="LAB_ACCEPT_EULA"):
        lab.lab_verify()
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    lab.lab_verify()
    password = lab.os.environ["LAB_SQL_PASSWORD"]
    assert len(password) >= 20
    output = capsys.readouterr()
    assert password not in output.out + output.err
    assert not any(password in " ".join(call) for call in fake.calls)
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert "up" in compose[0] and "lab-load-fixture" in compose[1]
    assert compose[2][-1] == "tools/verify.py" and compose[3][-1] == "down"
    assert "LAB_PREFLIGHT_FILE" in compose[2]
    assert [
        lab.os.environ[n] for n in ("LAB_VERIFY_SCOPE", "LAB_SQL_KIND", "LAB_DRIVER_SOURCE")
    ] == [
        "full",
        "lab",
        "lab",
    ]
    assert "確認できました: py.tar" in output.err
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:3] == ['"lab-verify"', '"PASS"']
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_verify(keep=True)
    assert not any(call[-1] == "down" for call in fake.calls)


# --- SQL Server の保存設定と --keep を、同意と同じく事前検査より前に確かめる（README.md「テスト」）---
def test_password_before_docker_when_keeping_database(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.setenv(
        "LAB_ODBC_DRIVER_DIR", str(lab.tmp / "mounts" / "odbc-driver" / "linux-arm64")
    )
    for action, storage, keep, existing, supplied in product(
        ("verify", "notebook"),
        ("ephemeral", "persistent"),
        (False, True),
        (False, True),
        (False, True),
    ):
        path = lab.tmp / f"{action}-{storage}-{keep}-{existing}-{supplied}.csv"
        monkeypatch.setenv("LAB_RESULTS_FILE", str(path))
        monkeypatch.setenv("LAB_SQL_STORAGE", storage)
        monkeypatch.setenv("LAB_SQL_SERVER", "tcp:sqlserver,1433" if existing else "")
        monkeypatch.setenv(
            "LAB_SQL_PASSWORD", lab_sqlserver.lab_random_password() if supplied else ""
        )
        fake = use(monkeypatch, FakeDocker(LOADED))
        if not supplied and (existing or keep or storage == "persistent"):
            reason = (
                "既にある SQL Server に繋ぐので、LAB_SQL_PASSWORD を設定してください。"
                if existing
                else "データを残す設定（LAB_SQL_STORAGE=persistent）か --keep で、"
                "ラボの SQL Server を使うときは、LAB_SQL_PASSWORD を設定してください。"
            )
            with pytest.raises(RuntimeError) as error:
                lab.LAB_ACTIONS[action](keep=keep)
            assert str(error.value) == reason
            assert fake.calls == []
            assert not path.exists()
        else:
            lab.LAB_ACTIONS[action](keep=keep)
            with path.open(encoding="utf-8-sig", newline="") as handle:
                assert list(csv.DictReader(handle))[-1]["result"] == "PASS"


# --- パスワードの準備とネットワークの用意で失敗した段を、実際の段名で残す（README.md「テスト」）---
def test_sqlserver_failure_stage_names(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.setenv("LAB_SQL_PASSWORD", lab_sqlserver.lab_random_password())
    use(monkeypatch, FakeDocker(LOADED))

    # --- ネットワークの準備に失敗した場合を再現する（README.md「テスト」）---
    def fail() -> None:
        raise RuntimeError("準備失敗")

    prepare_password = lab_sqlserver.lab_password
    monkeypatch.setattr(lab_sqlserver, "lab_network", fail)
    for stage in ("password", "db-start", "network"):
        monkeypatch.setattr(
            lab_sqlserver, "lab_password", fail if stage == "password" else prepare_password
        )
        with pytest.raises(RuntimeError, match="準備失敗"):
            lab.lab_run_with_server("lab-verify", stage == "network", lambda: None, keep=False)
        with (lab.tmp / "lab-results.csv").open(encoding="utf-8-sig", newline="") as handle:
            last = list(csv.DictReader(handle))[-1]
        assert (last["kind"], last["result"], last["failed"]) == ("lab-verify", "FAIL", stage)


# --- verify が途中で失敗しても、ラボの SQL Server は止める（README.md「テスト」）---
def test_verify_stops_sqlserver_even_when_it_fails(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = FakeDocker(LOADED)

    # --- 確認のコンテナだけが失敗する docker の代わり（README.md「テスト」）---
    def failing(args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
        result = fake(args, **kwargs)
        if args[-1] == "tools/verify.py":
            return subprocess.CompletedProcess(args, 1)
        return result

    monkeypatch.setattr(subprocess, "run", failing)
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    with pytest.raises(RuntimeError, match="docker compose が失敗しました"):
        lab.lab_verify()
    assert fake.calls[-1][-1] == "down"
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:4] == ['"lab-verify"', '"FAIL"', '"container"']


# --- notebook は描く道具を事前検査で確かめ、ラボの SQL Server を起こし、コンテナの中で描いてから止める（README.md「テスト」）---
def test_notebook_renders_with_lab_sqlserver(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_notebook()
    assert any("/opt/lab-quarto/bin/quarto --version" in call[-1] for call in fake.calls)
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert "up" in compose[0] and "lab-load-fixture" in compose[1]
    assert "compose.quarto.yaml" not in compose[0]
    assert compose[2][2:6] == ["-f", "compose.yaml", "-f", "compose.quarto.yaml"]
    code = compose[2][-1]
    assert "repro.render('notebooks/odbc-flow.qmd')" in code

    # --- 描画が止まる記録層の代わり（README.md「テスト」）---
    def broken(path: str) -> None:
        raise RuntimeError(f"描けません: {path}")

    monkeypatch.setitem(sys.modules, "repro", SimpleNamespace(render=broken))
    with pytest.raises(SystemExit) as stopped:
        exec(code, {})
    assert stopped.value.code == "Error: 描けません: notebooks/odbc-flow.qmd"
    assert "LAB_SQL_KIND" in compose[2] and compose[3][-1] == "down"
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:3] == ['"lab-notebook"', '"PASS"']
    runs = "Quarto（差し込んだ一式が動くか）"
    use(monkeypatch, FakeDocker(LOADED, driver_missing=runs + "\n"))
    with pytest.raises(RuntimeError, match=f"足りないもの: {runs}"):
        lab.lab_notebook()
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:3] == ['"preflight"', '"FAIL"']
    assert last.split(",")[3].endswith(f'・{runs}"')


# --- Quarto 一式はサイトのものを使い、無ければラボが公式の配布物から用意する（README.md「テスト」）---
def test_quarto_uses_site_bundle_or_builds_one(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    image = {"tag": "py-image:local", "platform": "linux/amd64"}
    fake = use(monkeypatch, FakeDocker(build=write_quarto))
    quarto = lab.lab_quarto(image)
    target = (lab.tmp / "mounts" / "quarto" / "linux-amd64").resolve()
    assert fake.calls[0][:3] == ["bash", str(lab.tmp / "mounts" / "build-quarto.sh"), "linux/amd64"]
    assert quarto == {"dir": target, "source": "lab", "version": "1.9.36"}
    assert lab.os.environ["LAB_QUARTO_MOUNT"] == str(target)
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:3] == ['"quarto-build"', '"PASS"']
    monkeypatch.setenv("LAB_QUARTO_DIR", str(write_quarto(lab.tmp / "elsewhere")))
    fake = use(monkeypatch, FakeDocker())
    assert lab.lab_quarto(image)["source"] == "site"
    assert fake.calls == []
    monkeypatch.setenv("LAB_QUARTO_DIR", str(lab.tmp))
    with pytest.raises(RuntimeError, match="Quarto 一式の形ではありません"):
        lab.lab_quarto(image)


# --- readonly-check は、ラボの SQL Server では読み取り専用の利用者を作り、その利用者で検査する（README.md「テスト」）---
def test_readonly_check_uses_readonly_login_on_lab_sqlserver(
    lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("LAB_SQL_PASSWORD", "sa-secret")
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_check(readonly=True)
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert compose[0][2:4] == ["-f", str(Path("..") / "sqlserver" / "compose.yaml")]
    assert compose[0][-6:] == [
        "exec",
        "-T",
        "-e",
        "LAB_SQL_READONLY_PASSWORD",
        "sqlserver",
        "lab-readonly-login",
    ]
    assert compose[1][-1] == "--readonly-check" and "LAB_SQL_USER" in compose[1]
    password = lab.os.environ["LAB_SQL_READONLY_PASSWORD"]
    assert lab.os.environ["LAB_SQL_USER"] == "lab_reader"
    assert lab.os.environ["LAB_SQL_PASSWORD"] == password != "sa-secret"
    assert not any(password in part for call in fake.calls for part in call)
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:3] == ['"lab-readonly-check"', '"PASS"']
    monkeypatch.setenv("LAB_SQL_USER", "site_reader")
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_check(readonly=True)
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert len(compose) == 1 and compose[0][-1] == "--readonly-check"
    assert lab.os.environ["LAB_SQL_USER"] == "site_reader"


# --- 既にある SQL Server では、ラボの SQL Server を起こさず接続だけを確かめる（README.md「テスト」）---
def test_verify_with_existing_sqlserver(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LAB_SQL_SERVER", "tcp:db.example,1433")
    monkeypatch.setenv(
        "LAB_ODBC_DRIVER_DIR", str(lab.tmp / "mounts" / "odbc-driver" / "linux-arm64")
    )
    use(monkeypatch, FakeDocker(LOADED))
    with pytest.raises(RuntimeError, match="LAB_SQL_PASSWORD"):
        lab.lab_verify()
    monkeypatch.setenv("LAB_ODBC_EXTRA", "\u3000Trusted_Connection\u00a0=\u00a0yes\u3000")
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_verify()
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert len(compose) == 1 and compose[0][-1] == "tools/verify.py"
    assert "LAB_ODBC_EXTRA" in compose[0]
    assert [
        lab.os.environ[n] for n in ("LAB_VERIFY_SCOPE", "LAB_SQL_KIND", "LAB_DRIVER_SOURCE")
    ] == [
        "connection",
        "existing",
        "site",
    ]


# --- SQL Server は ../sqlserver、解析環境は根の compose を使う（README.md「テスト」）---
def test_db_uses_shared_compose_and_client_uses_own(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_db_load_fixture()
    lab.lab_check()
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert compose[0][2:4] == ["-f", str(Path("..") / "sqlserver" / "compose.yaml")]
    assert compose[1][2:4] == ["-f", "compose.yaml"]
    assert compose[1][-1] == "--check"
    lab.lab_check(types=True)
    assert [call for call in fake.calls if call[1] == "compose"][-1][-1] == "--types-check"
    with pytest.raises(ValueError, match="1 つだけ"):
        lab.lab_check(diagnose=True, types=True)
    before = len(fake.calls)
    lab.lab_test()
    assert [call for call in fake.calls if call[1] == "compose"][-1][-1] == "tools/run_tests.py"
    new = fake.calls[before:]
    network = [index for index, call in enumerate(new) if call[1] == "network"]
    run = [index for index, call in enumerate(new) if "tools/run_tests.py" in call]
    assert network and len(run) == 1 and min(network) < run[0]
    monkeypatch.setenv("LAB_SQL_STORAGE", "persistent")
    lab.lab_db_stop()
    assert str(Path("..") / "sqlserver" / "compose.persistent.yaml") in fake.calls[-1]
    monkeypatch.setenv("LAB_SQL_STORAGE", "bad")
    with pytest.raises(ValueError, match="LAB_SQL_STORAGE"):
        lab.lab_db_stop()


# --- トークンが無ければ起こさず、根の外では動かない（README.md「テスト」）---
def test_start_needs_token_and_root(lab, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    fake = use(monkeypatch, FakeDocker())
    monkeypatch.delenv("LAB_LOCAL_CLIENT", raising=False)
    monkeypatch.delenv("LAB_JUPYTER_TOKEN", raising=False)
    with pytest.raises(RuntimeError, match="LAB_JUPYTER_TOKEN"):
        lab.lab_start()
    monkeypatch.chdir(tmp_path)
    with pytest.raises(RuntimeError, match="根を作業フォルダ"):
        lab.lab_stop()
    assert fake.calls == []


# --- ローカル起動ではブラウザの入力を省き、SQL Server のパスワードを再利用する（README.md「テスト」）---
def test_local_start_creates_and_reuses_sql_password(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LAB_LOCAL_CLIENT", "1")
    monkeypatch.delenv("LAB_JUPYTER_TOKEN", raising=False)
    monkeypatch.setenv("LAB_BROWSER_NO_AUTH", "")
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.setenv("LAB_SQL_PASSWORD", "")
    fake = FakeDocker(LOADED)
    running_password = ""

    # --- 起動済みの SQL Server のパスワードを返す（README.md「テスト」）---
    def docker_with_password(args, **kwargs):
        result = fake(args, **kwargs)
        if args[-2:] == ["printenv", "MSSQL_SA_PASSWORD"]:
            return subprocess.CompletedProcess(args, 0, stdout=running_password + "\n")
        return result

    monkeypatch.setattr(subprocess, "run", docker_with_password)
    lab.lab_start()
    assert os.environ["LAB_BROWSER_NO_AUTH"] == "1"
    running_password = os.environ["LAB_SQL_PASSWORD"]
    assert re.fullmatch(r"Aa1![0-9a-f]{32}", running_password)

    monkeypatch.delenv("LAB_SQL_PASSWORD")
    lab.lab_start()
    assert os.environ["LAB_SQL_PASSWORD"] == running_password

    monkeypatch.delenv("LAB_SQL_PASSWORD")
    lab.lab_check()
    assert os.environ["LAB_SQL_PASSWORD"] == running_password

    monkeypatch.setenv("LAB_JUPYTER_TOKEN", "example")
    lab.lab_start()
    assert os.environ["LAB_BROWSER_NO_AUTH"] == "0"


# --- start は事前検査をし、外側の段（SQL Server・コンテナ）の成否を lab-start として残す（README.md「テスト」）---
def test_start_records_outer_stages(read_csv, lab, monkeypatch: pytest.MonkeyPatch) -> None:

    monkeypatch.setenv("LAB_JUPYTER_TOKEN", "x")
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.setenv("LAB_SQL_PASSWORD", "y")
    fake = use(monkeypatch, FakeDocker(LOADED))
    lab.lab_start()
    compose = [call for call in fake.calls if call[1] == "compose"]
    assert compose[0][2:4] == ["-f", str(Path("..") / "sqlserver" / "compose.yaml")]
    assert compose[1][2:4] == ["-f", "compose.yaml"]
    assert "up" in compose[1]
    monkeypatch.delenv("LAB_SQL_PASSWORD")
    with pytest.raises(RuntimeError, match="LAB_SQL_PASSWORD"):
        lab.lab_start()
    results = read_csv(lab.tmp / "lab-results.csv")
    outer = [row for row in results if row["kind"] == "lab-start"]
    assert [row["result"] for row in outer] == ["PASS", "FAIL"]
    assert [row["failed"] for row in outer] == ["", "db-start"]
    assert all(row["file"].endswith("_preflight.csv") for row in outer)
    assert sum(row["kind"] == "preflight" for row in results) == 2


# --- ネットワークは無ければ作り、あれば作らない（README.md「テスト」）---
def test_network_is_created_only_when_missing(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list[list[str]] = []

    # --- ネットワークが無いと答える docker の代わり（README.md「テスト」）---
    def inspect_network(args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
        calls.append(list(args))
        return subprocess.CompletedProcess(args, 1 if missing and "inspect" in args else 0)

    missing = True
    monkeypatch.setattr(subprocess, "run", inspect_network)
    lab.lab_network()
    assert calls[-1] == ["docker", "network", "create", "sqlserver-odbc-lab"]
    calls.clear()
    missing = False
    lab.lab_network()
    assert calls == [["docker", "network", "inspect", "sqlserver-odbc-lab"]]


# --- docker やドライバー一式を作るスクリプトが失敗したら、R と同じ文で止め、作れなければ一覧に残す（README.md「テスト」）---
def test_command_failures_stop_with_the_same_messages_as_r(
    lab, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(subprocess, "run", lambda args, **kw: subprocess.CompletedProcess(args, 1))
    with pytest.raises(
        RuntimeError, match="docker network create sqlserver-odbc-lab が失敗しました"
    ):
        lab.lab_network()
    with pytest.raises(RuntimeError, match="docker compose が失敗しました（exit 1）"):
        lab.lab_stop()
    with pytest.raises(RuntimeError, match="py.tar を読み込めませんでした"):
        lab.lab_images()
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    amd = {"tag": "py-image:local", "platform": "linux/amd64"}
    with pytest.raises(RuntimeError, match="ODBC ドライバー一式を作れませんでした"):
        lab.lab_driver(amd)
    last = (lab.tmp / "lab-results.csv").read_text(encoding="utf-8-sig").splitlines()[-1]
    assert last.split(",")[1:4] == ['"driver-build"', '"FAIL"', '"build-odbc-driver.sh"']


# --- 知らせの文（[lab] …）は R の message() と同じく標準エラーに出す（README.md「テスト」）---
def test_messages_go_to_stderr(
    lab, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    use(monkeypatch, FakeDocker(LOADED))
    lab.lab_prepare()
    output = capsys.readouterr()
    assert "[lab] 事前検査の結果:" in output.err
    assert "[lab]" not in output.out


# --- 操作の名前は R と同じで、--keep は verify と notebook だけに使える（README.md「テスト」）---
def test_actions_match_r_and_keep_is_limited(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    assert list(lab.LAB_ACTIONS) == [
        "db-start",
        "db-load-fixture",
        "db-stop",
        "start",
        "stop",
        "check",
        "diagnose",
        "readonly-check",
        "types-check",
        "test",
        "verify",
        "notebook",
    ]
    with pytest.raises(SystemExit):
        lab.main(["check", "--keep"])
    seen = {}
    monkeypatch.setitem(lab.LAB_ACTIONS, "notebook", lambda **kwargs: seen.update(kwargs))
    assert lab.main(["notebook", "--keep"]) == 0
    assert seen == {"keep": True}


# --- 入口は、止まったら R の Rscript と同じく「Error: 理由」の 1 行を出して 1 を返す（README.md「テスト」）---
def test_main_prints_error_line_like_rscript(
    lab, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # --- 止まる操作の代わり（README.md「テスト」）---
    def broken() -> None:
        raise RuntimeError("こわれた")

    monkeypatch.setitem(lab.LAB_ACTIONS, "check", broken)
    assert lab.main(["check"]) == 1
    err = capsys.readouterr().err
    assert err == "Error: こわれた\n"


# --- 入口は、検査・実行のコンテナの中（LAB_RUNNER=1）でなければ、何もせずに止まる（README.md「テスト」）---
def test_main_runs_only_in_runner(
    lab, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    seen: list[str] = []
    monkeypatch.setitem(lab.LAB_ACTIONS, "check", lambda: seen.append("check"))
    monkeypatch.delenv("LAB_RUNNER")
    assert lab.main(["check"]) == 1
    assert seen == []
    assert "./lab python <操作>" in capsys.readouterr().err
    monkeypatch.setattr(subprocess, "run", None)
    for action in (lab.lab_network, lab.lab_db_stop):
        with pytest.raises(RuntimeError, match="./lab python <操作>"):
            action()
    monkeypatch.setenv("LAB_RUNNER", "1")
    assert lab.main(["check"]) == 0
    assert seen == ["check"]


# --- 実際の子プロセスの入口から、Docker より先の検査と stop の終了値を確かめる（README.md「テスト」）---
def test_child_entry_checks_runner_and_forwards_keep(lab, monkeypatch: pytest.MonkeyPatch) -> None:
    docker = lab.tmp / "docker"
    calls = lab.tmp / "docker-calls"
    docker.write_text('#!/bin/sh\necho called >> "$LAB_TEST_DOCKER_CALLS"\n', encoding="utf-8")
    docker.chmod(0o755)
    monkeypatch.setenv("PATH", f"{lab.tmp}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("LAB_TEST_DOCKER_CALLS", str(calls))
    monkeypatch.setenv("LAB_ACCEPT_EULA", "Y")
    monkeypatch.delenv("LAB_RUNNER")

    # --- 子のコマンドを起動し、終了値と出力を取る（README.md「テスト」）---
    def run(*args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "tools/lab.py", *args], cwd=ROOT, capture_output=True, text=True
        )

    stopped = run("stop")
    assert stopped.returncode == 1 and "Error: 検査・実行のコンテナの中" in stopped.stderr
    monkeypatch.setenv("LAB_RUNNER", "1")
    invalid = run("check", "--keep")
    assert invalid.returncode != 0 and "--keep は verify と notebook だけ" in invalid.stderr
    kept = run("notebook", "--keep")
    assert kept.returncode == 1 and "LAB_SQL_PASSWORD を設定してください。" in kept.stderr
    assert not calls.exists()
    assert run("stop").returncode == 0
    assert calls.read_text(encoding="utf-8").splitlines() == ["called"]


# --- 入口の ../lab は、知らない操作と --keep の誤りを、コンテナを起こす前に止める（README.md「テスト」）---
def test_entry_checks_action_before_docker(lab, tmp_path: Path) -> None:
    entry = ROOT.parent / "lab"
    if not entry.is_file() or shutil.which("bash") is None:
        pytest.skip("リポジトリの根の lab か bash が無い")
    lines = entry.read_text(encoding="utf-8").splitlines()
    line = next(text for text in lines if text.startswith("actions=("))
    assert line.removeprefix("actions=(").removesuffix(")").split() == list(lab.LAB_ACTIONS)
    calls = tmp_path / "calls"
    docker = tmp_path / "docker"
    docker.write_text(f"#!/bin/sh\necho \"$*\" >> '{calls}'\n", encoding="utf-8")
    docker.chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}"}
    wrong = (["r", "no-such-action"], ["r", "check", "--keep"], ["python", "verify", "--keep", "x"])
    for args in wrong:
        completed = subprocess.run(
            ["bash", str(entry), *args], env=env, capture_output=True, check=False
        )
        assert completed.returncode == 2
    assert not calls.exists()


# --- シェルのスクリプトで、変数の名前の直後に ASCII でない文字を置かない（README.md「テスト」）---
def test_shell_scripts_do_not_glue_variables_to_non_ascii() -> None:
    root = ROOT.parent
    if not (root / "lab").is_file():
        pytest.skip("リポジトリの根の lab が見えない")
    scripts = [root / "lab", root / ".githooks" / "pre-commit"]
    for folder in ("runner", "mounts", "sqlserver", "sqlserver_odbc_lab_*/tools"):
        scripts += sorted(root.glob(f"{folder}/*.sh"))
    pattern = re.compile(r"\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]")
    found = [
        f"{script.relative_to(root).as_posix()}:{number}"
        for script in scripts
        for number, line in enumerate(script.read_text(encoding="utf-8").splitlines(), 1)
        if pattern.search(line)
    ]
    assert found == []


# --- runner のイメージのタグを決めるファイルが、Dockerfile の COPY の元を全部含む（README.md「テスト」）---
def test_runner_tag_inputs_cover_dockerfile_copies() -> None:
    root = ROOT.parent
    if not (root / "lab").is_file():
        pytest.skip("リポジトリの根の lab が見えない")
    lines = (root / "lab").read_text(encoding="utf-8").splitlines()
    line = next(text for text in lines if text.startswith("runner_inputs=("))
    inputs = line.removeprefix("runner_inputs=(").removesuffix(")").split()
    sources = []
    for text in (root / "runner/Dockerfile").read_text(encoding="utf-8").splitlines():
        if text.startswith("COPY ") and "--from=" not in text:
            words = [word for word in text.split()[1:] if not word.startswith("--")]
            sources += words[:-1]
    assert "Dockerfile" in inputs
    assert [source for source in sources if source not in inputs] == []


# --- オブジェクトでない JSON を照合記録から外す（README.md「テスト」）---
def test_non_object_json_is_not_read_as_a_sender_record(lab, tmp_path: Path) -> None:
    records = tmp_path / "records"
    records.mkdir()
    for name, text in (("list.json", "[1, 2]"), ("text.json", '"text"'), ("number.json", "3")):
        (records / name).write_text(text, encoding="utf-8")
    assert lab_image.lab_records(records)["audits"] == []
