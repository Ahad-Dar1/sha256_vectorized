#!/usr/bin/env bash
# =============================================================================
# run_sim.sh — Compile and simulate the SHA-256 accelerator
#
# Requires: Icarus Verilog 10+ (iverilog / vvp)
# Usage:
#   chmod +x run_sim.sh && ./run_sim.sh
#   ./run_sim.sh --wave        # also open GTKWave if installed
#
# Output:
#   sim/sha256_sim.vcd   — waveform dump
#   sim/sim.log          — simulation transcript
# =============================================================================
set -e

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
RTL="$PROJ/rtl"
TB="$PROJ/tb"
OUT="$PROJ/sim"
mkdir -p "$OUT"

echo "========================================================"
echo "  SHA-256 Accelerator — Simulation"
echo "========================================================"

echo "[1/2] Compiling..."
iverilog -g2012 -Wall \
  -o "$OUT/sha256_sim" \
  "$RTL/sha256_pkg.sv" \
  "$RTL/sha256_core.sv" \
  "$RTL/sha256_accelerator.sv" \
  "$TB/tb_sha256_accelerator.sv" \
  2>&1 | tee "$OUT/compile.log"

echo "[2/2] Simulating..."
cd "$OUT"
vvp sha256_sim 2>&1 | tee sim.log

echo ""
echo "Results saved to: $OUT/sim.log"
echo "Waveform saved to: $OUT/sha256_sim.vcd"

if [[ "$1" == "--wave" ]] && command -v gtkwave &>/dev/null; then
  echo "Opening GTKWave..."
  gtkwave sha256_sim.vcd &
fi
echo "========================================================"
