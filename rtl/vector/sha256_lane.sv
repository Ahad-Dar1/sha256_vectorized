// =============================================================================
// File        : sha256_lane.sv
// Project     : SHA-256 Vectorized Accelerator
// Description : One SHA-256 compression lane — purely combinational datapath.
//
// This module represents ONE "vector element" in the parallel engine.
// The sha256_vector_core instantiates NUM_LANES copies of this module,
// all driven by the SAME control signals (round counter, K constant, FSM)
// but each carrying INDEPENDENT message data and working variables.
//
// This is analogous to one SIMD lane in a CPU vector unit:
//   - The "instruction" (which round, which K) is broadcast to all lanes
//   - The "data" (W[t], a..h, H0..H7) is private to each lane
//
// Ports:
//   a_in .. h_in  — working variables entering this round
//   w_in          — message schedule word W[t] for this lane
//   k_in          — round constant K[t]  (same for all lanes)
//   a_out .. h_out — updated working variables after this round
//
// Internal equations (FIPS 180-4, Section 6.2.2):
//   T1 = h + Σ1(e) + Ch(e,f,g) + K[t] + W[t]
//   T2 = Σ0(a) + Maj(a,b,c)
//   new_a = T1 + T2
//   new_e = d + T1
//   others shift down: h=g, g=f, f=e, d=c, c=b, b=a
// =============================================================================

module sha256_lane (
  // Working variable inputs (registered outside this module)
  input  logic [31:0] a_in, b_in, c_in, d_in,
  input  logic [31:0] e_in, f_in, g_in, h_in,

  // Per-lane message schedule word (W[t] for this lane's block)
  input  logic [31:0] w_in,

  // Round constant — SHARED across all lanes (broadcast from controller)
  input  logic [31:0] k_in,

  // Updated working variable outputs (to be registered by vector core)
  output logic [31:0] a_out, b_out, c_out, d_out,
  output logic [31:0] e_out, f_out, g_out, h_out
);

  // --------------------------------------------------------------------------
  // SHA-256 Upper-case Sigma functions (used in compression)
  //
  //   Σ0(a) = ROTR(a,2)  XOR ROTR(a,13) XOR ROTR(a,22)
  //   Σ1(e) = ROTR(e,6)  XOR ROTR(e,11) XOR ROTR(e,25)
  // --------------------------------------------------------------------------
  logic [31:0] SIGMA0_a, SIGMA1_e;

  assign SIGMA0_a = {a_in[1:0],  a_in[31:2]}   // ROTR 2
                  ^ {a_in[12:0], a_in[31:13]}   // ROTR 13
                  ^ {a_in[21:0], a_in[31:22]};  // ROTR 22

  assign SIGMA1_e = {e_in[5:0],  e_in[31:6]}   // ROTR 6
                  ^ {e_in[10:0], e_in[31:11]}   // ROTR 11
                  ^ {e_in[24:0], e_in[31:25]};  // ROTR 25

  // --------------------------------------------------------------------------
  // Logical functions
  //   Ch(e,f,g)  = (e AND f) XOR (NOT e AND g)
  //   Maj(a,b,c) = (a AND b) XOR (a AND c) XOR (b AND c)
  // --------------------------------------------------------------------------
  logic [31:0] Ch_efg, Maj_abc;

  assign Ch_efg  = (e_in & f_in) ^ (~e_in & g_in);
  assign Maj_abc = (a_in & b_in) ^ (a_in & c_in) ^ (b_in & c_in);

  // --------------------------------------------------------------------------
  // Temporary words T1 and T2
  // --------------------------------------------------------------------------
  logic [31:0] T1, T2;

  assign T1 = h_in + SIGMA1_e + Ch_efg + k_in + w_in;
  assign T2 = SIGMA0_a + Maj_abc;

  // --------------------------------------------------------------------------
  // Output: new working variable assignments for next round
  // --------------------------------------------------------------------------
  assign a_out = T1 + T2;   // new a
  assign b_out = a_in;       // new b = old a
  assign c_out = b_in;       // new c = old b
  assign d_out = c_in;       // new d = old c
  assign e_out = d_in + T1;  // new e = d + T1
  assign f_out = e_in;       // new f = old e
  assign g_out = f_in;       // new g = old f
  assign h_out = g_in;       // new h = old g

endmodule : sha256_lane
