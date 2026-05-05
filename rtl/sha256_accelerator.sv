// =============================================================================
// File        : sha256_accelerator.sv
// Project     : SHA-256 Hardware Accelerator  
// Description : AXI4-Lite wrapped SHA-256 accelerator
//
// Register Map (byte-addressed, 32-bit):
//   0x00  CTRL    [0]=START(self-clear) [1]=SW_RESET [2]=FIRST_BLOCK
//   0x04  STATUS  [0]=READY  [1]=DONE(cleared on START)
//   0x08  MSG_0   .. 0x44  MSG_15   (512-bit message block, big-endian words)
//   0x48  DIGEST_0 .. 0x64 DIGEST_7 (256-bit result, read-only)
// =============================================================================

module sha256_accelerator (
  input  logic        clk,
  input  logic        rst_n,

  // AXI4-Lite Write Address
  input  logic [7:0]  s_axil_awaddr,
  input  logic        s_axil_awvalid,
  output logic        s_axil_awready,

  // AXI4-Lite Write Data
  input  logic [31:0] s_axil_wdata,
  input  logic [3:0]  s_axil_wstrb,
  input  logic        s_axil_wvalid,
  output logic        s_axil_wready,

  // AXI4-Lite Write Response
  output logic [1:0]  s_axil_bresp,
  output logic        s_axil_bvalid,
  input  logic        s_axil_bready,

  // AXI4-Lite Read Address
  input  logic [7:0]  s_axil_araddr,
  input  logic        s_axil_arvalid,
  output logic        s_axil_arready,

  // AXI4-Lite Read Data
  output logic [31:0] s_axil_rdata,
  output logic [1:0]  s_axil_rresp,
  output logic        s_axil_rvalid,
  input  logic        s_axil_rready,

  // Interrupt: 1-cycle pulse when hash is complete
  output logic        irq_o
);

  import sha256_pkg::*;

  // --------------------------------------------------------------------------
  // Address constants
  // --------------------------------------------------------------------------
  localparam [7:0] ADDR_CTRL     = 8'h00;
  localparam [7:0] ADDR_STATUS   = 8'h04;
  localparam [7:0] ADDR_MSG_BASE = 8'h08;
  localparam [7:0] ADDR_DIG_BASE = 8'h48;

  // --------------------------------------------------------------------------
  // Register file
  // --------------------------------------------------------------------------
  logic [31:0] msg_words [0:15];
  logic [31:0] dig_words [0:7];

  // Control bits (individual FFs for clarity)
  logic ctrl_start;    // self-clearing after one cycle
  logic ctrl_reset;    // SW reset
  logic ctrl_first;    // first block flag

  logic done_flag;     // set when digest ready, cleared on next START

  // --------------------------------------------------------------------------
  // Core signals
  // --------------------------------------------------------------------------
  logic          core_valid;
  logic [511:0]  core_block;
  logic          core_first;
  logic          core_ready;
  logic          core_dv;
  logic          core_dv_r;
  logic [255:0]  core_digest;

  // Build 512-bit block from register array
  genvar gi;
  generate
    for (gi = 0; gi < 16; gi++) begin : g_blk
      assign core_block[511-32*gi -: 32] = msg_words[gi];
    end
  endgenerate

  // --------------------------------------------------------------------------
  // SHA-256 Core instantiation
  // --------------------------------------------------------------------------
  sha256_core u_core (
    .clk         (clk),
    .rst_n       (rst_n & ~ctrl_reset),
    .msg_valid   (core_valid),
    .msg_block   (core_block),
    .first_block (core_first),
    .msg_ready   (core_ready),
    .digest_valid(core_dv),
    .digest      (core_digest)
  );

  // --------------------------------------------------------------------------
  // Control logic
  // START is a 1-cycle strobe: when written, it pulses core_valid one cycle
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n || ctrl_reset) begin
      core_valid <= 1'b0;
      core_first <= 1'b1;
      done_flag  <= 1'b0;
      irq_o      <= 1'b0;
      core_dv_r  <= 1'b0;
      ctrl_start <= 1'b0;
      ctrl_reset <= 1'b0;
      ctrl_first <= 1'b1;
      for (int i = 0; i < 8; i++) dig_words[i] <= 32'h0;
    end else begin
      core_valid <= 1'b0;
      irq_o      <= 1'b0;
      core_dv_r  <= core_dv;

      // START strobe (set by AXI write decode below)
      if (ctrl_start && core_ready) begin
        core_valid <= 1'b1;
        core_first <= ctrl_first;
        done_flag  <= 1'b0;
      end
      ctrl_start <= 1'b0;  // always clear after 1 cycle

      // Capture digest on completion
      if (core_dv) begin
        done_flag <= 1'b1;
        irq_o     <= 1'b1;
      end

      // Latch digest the cycle AFTER core_dv (H regs now stable in core)
      if (core_dv_r) begin
        for (int i = 0; i < 8; i++)
          dig_words[i] <= core_digest[255 - 32*i -: 32];
      end
    end
  end

  wire [31:0] status_reg = {30'h0, done_flag, core_ready};

  // --------------------------------------------------------------------------
  // AXI4-Lite Write channel  (simple one-at-a-time)
  // --------------------------------------------------------------------------
  logic [7:0] wr_addr;
  typedef enum logic [1:0] {WS_IDLE, WS_ADDR, WS_DATA, WS_RESP} ws_t;
  ws_t ws;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ws             <= WS_IDLE;
      s_axil_awready <= 1'b0;
      s_axil_wready  <= 1'b0;
      s_axil_bvalid  <= 1'b0;
      s_axil_bresp   <= 2'b00;
      wr_addr        <= 8'h0;
      for (int i = 0; i < 16; i++) msg_words[i] <= 32'h0;
    end else begin
      case (ws)
        WS_IDLE: begin
          s_axil_awready <= 1'b1;
          s_axil_wready  <= 1'b1;
          s_axil_bvalid  <= 1'b0;
          // Accept address and data simultaneously if both valid
          if (s_axil_awvalid && s_axil_wvalid) begin
            wr_addr        <= s_axil_awaddr;
            s_axil_awready <= 1'b0;
            s_axil_wready  <= 1'b0;
            // Perform write immediately
            do_write(s_axil_awaddr, s_axil_wdata, s_axil_wstrb);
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
            do_write(wr_addr, s_axil_wdata, s_axil_wstrb);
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
  task do_write(input [7:0] addr, input [31:0] data, input [3:0] strb);
    if (addr == ADDR_CTRL) begin
      if (strb[0]) begin
        if (data[0]) ctrl_start <= 1'b1;  // START strobe
        if (data[1]) ctrl_reset <= 1'b1;
        ctrl_first <= data[2];
      end
    end else if (addr >= ADDR_MSG_BASE && addr <= 8'h44) begin
      for (int b = 0; b < 4; b++)
        if (strb[b])
          msg_words[(addr - ADDR_MSG_BASE) >> 2][8*b+:8] <= data[8*b+:8];
    end
    // STATUS and DIGEST are read-only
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
          s_axil_rdata <= {29'h0, ctrl_first, ctrl_reset, ctrl_start};
        else if (s_axil_araddr == ADDR_STATUS)
          s_axil_rdata <= status_reg;
        else if (s_axil_araddr >= ADDR_MSG_BASE && s_axil_araddr <= 8'h44)
          s_axil_rdata <= msg_words[(s_axil_araddr - ADDR_MSG_BASE) >> 2];
        else if (s_axil_araddr >= ADDR_DIG_BASE && s_axil_araddr <= 8'h64)
          s_axil_rdata <= dig_words[(s_axil_araddr - ADDR_DIG_BASE) >> 2];
        else
          s_axil_rdata <= 32'hDEAD_BEEF;
      end else if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid  <= 1'b0;
        s_axil_arready <= 1'b1;
      end
    end
  end

endmodule : sha256_accelerator
