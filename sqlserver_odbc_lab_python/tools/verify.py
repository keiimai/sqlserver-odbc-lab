# --- 通しの確認を実行し、記録を始めて閉じる（対：tools/verify.R、README.md「確認」）---
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

import odbc_verify  # noqa: E402
import repro  # noqa: E402


# --- 通しの確認を実行し、失敗理由を標準エラーに出す（README.md「確認」）---
def main(config: str = "configs/verify.yaml") -> int:
    try:
        root = repro.find_root()
        cfg = repro.config_load(root / config)
        repro.set_seed(cfg["seed"])
        inputs = [config]
        extract = cfg.get("extract")
        if extract is not None:
            inputs.extend(
                extract[key] for key in ("query", "validation") if extract.get(key) is not None
            )
        state = repro.run(cfg, inputs=inputs)
        try:
            reason = odbc_verify.odbc_verify(state, cfg)
        except Exception as exc:
            repro.fail(state, exc)
            raise
        if reason:
            repro.fail(state, reason)
            raise RuntimeError(reason)
        repro.finish(state)
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr, flush=True)
        return 1
    print("LAB VERIFY PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
