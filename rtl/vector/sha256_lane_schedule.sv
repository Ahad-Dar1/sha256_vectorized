// =============================================================================
// File        : sha256_lane_schedule.sv
// Project     : SHA-256 Vectorized Accelerator
// Description : Per-lane message schedule unit.
//
// Each lane has its OWN private copy of W[0..63] since every lane is
// processing a DIFFERENT 512-bit message block. This module manages
// the schedule for exactly one lane.
//
// Operation:
//   LOAD state   : W[0..15]  <- 16 words from msg_block (parallel, 1 cycle)
//   EXPAND state : W[16..63] <- sigma expansion (one word per cycle, 48 cycles)
//   ROUNDS state : W[cnt]    -> w_out  (direct read, cnt driven by controller)
//
// All lanes share the SAME cnt / load / expand control signals from the FSM.
// Only the data (msg_block) differs between lanes.
//
// sigma_0(x) = ROTR(x,7)  XOR ROTR(x,18) XOR SHR(x,3)
// sigma_1(x) = ROTR(x,17) XOR ROTR(x,19) XOR SHR(x,10)
// W[t]       = sigma_1(W[t-2]) + W[t-7] + sigma_0(W[t-15]) + W[t-16]
// =============================================================================

module sha256_lane_schedule (
  input  logic        clk,
  input  logic        rst_n,

  // --- Control (broadcast from vector FSM, same for every lane) ---
  input  logic        load,      // 1 cycle: load W[0..15] from msg_block
  input  logic        expand,    // 1 cycle per step: fill W[exp_idx]
  input  logic [5:0]  exp_idx,   // which W slot to fill (16..63)
  input  logic [5:0]  round_idx, // which W slot to output during ROUNDS

  // --- Per-lane data input ---
  input  logic [511:0] msg_block, // this lane's 512-bit padded message block

  // --- Output ---
  output logic [31:0]  w_out      // W[round_idx] for this lane's current round
);

  // --------------------------------------------------------------------------
  // 64-word message schedule registers (private to this lane)
  // --------------------------------------------------------------------------
  logic [31:0] W [0:63];

  // --------------------------------------------------------------------------
  // Expansion inputs — indices into W based on exp_idx
  // --------------------------------------------------------------------------
  logic [31:0] W_tm2, W_tm7, W_tm15, W_tm16;

  // During EXPAND, exp_idx steps from 0..47 (filling W[16..63])
  // W[t-2]  = W[exp_idx+14]  (since exp_idx = t-16, t-2 = exp_idx+14)
  // W[t-7]  = W[exp_idx+9]
  // W[t-15] = W[exp_idx+1]
  // W[t-16] = W[exp_idx]
  assign W_tm2  = W[exp_idx + 6'd14];
  assign W_tm7  = W[exp_idx + 6'd9];
  assign W_tm15 = W[exp_idx + 6'd1];
  assign W_tm16 = W[exp_idx];

  // --------------------------------------------------------------------------
  // sigma_0(W[t-15]) = ROTR(x,7) ^ ROTR(x,18) ^ SHR(x,3)
  // --------------------------------------------------------------------------
  logic [31:0] sig0;
  assign sig0 = {W_tm15[6:0],  W_tm15[31:7]}    // ROTR 7
              ^ {W_tm15[17:0], W_tm15[31:18]}    // ROTR 18
              ^ {3'b0,         W_tm15[31:3]};    // SHR 3

  // --------------------------------------------------------------------------
  // sigma_1(W[t-2]) = ROTR(x,17) ^ ROTR(x,19) ^ SHR(x,10)
  // --------------------------------------------------------------------------
  logic [31:0] sig1;
  assign sig1 = {W_tm2[16:0], W_tm2[31:17]}    // ROTR 17
              ^ {W_tm2[18:0], W_tm2[31:19]}     // ROTR 19
              ^ {10'b0,       W_tm2[31:10]};    // SHR 10

  // New expanded word: W[t] = sig1 + W[t-7] + sig0 + W[t-16]
  logic [31:0] W_new;
  assign W_new = sig1 + W_tm7 + sig0 + W_tm16;

  // --------------------------------------------------------------------------
  // Sequential: load and expand
  // --------------------------------------------------------------------------
  integer ii;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (ii = 0; ii < 64; ii++) W[ii] <= 32'h0;
    end else begin

      if (load) begin
        // Load the 16 input words from msg_block (big-endian word order)
        // msg_block[511:480] = W[0] (first word), msg_block[31:0] = W[15]
        for (ii = 0; ii < 16; ii++)
          W[ii] <= msg_block[511 - 32*ii -: 32];
      end

      if (expand) begin
        // Store newly computed word into W[exp_idx + 16]
        // (exp_idx runs 0..47, filling W[16..63])
        W[exp_idx + 6'd16] <= W_new;
      end

    end
  end

  // --------------------------------------------------------------------------
  // Output: current round's W word (read directly — W is already fully
  // expanded before ROUNDS state begins)
  // --------------------------------------------------------------------------
  assign w_out = W[round_idx];

endmodule : sha256_lane_schedule
