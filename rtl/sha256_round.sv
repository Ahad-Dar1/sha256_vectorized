// =============================================================================
// File        : sha256_round.sv
// Project     : SHA-256 Hardware Accelerator
// Author      : Hardware Design
// Description : Single SHA-256 compression round (combinational)
//
// Each compression round takes working variables {a,b,c,d,e,f,g,h} and
// produces updated working variables for the next round.
//
// Round equations (FIPS 180-4, Section 6.2.2 Step 3):
//
//   T1 = h + SIGMA_1(e) + Ch(e,f,g) + K[t] + W[t]
//   T2 = SIGMA_0(a) + Maj(a,b,c)
//   h = g
//   g = f
//   f = e
//   e = d + T1
//   d = c
//   c = b
//   b = a
//   a = T1 + T2
//
// This module is purely combinational for maximum flexibility.
// The top-level core registers the outputs between rounds.
//
// Reference: FIPS PUB 180-4, Section 6.2.2
// =============================================================================

module sha256_round
  import sha256_pkg::*;
(
  // Current working variables (inputs)
  input  word_t a_in, b_in, c_in, d_in,
  input  word_t e_in, f_in, g_in, h_in,

  // Current round's message schedule word and round constant
  input  word_t w_in,   // W[t]
  input  word_t k_in,   // K[t]

  // Updated working variables (outputs)
  output word_t a_out, b_out, c_out, d_out,
  output word_t e_out, f_out, g_out, h_out
);

  // ---------------------------------------------------------------------------
  // Intermediate values
  // ---------------------------------------------------------------------------
  word_t sigma1_e;  // SIGMA_1(e)
  word_t sigma0_a;  // SIGMA_0(a)
  word_t ch_efg;    // Ch(e, f, g)
  word_t maj_abc;   // Maj(a, b, c)
  word_t T1, T2;

  // ---------------------------------------------------------------------------
  // SIGMA_1(e) = ROTR(e,6) XOR ROTR(e,11) XOR ROTR(e,25)
  // ---------------------------------------------------------------------------
  assign sigma1_e = {e_in[5:0],  e_in[31:6]}   // ROTR 6
                  ^ {e_in[10:0], e_in[31:11]}   // ROTR 11
                  ^ {e_in[24:0], e_in[31:25]};  // ROTR 25

  // ---------------------------------------------------------------------------
  // SIGMA_0(a) = ROTR(a,2) XOR ROTR(a,13) XOR ROTR(a,22)
  // ---------------------------------------------------------------------------
  assign sigma0_a = {a_in[1:0],  a_in[31:2]}   // ROTR 2
                  ^ {a_in[12:0], a_in[31:13]}   // ROTR 13
                  ^ {a_in[21:0], a_in[31:22]};  // ROTR 22

  // ---------------------------------------------------------------------------
  // Ch(e, f, g) = (e AND f) XOR (NOT e AND g)
  // ---------------------------------------------------------------------------
  assign ch_efg = (e_in & f_in) ^ (~e_in & g_in);

  // ---------------------------------------------------------------------------
  // Maj(a, b, c) = (a AND b) XOR (a AND c) XOR (b AND c)
  // ---------------------------------------------------------------------------
  assign maj_abc = (a_in & b_in) ^ (a_in & c_in) ^ (b_in & c_in);

  // ---------------------------------------------------------------------------
  // Temporary words
  //   T1 = h + SIGMA_1(e) + Ch(e,f,g) + K[t] + W[t]
  //   T2 = SIGMA_0(a) + Maj(a,b,c)
  // ---------------------------------------------------------------------------
  assign T1 = h_in + sigma1_e + ch_efg + k_in + w_in;
  assign T2 = sigma0_a + maj_abc;

  // ---------------------------------------------------------------------------
  // New working variable assignments
  // ---------------------------------------------------------------------------
  assign h_out = g_in;
  assign g_out = f_in;
  assign f_out = e_in;
  assign e_out = d_in + T1;  // e = d + T1
  assign d_out = c_in;
  assign c_out = b_in;
  assign b_out = a_in;
  assign a_out = T1 + T2;    // a = T1 + T2

endmodule : sha256_round
