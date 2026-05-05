// =============================================================================
// File        : sha256_vector_accelerator.sv
// Project     : SHA-256 Vectorized Accelerator
// Description : Top-level AXI4-Lite wrapper for the vector SHA-256 engine.
//
// Register Map (base address + offset, 32-bit registers):
//
//   0x000  CTRL          [0]=START  [1]=SW_RESET  (write 1, self-clears)
//   0x004  STATUS        [0]=READY  [1]=DONE
//   0x008  LANE_CFG      [NL-1:0]=FIRST_BLOCK per-lane flags
//   0x00C  LANE_EN       [NL-1:0]=lane enable mask
//
//   Per-lane message blocks  (NL lanes × 16 words × 4 bytes):
//   0x100 + lane*0x40 + word*4    MSG[lane][word]   (W[0..15] of lane's block)
//     e.g. NL=4:
//       Lane 0: 0x100..0x13C
//       Lane 1: 0x140..0x17C
//       Lane 2: 0x180..0x1BC
//       Lane 3: 0x1C0..0x1FC
//
//   Per-lane digest output  (NL lanes × 8 words × 4 bytes):
//   0x300 + lane*0x20 + word*4    DIGEST[lane][word]
//     e.g. NL=4:
//       Lane 0: 0x300..0x31C
//       Lane 1: 0x320..0x33C
//       Lane 2: 0x340..0x35C
//       Lane 3: 0x360..0x37C
//
// Usage:
//   1. Write LANE_EN  to select which lanes carry valid messages
//   2. Write LANE_CFG with per-lane FIRST_BLOCK flags
//   3. Write MSG[lane][0..15] for each active lane
//   4. Write CTRL=0x1 (START)
//   5. Poll STATUS[1]=DONE or wait for irq_o[lane] pulse
//   6. Read DIGEST[lane][0..7] for each active lane
//
// Throughput example (NL=4):
//   4 independent SHA-256 hashes complete in the same 114 cycles as 1 hash.
// =============================================================================

module sha256_vector_accelerator
  import sha256_vector_pkg::*;
#(
  parameter int NL = NUM_LANES   // number of parallel lanes
)(
  input  logic        clk,
  input  logic        rst_n,

  // AXI4-Lite Slave
  input  logic [11:0] s_axil_awaddr,
  input  logic        s_axil_awvalid,
  output logic        s_axil_awready,

  input  logic [31:0] s_axil_wdata,
  input  logic [3:0]  s_axil_wstrb,
  input  logic        s_axil_wvalid,
  output logic        s_axil_wready,

  output logic [1:0]  s_axil_bresp,
  output logic        s_axil_bvalid,
  input  logic        s_axil_bready,

  input  logic [11:0] s_axil_araddr,
  input  logic        s_axil_arvalid,
  output logic        s_axil_arready,

  output logic [31:0] s_axil_rdata,
  output logic [1:0]  s_axil_rresp,
  output logic        s_axil_rvalid,
  input  logic        s_axil_rready,

  // One interrupt per lane — fires for 1 cycle when that lane's digest is ready
  output logic [NL-1:0] irq_o
);

  // --------------------------------------------------------------------------
  // Address decoding helpers
  // MSG base  : 0x100  — each lane occupies 0x40 (16 words × 4 bytes)
  // DIGEST base: 0x300  — each lane occupies 0x20 (8 words × 4 bytes)
  // --------------------------------------------------------------------------
  localparam [11:0] ADDR_CTRL    = 12'h000;
  localparam [11:0] ADDR_STATUS  = 12'h004;
  localparam [11:0] ADDR_LANE_CFG= 12'h008;
  localparam [11:0] ADDR_LANE_EN = 12'h00C;
  localparam [11:0] ADDR_MSG_BASE= 12'h100;
  localparam [11:0] ADDR_DIG_BASE= 12'h300;

  // --------------------------------------------------------------------------
  // Register file
  // --------------------------------------------------------------------------
  logic [NL-1:0] reg_first_block;  // per-lane first_block flags
  logic [NL-1:0] reg_lane_en;      // per-lane enable mask
  logic [31:0]   msg_mem  [0:NL-1][0:15];  // per-lane message block
  logic [31:0]   dig_mem  [0:NL-1][0:7];   // per-lane latched digest

  // Control strobes (set by AXI write, cleared next cycle)
  logic ctrl_start;
  logic ctrl_reset;
  logic done_flag;

  // --------------------------------------------------------------------------
  // Core interface wires
  // --------------------------------------------------------------------------
  logic [511:0] core_blocks   [0:NL-1];
  logic         core_first    [0:NL-1];
  logic [NL-1:0] core_lane_en;
  logic          core_valid;
  logic          core_ready;
  logic          core_dv;
  logic          core_dv_r;
  logic [255:0]  core_digests [0:NL-1];

  // Build 512-bit blocks from register file
  genvar gi, gj;
  generate
    for (gi = 0; gi < NL; gi++) begin : g_blk
      for (gj = 0; gj < 16; gj++) begin : g_word
        assign core_blocks[gi][511 - 32*gj -: 32] = msg_mem[gi][gj];
      end
      assign core_first[gi] = reg_first_block[gi];
    end
  endgenerate

  assign core_lane_en = reg_lane_en;

  // --------------------------------------------------------------------------
  // Vector Core instantiation
  // --------------------------------------------------------------------------
  sha256_vector_core #(.NL(NL)) u_vcore (
    .clk          (clk),
    .rst_n        (rst_n & ~ctrl_reset),
    .msg_blocks   (core_blocks),
    .first_block  (core_first),
    .lane_en      (core_lane_en),
    .msg_valid    (core_valid),
    .msg_ready    (core_ready),
    .digest_valid (core_dv),
    .digests      (core_digests)
  );

  // --------------------------------------------------------------------------
  // Control logic
  // --------------------------------------------------------------------------
  integer li;

  always_ff @(posedge clk) begin
    if (!rst_n || ctrl_reset) begin
      core_valid    <= 1'b0;
      done_flag     <= 1'b0;
      core_dv_r     <= 1'b0;
      ctrl_start    <= 1'b0;
      ctrl_reset    <= 1'b0;
      irq_o         <= '0;
      reg_first_block <= '1;    // default: first_block=1 for all lanes
      reg_lane_en   <= '1;      // default: all lanes enabled
      for (li = 0; li < NL; li++) begin
        for (int w = 0; w < 8; w++) dig_mem[li][w] <= 32'h0;
      end
    end else begin
      core_valid <= 1'b0;
      irq_o      <= '0;
      core_dv_r  <= core_dv;

      // START strobe
      if (ctrl_start && core_ready) begin
        core_valid <= 1'b1;
        done_flag  <= 1'b0;
      end
      ctrl_start <= 1'b0;  // self-clear

      // Completion
      if (core_dv) begin
        done_flag <= 1'b1;
        irq_o     <= reg_lane_en;  // pulse IRQ for all active lanes
      end

      // Latch digests one cycle after core_dv (H regs now stable)
      if (core_dv_r) begin
        for (li = 0; li < NL; li++) begin
          for (int w = 0; w < 8; w++)
            dig_mem[li][w] <= core_digests[li][255 - 32*w -: 32];
        end
      end
    end
  end

  wire [31:0] status_reg = {30'h0, done_flag, core_ready};

  // --------------------------------------------------------------------------
  // AXI4-Lite Write channel
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] {WS_IDLE, WS_DATA, WS_RESP} ws_t;
  ws_t ws;
  logic [11:0] wr_addr;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ws             <= WS_IDLE;
      s_axil_awready <= 1'b0;
      s_axil_wready  <= 1'b0;
      s_axil_bvalid  <= 1'b0;
      s_axil_bresp   <= 2'b00;
      wr_addr        <= 12'h0;
      for (li = 0; li < NL; li++)
        for (int w = 0; w < 16; w++) msg_mem[li][w] <= 32'h0;
    end else begin
      case (ws)

        WS_IDLE: begin
          s_axil_bvalid <= 1'b0;
          s_axil_awready <= 1'b1;
          s_axil_wready  <= 1'b1;
          if (s_axil_awvalid && s_axil_wvalid) begin
            wr_addr        <= s_axil_awaddr;
            s_axil_awready <= 1'b0;
            s_axil_wready  <= 1'b0;
            do_reg_write(s_axil_awaddr, s_axil_wdata, s_axil_wstrb);
            s_axil_bvalid  <= 1'b1;
            ws             <= WS_RESP;
          end else if (s_axil_awvalid) begin
            wr_addr        <= s_axil_awaddr;
            s_axil_awready <= 1'b0;
            ws             <= WS_DATA;
          end
        end

        WS_DATA: begin
          s_axil_wready <= 1'b1;
          if (s_axil_wvalid) begin
            s_axil_wready <= 1'b0;
            do_reg_write(wr_addr, s_axil_wdata, s_axil_wstrb);
            s_axil_bvalid <= 1'b1;
            ws            <= WS_RESP;
          end
        end

        WS_RESP: begin
          if (s_axil_bready) begin
            s_axil_bvalid  <= 1'b0;
            ws             <= WS_IDLE;
          end
        end

        default: ws <= WS_IDLE;
      endcase
    end
  end

  // Write decode task
  task do_reg_write(input [11:0] addr, input [31:0] data, input [3:0] strb);
    // Global control registers
    if (addr == ADDR_CTRL) begin
      if (strb[0] && data[0]) ctrl_start <= 1'b1;
      if (strb[0] && data[1]) ctrl_reset <= 1'b1;
    end else if (addr == ADDR_LANE_CFG) begin
      for (int b = 0; b < 4; b++)
        if (strb[b] && b < NL/8 + 1) begin
          // Write per-lane FIRST_BLOCK bits
          for (int bl = 0; bl < 8 && b*8+bl < NL; bl++)
            reg_first_block[b*8+bl] <= data[b*8+bl];
        end
    end else if (addr == ADDR_LANE_EN) begin
      for (int b = 0; b < 4; b++)
        if (strb[b])
          for (int bl = 0; bl < 8 && b*8+bl < NL; bl++)
            reg_lane_en[b*8+bl] <= data[b*8+bl];

    // Per-lane message block writes: 0x100 + lane*0x40 + word*4
    end else if (addr >= ADDR_MSG_BASE && addr < 12'h300) begin
      begin
        logic [11:0] offset;
        int lane_idx, word_idx;
        offset   = addr - ADDR_MSG_BASE;
        lane_idx = offset[11:6];   // upper bits = lane (each lane = 0x40 = 64 bytes)
        word_idx = offset[5:2];    // lower bits = word index within lane block
        if (lane_idx < NL && word_idx < 16) begin
          for (int b = 0; b < 4; b++)
            if (strb[b]) msg_mem[lane_idx][word_idx][8*b+:8] <= data[8*b+:8];
        end
      end
    end
    // DIGEST registers are read-only — ignore writes
  endtask

  // --------------------------------------------------------------------------
  // AXI4-Lite Read channel
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      s_axil_arready <= 1'b1;
      s_axil_rvalid  <= 1'b0;
      s_axil_rdata   <= 32'h0;
      s_axil_rresp   <= 2'b00;
    end else begin
      if (s_axil_arvalid && s_axil_arready) begin
        s_axil_arready <= 1'b0;
        s_axil_rvalid  <= 1'b1;
        s_axil_rresp   <= 2'b00;

        if (s_axil_araddr == ADDR_CTRL)
          s_axil_rdata <= {30'h0, ctrl_reset, ctrl_start};
        else if (s_axil_araddr == ADDR_STATUS)
          s_axil_rdata <= status_reg;
        else if (s_axil_araddr == ADDR_LANE_CFG)
          s_axil_rdata <= {{(32-NL){1'b0}}, reg_first_block};
        else if (s_axil_araddr == ADDR_LANE_EN)
          s_axil_rdata <= {{(32-NL){1'b0}}, reg_lane_en};

        // Message block read
        else if (s_axil_araddr >= ADDR_MSG_BASE && s_axil_araddr < 12'h300) begin
          logic [11:0] off;
          off = s_axil_araddr - ADDR_MSG_BASE;
          s_axil_rdata <= msg_mem[off[11:6]][off[5:2]];
        end

        // Digest read: 0x300 + lane*0x20 + word*4
        else if (s_axil_araddr >= ADDR_DIG_BASE && s_axil_araddr < 12'h400) begin
          logic [11:0] off;
          off = s_axil_araddr - ADDR_DIG_BASE;
          s_axil_rdata <= dig_mem[off[11:5]][off[4:2]];
        end

        else
          s_axil_rdata <= 32'hDEAD_BEEF;

      end else if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid  <= 1'b0;
        s_axil_arready <= 1'b1;
      end
    end
  end

endmodule : sha256_vector_accelerator
