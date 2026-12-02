#!/usr/bin/env bash
# Overnight rebuild after face extraction finishes (2026-12-01/02). Two chains, both logged in probe_cache/logs:
#   v0_repro.log : the ORIGINAL v0 scripts, unchanged, to reproduce the report's published numbers from the rebuilt features
#   v1_final.log : the v1 recipe (speaker norm + MELD 0.5 + soft labels) and the v0 recipe under the same v1 protocols
# Run from this folder:  bash overnight_v1.sh   (paths from emotion_server/local.env: SOLACE_TRAIN_PYTHON, SOLACE_FEATURE_CACHE)
set -u
cd "$(dirname "$0")"
setting() { local v="${!1:-}"; [ -n "$v" ] || v=$(grep -E "^$1=" ../../emotion_server/local.env | head -1 | cut -d= -f2- | tr -d '\r'); echo "$v"; }
E=$(setting SOLACE_TRAIN_PYTHON)
CACHE=$(setting SOLACE_FEATURE_CACHE)
LOGS="$CACHE/logs"
FACE="$CACHE/face_v2/full"
until [ -f "$FACE/meld_027.npz" ]; do sleep 60; done   # last MELD face block (13,706 clips / 500)
sleep 30

v0_chain() {
  L=$LOGS/v0_repro.log
  for step in fused_cache.py eval_grouped.py eval_grouped_report.py eval_grouped_va.py eval_grouped_va_report.py \
              ref_stats.py train_prod.py eval_meld.py; do
    echo "=== $step $(date +%T)" >> $L
    $E $step >> $L 2>&1 || echo "FAILED $step" >> $L
  done
  echo "V0 REPRO DONE $(date +%T)" >> $L
}

v1_chain() {
  L=$LOGS/v1_final.log
  V1="--norm speaker --meld 0.5 --soft"
  run() { echo "=== $* $(date +%T)" >> $L; $E "$@" >> $L 2>&1 || echo "FAILED $*" >> $L; }
  run train_v1.py --name full_v0r                  # v0 recipe, all face, val (as served)
  run train_v1.py --name full_v1 $V1               # v1 recipe, all face, val; its temps calibrate the export
  run grouped_v1.py --name v0r                     # person-grouped OOF, v0 recipe as served
  run grouped_v1.py --name v1 $V1                  # person-grouped OOF, v1 recipe
  run train_v1.py --name final_v1 $V1 --final --seeds 5    # deployable heads; TEST splits incl. MELD test (once)
  run train_v1.py --name final_v0r --final --seeds 5       # v0 recipe on the same test protocol, for the comparison
  run export_v1.py --final final_v1 --ablation full_v1 --version emotion-v1
  echo "V1 FINAL DONE $(date +%T)" >> $L
}

v0_chain &
v1_chain &
wait
echo "OVERNIGHT DONE $(date +%T)" >> $LOGS/v1_final.log
