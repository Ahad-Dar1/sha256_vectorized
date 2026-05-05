# SHA-256 Vectorized Accelerator

Extension of the scalar SHA-256 core into a **multi-lane parallel engine** — hashing N independent messages in the same number of cycles as one.

---

## What "Vectorized" Means Here

```
Scalar (original core):           Vectorized (this design, NL=4):

Round t:                          Round t — all 4 messages simultaneously:
  K[t] ──► one_round(a,b,...,W)     K[t] ──► lane_0_round(a0,b0,...,W0)
                                           ──► lane_1_round(a1,b1,...,W1)
  1 hash every 114 cycles           ──► lane_2_round(a2,b2,...,W2)
                                           ──► lane_3_round(a3,b3,...,W3)

                                    4 hashes every 114 cycles  (4× speedup)
```

The FSM, round counter, and K[t] constant are **shared** (one copy, broadcast).  
The message schedule W[t], working variables {a..h}, and hash H[0..7] are **private per lane**.

This is the hardware equivalent of **SIMD multi-buffer hashing** (like Intel AVX2 does in software).

---

## Verified Results

```
[TEST 1] All 4 lanes SHA256("abc")        → PASS (all 4 lanes)
[TEST 2] All 4 lanes SHA256("")           → PASS (all 4 lanes)
[TEST 3] 4 different msgs simultaneously  → PASS (lanes 0/2=abc, 1/3=empty)
[TEST 4] Throughput measurement:
         Vector (4 lanes): 4 hashes / 116 cycles  [29.0 cycles/hash]
         Scalar (1 lane) : 4 hashes / 464 cycles [116.0 cycles/hash]
         Speedup: 4.00×
[TEST 5] Multi-block chaining lane 0      → PASS

TOTAL: 20/20 PASSED
```

---

## New Files

```
rtl/vector/
├── sha256_vector_pkg.sv          ← Package: NUM_LANES param, types, get_K()
├── sha256_lane.sv                ← One combinational compression round (1 lane)
├── sha256_lane_schedule.sv       ← Per-lane W[0..63] schedule unit
├── sha256_vector_core.sv         ← NL parallel lanes + shared FSM  ← KEY FILE
└── sha256_vector_accelerator.sv  ← AXI4-Lite top-level for vector engine

tb/vector/
└── tb_sha256_vector_core.sv      ← Self-checking 5-test testbench

sim/
└── run_vector_sim.sh             ← Compile & simulate script
```

---

## Architecture

```
┌──────────────────────────────────────────────────────────────────┐
│                    sha256_vector_core  (NL=4)                    │
│                                                                  │
│   ┌─────────────────────────────────────────────────────────┐   │
│   │               Shared Control (broadcast)                │   │
│   │   FSM: IDLE→LOAD→EXPAND→ROUNDS→DONE                    │   │
│   │   cnt[5:0]  ──────────────────────────────────────────► │   │
│   │   K[t] = get_K(cnt)  ──────────────────────────────────► │   │
│   └─────────────────────────────────────────────────────────┘   │
│         │                │                │               │      │
│         ▼                ▼                ▼               ▼      │
│   ┌──────────┐    ┌──────────┐    ┌──────────┐   ┌──────────┐  │
│   │  Lane 0  │    │  Lane 1  │    │  Lane 2  │   │  Lane 3  │  │
│   │──────────│    │──────────│    │──────────│   │──────────│  │
│   │W[0..63]  │    │W[0..63]  │    │W[0..63]  │   │W[0..63]  │  │
│   │a,b,c,d,  │    │a,b,c,d,  │    │a,b,c,d,  │   │a,b,c,d,  │  │
│   │e,f,g,h   │    │e,f,g,h   │    │e,f,g,h   │   │e,f,g,h   │  │
│   │H[0..7]   │    │H[0..7]   │    │H[0..7]   │   │H[0..7]   │  │
│   │──────────│    │──────────│    │──────────│   │──────────│  │
│   │digest[0] │    │digest[1] │    │digest[2] │   │digest[3] │  │
│   └──────────┘    └──────────┘    └──────────┘   └──────────┘  │
└──────────────────────────────────────────────────────────────────┘
```

---

## Timing (NL=4)

| Phase  | Cycles | Description |
|--------|--------|-------------|
| LOAD   | 1      | All 4 lanes load W[0..15] in parallel |
| EXPAND | 48     | All 4 lanes expand W[16..63] in lockstep |
| ROUNDS | 64     | All 4 lanes run 64 compression rounds |
| DONE   | 1      | All 4 lanes accumulate H and output digests |
| **Total** | **114** | **4 hashes in 114 cycles → 29 cycles/hash** |

Scaling to NL=8 gives 8 hashes in 114 cycles (14.25 cycles/hash), etc.

---

## Quickstart

```bash
cd sha256_accelerator/sim
chmod +x run_vector_sim.sh
./run_vector_sim.sh
```

---

## Scaling

Change one line in `sha256_vector_pkg.sv`:

```systemverilog
parameter int NUM_LANES = 8;   // was 4 — now 8× throughput
```

Hardware cost scales linearly with NL:
- Registers: NL × (64 W-words + 8 H-words + 8 working vars) × 32 bits
- Logic: NL × one compression round (adders + rotations)
- K[t] ROM and FSM: shared, **does not scale**

---

## AXI4-Lite Vector Register Map

| Offset | Register | Description |
|--------|----------|-------------|
| `0x000` | CTRL | [0]=START [1]=SW_RESET |
| `0x004` | STATUS | [0]=READY [1]=DONE |
| `0x008` | LANE_CFG | Per-lane FIRST_BLOCK flags [NL-1:0] |
| `0x00C` | LANE_EN | Per-lane enable mask [NL-1:0] |
| `0x100 + lane*0x40 + word*4` | MSG[lane][word] | 512-bit message block for each lane |
| `0x300 + lane*0x20 + word*4` | DIGEST[lane][word] | 256-bit digest for each lane |

---

## Connection to RISC-V

The `irq_o[NL-1:0]` port provides one interrupt per lane. In a RISC-V SoC:
- Route each bit to a separate PLIC source, **or**
- OR all bits together for a single shared interrupt, **or**
- Use the LANE_EN mask to only activate needed lanes per workload
