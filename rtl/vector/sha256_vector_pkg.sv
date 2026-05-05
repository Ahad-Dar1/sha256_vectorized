// =============================================================================
// File        : sha256_vector_pkg.sv
// Project     : SHA-256 Vectorized Accelerator
// Description : Package for the vectorized (multi-lane) SHA-256 engine.
//
// "Vectorized" means we replicate the SHA-256 compression datapath across
// NUM_LANES independent lanes. All lanes execute the SAME round (t) every
// cycle, but each lane carries a DIFFERENT message block and working variables.
//
// This is the hardware equivalent of CPU SIMD multi-buffer hashing:
//   - AVX2  approach : 8  parallel messages in software 256-bit vectors
//   - Our approach   : NUM_LANES parallel messages in hardware flip-flops
//
// Throughput : NUM_LANES hashes per 114 clock cycles
// Latency    : same 114 cycles regardless of NUM_LANES (no extra pipeline cost)
//
// NUM_LANES must be a power-of-two (1, 2, 4, 8, 16, ...)
// =============================================================================

package sha256_vector_pkg;

  // --------------------------------------------------------------------------
  // Vector width — change this one parameter to scale the engine
  // --------------------------------------------------------------------------
  parameter int NUM_LANES = 4;   // 4 independent SHA-256 lanes

  // --------------------------------------------------------------------------
  // Derived types (arrays of words, one entry per lane)
  // --------------------------------------------------------------------------
  typedef logic [31:0] word_t;
  typedef logic [31:0] lane_word_t  [0:NUM_LANES-1];  // one 32-b word per lane
  typedef logic [255:0] lane_hash_t [0:NUM_LANES-1];  // one digest per lane
  typedef logic [511:0] lane_block_t [0:NUM_LANES-1]; // one block per lane

  // --------------------------------------------------------------------------
  // SHA-256 initial hash constants (square roots of first 8 primes)
  // --------------------------------------------------------------------------
  parameter logic [31:0] H0_INIT = 32'h6a09e667;
  parameter logic [31:0] H1_INIT = 32'hbb67ae85;
  parameter logic [31:0] H2_INIT = 32'h3c6ef372;
  parameter logic [31:0] H3_INIT = 32'ha54ff53a;
  parameter logic [31:0] H4_INIT = 32'h510e527f;
  parameter logic [31:0] H5_INIT = 32'h9b05688c;
  parameter logic [31:0] H6_INIT = 32'h1f83d9ab;
  parameter logic [31:0] H7_INIT = 32'h5be0cd19;

  // --------------------------------------------------------------------------
  // Round constant lookup K[t]  (cube roots of first 64 primes)
  // --------------------------------------------------------------------------
  function automatic logic [31:0] get_K(input logic [5:0] t);
    case (t)
      6'd0 : get_K = 32'h428a2f98;  6'd1 : get_K = 32'h71374491;
      6'd2 : get_K = 32'hb5c0fbcf;  6'd3 : get_K = 32'he9b5dba5;
      6'd4 : get_K = 32'h3956c25b;  6'd5 : get_K = 32'h59f111f1;
      6'd6 : get_K = 32'h923f82a4;  6'd7 : get_K = 32'hab1c5ed5;
      6'd8 : get_K = 32'hd807aa98;  6'd9 : get_K = 32'h12835b01;
      6'd10: get_K = 32'h243185be;  6'd11: get_K = 32'h550c7dc3;
      6'd12: get_K = 32'h72be5d74;  6'd13: get_K = 32'h80deb1fe;
      6'd14: get_K = 32'h9bdc06a7;  6'd15: get_K = 32'hc19bf174;
      6'd16: get_K = 32'he49b69c1;  6'd17: get_K = 32'hefbe4786;
      6'd18: get_K = 32'h0fc19dc6;  6'd19: get_K = 32'h240ca1cc;
      6'd20: get_K = 32'h2de92c6f;  6'd21: get_K = 32'h4a7484aa;
      6'd22: get_K = 32'h5cb0a9dc;  6'd23: get_K = 32'h76f988da;
      6'd24: get_K = 32'h983e5152;  6'd25: get_K = 32'ha831c66d;
      6'd26: get_K = 32'hb00327c8;  6'd27: get_K = 32'hbf597fc7;
      6'd28: get_K = 32'hc6e00bf3;  6'd29: get_K = 32'hd5a79147;
      6'd30: get_K = 32'h06ca6351;  6'd31: get_K = 32'h14292967;
      6'd32: get_K = 32'h27b70a85;  6'd33: get_K = 32'h2e1b2138;
      6'd34: get_K = 32'h4d2c6dfc;  6'd35: get_K = 32'h53380d13;
      6'd36: get_K = 32'h650a7354;  6'd37: get_K = 32'h766a0abb;
      6'd38: get_K = 32'h81c2c92e;  6'd39: get_K = 32'h92722c85;
      6'd40: get_K = 32'ha2bfe8a1;  6'd41: get_K = 32'ha81a664b;
      6'd42: get_K = 32'hc24b8b70;  6'd43: get_K = 32'hc76c51a3;
      6'd44: get_K = 32'hd192e819;  6'd45: get_K = 32'hd6990624;
      6'd46: get_K = 32'hf40e3585;  6'd47: get_K = 32'h106aa070;
      6'd48: get_K = 32'h19a4c116;  6'd49: get_K = 32'h1e376c08;
      6'd50: get_K = 32'h2748774c;  6'd51: get_K = 32'h34b0bcb5;
      6'd52: get_K = 32'h391c0cb3;  6'd53: get_K = 32'h4ed8aa4a;
      6'd54: get_K = 32'h5b9cca4f;  6'd55: get_K = 32'h682e6ff3;
      6'd56: get_K = 32'h748f82ee;  6'd57: get_K = 32'h78a5636f;
      6'd58: get_K = 32'h84c87814;  6'd59: get_K = 32'h8cc70208;
      6'd60: get_K = 32'h90befffa;  6'd61: get_K = 32'ha4506ceb;
      6'd62: get_K = 32'hbef9a3f7;  6'd63: get_K = 32'hc67178f2;
      default: get_K = 32'h0;
    endcase
  endfunction

endpackage : sha256_vector_pkg
