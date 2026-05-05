// =============================================================================
// File        : tb_sha256_accelerator.sv
// Project     : SHA-256 Hardware Accelerator — Self-Checking Testbench
// Description : Verifies sha256_accelerator via AXI4-Lite. NIST FIPS 180-4.
//
// Test Vectors:
//   SHA256("abc")  -> ba7816bf 8f01cfea 414140de 5dae2223
//                     b00361a3 96177a9c b410ff61 f20015ad
//   SHA256("")     -> e3b0c442 98fc1c14 9afbf4c8 996fb924
//                     27ae41e4 649b934c a495991b 7852b855
// =============================================================================
`timescale 1ns/1ps

module tb_sha256_accelerator;

  import sha256_pkg::*;

  // --------------------------------------------------------------------------
  // Ports
  // --------------------------------------------------------------------------
  logic        clk, rst_n;
  logic [7:0]  s_axil_awaddr;  logic s_axil_awvalid, s_axil_awready;
  logic [31:0] s_axil_wdata;   logic [3:0] s_axil_wstrb;
  logic        s_axil_wvalid,  s_axil_wready;
  logic [1:0]  s_axil_bresp;   logic s_axil_bvalid, s_axil_bready;
  logic [7:0]  s_axil_araddr;  logic s_axil_arvalid, s_axil_arready;
  logic [31:0] s_axil_rdata;   logic [1:0] s_axil_rresp;
  logic        s_axil_rvalid,  s_axil_rready;
  logic        irq_o;

  sha256_accelerator dut (.*);

  initial clk = 1'b0;
  always  #5 clk = ~clk;

  int pass_cnt = 0;
  int fail_cnt = 0;

  // --------------------------------------------------------------------------
  // AXI write: negedge-drive, wait for both channels simultaneously accepted
  // --------------------------------------------------------------------------
  task automatic axil_write(input [7:0] addr, input [31:0] data);
    @(negedge clk);
    s_axil_awaddr = addr; s_axil_awvalid = 1;
    s_axil_wdata  = data; s_axil_wstrb   = 4'hF; s_axil_wvalid = 1;
    @(posedge clk);
    @(negedge clk); s_axil_awvalid = 0; s_axil_wvalid = 0; s_axil_bready = 1;
    @(posedge clk);
    @(negedge clk); s_axil_bready = 0;
    @(posedge clk);
  endtask

  // --------------------------------------------------------------------------
  // AXI read
  // --------------------------------------------------------------------------
  task automatic axil_read(input [7:0] addr, output [31:0] data);
    @(negedge clk);
    s_axil_araddr = addr; s_axil_arvalid = 1; s_axil_rready = 1;
    @(posedge clk);
    @(negedge clk); s_axil_arvalid = 0;
    @(posedge clk); data = s_axil_rdata;
    @(negedge clk); s_axil_rready = 0;
    @(posedge clk);
  endtask

  // --------------------------------------------------------------------------
  // Reset
  // --------------------------------------------------------------------------
  task automatic do_reset();
    rst_n = 0;
    s_axil_awvalid = 0; s_axil_wvalid  = 0;
    s_axil_bready  = 0; s_axil_arvalid = 0; s_axil_rready  = 0;
    s_axil_awaddr  = 0; s_axil_araddr  = 0;
    s_axil_wdata   = 0; s_axil_wstrb   = 0;
    repeat(4) @(posedge clk);
    rst_n = 1;
    repeat(2) @(posedge clk);
  endtask

  // --------------------------------------------------------------------------
  // Poll STATUS[1] DONE bit (up to 400 polls ~ ~3200 cycles each)
  // --------------------------------------------------------------------------
  task automatic wait_done();
    logic [31:0] st;
    int cnt;
    cnt = 0; st = 0;
    while (!st[1] && cnt < 400) begin
      axil_read(8'h04, st);
      cnt++;
    end
    if (cnt >= 400) begin
      $display("  [TIMEOUT] DONE bit never set after %0d polls", cnt);
      fail_cnt++;
    end
  endtask

  // --------------------------------------------------------------------------
  // Shared message and expected arrays (module-level to avoid iverilog limits)
  // --------------------------------------------------------------------------
  logic [31:0] msg [0:15];
  logic [31:0] exp [0:7];

  task automatic write_msg_block();
    for (int i = 0; i < 16; i++)
      axil_write(8'h08 + 8'(i*4), msg[i]);
  endtask

  task automatic check_digest(input string name);
    logic [31:0] got;
    logic        ok;
    ok = 1;
    $display("\n  --- %s ---", name);
    $display("  Idx  Expected    Got         Match");
    $display("  ---  ----------  ----------  -----");
    for (int i = 0; i < 8; i++) begin
      axil_read(8'h48 + 8'(i*4), got);
      if (got === exp[i]) begin
        $display("  [%0d]  %08h    %08h    PASS", i, exp[i], got);
      end else begin
        $display("  [%0d]  %08h    %08h    FAIL <<<", i, exp[i], got);
        ok = 0;
      end
    end
    if (ok) begin $display("  => PASSED: %s\n", name); pass_cnt++; end
    else    begin $display("  => FAILED: %s\n", name); fail_cnt++; end
  endtask

  // ==========================================================================
  // Main test
  // ==========================================================================
  initial begin
    $dumpfile("sha256_sim.vcd");
    $dumpvars(0, tb_sha256_accelerator);

    $display("\n=============================================================");
    $display("   SHA-256 Accelerator — Full System Testbench");
    $display("   Reference: FIPS PUB 180-4");
    $display("=============================================================");

    do_reset();

    // ========================================================================
    // TEST 1 — SHA256("abc")
    // ========================================================================
    $display("\n[TEST 1] SHA256(\"abc\")");

    msg[0]  = 32'h61626380;
    msg[1]  = 32'h0; msg[2]  = 32'h0; msg[3]  = 32'h0;
    msg[4]  = 32'h0; msg[5]  = 32'h0; msg[6]  = 32'h0;
    msg[7]  = 32'h0; msg[8]  = 32'h0; msg[9]  = 32'h0;
    msg[10] = 32'h0; msg[11] = 32'h0; msg[12] = 32'h0;
    msg[13] = 32'h0; msg[14] = 32'h0; msg[15] = 32'h00000018;

    exp[0]=32'hba7816bf; exp[1]=32'h8f01cfea;
    exp[2]=32'h414140de; exp[3]=32'h5dae2223;
    exp[4]=32'hb00361a3; exp[5]=32'h96177a9c;
    exp[6]=32'hb410ff61; exp[7]=32'hf20015ad;

    axil_write(8'h00, 32'h04);   // CTRL: FIRST_BLOCK=1
    write_msg_block();
    axil_write(8'h00, 32'h05);   // CTRL: START=1, FIRST_BLOCK=1
    wait_done();
    check_digest("SHA256(abc)");

    // ========================================================================
    // TEST 2 — SHA256("") empty
    // ========================================================================
    $display("[TEST 2] SHA256(\"\") empty string");

    msg[0] = 32'h80000000;
    for (int i = 1; i < 16; i++) msg[i] = 32'h0;

    exp[0]=32'he3b0c442; exp[1]=32'h98fc1c14;
    exp[2]=32'h9afbf4c8; exp[3]=32'h996fb924;
    exp[4]=32'h27ae41e4; exp[5]=32'h649b934c;
    exp[6]=32'ha495991b; exp[7]=32'h7852b855;

    do_reset();
    axil_write(8'h00, 32'h04);
    write_msg_block();
    axil_write(8'h00, 32'h05);
    wait_done();
    check_digest("SHA256(empty)");

    // ========================================================================
    // TEST 3 — STATUS bits READY and DONE
    // ========================================================================
    $display("[TEST 3] STATUS register bits");
    begin
      logic [31:0] st;

      do_reset();
      axil_read(8'h04, st);
      if (st[0]) begin
        $display("  STATUS[READY]=1 before start : PASS"); pass_cnt++;
      end else begin
        $display("  STATUS[READY]=1 before start : FAIL got=%08h", st); fail_cnt++;
      end
      if (!st[1]) begin
        $display("  STATUS[DONE]=0  before start : PASS"); pass_cnt++;
      end else begin
        $display("  STATUS[DONE]=0  before start : FAIL got=%08h", st); fail_cnt++;
      end

      // Run a quick hash and check DONE
      msg[0] = 32'h80000000;
      for (int i = 1; i < 16; i++) msg[i] = 32'h0;
      axil_write(8'h00, 32'h04);
      write_msg_block();
      axil_write(8'h00, 32'h05);
      wait_done();

      axil_read(8'h04, st);
      if (st[1]) begin
        $display("  STATUS[DONE]=1  after hash   : PASS"); pass_cnt++;
      end else begin
        $display("  STATUS[DONE]=1  after hash   : FAIL got=%08h", st); fail_cnt++;
      end
    end

    // ========================================================================
    // TEST 4 — IRQ pulse
    // ========================================================================
    $display("\n[TEST 4] IRQ pulse detection");
    begin
      int irq_seen;
      int cnt;

      do_reset();
      msg[0] = 32'h80000000;
      for (int i = 1; i < 16; i++) msg[i] = 32'h0;
      axil_write(8'h00, 32'h04);
      write_msg_block();
      axil_write(8'h00, 32'h05);

      irq_seen = 0; cnt = 0;
      while (!irq_seen && cnt < 600) begin
        @(posedge clk);
        if (irq_o) irq_seen = 1;
        cnt++;
      end

      if (irq_seen) begin
        $display("  IRQ pulse at cycle %0d : PASS", cnt); pass_cnt++;
      end else begin
        $display("  IRQ not seen in 600 cycles : FAIL"); fail_cnt++;
      end
    end

    // ========================================================================
    // TEST 5 — START bit self-clears
    // ========================================================================
    $display("\n[TEST 5] START bit self-clearing");
    begin
      logic [31:0] ctrl_val;

      do_reset();
      msg[0] = 32'h80000000;
      for (int i = 1; i < 16; i++) msg[i] = 32'h0;
      axil_write(8'h00, 32'h04);
      write_msg_block();
      axil_write(8'h00, 32'h05);  // START
      // Read CTRL — START should be 0 already
      axil_read(8'h00, ctrl_val);
      if (!ctrl_val[0]) begin
        $display("  START cleared after write    : PASS"); pass_cnt++;
      end else begin
        $display("  START NOT cleared            : FAIL CTRL=%08h", ctrl_val); fail_cnt++;
      end
    end

    // ========================================================================
    // Summary
    // ========================================================================
    repeat(4) @(posedge clk);
    $display("\n=============================================================");
    $display("  TESTBENCH COMPLETE");
    $display("  PASSED : %0d", pass_cnt);
    $display("  FAILED : %0d", fail_cnt);
    if (fail_cnt == 0)
      $display("  *** ALL TESTS PASSED ***");
    else
      $display("  *** %0d TEST(S) FAILED — review log above ***", fail_cnt);
    $display("=============================================================\n");
    $finish;
  end

  // Watchdog 50 ms
  initial begin
    #50_000_000;
    $display("[WATCHDOG] Simulation timed out at 50ms!");
    $finish;
  end

endmodule : tb_sha256_accelerator
