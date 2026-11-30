// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Advanced Micro Devices, Inc
// Testbench for the user-region control-path firewall (slash_ctl_firewall_create).
//
// S_HOST stands in for the S_AXILITE_INI NSU: host MMIO, AXI4, static clock.
// M_KA / M_KB are two kernels' AXI-Lite control ports on the kernel clock. KB can be
// made to hang in several ways; KA is always well behaved but can return DECERR.
//
// Every host access is bounded by HOST_CTO_NS. Exceeding it is what a PCIe
// completion timeout would be on the real host, and fails the test.

`timescale 1ps / 1ps

module tb_ctl_firewall;

  localparam real STATIC_NS   = 2.778;    // 360 MHz static_region_clk
  localparam real USER_NS     = 3.333;    // 300 MHz user_clk
  localparam int  TIMEOUT_CYC = 1800;     // ctl_fw_init TIMEOUT_CYCLES
  localparam real TIMEOUT_NS  = TIMEOUT_CYC * STATIC_NS;
  localparam real HOST_CTO_NS = 50000.0;  // 50 us: the shortest PCIe completion timeout range

  localparam logic [63:0] KA     = 64'h0202_0000_0000;
  localparam logic [63:0] KB     = 64'h0202_0001_0000;
  localparam logic [63:0] FW     = 64'h0202_07FF_0000;
  localparam logic [63:0] FW_STATUS  = FW + 'h000;
  localparam logic [63:0] FW_UNBLOCK = FW + 'h008;
  localparam logic [63:0] FW_VERSION = FW + 'h010;
  localparam logic [63:0] FW_MAX_RD  = FW + 'h030;
  localparam logic [63:0] FW_MAX_AR  = FW + 'h038;
  // The 16-byte blocks of the firewall window that hold PG293 registers: status/soft/unblock,
  // version, and the five MI-side wait limits (0x030-0x040).
  localparam logic [11:0] FW_BLOCKS [4] = '{12'h000, 12'h010, 12'h030, 12'h040};

  localparam logic [1:0] OKAY = 2'b00, SLVERR = 2'b10, DECERR = 2'b11;

  // ------------------------------------------------------------------ clocks
  logic static_clk = 0, user_clk = 0, user_clk_en = 1, user_rstn = 0;
  always #(STATIC_NS * 500.0) static_clk = ~static_clk;
  always #(USER_NS * 500.0) if (user_clk_en) user_clk = ~user_clk;

  // ------------------------------------------------------------------ DUT
  logic [63:0] S_HOST_araddr, S_HOST_awaddr;
  logic [1:0]  S_HOST_arburst = 2'b01, S_HOST_awburst = 2'b01;
  logic [3:0]  S_HOST_arcache = 0, S_HOST_awcache = 0, S_HOST_arqos = 0, S_HOST_awqos = 0;
  logic [1:0]  S_HOST_arid = 0, S_HOST_awid = 0;
  logic [7:0]  S_HOST_arlen = 0, S_HOST_awlen = 0;
  logic [0:0]  S_HOST_arlock = 0, S_HOST_awlock = 0;
  logic [2:0]  S_HOST_arprot = 0, S_HOST_awprot = 0;
  logic [2:0]  S_HOST_arsize = 3'd2, S_HOST_awsize = 3'd2;
  logic        S_HOST_arvalid = 0, S_HOST_awvalid = 0, S_HOST_wvalid = 0, S_HOST_wlast = 1;
  logic        S_HOST_rready = 0, S_HOST_bready = 0;
  logic [31:0] S_HOST_wdata;
  logic [3:0]  S_HOST_wstrb = 4'hF;
  wire         S_HOST_arready, S_HOST_awready, S_HOST_wready, S_HOST_rvalid, S_HOST_bvalid, S_HOST_rlast;
  wire [1:0]   S_HOST_rresp, S_HOST_bresp, S_HOST_rid, S_HOST_bid;
  wire [31:0]  S_HOST_rdata;

  `define KPORTS(P) \
    wire [41:0] P``_araddr, P``_awaddr; wire [2:0] P``_arprot, P``_awprot; \
    wire P``_arvalid, P``_awvalid, P``_wvalid, P``_rready, P``_bready; \
    wire [31:0] P``_wdata; wire [3:0] P``_wstrb; \
    logic P``_arready, P``_awready, P``_wready, P``_rvalid, P``_bvalid; \
    logic [1:0] P``_rresp, P``_bresp; logic [31:0] P``_rdata;
  `KPORTS(M_KA)
  `KPORTS(M_KB)

  fwtb_wrapper dut (.*);

  // ------------------------------------------------------------------ kernel models
  // mode: 0 normal, 1 accept AR but never return R, 3 accept write but never return B,
  //       4 never accept AR. KA returns DECERR for offset 0xFFC.
  typedef enum int {NORMAL = 0, HANG_R = 1, HANG_B = 3, HANG_AR = 4} kmode_t;
  kmode_t ka_mode = NORMAL, kb_mode = NORMAL;

  `define KMODEL(P, MODE, NAME) \
    logic [31:0] P``_regs [0:1023]; \
    logic P``_rpend = 0, P``_awgot = 0, P``_wgot = 0; logic [41:0] P``_ra, P``_wa; logic [31:0] P``_wd; \
    initial for (int i = 0; i < 1024; i++) P``_regs[i] = 32'h1000_0000 + i; \
    assign P``_arready = user_rstn && !P``_rpend && (MODE != HANG_AR); \
    assign P``_rvalid  = user_rstn && P``_rpend && (MODE != HANG_R); \
    assign P``_rdata   = P``_regs[P``_ra[11:2]]; \
    assign P``_rresp   = (NAME == "KA" && P``_ra[11:0] == 12'hFFC) ? DECERR : OKAY; \
    assign P``_awready = user_rstn && !P``_awgot; \
    assign P``_wready  = user_rstn && !P``_wgot; \
    assign P``_bvalid  = user_rstn && P``_awgot && P``_wgot && (MODE != HANG_B); \
    assign P``_bresp   = OKAY; \
    always @(posedge user_clk) begin \
      if (!user_rstn) begin P``_rpend <= 0; P``_awgot <= 0; P``_wgot <= 0; end \
      else begin \
        if (P``_arvalid && P``_arready) begin P``_rpend <= 1; P``_ra <= P``_araddr; end \
        else if (P``_rvalid && P``_rready) P``_rpend <= 0; \
        if (P``_awvalid && P``_awready) begin P``_awgot <= 1; P``_wa <= P``_awaddr; end \
        if (P``_wvalid && P``_wready) begin P``_wgot <= 1; P``_wd <= P``_wdata; end \
        if (P``_bvalid && P``_bready) begin P``_awgot <= 0; P``_wgot <= 0; P``_regs[P``_wa[11:2]] <= P``_wd; end \
      end \
    end
  `KMODEL(M_KA, ka_mode, "KA")
  `KMODEL(M_KB, kb_mode, "KB")

  // ------------------------------------------------------------------ host tasks
  int errors = 0;

  task automatic check(input bit cond, input string what);
    if (cond) $display("[%0t ns] PASS  %s", $time / 1000, what);
    else begin $display("[%0t ns] FAIL  %s", $time / 1000, what); errors++; end
  endtask

  task automatic host_read(input logic [63:0] addr, output logic [31:0] data,
                           output logic [1:0] resp, output real lat_ns);
    realtime t0;
    @(posedge static_clk);
    t0 = $realtime;
    S_HOST_araddr <= addr; S_HOST_arvalid <= 1; S_HOST_rready <= 1;
    fork
      begin
        do @(posedge static_clk); while (!S_HOST_arready);
        S_HOST_arvalid <= 0;
        while (!S_HOST_rvalid) @(posedge static_clk);
        data = S_HOST_rdata; resp = S_HOST_rresp;
        if (!S_HOST_rlast) begin $display("FAIL rlast low"); errors++; end
        S_HOST_rready <= 0;
      end
      begin
        #(HOST_CTO_NS * 1000.0);
        $display("[%0t ns] FAIL  read 0x%0h got no response in %0.0f ns: host completion timeout",
                 $time / 1000, addr, HOST_CTO_NS);
        $display("TEST FAILED");
        $finish;
      end
    join_any
    disable fork;
    lat_ns = ($realtime - t0) / 1000.0;
  endtask

  task automatic host_write(input logic [63:0] addr, input logic [31:0] data,
                            output logic [1:0] resp, output real lat_ns);
    realtime t0;
    @(posedge static_clk);
    t0 = $realtime;
    S_HOST_awaddr <= addr; S_HOST_awvalid <= 1;
    S_HOST_wdata <= data; S_HOST_wvalid <= 1; S_HOST_bready <= 1;
    fork
      begin
        fork
          begin do @(posedge static_clk); while (!S_HOST_awready); S_HOST_awvalid <= 0; end
          begin do @(posedge static_clk); while (!S_HOST_wready);  S_HOST_wvalid  <= 0; end
        join
        while (!S_HOST_bvalid) @(posedge static_clk);
        resp = S_HOST_bresp;
        S_HOST_bready <= 0;
      end
      begin
        #(HOST_CTO_NS * 1000.0);
        $display("[%0t ns] FAIL  write 0x%0h got no response in %0.0f ns", $time / 1000, addr, HOST_CTO_NS);
        $display("TEST FAILED");
        $finish;
      end
    join_any
    disable fork;
    lat_ns = ($realtime - t0) / 1000.0;
  endtask

  // An INCR burst of `beats` 32-bit beats, as the NSU issues for a host access wider than
  // one word. Returns every beat's data and response; checks RLAST on the last beat only.
  task automatic host_read_burst(input logic [63:0] addr, input int beats,
                                 output logic [31:0] data[4], output logic [1:0] resp[4],
                                 output real lat_ns);
    realtime t0;
    @(posedge static_clk);
    t0 = $realtime;
    S_HOST_araddr <= addr; S_HOST_arlen <= beats - 1; S_HOST_arvalid <= 1; S_HOST_rready <= 1;
    fork
      begin
        do @(posedge static_clk); while (!S_HOST_arready);
        S_HOST_arvalid <= 0;
        for (int b = 0; b < beats; b++) begin
          while (!S_HOST_rvalid) @(posedge static_clk);
          data[b] = S_HOST_rdata; resp[b] = S_HOST_rresp;
          if (S_HOST_rlast != (b == beats - 1)) begin
            $display("FAIL rlast %0d on beat %0d of %0d", S_HOST_rlast, b, beats); errors++;
          end
          @(posedge static_clk);
        end
        S_HOST_rready <= 0; S_HOST_arlen <= 0;
      end
      begin
        #(HOST_CTO_NS * 1000.0);
        $display("[%0t ns] FAIL  burst read 0x%0h got no response in %0.0f ns: host completion timeout",
                 $time / 1000, addr, HOST_CTO_NS);
        $display("TEST FAILED");
        $finish;
      end
    join_any
    disable fork;
    lat_ns = ($realtime - t0) / 1000.0;
  endtask

  function automatic string rs(logic [1:0] r);
    return r == OKAY ? "OKAY" : r == SLVERR ? "SLVERR" : r == DECERR ? "DECERR" : "EXOKAY";
  endfunction

  // Expect a fast OKAY read of `exp`.
  task automatic read_ok(input logic [63:0] a, input logic [31:0] exp, input string what);
    logic [31:0] d; logic [1:0] r; real ns;
    host_read(a, d, r, ns);
    check(r == OKAY && d == exp && ns < 1000.0,
          $sformatf("%s: read 0x%0h = 0x%08h %s in %0.0f ns (want 0x%08h OKAY)", what, a, d, rs(r), ns, exp));
  endtask

  task automatic status(output logic [31:0] s);
    logic [1:0] r; real ns;
    host_read(FW_STATUS, s, r, ns);
    check(r == OKAY && ns < 1000.0, $sformatf("firewall status 0x%08h readable (%s, %0.0f ns)", s, rs(r), ns));
  endtask

  // Late responses from a slave that timed out re-trip the firewall once it is unblocked
  // (R/B with no request outstanding). Clearing therefore unblocks until the status stays
  // clean, which is what the runtime does. Any timeout bit means the slave is still hung.
  localparam logic [31:0] LATE_RESP_BITS = 32'h0010_0010;  // unexpected R (bit 4), unexpected B (bit 20)

  task automatic unblock();
    logic [1:0] r; real ns; logic [31:0] s; int rounds = 0;
    do begin
      host_write(FW_UNBLOCK, 32'h1, r, ns);
      check(r == OKAY, $sformatf("unblock write %s", rs(r)));
      repeat (200) @(posedge static_clk);
      status(s);
      rounds++;
    end while (s != 0 && (s & ~LATE_RESP_BITS) == 0 && rounds < 4);
    check(s == 0, $sformatf("status clear after %0d unblock round(s) (0x%08h)", rounds, s));
  endtask

  // Expect a timeout-bounded SLVERR from a hung slave.
  task automatic read_trips(input logic [63:0] a, input string what);
    logic [31:0] d, s; logic [1:0] r; real ns;
    host_read(a, d, r, ns);
    check(r == SLVERR && ns >= 0.9 * TIMEOUT_NS && ns < 10000.0,
          $sformatf("%s: read 0x%0h -> %s data 0x%08h after %0.0f ns (limit %0.0f ns)", what, a, rs(r), d, ns, TIMEOUT_NS));
    status(s);
    check(s != 0, $sformatf("%s: trip recorded in status (0x%08h)", what, s));
  endtask

  // ------------------------------------------------------------------ test sequence
  initial begin
    logic [31:0] d, s; logic [1:0] r; real ns;

    #(200_000);
    user_rstn = 1;
    #(2_000_000);

    $display("== T0 firewall present and programmed");
    host_read(FW_VERSION, d, r, ns);
    check(r == OKAY && d == 32'h2, $sformatf("IP_VERSION = 0x%0h %s", d, rs(r)));
    host_read(FW_MAX_RD, d, r, ns);
    check(d == TIMEOUT_CYC, $sformatf("MAX_CONTINUOUS_RTRANSFERS_WAITS = %0d (want %0d)", d, TIMEOUT_CYC));
    host_read(FW_MAX_AR, d, r, ns);
    check(d == TIMEOUT_CYC, $sformatf("MAX_ARREADY_WAITS = %0d (want %0d)", d, TIMEOUT_CYC));
    status(s);
    check(s == 0, "status clear at start");

    $display("== T1 normal traffic passes");
    host_write(KA + 'h10, 32'hCAFE_F00D, r, ns);
    check(r == OKAY && ns < 1000.0, $sformatf("write KA %s in %0.0f ns", rs(r), ns));
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA");
    read_ok(KB + 'h20, 32'h1000_0008, "KB");

    $display("== T2 a kernel's own error response passes through without tripping");
    host_read(KA + 'hFFC, d, r, ns);
    check(r == DECERR, $sformatf("KA DECERR passed through (%s)", rs(r)));
    status(s);
    check(s == 0, $sformatf("no trip on DECERR (0x%08h)", s));

    $display("== T3 kernel accepts a read and never answers");
    kb_mode = HANG_R;
    read_trips(KB + 'h0, "KB hang-R");
    $display("-- while tripped, every kernel is blocked, status stays readable");
    host_read(KA + 'h10, d, r, ns);
    check(r == SLVERR && ns < 1000.0, $sformatf("KA read blocked: %s in %0.0f ns", rs(r), ns));
    host_write(KA + 'h14, 32'h0000_0BAD, r, ns);
    check(r == OKAY && ns < 1000.0,
          $sformatf("KA write still passes: read and write sides trip independently (%s in %0.0f ns)", rs(r), ns));
    $display("-- kernel recovers, then the host unblocks");
    kb_mode = NORMAL;
    repeat (50) @(posedge static_clk);
    unblock();
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA after unblock");
    read_ok(KA + 'h14, 32'h0000_0BAD, "KA write made while reads were blocked");
    read_ok(KB + 'h0, 32'h1000_0000, "KB after unblock");

    $display("== T4 unblock while the kernel is still hung: the next access trips again");
    kb_mode = HANG_R;
    read_trips(KB + 'h4, "KB hang-R");
    unblock();
    read_trips(KB + 'h8, "KB still hung");
    kb_mode = NORMAL;
    repeat (50) @(posedge static_clk);
    unblock();
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA after recovery");

    $display("== T5 kernel never returns a write response");
    kb_mode = HANG_B;
    host_write(KB + 'h40, 32'h1234_5678, r, ns);
    check(r == SLVERR && ns >= 0.9 * TIMEOUT_NS && ns < 10000.0,
          $sformatf("KB hang-B write -> %s after %0.0f ns", rs(r), ns));
    status(s);
    check(s != 0, $sformatf("write trip recorded (0x%08h)", s));
    kb_mode = NORMAL;
    repeat (50) @(posedge static_clk);
    unblock();
    read_ok(KB + 'h40, 32'h1234_5678, "KB write landed once it recovered");

    $display("== T6 kernel never accepts the read address");
    kb_mode = HANG_AR;
    read_trips(KB + 'h0, "KB hang-AR");
    kb_mode = NORMAL;
    repeat (50) @(posedge static_clk);
    unblock();
    read_ok(KB + 'h0, 32'h1000_0000, "KB after hang-AR recovery");

    $display("== T7 kernel clock stopped");
    user_clk_en = 0;
    read_trips(KA + 'h10, "user_clk stopped");
    host_read(KB + 'h0, d, r, ns);
    check(r == SLVERR && ns < 1000.0, $sformatf("second access blocked: %s in %0.0f ns", rs(r), ns));
    user_clk_en = 1;
    repeat (200) @(posedge static_clk);
    unblock();
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA after user_clk restarts");

    $display("== T8 kernel domain held in reset");
    user_rstn = 0;
    read_trips(KA + 'h10, "user reset held");
    user_rstn = 1;
    repeat (200) @(posedge static_clk);
    unblock();
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA after user reset releases");

    $display("== T9 INFO: unblock while a kernel is still hung, then it wakes inside the window");
    kb_mode = HANG_R;
    read_trips(KB + 'h0, "KB hang-R");
    host_write(FW_UNBLOCK, 32'h1, r, ns);
    fork
      begin #(1_000_000); kb_mode = NORMAL; end
      begin
        host_read(KA + 'h10, d, r, ns);
        $display("[%0t ns] INFO  KA read issued right after unblock: 0x%08h %s in %0.0f ns%s", $time / 1000,
                 d, rs(r), ns, (r == OKAY && d != 32'hCAFE_F00D) ? "  <-- late KB data delivered as KA's" : "");
      end
    join
    repeat (200) @(posedge static_clk);
    status(s);
    $display("[%0t ns] INFO  status afterwards 0x%08h", $time / 1000, s);
    unblock();
    read_ok(KA + 'h10, 32'hCAFE_F00D, "KA after drain");

    $display("== T11 every word of the firewall's 16-byte register blocks answers OKAY (v80-hw-decerr rule)");
    // On the V80 a host access can reach a 16-byte block as a whole: a block where any word
    // decodes to an error fails every word of it. The window's blocks that hold registers must
    // therefore answer on all four words.
    foreach (FW_BLOCKS[i]) begin
      for (int w = 0; w < 4; w++) begin
        host_read(FW + FW_BLOCKS[i] + 4 * w, d, r, ns);
        check(r == OKAY && ns < 1000.0,
              $sformatf("firewall word 0x%03h: %s in %0.0f ns", FW_BLOCKS[i] + 4 * w, rs(r), ns));
      end
    end
    status(s);
    check(s == 0, $sformatf("reading the whole window trips nothing (0x%08h)", s));

    $display("== T12 multi-beat host reads (as the NSU issues a 64-bit or 128-bit access)");
    begin
      logic [31:0] bd[4]; logic [1:0] br[4];
      foreach (FW_BLOCKS[i]) begin
        host_read_burst(FW + FW_BLOCKS[i], 4, bd, br, ns);
        check(br[0] == OKAY && br[1] == OKAY && br[2] == OKAY && br[3] == OKAY && ns < 2000.0,
              $sformatf("firewall block 0x%03h as one 4-beat burst: %s %s %s %s in %0.0f ns",
                        FW_BLOCKS[i], rs(br[0]), rs(br[1]), rs(br[2]), rs(br[3]), ns));
      end
      host_read_burst(KA + 'h100, 4, bd, br, ns);
      check(br[0] == OKAY && br[1] == OKAY && br[2] == OKAY && br[3] == OKAY &&
              bd[0] == 32'h1000_0040 && bd[3] == 32'h1000_0043 && ns < 2000.0,
            $sformatf("KA 4-beat burst: 0x%08h..0x%08h %s..%s in %0.0f ns", bd[0], bd[3], rs(br[0]), rs(br[3]), ns));
      host_read_burst(KB + 'h20, 2, bd, br, ns);
      check(br[0] == OKAY && br[1] == OKAY && bd[0] == 32'h1000_0008 && bd[1] == 32'h1000_0009,
            $sformatf("KB 2-beat burst (64-bit access): 0x%08h 0x%08h %s %s", bd[0], bd[1], rs(br[0]), rs(br[1])));
      kb_mode = HANG_R;
      host_read_burst(KB + 'h20, 4, bd, br, ns);
      check(br[0] == SLVERR && br[1] == SLVERR && br[2] == SLVERR && br[3] == SLVERR && ns < 10000.0,
            $sformatf("KB hung, 4-beat burst: %s %s %s %s after %0.0f ns (limit %0.0f ns + beats)",
                      rs(br[0]), rs(br[1]), rs(br[2]), rs(br[3]), ns, TIMEOUT_NS));
      status(s);
      check(s != 0, $sformatf("burst trip recorded (0x%08h)", s));
      kb_mode = NORMAL;
      repeat (50) @(posedge static_clk);
      unblock();
      read_ok(KB + 'h20, 32'h1000_0008, "KB after the burst trip");
    end

    $display("== T10 back-to-back traffic after all of the above");
    for (int i = 0; i < 8; i++) begin
      host_write(KA + 'h100 + 4*i, 32'hA5A5_0000 + i, r, ns);
      if (r != OKAY) begin $display("FAIL write %0d %s", i, rs(r)); errors++; end
    end
    for (int i = 0; i < 8; i++) read_ok(KA + 'h100 + 4*i, 32'hA5A5_0000 + i, $sformatf("KA burst %0d", i));

    if (errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED (%0d errors)", errors);
    $finish;
  end

endmodule
