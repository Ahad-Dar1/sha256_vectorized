// =============================================================================
// File        : sha256_core.sv
// Project     : SHA-256 Hardware Accelerator
// Description : SHA-256 compression core - iterative, 1 round/cycle
//
// Architecture:
//   - Full 64-word message schedule stored in registers W[0..63]
//   - LOAD state fills W[0..15] from block, then EXPAND fills W[16..63]
//   - ROUNDS state runs 64 compression rounds sequentially
//   - DONE state accumulates result into H[0..7] and pulses digest_valid
//
// Latency: ~82 cycles per block (1 LOAD + 16 EXPAND + 64 ROUNDS + 1 DONE)
// Reference: FIPS PUB 180-4
// =============================================================================

module sha256_core (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          msg_valid,
  input  logic [511:0]  msg_block,
  input  logic          first_block,
  output logic          msg_ready,
  output logic          digest_valid,
  output logic [255:0]  digest
);

  import sha256_pkg::*;

  // ---------------------------------------------------------------------------
  // FSM
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] {IDLE, LOAD, EXPAND, ROUNDS, DONE} state_t;
  state_t state;

  logic [5:0] cnt;   // round or expand counter

  // ---------------------------------------------------------------------------
  // Intermediate hash H[0..7]
  // ---------------------------------------------------------------------------
  logic [31:0] H0,H1,H2,H3,H4,H5,H6,H7;

  // ---------------------------------------------------------------------------
  // Working variables a..h
  // ---------------------------------------------------------------------------
  logic [31:0] a,b,c,d,e,f,g,hv;

  // ---------------------------------------------------------------------------
  // Full 64-word message schedule
  // ---------------------------------------------------------------------------
  logic [31:0] W [0:63];

  // ---------------------------------------------------------------------------
  // Combinational: compression round outputs for current (a..h, W[cnt])
  // ---------------------------------------------------------------------------
  logic [31:0] S1,S0,Ch,Maj,T1,T2;
  logic [31:0] W_cur, K_cur;

  assign W_cur    = W[cnt];
  assign K_cur    = get_K(cnt);

  assign S1  = {e[5:0], e[31:6]} ^ {e[10:0],e[31:11]} ^ {e[24:0],e[31:25]};
  assign S0  = {a[1:0], a[31:2]} ^ {a[12:0],a[31:13]} ^ {a[21:0],a[31:22]};
  assign Ch  = (e & f) ^ (~e & g);
  assign Maj = (a & b) ^ (a & c) ^ (b & c);
  assign T1  = hv + S1 + Ch + K_cur + W_cur;
  assign T2  = S0 + Maj;

  // ---------------------------------------------------------------------------
  // Combinational: message schedule expansion for W[cnt+16]
  // sigma_0(W[cnt+1]), sigma_1(W[cnt+14]), add W[cnt+9] + W[cnt]
  // ---------------------------------------------------------------------------
  logic [31:0] exp_sig0, exp_sig1, W_new;
  logic [5:0]  exp_idx;     // which W slot we're filling (16..63)
  logic [5:0]  i1,i7,i14,i16;

  assign exp_idx = cnt + 6'd16;        // target slot
  assign i1      = cnt + 6'd1;         // W[t-15]
  assign i7      = cnt + 6'd9;         // W[t-7]  (relative: 16-7=9 offset from cnt)
  assign i14     = cnt + 6'd14;        // W[t-2]
  assign i16     = cnt;                // W[t-16]

  assign exp_sig0 = {W[i1][6:0], W[i1][31:7]}
                  ^ {W[i1][17:0],W[i1][31:18]}
                  ^ {3'b0,       W[i1][31:3]};

  assign exp_sig1 = {W[i14][16:0],W[i14][31:17]}
                  ^ {W[i14][18:0],W[i14][31:19]}
                  ^ {10'b0,       W[i14][31:10]};

  assign W_new = exp_sig1 + W[i7] + exp_sig0 + W[i16];

  // ---------------------------------------------------------------------------
  // Sequential logic
  // ---------------------------------------------------------------------------
  integer ii;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state        <= IDLE;
      cnt          <= 6'd0;
      digest_valid <= 1'b0;
      H0<=H0_INIT; H1<=H1_INIT; H2<=H2_INIT; H3<=H3_INIT;
      H4<=H4_INIT; H5<=H5_INIT; H6<=H6_INIT; H7<=H7_INIT;
      a<=0;b<=0;c<=0;d<=0;e<=0;f<=0;g<=0;hv<=0;
      for(ii=0;ii<64;ii++) W[ii]<=0;
    end else begin
      digest_valid <= 1'b0;

      case(state)

        // -------------------------------------------------------------------
        IDLE: begin
          cnt <= 6'd0;
          if (msg_valid) begin
            if (first_block) begin
              H0<=H0_INIT; H1<=H1_INIT; H2<=H2_INIT; H3<=H3_INIT;
              H4<=H4_INIT; H5<=H5_INIT; H6<=H6_INIT; H7<=H7_INIT;
            end
            state <= LOAD;
          end
        end

        // -------------------------------------------------------------------
        // Load W[0..15] from message block (1 cycle, parallel)
        LOAD: begin
          for(ii=0;ii<16;ii++)
            W[ii] <= msg_block[511-32*ii -: 32];
          cnt   <= 6'd0;
          state <= EXPAND;
        end

        // -------------------------------------------------------------------
        // Expand W[16..63], one word per cycle (48 cycles)
        EXPAND: begin
          W[exp_idx] <= W_new;
          cnt        <= cnt + 6'd1;
          if (cnt == 6'd47) begin
            // Done expanding; init working vars and start rounds
            a  <= H0; b  <= H1; c  <= H2; d  <= H3;
            e  <= H4; f  <= H5; g  <= H6; hv <= H7;
            cnt   <= 6'd0;
            state <= ROUNDS;
          end
        end

        // -------------------------------------------------------------------
        // 64 compression rounds, one per cycle
        ROUNDS: begin
          hv <= g;
          g  <= f;
          f  <= e;
          e  <= d + T1;
          d  <= c;
          c  <= b;
          b  <= a;
          a  <= T1 + T2;
          cnt <= cnt + 6'd1;
          if (cnt == 6'd63)
            state <= DONE;
        end

        // -------------------------------------------------------------------
        // Accumulate and output (1 cycle)
        DONE: begin
          H0 <= H0 + a;  H1 <= H1 + b;
          H2 <= H2 + c;  H3 <= H3 + d;
          H4 <= H4 + e;  H5 <= H5 + f;
          H6 <= H6 + g;  H7 <= H7 + hv;
          digest_valid <= 1'b1;
          state        <= IDLE;
        end

      endcase
    end
  end

  // ---------------------------------------------------------------------------
  // Outputs
  // digest reads from H regs updated in DONE; valid 1 cycle after DONE
  // ---------------------------------------------------------------------------
  assign msg_ready = (state == IDLE);
  assign digest    = {H0, H1, H2, H3, H4, H5, H6, H7};

endmodule : sha256_core
