// =============================================================================
// File        : sha256_vector_core.sv
// Project     : SHA-256 Vectorized Accelerator
// Description : NUM_LANES parallel SHA-256 compression engines sharing one FSM.
//
// ┌─────────────────────────────────────────────────────────────────────────┐
// │                        sha256_vector_core                               │
// │                                                                         │
// │  Shared FSM + Counter (broadcast to all lanes)                          │
// │  ┌────────┐  ┌──────────────────────────────────────────────────────┐   │
// │  │  FSM   │  │              Vector Datapath                          │   │
// │  │IDLE    │  │  Lane 0          Lane 1    ...   Lane N-1            │   │
// │  │LOAD    │─►│  ┌──────────┐  ┌──────────┐     ┌──────────┐        │   │
// │  │EXPAND  │  │  │ schedule │  │ schedule │     │ schedule │        │   │
// │  │ROUNDS  │  │  │ W[0..63] │  │ W[0..63] │     │ W[0..63] │        │   │
// │  │DONE    │  │  └────┬─────┘  └────┬─────┘     └────┬─────┘        │   │
// │  └────────┘  │       │w[t]          │w[t]            │w[t]           │   │
// │              │  ┌────▼─────┐  ┌────▼─────┐     ┌────▼─────┐        │   │
// │  K[t] ──────►│  │sha256    │  │sha256    │     │sha256    │        │   │
// │  (shared)    │  │  _lane   │  │  _lane   │     │  _lane   │        │   │
// │              │  │ a..h regs│  │ a..h regs│     │ a..h regs│        │   │
// │              │  └────┬─────┘  └────┬─────┘     └────┬─────┘        │   │
// │              │       │              │                 │              │   │
// │              │  H0..H7[0]     H0..H7[1]         H0..H7[N-1]        │   │
// │              └──────────────────────────────────────────────────────┘   │
// └─────────────────────────────────────────────────────────────────────────┘
//
// KEY INSIGHT — what makes this "vectorized":
//   - The FSM, round counter, and K[t] are SHARED (one instance, broadcast)
//   - Every lane executes IDENTICAL operations every cycle
//   - Only the DATA differs: W[t], a..h, H0..H7 are all private per-lane
//   - This is identical in concept to SIMD: Single Instruction, Multiple Data
//
// Parameters:
//   NUM_LANES  — number of parallel SHA-256 lanes (power of 2: 1,2,4,8,16)
//
// Timing:
//   All NUM_LANES hashes complete in the same 114 cycles as a scalar hash.
//   Throughput = NUM_LANES / 114 hashes per cycle.
//
// Interface:
//   msg_blocks   — NUM_LANES × 512-bit input, one block per lane
//   first_block  — NUM_LANES bits, per-lane first-block flag (for chaining)
//   msg_valid    — start processing (all lanes launch together)
//   digests      — NUM_LANES × 256-bit output
//   digest_valid — 1-cycle pulse when all digests are ready
//   lane_active  — NUM_LANES-bit mask; which lanes have valid data loaded
// =============================================================================

module sha256_vector_core
  import sha256_vector_pkg::*;
#(
  parameter int NL = NUM_LANES  // number of parallel lanes
)(
  input  logic         clk,
  input  logic         rst_n,

  // --- Input: one block per lane ---
  input  logic [511:0] msg_blocks  [0:NL-1], // per-lane 512-bit padded block
  input  logic         first_block [0:NL-1], // 1=use init H, 0=chain previous
  input  logic [NL-1:0] lane_en,             // which lanes carry valid data

  // --- Handshake ---
  input  logic         msg_valid,   // pulse: load all lanes and begin
  output logic         msg_ready,   // 1 when idle and ready for new batch
  output logic         digest_valid, // 1-cycle pulse when digests are ready

  // --- Output: one digest per lane ---
  output logic [NL-1:0][255:0] digests_packed  // packed: digests_packed[lane]
);

  // --------------------------------------------------------------------------
  // FSM state encoding
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] {
    IDLE   = 3'd0,
    LOAD   = 3'd1,
    EXPAND = 3'd2,
    ROUNDS = 3'd3,
    DONE   = 3'd4
  } state_t;

  state_t state;

  // --------------------------------------------------------------------------
  // Shared counter (used for both EXPAND and ROUNDS phases)
  // --------------------------------------------------------------------------
  logic [5:0] cnt;          // 0..63

  // Shared control signals broadcast to all lanes
  logic       sched_load;   // pulse: load W[0..15]
  logic       sched_expand; // pulse: fill one W word
  logic [5:0] exp_idx;      // which expansion slot (0..47 -> W[16..63])

  // Shared round constant K[t] — computed once, used by all lanes
  logic [31:0] K_t;
  assign K_t = get_K(cnt);

  // --------------------------------------------------------------------------
  // Per-lane intermediate hash accumulators H[0..7]
  // These persist between blocks for multi-block chaining
  // --------------------------------------------------------------------------
  logic [31:0] H [0:NL-1][0:7];  // H[lane][word]

  // --------------------------------------------------------------------------
  // Per-lane working variables a..h (registered between rounds)
  // --------------------------------------------------------------------------
  logic [31:0] a_r [0:NL-1], b_r [0:NL-1], c_r [0:NL-1], d_r [0:NL-1];
  logic [31:0] e_r [0:NL-1], f_r [0:NL-1], g_r [0:NL-1], h_r [0:NL-1];

  // --------------------------------------------------------------------------
  // Per-lane combinational round outputs (wires from sha256_lane instances)
  // --------------------------------------------------------------------------
  logic [31:0] a_nx [0:NL-1], b_nx [0:NL-1], c_nx [0:NL-1], d_nx [0:NL-1];
  logic [31:0] e_nx [0:NL-1], f_nx [0:NL-1], g_nx [0:NL-1], h_nx [0:NL-1];

  // --------------------------------------------------------------------------
  // Per-lane message schedule W outputs
  // --------------------------------------------------------------------------
  logic [31:0] W_lane [0:NL-1];  // W[t] for each lane this round

  // --------------------------------------------------------------------------
  // Generate: instantiate NL schedule units and NL compression lanes
  // --------------------------------------------------------------------------
  genvar gl;
  generate
    for (gl = 0; gl < NL; gl++) begin : gen_lane

      // ---- Per-lane message schedule ----------------------------------------
      sha256_lane_schedule u_sched (
        .clk       (clk),
        .rst_n     (rst_n),
        .load      (sched_load),
        .expand    (sched_expand),
        .exp_idx   (exp_idx),
        .round_idx (cnt),
        .msg_block (msg_blocks[gl]),
        .w_out     (W_lane[gl])
      );

      // ---- Per-lane compression round (combinational) -----------------------
      sha256_lane u_lane (
        .a_in  (a_r[gl]), .b_in (b_r[gl]),
        .c_in  (c_r[gl]), .d_in (d_r[gl]),
        .e_in  (e_r[gl]), .f_in (f_r[gl]),
        .g_in  (g_r[gl]), .h_in (h_r[gl]),
        .w_in  (W_lane[gl]),
        .k_in  (K_t),         // SHARED K[t] broadcast to all lanes
        .a_out (a_nx[gl]), .b_out (b_nx[gl]),
        .c_out (c_nx[gl]), .d_out (d_nx[gl]),
        .e_out (e_nx[gl]), .f_out (f_nx[gl]),
        .g_out (g_nx[gl]), .h_out (h_nx[gl])
      );

    end
  endgenerate

  // --------------------------------------------------------------------------
  // FSM + Datapath sequential logic
  // --------------------------------------------------------------------------
  integer li;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state        <= IDLE;
      cnt          <= 6'd0;
      digest_valid <= 1'b0;
      sched_load   <= 1'b0;
      sched_expand <= 1'b0;
      exp_idx      <= 6'd0;

      // Initialise all lane H registers to SHA-256 initial values
      for (li = 0; li < NL; li++) begin
        H[li][0] <= H0_INIT; H[li][1] <= H1_INIT;
        H[li][2] <= H2_INIT; H[li][3] <= H3_INIT;
        H[li][4] <= H4_INIT; H[li][5] <= H5_INIT;
        H[li][6] <= H6_INIT; H[li][7] <= H7_INIT;
        a_r[li] <= 32'h0; b_r[li] <= 32'h0;
        c_r[li] <= 32'h0; d_r[li] <= 32'h0;
        e_r[li] <= 32'h0; f_r[li] <= 32'h0;
        g_r[li] <= 32'h0; h_r[li] <= 32'h0;
      end

    end else begin
      // Default deasserts
      sched_load   <= 1'b0;
      sched_expand <= 1'b0;
      digest_valid <= 1'b0;

      case (state)

        // --------------------------------------------------------------------
        // IDLE: wait for msg_valid handshake
        // --------------------------------------------------------------------
        IDLE: begin
          cnt <= 6'd0;
          if (msg_valid) begin
            // For each lane, reload H if first_block, else keep chained H
            for (li = 0; li < NL; li++) begin
              if (first_block[li]) begin
                H[li][0] <= H0_INIT; H[li][1] <= H1_INIT;
                H[li][2] <= H2_INIT; H[li][3] <= H3_INIT;
                H[li][4] <= H4_INIT; H[li][5] <= H5_INIT;
                H[li][6] <= H6_INIT; H[li][7] <= H7_INIT;
              end
            end
            state <= LOAD;
          end
        end

        // --------------------------------------------------------------------
        // LOAD: parallel load of W[0..15] for all lanes (1 cycle)
        // Also initialise working variables from H
        // --------------------------------------------------------------------
        LOAD: begin
          sched_load <= 1'b1;  // broadcast to all lane schedules

          // Initialise per-lane working variables from their H[i]
          for (li = 0; li < NL; li++) begin
            a_r[li] <= H[li][0]; b_r[li] <= H[li][1];
            c_r[li] <= H[li][2]; d_r[li] <= H[li][3];
            e_r[li] <= H[li][4]; f_r[li] <= H[li][5];
            g_r[li] <= H[li][6]; h_r[li] <= H[li][7];
          end

          cnt   <= 6'd0;
          state <= EXPAND;
        end

        // --------------------------------------------------------------------
        // EXPAND: fill W[16..63] across all lanes simultaneously (48 cycles)
        //   cnt runs 0..47, exp_idx = cnt, target slot = cnt+16
        // --------------------------------------------------------------------
        EXPAND: begin
          sched_expand <= 1'b1;
          exp_idx      <= cnt;   // lane schedules use exp_idx to index W

          cnt <= cnt + 6'd1;
          if (cnt == 6'd47) begin
            cnt   <= 6'd0;
            state <= ROUNDS;
          end
        end

        // --------------------------------------------------------------------
        // ROUNDS: 64 compression rounds (1 cycle each, all lanes in lockstep)
        //   K[t] is shared; W[t] and working vars are per-lane private
        // --------------------------------------------------------------------
        ROUNDS: begin
          // Register all lanes' updated working variables simultaneously
          for (li = 0; li < NL; li++) begin
            a_r[li] <= a_nx[li]; b_r[li] <= b_nx[li];
            c_r[li] <= c_nx[li]; d_r[li] <= d_nx[li];
            e_r[li] <= e_nx[li]; f_r[li] <= f_nx[li];
            g_r[li] <= g_nx[li]; h_r[li] <= h_nx[li];
          end

          cnt <= cnt + 6'd1;
          if (cnt == 6'd63)
            state <= DONE;
        end

        // --------------------------------------------------------------------
        // DONE: accumulate all lanes' results into H[lane][0..7]
        //       pulse digest_valid for 1 cycle
        // --------------------------------------------------------------------
        DONE: begin
          for (li = 0; li < NL; li++) begin
            H[li][0] <= H[li][0] + a_r[li];
            H[li][1] <= H[li][1] + b_r[li];
            H[li][2] <= H[li][2] + c_r[li];
            H[li][3] <= H[li][3] + d_r[li];
            H[li][4] <= H[li][4] + e_r[li];
            H[li][5] <= H[li][5] + f_r[li];
            H[li][6] <= H[li][6] + g_r[li];
            H[li][7] <= H[li][7] + h_r[li];
          end
          digest_valid <= 1'b1;
          state        <= IDLE;
        end

      endcase
    end
  end

  // --------------------------------------------------------------------------
  // Output: register digests into packed output port in DONE state
  // digests_packed[lane] holds result, valid on digest_valid pulse and after
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (li = 0; li < NL; li++)
        digests_packed[li] <= 256'h0;
    end else if (state == DONE) begin
      for (li = 0; li < NL; li++)
        digests_packed[li] <= {H[li][0] + a_r[li], H[li][1] + b_r[li],
                               H[li][2] + c_r[li], H[li][3] + d_r[li],
                               H[li][4] + e_r[li], H[li][5] + f_r[li],
                               H[li][6] + g_r[li], H[li][7] + h_r[li]};
    end
  end

  assign msg_ready = (state == IDLE);

endmodule : sha256_vector_core
