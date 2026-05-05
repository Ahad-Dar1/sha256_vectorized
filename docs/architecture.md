# SHA-256 Accelerator — Architecture Notes

## Block Diagram

```
                    ┌──────────────────────────────────────────────────┐
                    │             sha256_accelerator                   │
                    │                                                  │
 AXI4-Lite ────────►│  ┌─────────────────┐   ┌─────────────────────┐  │
 Write/Read         │  │  AXI4-Lite FSM  │   │    Register File    │  │
 Channels           │  │  (WS_IDLE /     │──►│  CTRL / STATUS      │  │
                    │  │   WS_DATA /     │   │  MSG_0 .. MSG_15    │  │
                    │  │   WS_RESP)      │   │  DIGEST_0..DIGEST_7 │  │
                    │  └─────────────────┘   └────────┬────────────┘  │
                    │                                 │                │
                    │                         core_block (512b)        │
                    │                         core_valid, core_first   │
                    │                                 │                │
                    │                   ┌─────────────▼─────────────┐  │
                    │                   │        sha256_core        │  │
                    │                   │                           │  │
                    │                   │  IDLE → LOAD → EXPAND    │  │
                    │                   │       → ROUNDS → DONE    │  │
                    │                   │                           │  │
                    │                   │  W[0..63]  (64 × 32b FF) │  │
                    │                   │  a,b,c,d,e,f,g,h (8×32b) │  │
                    │                   │  H0..H7  (8 × 32b)       │  │
                    │                   └────────────┬──────────────┘  │
                    │                               │                  │
                    │                  digest[255:0], digest_valid     │
                    │                               │                  │
                    │             ┌─────────────────▼──────────┐       │
                    │             │  Digest Latch (1-cycle DLY)│       │
                    │             │  dig_words[0..7]           │       │
                    │             └────────────────────────────┘       │
                    │                                                  │
 irq_o ◄───────────│── done_flag / core_dv                           │
                    └──────────────────────────────────────────────────┘
```

## Key Design Decisions

### Full 64-word Schedule Array
The implementation stores all 64 W words in registers rather than using a
16-word sliding window. This simplifies the datapath: the EXPAND state fills
W[16..63] sequentially before ROUNDS begins, so the ROUNDS state can simply
index W[cnt] directly with no shifting or reordering logic.

Trade-off: uses 64×32 = 2048 bits of registers vs 16×32 = 512 bits for a
sliding window. Acceptable for most targets; a sliding window variant is
provided in sha256_msg_schedule.sv for area-constrained designs.

### One Round per Cycle
Each clock cycle in the ROUNDS state advances all 8 working variables (a..h)
by one SHA-256 compression round. This is a fully iterative design with no
loop unrolling or pipelining between rounds.

### Digest Capture Timing
The digest output of sha256_core reads directly from H0..H7 registers, which
are updated in the DONE state. The `digest_valid` pulse fires the same cycle
as the register update. Because of non-blocking assignment (NBA) semantics,
the digest output is stable on the *next* cycle. The accelerator therefore
uses a 1-cycle delay (`core_dv_r`) before latching `dig_words`.

### AXI4-Lite Simultaneous Address+Data
The write state machine optimises for the common case where the host drives
both `awvalid` and `wvalid` in the same cycle (typical for AXI4-Lite masters).
It accepts both in a single cycle and moves directly to WS_RESP.

## Latency Breakdown (cycles per 512-bit block)

| Phase   | Cycles | Description                        |
|---------|--------|------------------------------------|
| LOAD    | 1      | Parallel load of W[0..15]          |
| EXPAND  | 48     | Fill W[16..63], one word per cycle |
| ROUNDS  | 64     | 64 compression rounds              |
| DONE    | 1      | H accumulation + digest_valid      |
| **Total** | **114** | **Cycles from msg_valid to digest_valid** |

Plus AXI overhead for register writes/reads.
