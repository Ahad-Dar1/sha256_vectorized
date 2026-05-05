// =============================================================================
// File        : sha256_msg_schedule.sv
// Project     : SHA-256 Hardware Accelerator
// Author      : Hardware Design
// Description : Message Schedule (W array) expander for SHA-256
//
// The SHA-256 message schedule expands a 512-bit (16-word) message block
// into 64 words (W[0..63]) used during the 64 compression rounds.
//
// Expansion rule:
//   W[t] = sigma_1(W[t-2]) + W[t-7] + sigma_0(W[t-15]) + W[t-16]
//   for t = 16..63
//
//   Where:
//     sigma_0(x) = ROTR(x,7)  XOR ROTR(x,18) XOR SHR(x,3)
//     sigma_1(x) = ROTR(x,17) XOR ROTR(x,19) XOR SHR(x,10)
//
// Architecture:
//   - Sequential pipeline: one new W word generated per clock cycle
//   - 16-entry shift register holds the sliding window of W words
//   - round_idx input selects which K constant and drives schedule output
//
// Reference: FIPS PUB 180-4, Section 6.2.2 Step 1
// =============================================================================

module sha256_msg_schedule
  import sha256_pkg::*;
(
  input  logic   clk,
  input  logic   rst_n,    // Active-low synchronous reset

  // Control
  input  logic   load,     // Load the initial 16 words from message block
  input  logic   enable,   // Advance schedule by one round (one word/cycle)

  // 512-bit message block input (16 x 32-bit big-endian words)
  input  block_t msg_block,

  // Round index (0..63) drives which W and K word is output
  input  logic [5:0] round_idx,

  // Current schedule word output and corresponding round constant
  output word_t  w_out,    // W[round_idx]
  output word_t  k_out     // K[round_idx]
);

  // ---------------------------------------------------------------------------
  // Internal: 16-word sliding window register (W[t-15] .. W[t])
  // w_reg[0] = oldest = W[t-15], w_reg[15] = newest = W[t]
  // After load: w_reg[0..15] = message block words M[0..15]
  // ---------------------------------------------------------------------------
  word_t w_reg [0:15];

  // ---------------------------------------------------------------------------
  // sigma_0 and sigma_1 computed on the appropriate tap points
  //   sigma_1 applied to w_reg[14] (which is W[t-2])
  //   sigma_0 applied to w_reg[1]  (which is W[t-15])
  // ---------------------------------------------------------------------------
  word_t sigma0_w, sigma1_w;

  // sigma_0(W[t-15])
  assign sigma0_w = {w_reg[1][6:0],  w_reg[1][31:7]}    // ROTR 7
                  ^ {w_reg[1][17:0], w_reg[1][31:18]}    // ROTR 18
                  ^ {3'b000,         w_reg[1][31:3]};     // SHR 3

  // sigma_1(W[t-2])
  assign sigma1_w = {w_reg[14][16:0], w_reg[14][31:17]}  // ROTR 17
                  ^ {w_reg[14][18:0], w_reg[14][31:19]}   // ROTR 19
                  ^ {10'b0,           w_reg[14][31:10]};  // SHR 10

  // New word: W[t] = sigma_1(W[t-2]) + W[t-7] + sigma_0(W[t-15]) + W[t-16]
  word_t w_new;
  assign w_new = sigma1_w + w_reg[9] + sigma0_w + w_reg[0];

  // ---------------------------------------------------------------------------
  // Sequential: shift register update
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      // Reset all schedule registers to zero
      for (int i = 0; i < 16; i++) begin
        w_reg[i] <= '0;
      end
    end else if (load) begin
      // Load the 16 words of the message block (big-endian byte order)
      // msg_block[511:480] = W[0], msg_block[479:448] = W[1], etc.
      for (int i = 0; i < 16; i++) begin
        w_reg[i] <= msg_block[511 - 32*i -: 32];
      end
    end else if (enable) begin
      // Shift left: drop W[t-16], bring in new W[t]
      for (int i = 0; i < 15; i++) begin
        w_reg[i] <= w_reg[i+1];
      end
      w_reg[15] <= w_new;
    end
  end

  // ---------------------------------------------------------------------------
  // Output assignments
  // ---------------------------------------------------------------------------
  // During rounds 0-15: w_out = w_reg[round_idx % 16]
  // During rounds 16-63: the shift register has already shifted,
  //   w_reg[15] always holds the current W[t]
  // Since we shift one per enable, the top of the register is always current
  assign w_out = (round_idx < 6'd16) ? w_reg[round_idx] : w_reg[0];

  // Round constant K[round_idx] via package function
  assign k_out = get_K(round_idx);

endmodule : sha256_msg_schedule
