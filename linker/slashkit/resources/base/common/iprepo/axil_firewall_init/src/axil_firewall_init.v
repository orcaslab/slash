/**
 * The MIT License (MIT)
 * Copyright (c) 2025-2026 Advanced Micro Devices, Inc. All rights reserved.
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

// Front end for the control port of an AXI Firewall (axi_firewall, PG293).
//
// The firewall's MI-side wait limits reset to 0xFFFF cycles and can only be
// lowered through its control registers. Out of reset this block writes
// TIMEOUT_CYCLES into all five of them, so the firewall answers a hung slave
// within that many cycles even if no software ever touches it. After that it
// is a wire: the host reads the fault status and writes the unblock register
// through s_axi exactly as it would on the firewall itself.
//
// While the limits are being written s_axi stalls (ready low). That window is
// a few tens of cycles after reset.

`timescale 1ns / 1ps

module axil_firewall_init #(
  parameter integer TIMEOUT_CYCLES = 1800
)(
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:m_axi, ASSOCIATED_RESET aresetn" *)
  input  wire        aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input  wire        aresetn,

  // Host side: the firewall's register window.
  input  wire [11:0] s_axi_awaddr,
  input  wire        s_axi_awvalid,
  output wire        s_axi_awready,
  input  wire [31:0] s_axi_wdata,
  input  wire [3:0]  s_axi_wstrb,
  input  wire        s_axi_wvalid,
  output wire        s_axi_wready,
  output wire [1:0]  s_axi_bresp,
  output wire        s_axi_bvalid,
  input  wire        s_axi_bready,
  input  wire [11:0] s_axi_araddr,
  input  wire        s_axi_arvalid,
  output wire        s_axi_arready,
  output wire [31:0] s_axi_rdata,
  output wire [1:0]  s_axi_rresp,
  output wire        s_axi_rvalid,
  input  wire        s_axi_rready,

  // Firewall side: connects to axi_firewall S_AXI_CTL.
  output wire [11:0] m_axi_awaddr,
  output wire        m_axi_awvalid,
  input  wire        m_axi_awready,
  output wire [31:0] m_axi_wdata,
  output wire [3:0]  m_axi_wstrb,
  output wire        m_axi_wvalid,
  input  wire        m_axi_wready,
  input  wire [1:0]  m_axi_bresp,
  input  wire        m_axi_bvalid,
  output wire        m_axi_bready,
  output wire [11:0] m_axi_araddr,
  output wire        m_axi_arvalid,
  input  wire        m_axi_arready,
  input  wire [31:0] m_axi_rdata,
  input  wire [1:0]  m_axi_rresp,
  input  wire        m_axi_rvalid,
  output wire        m_axi_rready
);

  // PG293 MI-side wait-limit registers, written in this order.
  localparam integer NUM_LIMITS = 5;

  function [11:0] limit_addr(input [2:0] idx);
    case (idx)
      3'd0:    limit_addr = 12'h030;  // MAX_CONTINUOUS_RTRANSFERS_WAITS
      3'd1:    limit_addr = 12'h034;  // MAX_WRITE_TO_BVALID_WAITS
      3'd2:    limit_addr = 12'h038;  // MAX_ARREADY_WAITS
      3'd3:    limit_addr = 12'h03C;  // MAX_AWREADY_WAITS
      default: limit_addr = 12'h040;  // MAX_WREADY_WAITS
    endcase
  endfunction

  // Hold off for a few cycles so the firewall, which shares aresetn, is out
  // of reset before the first write is presented.
  reg [3:0] start_dly;
  reg       init_done;
  reg [2:0] idx;
  reg       aw_sent;
  reg       w_sent;

  wire init_active = ~init_done & (&start_dly);

  always @(posedge aclk) begin
    if (~aresetn) begin
      start_dly <= 4'd0;
      init_done <= 1'b0;
      idx       <= 3'd0;
      aw_sent   <= 1'b0;
      w_sent    <= 1'b0;
    end else begin
      if (~&start_dly) begin
        start_dly <= start_dly + 4'd1;
      end
      if (init_active) begin
        if (m_axi_awvalid & m_axi_awready) aw_sent <= 1'b1;
        if (m_axi_wvalid & m_axi_wready)   w_sent  <= 1'b1;
        if (m_axi_bvalid) begin
          aw_sent <= 1'b0;
          w_sent  <= 1'b0;
          if (idx == NUM_LIMITS - 1) begin
            init_done <= 1'b1;
          end else begin
            idx <= idx + 3'd1;
          end
        end
      end
    end
  end

  // Write channels: driven by the init sequence until it is done, then by the host.
  assign m_axi_awaddr  = init_done ? s_axi_awaddr  : limit_addr(idx);
  assign m_axi_awvalid = init_done ? s_axi_awvalid : (init_active & ~aw_sent);
  assign s_axi_awready = init_done & m_axi_awready;

  assign m_axi_wdata   = init_done ? s_axi_wdata   : TIMEOUT_CYCLES;
  assign m_axi_wstrb   = init_done ? s_axi_wstrb   : 4'hF;
  assign m_axi_wvalid  = init_done ? s_axi_wvalid  : (init_active & ~w_sent);
  assign s_axi_wready  = init_done & m_axi_wready;

  assign s_axi_bresp   = m_axi_bresp;
  assign s_axi_bvalid  = init_done & m_axi_bvalid;
  assign m_axi_bready  = init_done ? s_axi_bready : 1'b1;

  // Read channels: the init sequence issues no reads.
  assign m_axi_araddr  = s_axi_araddr;
  assign m_axi_arvalid = init_done & s_axi_arvalid;
  assign s_axi_arready = init_done & m_axi_arready;

  assign s_axi_rdata   = m_axi_rdata;
  assign s_axi_rresp   = m_axi_rresp;
  assign s_axi_rvalid  = init_done & m_axi_rvalid;
  assign m_axi_rready  = init_done ? s_axi_rready : 1'b1;

endmodule
