..
   comment:: SPDX-License-Identifier: MIT
   comment:: Copyright (C) 2026 Advanced Micro Devices, Inc

##########################################################
Let vrtd replace a design safely: the RM drain contract
##########################################################

A design write replaces the reconfigurable module (RM) in the user region. If the old RM
still has AXI transactions outstanding on the NoC, or its control port no longer answers,
the reconfiguration can leave a host access without a PCIe completion, and on hosts with
firmware-first error handling that resets the host. vrtd therefore refuses to write a design
over a loaded RM unless it can show that the RM is drained, or the user forces the write.

An RM shows it through a **drain-then-reset block** in one of its kernels' AXI-Lite windows.
This page defines the block (contract version 1) and how a design declares it.

The block
=========

32 bytes of 32-bit registers at a 16-byte-aligned offset of the kernel's AXI-Lite window.
Both 16-byte halves must decode on all four words: the V80's host path can reach a 16-byte
block as a whole, and a block with one undecoded word fails on every word.

+--------+---------+-----------------------------------------------------------------------+
| Offset | Name    | Meaning                                                               |
+========+=========+=======================================================================+
| 0x00   | ID      | Read only. The non-zero value the design declares (``drain=...:id``). |
+--------+---------+-----------------------------------------------------------------------+
| 0x04   | CTRL    | Write 1 to bit 0: start a drain-then-reset sequence. Other bits are   |
|        |         | the kernel's own; vrtd writes ``0x1`` only.                           |
+--------+---------+-----------------------------------------------------------------------+
| 0x08   | STATUS  | Read only.                                                            |
|        |         |                                                                       |
|        |         | - [0] BUSY: a sequence runs.                                          |
|        |         | - [1] DONE: the last sequence drained every master, reset the kernel  |
|        |         |   and reopened it.                                                    |
|        |         | - [2] REFUSED: a master did not drain; nothing was reset.             |
|        |         | - [3] UNSETTLED: reset, but the kernel did not go quiet; its masters  |
|        |         |   stay isolated.                                                      |
|        |         | - [5] DRAINED: now, no AXI master of the kernel has a transaction in  |
|        |         |   flight.                                                             |
|        |         | - [7] ISOLATED: the masters are gated; the gate answers for the       |
|        |         |   interconnect.                                                       |
|        |         | - [31:16] the number of sequences ended (DONE, REFUSED or UNSETTLED); |
|        |         |   it wraps.                                                           |
|        |         |                                                                       |
|        |         | Bits 4, 6 and 8-15 are the kernel's own.                              |
+--------+---------+-----------------------------------------------------------------------+
| 0x0C-  |         | The kernel's own. Reads must have no side effects.                    |
| 0x1C   |         |                                                                       |
+--------+---------+-----------------------------------------------------------------------+

The kernel guarantees:

1. **Every read of the block is free of side effects.** Only a write of CTRL acts.
2. **Every access to the block completes within microseconds, whatever the kernel's
   state:** while a sequence runs, after the shell's ``ap_rst_n``, and with its datapath
   or memory masters hung. The control endpoint must not wait on the datapath. (Images
   linked for the compute shell also put the control-path firewall in front of every
   kernel, which turns a dead endpoint into an error response instead of a host hang, but
   the block must not rely on it.)
3. **A sequence ends** (STATUS[0] falls and STATUS[31:16] advances) within 1 s.
4. **The sequence does not depend on** ``ap_rst_n``: the shell resets the user region on
   every clock change, and a drain and its isolation must outlive that.
5. After DONE the kernel should stay idle until the host starts it again. A kernel that
   still issues memory requests after its reset reads DRAINED low, and vrtd refuses the
   write.

The register map is the Foldsim kernel's RST block (``foldsim_regs.vh``, 0x1000-0x101F,
ID ``0x46525354``), which is version 1 of this contract.

Declaring it
============

In the link configuration, one line per kernel that has the block::

    [connectivity]
    nk=foldsim_afu:1:foldsim_afu_0
    drain=foldsim_afu_0:0x1000:0x46525354

The linker checks that the block is 16-byte aligned, fits the kernel's AXI-Lite window and
does not fall in BAR offsets 0x40-0xBF (the V80's MSI-X table answers those), and records it
in ``system_map.xml``::

    <Kernel>
      <Name>foldsim_afu_0</Name>
      <BaseAddress>0x20200000000</BaseAddress>
      <Range>0x10000</Range>
      <Drain offset="0x1000" id="0x46525354" version="1" />

libvrt sends the blocks of a design with its design write, and vrtd keeps them as long as
that design is loaded.

What vrtd does before it writes a design
========================================

vrtd tracks the RM of each device: *empty* (vrtd reset the card into its shell), *loaded*
(with or without a contract), or *unknown* (since vrtd started, after a failed write, or
after an image was loaded outside vrtd). Before any step of a write that touches the card:

- **Empty:** the write goes ahead.
- **Loaded with a contract:** vrtd reads the control-path firewall's status, if the design
  has one, then for each block: checks ID, waits for a running sequence to end, and, unless
  the masters are already isolated and drained, starts a sequence and waits for it. The
  write goes ahead if every block reports DONE or ISOLATED, and DRAINED. Otherwise it fails
  with ``VRTD_RET_RM_LIVE`` and the log says what the block reported.
- **Loaded without a contract, or unknown:** the write fails with ``VRTD_RET_RM_LIVE``.

Only then does vrtd park the user clock (which resets the user region) and write.

When the last client of a design disconnects, vrtd leaves the design and its clock as they
are: changing the clock would reset a design that may still have transactions in flight.

Forcing a write
===============

The user can force a write over a live or unknown RM with ``VRT_REPLACE_LIVE_RM=1`` in the
environment of the program that writes it (``vrt::Device``, ``v80-smi program``), or the
``VRTD_DESIGN_WRITE_REPLACE_LIVE`` flag through libvrtd. vrtd still runs the contract's
sequence when there is one and logs what it found. Force a write only when you know the RM
is idle: the card was just power-cycled, or the kernel's own reset was confirmed.
