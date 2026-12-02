"""Self-test for the resume guard: preds_io.skip_done(). Assert-based, no fixtures."""
import json
import shutil
import tempfile
from pathlib import Path

import preds_io

tmp = Path(tempfile.mkdtemp())
cfg = {"out": tmp, "out_dir": str(tmp)}


def make_run(name, meta):
    p = tmp / "preds" / name
    p.mkdir(parents=True)
    (p / "run.json").write_text(meta, encoding="utf-8")


# complete cv run -> skip
make_run("done5", json.dumps({"folds": [0, 1, 2, 3, 4]}))
assert preds_io.skip_done(cfg, "done5", [0, 1, 2, 3, 4]) is True
# partial folds (killed mid-run) -> retrain
make_run("partial", json.dumps({"folds": [0, 1, 2]}))
assert preds_io.skip_done(cfg, "partial", [0, 1, 2, 3, 4]) is False
# no run.json at all -> retrain
assert preds_io.skip_done(cfg, "nonexistent", [0, 1, 2, 3, 4]) is False
# corrupt json (killed during write) -> retrain
make_run("corrupt", "{broken")
assert preds_io.skip_done(cfg, "corrupt", [0, 1, 2, 3, 4]) is False
# loco style: only fold 0 expected and present -> skip
make_run("loco0", json.dumps({"folds": [0]}))
assert preds_io.skip_done(cfg, "loco0", [0]) is True
# meta without folds key -> never treat as done
make_run("nofolds", json.dumps({"kind": "baseline"}))
assert preds_io.skip_done(cfg, "nofolds", [0, 1, 2, 3, 4]) is False

shutil.rmtree(tmp)
print("skip_done self-test OK")
