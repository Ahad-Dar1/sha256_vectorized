#!/usr/bin/env bash
# =============================================================================
# run_vector_sim.sh — Compile and simulate the vectorized SHA-256 engine
#
# Requires: Icarus Verilog 10+
# Usage:  chmod +x run_vector_sim.sh && ./run_vector_sim.sh
# =============================================================================
set -e

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
RTL="$PROJ/rtl"
TB="$PROJ/tb"
OUT="$PROJ/sim"
mkdir -p "$OUT"

echo "========================================================"
echo "  SHA-256 Vector Accelerator — Simulation"
echo "========================================================"

echo "[1/2] Compiling..."
iverilog -g2012 -Wall \
  -o "$OUT/sha256_vector_sim" \
  "$RTL/vector/sha256_vector_pkg.sv" \
  "$RTL/vector/sha256_lane.sv" \
  "$RTL/vector/sha256_lane_schedule.sv" \
  "$RTL/vector/sha256_vector_core.sv" \
  "$TB/vector/tb_sha256_vector_core.sv" \
  2>&1 | tee "$OUT/vector_compile.log"

echo "[2/2] Simulating..."
cd "$OUT"
vvp sha256_vector_sim 2>&1 | tee vector_sim.log

echo ""
echo "Log      : $OUT/vector_sim.log"
echo "Waveform : $OUT/sha256_vector_sim.vcd"

if [[ "$1" == "--wave" ]] && command -v gtkwave &>/dev/null; then
  gtkwave sha256_vector_sim.vcd &
fi
echo "========================================================"
