// =============================================================================
// File        : sha256_functions.sv
// Project     : SHA-256 Hardware Accelerator
// Author      : Hardware Design
// Description : Combinational SHA-256 logical and sigma functions
//
// SHA-256 uses the following functions (all 32-bit):
//
//  Logical Functions:
//    Ch(x,y,z)   = (x AND y) XOR (NOT x AND z)
//    Maj(x,y,z)  = (x AND y) XOR (x AND z) XOR (y AND z)
//
//  Sigma Functions (compression):
//    SIGMA_0(x)  = ROTR(x,2)  XOR ROTR(x,13) XOR ROTR(x,22)
//    SIGMA_1(x)  = ROTR(x,6)  XOR ROTR(x,11) XOR ROTR(x,25)
//
//  Sigma Functions (message schedule):
//    sigma_0(x)  = ROTR(x,7)  XOR ROTR(x,18) XOR SHR(x,3)
//    sigma_1(x)  = ROTR(x,17) XOR ROTR(x,19) XOR SHR(x,10)
//
// Reference: FIPS PUB 180-4, Section 4.1.2
// =============================================================================

module sha256_functions
  import sha256_pkg::*;
(
  // Inputs for logical functions
  input  word_t x,
  input  word_t y,
  input  word_t z,

  // Logical function outputs
  output word_t ch_out,     // Ch(x,y,z)
  output word_t maj_out,    // Maj(x,y,z)

  // Uppercase Sigma outputs (used in compression rounds)
  output word_t SIGMA_0_out, // Big-sigma-0(x)
  output word_t SIGMA_1_out, // Big-sigma-1(x)

  // Lowercase sigma outputs (used in message schedule)
  output word_t sigma_0_out, // Small-sigma-0(x)
  output word_t sigma_1_out  // Small-sigma-1(x)
);

  // ---------------------------------------------------------------------------
  // Ch(x, y, z) = (x AND y) XOR (NOT x AND z)
  // "Choose" function: x selects bits from y (where x=1) or z (where x=0)
  // ---------------------------------------------------------------------------
  assign ch_out = (x & y) ^ (~x & z);

  // ---------------------------------------------------------------------------
  // Maj(x, y, z) = (x AND y) XOR (x AND z) XOR (y AND z)
  // "Majority" function: result bit = majority vote of x, y, z bits
  // ---------------------------------------------------------------------------
  assign maj_out = (x & y) ^ (x & z) ^ (y & z);

  // ---------------------------------------------------------------------------
  // SIGMA_0(x) = ROTR(x,2) XOR ROTR(x,13) XOR ROTR(x,22)
  // Upper-case Sigma-0: used in the compression function (a-side)
  // ---------------------------------------------------------------------------
  assign SIGMA_0_out = {x[1:0],  x[31:2]}   // ROTR 2
                     ^ {x[12:0], x[31:13]}   // ROTR 13
                     ^ {x[21:0], x[31:22]};  // ROTR 22

  // ---------------------------------------------------------------------------
  // SIGMA_1(x) = ROTR(x,6) XOR ROTR(x,11) XOR ROTR(x,25)
  // Upper-case Sigma-1: used in the compression function (e-side)
  // ---------------------------------------------------------------------------
  assign SIGMA_1_out = {x[5:0],  x[31:6]}   // ROTR 6
                     ^ {x[10:0], x[31:11]}   // ROTR 11
                     ^ {x[24:0], x[31:25]};  // ROTR 25

  // ---------------------------------------------------------------------------
  // sigma_0(x) = ROTR(x,7) XOR ROTR(x,18) XOR SHR(x,3)
  // Lower-case sigma-0: used in message schedule expansion
  // ---------------------------------------------------------------------------
  assign sigma_0_out = {x[6:0],  x[31:7]}    // ROTR 7
                     ^ {x[17:0], x[31:18]}    // ROTR 18
                     ^ {3'b000,  x[31:3]};    // SHR 3

  // ---------------------------------------------------------------------------
  // sigma_1(x) = ROTR(x,17) XOR ROTR(x,19) XOR SHR(x,10)
  // Lower-case sigma-1: used in message schedule expansion
  // ---------------------------------------------------------------------------
  assign sigma_1_out = {x[16:0], x[31:17]}   // ROTR 17
                     ^ {x[18:0], x[31:19]}    // ROTR 19
                     ^ {10'b00_0000_0000, x[31:10]}; // SHR 10

endmodule : sha256_functions
