"""Step 5: one Phase 3 report, results/phase3/phase3.md, from the four step reports (whichever exist)."""
from common3 import load

PARTS = ["baseline.md", "probes.md", "swaps.md", "calibration.md", "gate.md"]


def main():
    cfg = load()
    body = ["# Phase 3: closing the single-encoder track",
            "Figures: `figures/phase3/` (probes.png, swaps.png, risk_coverage.png, coverage.png)."]
    for name in PARTS:
        p = cfg["r3"] / name
        if p.exists():
            body.append(p.read_text(encoding="utf-8").replace("\n# ", "\n## ", 1).replace("# ", "## ", 1))
        else:
            body.append(f"## {name}: missing (that step did not finish)")
    out = cfg["r3"] / "phase3.md"
    out.write_text("\n\n".join(body) + "\n", encoding="utf-8")
    print(f"-> {out}")


if __name__ == "__main__":
    main()
