# SHA-256 Hardware Accelerator

A fully verified, production-quality **SHA-256 hardware accelerator** implemented in **SystemVerilog**, with an **AXI4-Lite** register interface. Validated against NIST FIPS 180-4 test vectors.

---

## Table of Contents

1. [Overview](#overview)
2. [Directory Structure](#directory-structure)
3. [Architecture](#architecture)
4. [Register Map](#register-map)
5. [Timing & Performance](#timing--performance)
6. [Simulation (Quickstart)](#simulation-quickstart)
7. [File Descriptions](#file-descriptions)
8. [AXI4-Lite Usage Flow](#axi4-lite-usage-flow)
9. [SHA-256 Algorithm Summary](#sha-256-algorithm-summary)
10. [Test Vectors](#test-vectors)
11. [Synthesis Notes](#synthesis-notes)
12. [Future Work (RISC-V Integration)](#future-work-risc-v-integration)

---

## Overview

```
┌────────────────────────────────────────────────────────┐
│               sha256_accelerator (Top Level)           │
│                                                        │
│   AXI4-Lite ──► Register File ──► sha256_core         │
│    Slave         (CTRL/STATUS/      │                  │
│    Interface      MSG/DIGEST)       ▼                  │
│                               ┌──────────────┐         │
│                               │  sha256_core │         │
│                               │  (FSM-based) │         │
│                               │  64-round    │         │
│                               │  compression │         │
│                               └──────────────┘         │
│                                                        │
│   irq_o ◄─────────────────── digest_valid (1-cycle)   │
└────────────────────────────────────────────────────────┘
```

Key features:
- **Full SHA-256** per FIPS PUB 180-4
- **AXI4-Lite** slave interface for easy SoC integration
- **Multi-block** support via `FIRST_BLOCK` flag (chain blocks for long messages)
- **Interrupt** output (`irq_o`) pulses one cycle when a hash completes
- **Self-checking testbench** with NIST reference vectors
- Clean, fully commented **SystemVerilog** source

---

## Directory Structure

```
sha256_accelerator/
├── README.md                    ← This file
│
├── rtl/                         ← Synthesisable RTL
│   ├── sha256_pkg.sv            ← Types, constants, K() function
│   ├── sha256_core.sv           ← SHA-256 compression engine (FSM)
│   ├── sha256_accelerator.sv    ← Top-level with AXI4-Lite interface
│   │
│   │   (Reference / standalone modules — not in synthesis hierarchy)
│   ├── sha256_functions.sv      ← Ch, Maj, Sigma combinational functions
│   ├── sha256_round.sv          ← Single compression round (combinational)
│   └── sha256_msg_schedule.sv   ← Sliding-window message schedule expander
│
├── tb/
│   └── tb_sha256_accelerator.sv ← Self-checking AXI testbench (5 tests)
│
├── sim/
│   └── run_sim.sh               ← Compile & simulate script (Icarus Verilog)
│
└── docs/
    └── (see this README)
```

---

## Architecture

### sha256_core FSM

The core uses a 5-state FSM:

```
          msg_valid
 IDLE ─────────────► LOAD ──► EXPAND ──► ROUNDS ──► DONE
  ▲                                                    │
  └────────────────────────────────────────────────────┘
                      digest_valid pulse on DONE exit
```

| State  | Duration | Action |
|--------|----------|--------|
| IDLE   | until `msg_valid` | Wait; optionally reload H constants |
| LOAD   | 1 cycle | Copy 16 message words into `W[0..15]` in parallel |
| EXPAND | 48 cycles | Compute `W[16..63]` (one word/cycle) |
| ROUNDS | 64 cycles | Run 64 compression rounds (one/cycle) |
| DONE   | 1 cycle | `H[i] += working_var[i]`; pulse `digest_valid` |

**Total latency:** 115 cycles per 512-bit block.

### sha256_accelerator Write Flow

```
Host writes CTRL[START] ─► ctrl_start strobe ─► core_valid pulse ─► core begins
                                                         ▲
                                                    (if core_ready)
```

---

## Register Map

Base address determined by your SoC interconnect.

| Offset | Name      | R/W | Description |
|--------|-----------|-----|-------------|
| `0x00` | `CTRL`    | R/W | Control register |
| `0x04` | `STATUS`  | R   | Status register |
| `0x08` | `MSG_0`   | R/W | Message block word 0 (bits [511:480]) |
| `0x0C` | `MSG_1`   | R/W | Message block word 1 (bits [479:448]) |
| ...    | ...       | ... | ... |
| `0x44` | `MSG_15`  | R/W | Message block word 15 (bits [31:0]) |
| `0x48` | `DIGEST_0`| R   | Hash output word 0 (bits [255:224]) |
| `0x4C` | `DIGEST_1`| R   | Hash output word 1 |
| ...    | ...       | ... | ... |
| `0x64` | `DIGEST_7`| R   | Hash output word 7 (bits [31:0]) |

### CTRL Register (0x00)

| Bit | Name         | Description |
|-----|--------------|-------------|
| 0   | `START`      | Write 1 to start hashing. Self-clears after one cycle. |
| 1   | `SW_RESET`   | Write 1 to synchronously reset the core. |
| 2   | `FIRST_BLOCK`| 1 = use SHA-256 initial hash constants (first block of message). 0 = chain from previous digest (subsequent blocks). |

### STATUS Register (0x04)

| Bit | Name    | Description |
|-----|---------|-------------|
| 0   | `READY` | 1 = core is idle and ready to accept a new block. |
| 1   | `DONE`  | 1 = hash complete; digest is valid. Cleared on next START. |

---

## Timing & Performance

| Parameter           | Value              |
|---------------------|--------------------|
| Clock               | Any (tested at simulation) |
| Latency per block   | 115 clock cycles   |
| Throughput          | 512 bits / 115 cycles |
| Multi-block support | Yes (FIRST_BLOCK=0 to chain) |
| Reset               | Synchronous, active-low (`rst_n`) |

---

## Simulation (Quickstart)

**Requirements:** [Icarus Verilog](http://iverilog.icarus.com/) ≥ 10.0

```bash
cd sha256_accelerator/sim
chmod +x run_sim.sh
./run_sim.sh
```

Expected output:

```
=============================================================
   SHA-256 Accelerator — Full System Testbench
   Reference: FIPS PUB 180-4
=============================================================

[TEST 1] SHA256("abc")
  [0]  ba7816bf    ba7816bf    PASS
  [1]  8f01cfea    8f01cfea    PASS
  ...
  => PASSED: SHA256(abc)

[TEST 2] SHA256("") empty string
  => PASSED: SHA256(empty)

[TEST 3] STATUS register bits
  STATUS[READY]=1 before start : PASS
  STATUS[DONE]=0  before start : PASS
  STATUS[DONE]=1  after hash   : PASS

[TEST 4] IRQ pulse detection
  IRQ pulse at cycle 116 : PASS

[TEST 5] START bit self-clearing
  START cleared after write    : PASS

=============================================================
  PASSED : 7   FAILED : 0
  *** ALL TESTS PASSED ***
=============================================================
```

To view waveforms (requires GTKWave):

```bash
./run_sim.sh --wave
```

---

## File Descriptions

### `rtl/sha256_pkg.sv`
SystemVerilog package imported by all modules. Contains:
- `typedef logic [31:0] word_t` — 32-bit word alias
- `typedef logic [255:0] hash_t` — 256-bit digest alias
- `typedef logic [511:0] block_t` — 512-bit block alias
- Initial hash constants `H0_INIT` … `H7_INIT`
- `function get_K(t)` — returns round constant K[t] via a `case` statement

### `rtl/sha256_core.sv`
The SHA-256 compression engine. Uses a **5-state FSM**:
- Stores 64 message schedule words `W[0..63]` in registers
- EXPAND state fills W[16..63] one word per cycle
- ROUNDS state executes 64 compression rounds
- All SHA-256 functions (Ch, Maj, Σ0, Σ1, σ0, σ1) are computed inline as combinational logic

### `rtl/sha256_accelerator.sv`
Top-level wrapper. Provides:
- AXI4-Lite slave write path (3-state FSM: `WS_IDLE → WS_DATA → WS_RESP`)
- AXI4-Lite slave read path (registered, single-cycle latency)
- Register file: CTRL, STATUS, MSG_0..15, DIGEST_0..7
- 1-cycle delayed digest latch (`core_dv_r`) ensures H registers are stable before capture
- `irq_o` 1-cycle pulse on completion

### `rtl/sha256_functions.sv` *(Reference)*
Standalone combinational module implementing all six SHA-256 functions as explicit port outputs. Useful for understanding or unit-testing the functions independently.

### `rtl/sha256_round.sv` *(Reference)*
Standalone combinational module for a single SHA-256 compression round. Can be used in an unrolled (fully pipelined) implementation.

### `rtl/sha256_msg_schedule.sv` *(Reference)*
Sliding-window (16-deep) message schedule expander. An alternative to the full 64-register approach, trading register count for more complex timing.

### `tb/tb_sha256_accelerator.sv`
Self-checking testbench with 5 tests and 7 assertions:
1. SHA256("abc") — full digest check
2. SHA256("") — full digest check
3. STATUS[READY] and STATUS[DONE] bit behaviour
4. IRQ pulse detection
5. START bit self-clearing

---

## AXI4-Lite Usage Flow

### Single-block message (≤ 55 bytes + padding fits in 512 bits)

```
1. Pad your message to 512 bits:
      [message bytes] [0x80] [zero padding] [64-bit big-endian bit-length]

2. Write 16 x 32-bit words to MSG_0..MSG_15 (big-endian word order).

3. Write CTRL = 0x05  (START=1, FIRST_BLOCK=1)

4. Poll STATUS until STATUS[DONE]=1   (or wait for irq_o pulse)

5. Read DIGEST_0..DIGEST_7 for the 256-bit hash (big-endian word order).
```

### Multi-block message

```
Block 1:  Write MSG, write CTRL=0x05 (FIRST_BLOCK=1), wait DONE
Block 2:  Write MSG, write CTRL=0x01 (FIRST_BLOCK=0), wait DONE
...
Block N:  Write MSG, write CTRL=0x01 (FIRST_BLOCK=0), wait DONE → read DIGEST
```

---

## SHA-256 Algorithm Summary

SHA-256 processes messages in 512-bit blocks. Each block goes through:

1. **Message Schedule Expansion**: 16 input words → 64 schedule words W[0..63]
   ```
   W[t] = σ1(W[t-2]) + W[t-7] + σ0(W[t-15]) + W[t-16]   for t = 16..63
   ```

2. **Compression** (64 rounds): Eight 32-bit working variables {a,b,c,d,e,f,g,h}
   ```
   T1 = h + Σ1(e) + Ch(e,f,g) + K[t] + W[t]
   T2 = Σ0(a) + Maj(a,b,c)
   {h,g,f,e,d,c,b,a} = {g,f,e,d+T1,c,b,a,T1+T2}
   ```

3. **Accumulation**: `H[i] += working_variable[i]` (mod 2³²)

**SHA-256 Functions:**

| Symbol | Formula |
|--------|---------|
| Ch(x,y,z) | `(x & y) ^ (~x & z)` |
| Maj(x,y,z) | `(x & y) ^ (x & z) ^ (y & z)` |
| Σ0(x) | `ROTR(x,2) ^ ROTR(x,13) ^ ROTR(x,22)` |
| Σ1(x) | `ROTR(x,6) ^ ROTR(x,11) ^ ROTR(x,25)` |
| σ0(x) | `ROTR(x,7) ^ ROTR(x,18) ^ SHR(x,3)` |
| σ1(x) | `ROTR(x,17) ^ ROTR(x,19) ^ SHR(x,10)` |

---

## Test Vectors

From NIST FIPS 180-4:

### SHA256("abc")
```
Message (hex): 61 62 63
Padded block:  61626380 00000000 00000000 00000000
               00000000 00000000 00000000 00000000
               00000000 00000000 00000000 00000000
               00000000 00000000 00000000 00000018

Digest: ba7816bf 8f01cfea 414140de 5dae2223
        b00361a3 96177a9c b410ff61 f20015ad
```

### SHA256("") (empty string)
```
Padded block:  80000000 00000000 00000000 00000000
               00000000 00000000 00000000 00000000
               00000000 00000000 00000000 00000000
               00000000 00000000 00000000 00000000

Digest: e3b0c442 98fc1c14 9afbf4c8 996fb924
        27ae41e4 649b934c a495991b 7852b855
```

---

## Synthesis Notes

- All RTL is **synchronous** with a single clock domain.
- Reset is **active-low synchronous** (`rst_n`).
- The 64-word W array (`W[0:63]`) synthesises to flip-flops (~2048 bits).
- No memories, RAMs, or IP blocks are used — purely standard cells.
- The `do_write` task in `sha256_accelerator.sv` generates a synthesis warning in some tools; it can be inlined if needed.
- Target any FPGA or ASIC process — no vendor primitives used.

---

## Future Work (RISC-V Integration)

The second goal of this project is to integrate this accelerator as a **memory-mapped peripheral** in a RISC-V SoC. The AXI4-Lite interface is already the standard attachment point. Next steps:

1. **Memory map assignment**: Place the accelerator at a fixed base address in the RISC-V address space (e.g., `0x4000_0000`).
2. **PLIC interrupt**: Route `irq_o` to the platform-level interrupt controller.
3. **Driver software**: Write a C driver using the register map defined above.
4. **Verification**: Run the NIST vectors from RISC-V software, checking digest via memory-mapped read.

---

*Reference: NIST FIPS PUB 180-4 — Secure Hash Standard (SHS)*
