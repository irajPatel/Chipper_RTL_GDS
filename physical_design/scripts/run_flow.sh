#!/usr/bin/env bash
# run_flow.sh - full RTL->GDS (LibreLane Classic flow, Docker) for ringsec80_top
#   bash scripts/run_flow.sh [run_tag]            (default tag: pnr)
# Output: physical_design/runs/<tag>/, console log: physical_design/logs/<tag>.log
set -euo pipefail
PD=$(cd "$(dirname "$0")/.." && pwd)
TAG=${1:-pnr}
cd "$PD"
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root "$HOME/.ciel" \
          --run-tag "$TAG" --overwrite config.json 2>&1 | tee "logs/$TAG.log"
