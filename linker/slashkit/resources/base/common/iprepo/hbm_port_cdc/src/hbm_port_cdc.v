/**
 * The MIT License (MIT)
 * Copyright (c) 2026 Advanced Micro Devices, Inc. All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software
 * and associated documentation files (the "Software"), to deal in the Software without restriction,
 * including without limitation the rights to use, copy, modify, merge, publish, distribute,
 * sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all copies or
 * substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
 * NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

// AXI4 clock-domain crossing for one HBM port of the compute shell, used as the root of a channel with a
// single master in place of a 1:1 clock-converting SmartConnect (Versal has no axi_clock_converter; a 1:1
// SmartConnect keeps its full entry / switch / exit pipeline, ~65 ns of the round trip at 200 MHz against ~25 ns
// here). Five asynchronous FIFOs (gray-code pointers, SYNC-stage synchronizers, LUTRAM storage, first-word
// fall-through) carry AW / W / AR and B / R; two in-order ID FIFOs on the slave side return the IDs, because the
// HBM ports have no ID signals and answer in order.
//   s_* : slave side, kernel clock s_aclk, with IDs (ID_WIDTH)
//   m_* : master side, the shell's static clock m_aclk, no ID / USER / REGION (as the HBM_AXI_<k> ports)
// Outstanding reads and writes are limited to 2**OUT_LOG each (the ID FIFO depth); a full ID FIFO holds AR / AW.
// Reset: one active-low reset for both sides, synchronized into each clock (asynchronous assertion).
// hbm_port_cdc.xdc (next to this IP) constrains the crossings.
`timescale 1ns / 1ps
`default_nettype none

module hbm_port_cdc #(
  parameter integer ADDR_WIDTH = 64,
  parameter integer DATA_WIDTH = 256,
  parameter integer ID_WIDTH   = 6,
  parameter integer DEPTH_LOG  = 4,    // async FIFO depth 2**DEPTH_LOG
  parameter integer OUT_LOG    = 5,    // outstanding transactions per direction 2**OUT_LOG
  parameter integer SYNC       = 2     // synchronizer stages
) (
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET aresetn" *)
  input  wire                      s_aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 m_aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF m_axi" *)
  input  wire                      m_aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input  wire                      aresetn,
  // slave (kernel clock)
  input  wire [ID_WIDTH-1:0]       s_axi_awid,
  input  wire [ADDR_WIDTH-1:0]     s_axi_awaddr,
  input  wire [7:0]                s_axi_awlen,
  input  wire [2:0]                s_axi_awsize,
  input  wire [1:0]                s_axi_awburst,
  input  wire [0:0]                s_axi_awlock,
  input  wire [3:0]                s_axi_awcache,
  input  wire [2:0]                s_axi_awprot,
  input  wire [3:0]                s_axi_awqos,
  input  wire                      s_axi_awvalid,
  output wire                      s_axi_awready,
  input  wire [DATA_WIDTH-1:0]     s_axi_wdata,
  input  wire [DATA_WIDTH/8-1:0]   s_axi_wstrb,
  input  wire                      s_axi_wlast,
  input  wire                      s_axi_wvalid,
  output wire                      s_axi_wready,
  output wire [ID_WIDTH-1:0]       s_axi_bid,
  output wire [1:0]                s_axi_bresp,
  output wire                      s_axi_bvalid,
  input  wire                      s_axi_bready,
  input  wire [ID_WIDTH-1:0]       s_axi_arid,
  input  wire [ADDR_WIDTH-1:0]     s_axi_araddr,
  input  wire [7:0]                s_axi_arlen,
  input  wire [2:0]                s_axi_arsize,
  input  wire [1:0]                s_axi_arburst,
  input  wire [0:0]                s_axi_arlock,
  input  wire [3:0]                s_axi_arcache,
  input  wire [2:0]                s_axi_arprot,
  input  wire [3:0]                s_axi_arqos,
  input  wire                      s_axi_arvalid,
  output wire                      s_axi_arready,
  output wire [ID_WIDTH-1:0]       s_axi_rid,
  output wire [DATA_WIDTH-1:0]     s_axi_rdata,
  output wire [1:0]                s_axi_rresp,
  output wire                      s_axi_rlast,
  output wire                      s_axi_rvalid,
  input  wire                      s_axi_rready,
  // master (static clock, HBM port: no ID)
  output wire [ADDR_WIDTH-1:0]     m_axi_awaddr,
  output wire [7:0]                m_axi_awlen,
  output wire [2:0]                m_axi_awsize,
  output wire [1:0]                m_axi_awburst,
  output wire [0:0]                m_axi_awlock,
  output wire [3:0]                m_axi_awcache,
  output wire [2:0]                m_axi_awprot,
  output wire [3:0]                m_axi_awqos,
  output wire                      m_axi_awvalid,
  input  wire                      m_axi_awready,
  output wire [DATA_WIDTH-1:0]     m_axi_wdata,
  output wire [DATA_WIDTH/8-1:0]   m_axi_wstrb,
  output wire                      m_axi_wlast,
  output wire                      m_axi_wvalid,
  input  wire                      m_axi_wready,
  input  wire [1:0]                m_axi_bresp,
  input  wire                      m_axi_bvalid,
  output wire                      m_axi_bready,
  output wire [ADDR_WIDTH-1:0]     m_axi_araddr,
  output wire [7:0]                m_axi_arlen,
  output wire [2:0]                m_axi_arsize,
  output wire [1:0]                m_axi_arburst,
  output wire [0:0]                m_axi_arlock,
  output wire [3:0]                m_axi_arcache,
  output wire [2:0]                m_axi_arprot,
  output wire [3:0]                m_axi_arqos,
  output wire                      m_axi_arvalid,
  input  wire                      m_axi_arready,
  input  wire [DATA_WIDTH-1:0]     m_axi_rdata,
  input  wire [1:0]                m_axi_rresp,
  input  wire                      m_axi_rlast,
  input  wire                      m_axi_rvalid,
  output wire                      m_axi_rready
);
  localparam integer AXW = ADDR_WIDTH + 8 + 3 + 2 + 1 + 4 + 3 + 4;
  localparam integer WW  = DATA_WIDTH + DATA_WIDTH / 8 + 1;
  localparam integer RW  = DATA_WIDTH + 2 + 1;

  wire s_rst, m_rst;
  hbmcdc_rst #(.SYNC(SYNC + 1)) u_srst (.clk(s_aclk), .arstn(aresetn), .rst(s_rst));
  hbmcdc_rst #(.SYNC(SYNC + 1)) u_mrst (.clk(m_aclk), .arstn(aresetn), .rst(m_rst));

  // ---- in-order ID FIFOs (slave clock): pushed at AR / AW, popped at the last R / at B ----
  wire ar_ok, aw_ok, rid_ne, bid_ne;
  wire ar_hs = s_axi_arvalid && s_axi_arready;
  wire aw_hs = s_axi_awvalid && s_axi_awready;
  wire r_end = s_axi_rvalid && s_axi_rready && s_axi_rlast;
  wire b_end = s_axi_bvalid && s_axi_bready;
  hbmcdc_sfifo #(.W(ID_WIDTH), .L(OUT_LOG)) u_rid (.clk(s_aclk), .rst(s_rst), .push(ar_hs), .din(s_axi_arid),
    .pop(r_end), .dout(s_axi_rid), .notfull(ar_ok), .notempty(rid_ne));
  hbmcdc_sfifo #(.W(ID_WIDTH), .L(OUT_LOG)) u_bid (.clk(s_aclk), .rst(s_rst), .push(aw_hs), .din(s_axi_awid),
    .pop(b_end), .dout(s_axi_bid), .notfull(aw_ok), .notempty(bid_ne));

  // ---- forward channels (slave -> master) ----
  wire aw_rdy, ar_rdy;
  assign s_axi_awready = aw_rdy && aw_ok;
  assign s_axi_arready = ar_rdy && ar_ok;
  hbmcdc_afifo #(.W(AXW), .L(DEPTH_LOG), .SYNC(SYNC)) u_aw (
    .wclk(s_aclk), .wrst(s_rst), .wvalid(s_axi_awvalid && aw_ok), .wready(aw_rdy),
    .wdata({s_axi_awaddr, s_axi_awlen, s_axi_awsize, s_axi_awburst, s_axi_awlock, s_axi_awcache, s_axi_awprot, s_axi_awqos}),
    .rclk(m_aclk), .rrst(m_rst), .rvalid(m_axi_awvalid), .rready(m_axi_awready),
    .rdata({m_axi_awaddr, m_axi_awlen, m_axi_awsize, m_axi_awburst, m_axi_awlock, m_axi_awcache, m_axi_awprot, m_axi_awqos}));
  hbmcdc_afifo #(.W(WW), .L(DEPTH_LOG), .SYNC(SYNC)) u_w (
    .wclk(s_aclk), .wrst(s_rst), .wvalid(s_axi_wvalid), .wready(s_axi_wready),
    .wdata({s_axi_wdata, s_axi_wstrb, s_axi_wlast}),
    .rclk(m_aclk), .rrst(m_rst), .rvalid(m_axi_wvalid), .rready(m_axi_wready),
    .rdata({m_axi_wdata, m_axi_wstrb, m_axi_wlast}));
  hbmcdc_afifo #(.W(AXW), .L(DEPTH_LOG), .SYNC(SYNC)) u_ar (
    .wclk(s_aclk), .wrst(s_rst), .wvalid(s_axi_arvalid && ar_ok), .wready(ar_rdy),
    .wdata({s_axi_araddr, s_axi_arlen, s_axi_arsize, s_axi_arburst, s_axi_arlock, s_axi_arcache, s_axi_arprot, s_axi_arqos}),
    .rclk(m_aclk), .rrst(m_rst), .rvalid(m_axi_arvalid), .rready(m_axi_arready),
    .rdata({m_axi_araddr, m_axi_arlen, m_axi_arsize, m_axi_arburst, m_axi_arlock, m_axi_arcache, m_axi_arprot, m_axi_arqos}));

  // ---- response channels (master -> slave) ----
  wire b_v, r_v;
  hbmcdc_afifo #(.W(2), .L(DEPTH_LOG), .SYNC(SYNC)) u_b (
    .wclk(m_aclk), .wrst(m_rst), .wvalid(m_axi_bvalid), .wready(m_axi_bready), .wdata(m_axi_bresp),
    .rclk(s_aclk), .rrst(s_rst), .rvalid(b_v), .rready(s_axi_bready && bid_ne), .rdata(s_axi_bresp));
  hbmcdc_afifo #(.W(RW), .L(DEPTH_LOG), .SYNC(SYNC)) u_r (
    .wclk(m_aclk), .wrst(m_rst), .wvalid(m_axi_rvalid), .wready(m_axi_rready),
    .wdata({m_axi_rdata, m_axi_rresp, m_axi_rlast}),
    .rclk(s_aclk), .rrst(s_rst), .rvalid(r_v), .rready(s_axi_rready && rid_ne),
    .rdata({s_axi_rdata, s_axi_rresp, s_axi_rlast}));
  assign s_axi_bvalid = b_v && bid_ne;   // a response always has its ID queued; the AND only guards reset edges
  assign s_axi_rvalid = r_v && rid_ne;
endmodule

// reset synchronizer: asynchronous assertion, synchronous release after SYNC cycles
module hbmcdc_rst #(parameter integer SYNC = 3) (input wire clk, input wire arstn, output wire rst);
  (* ASYNC_REG = "TRUE" *) reg [SYNC-1:0] q = {SYNC{1'b1}};
  always @(posedge clk or negedge arstn)
    if (!arstn) q <= {SYNC{1'b1}};
    else        q <= {q[SYNC-2:0], 1'b0};
  assign rst = q[SYNC-1];
endmodule

// synchronous FIFO (IDs), first-word fall-through, depth 2**L
module hbmcdc_sfifo #(parameter integer W = 6, parameter integer L = 5) (
  input wire clk, input wire rst, input wire push, input wire [W-1:0] din,
  input wire pop, output wire [W-1:0] dout, output wire notfull, output wire notempty);
  reg [W-1:0] mem [0:(1<<L)-1];
  reg [L:0] wp = 0, rp = 0;
  always @(posedge clk) begin
    if (push) mem[wp[L-1:0]] <= din;
    if (rst) begin wp <= 0; rp <= 0; end
    else begin wp <= wp + push; rp <= rp + pop; end
  end
  assign dout = mem[rp[L-1:0]];
  assign notempty = wp != rp;
  assign notfull  = (wp[L-1:0] != rp[L-1:0]) || (wp[L] == rp[L]);
endmodule

// asynchronous FIFO (Cummings style): binary + gray pointers per side, gray pointer synchronized into the other side,
// LUTRAM storage read asynchronously at the read pointer (first-word fall-through; data is stable while visible).
module hbmcdc_afifo #(parameter integer W = 8, parameter integer L = 4, parameter integer SYNC = 2) (
  input  wire wclk, input wire wrst, input wire wvalid, output wire wready, input wire [W-1:0] wdata,
  input  wire rclk, input wire rrst, output wire rvalid, input wire rready, output wire [W-1:0] rdata);
  (* ram_style = "distributed" *) reg [W-1:0] mem [0:(1<<L)-1];
  reg [L:0] wbin = 0, wgray = 0, rbin = 0, rgray = 0;
  (* ASYNC_REG = "TRUE" *) reg [L:0] w2r [0:SYNC-1];   // wgray in the read clock
  (* ASYNC_REG = "TRUE" *) reg [L:0] r2w [0:SYNC-1];   // rgray in the write clock
  integer i;
  // write side
  wire [L:0] rg_w = r2w[SYNC-1];
  wire full = wgray == {~rg_w[L:L-1], rg_w[L-2:0]};
  assign wready = !full && !wrst;
  wire push = wvalid && wready;
  wire [L:0] wbin_n = wbin + push;
  always @(posedge wclk) begin
    if (push) mem[wbin[L-1:0]] <= wdata;
    if (wrst) begin wbin <= 0; wgray <= 0; end
    else begin wbin <= wbin_n; wgray <= wbin_n ^ (wbin_n >> 1); end
  end
  always @(posedge wclk) begin
    r2w[0] <= wrst ? {(L+1){1'b0}} : rgray;
    for (i = 1; i < SYNC; i = i + 1) r2w[i] <= wrst ? {(L+1){1'b0}} : r2w[i-1];
  end
  // read side
  wire [L:0] wg_r = w2r[SYNC-1];
  wire empty = rgray == wg_r;
  assign rvalid = !empty && !rrst;
  wire pop = rvalid && rready;
  wire [L:0] rbin_n = rbin + pop;
  always @(posedge rclk) begin
    if (rrst) begin rbin <= 0; rgray <= 0; end
    else begin rbin <= rbin_n; rgray <= rbin_n ^ (rbin_n >> 1); end
  end
  always @(posedge rclk) begin
    w2r[0] <= rrst ? {(L+1){1'b0}} : wgray;
    for (i = 1; i < SYNC; i = i + 1) w2r[i] <= rrst ? {(L+1){1'b0}} : w2r[i-1];
  end
  assign rdata = mem[rbin[L-1:0]];
endmodule
`default_nettype wire
