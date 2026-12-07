..
   comment:: SPDX-License-Identifier: MIT
   comment:: Copyright (C) 2026 Advanced Micro Devices, Inc

#####################################################
Build and Use the High-Bandwidth HBM Compute Shell
#####################################################

The compute shell in this tree (internally *asl12*) gets more HBM bandwidth
out of the V80 than the earlier per-SLR shell (*asl9*) in two ways:

* **Per-SLR ports spread over the VNoC.** HBM traffic from NMU512 units
  reaches the HBM NoC through 8 VNoC channel tops (4 columns x 2
  channels). asl9 put the SLR0 and SLR1 ports (``MEM_SLR0`` / ``MEM_SLR1``)
  into columns 0 and 1 only, next to four of the eight ``MEM`` units, so
  those links saturated. Port *k* of each SLR now sits in VNoC column *k*,
  and higher bookings make the NoC compiler use both channels of every
  column.
* **Direct HBM ports at 250 MHz.** The 64 ``HBM_AXI_<k>`` ports run on the
  shell's static clock (``static_region_clk``). It was 360 MHz, and the
  NMU <-> fabric paths never closed timing there: the ``NOC_NMU_HBM2E``
  sites sit in a clock-region row with no fabric. It is now 250 MHz.

Building the shell
==================

The shell is built by ``slashkit install`` as usual (see
:doc:`build-from-source`). The bookings below are the defaults; each can be
overridden for exploration through an environment variable of the
``slashkit install`` run:

==========================  =======  ==================================================
Variable                    Default  Meaning
==========================  =======  ==================================================
``SLASH_ASL_BW``            2000     MB/s per direction booked by each per-SLR port
                                     (spread over its pseudo-channels)
``SLASH_ASL_MEM_BW``        2000     MB/s per direction booked by each ``MEM`` vNoC
                                     unit (NMU and the static per-PC shares)
``SLASH_ASL_DIRECT_BW``     1000     MB/s per direction booked by each direct
                                     ``HBM_AXI_<k>`` port
``SLASH_ASL_PER_SLR``       4        per-SLR ports kept in each of SLR0 and SLR1
``SLASH_ANY_SLR_HBM``       (1)      ``0`` builds the classic compute shell without
                                     per-SLR ports
==========================  =======  ==================================================

Bookings decide routes; they are Best Effort floors, not caps. 2000 / 2000 /
1000 is the highest set whose NoC solution is complete (OPTIMAL, no unmet
paths) in implementation. Solves at 3000-5000 MB/s relax, and 2500 solves but
routes worse.

.. code-block:: bash

   cd linker
   python3 -m slashkit install --shell-type compute \
       --build-dir install.prj.compute --out-dir slashkit/resources

Flash the resulting FPT PDI (``static_shell_compute/amd_v80_gen5x8_25.1.pdi``)
into **both** OSPI partitions, compute first, then cold- or warm-reboot the
host:

.. code-block:: bash

   sudo v80-smi write-static-shell --flash -d <BDF> --shell-type compute --pdi <pdi>
   sudo v80-smi write-static-shell --flash -d <BDF> --shell-type service --pdi <pdi>

Keep a copy of the PDI that is on the card before you flash. Rolling back is
the same two commands with that PDI.

Relinking
=========

Images linked against another shell do not load on this one: relink every
design with the slashkit that installed the flashed shell. The linker reads
the per-SLR and ``MEM`` bookings from the installed shell, so link
configurations do not change.

Lower-latency roots for single-master HBM ports
===============================================

A 1:1 root SmartConnect only crosses from the kernel clock to the static
clock, but it keeps its whole entry, switch and exit pipeline: about 65 ns of
every round trip at 200 MHz. Versal has no ``axi_clock_converter``. With
``hbm_port_root=cdc``, every HBM channel that has a single master is rooted
instead by ``hbm_port_cdc``, a small clock crossing (asynchronous FIFOs and
in-order ID FIFOs, about 580 LUTs, about 25 ns):

.. code-block:: ini

   [user_region]
   hbm_port_root=cdc

Measured on a V80 at 200 MHz, round trip in ns (one outstanding transaction):

========================  ==================  ================
HBM port in               64 B read           64 B write
========================  ==================  ================
SLR2                      201 -> 162          150 -> 105
SLR1                      213 -> 172          160 -> 115
SLR0                      239 -> 191          180 -> 135
========================  ==================  ================

With 44 ports at 8 outstanding transactions, 64 B reads went from 51.4 to
64.2 GB/s and 64 B writes from 71.3 to 99.8 GB/s; 1 KB transfers stay at the
ports' line rate. Single-master SLR2 ports then answer faster than the
``MEM`` vNoC (162 ns against 178 ns).

The crossing also closes timing with a 250 MHz kernel clock (52 ports,
256-bit masters). There, 64 B reads take 155 / 164 / 181 ns (SLR2 / SLR1 /
SLR0), 64 B writes 100 ns on SLR2, and each port's line rate rises from 6.4 to
8.0 GB/s (44 ports: 351.9 GB/s of 1 KB reads).

* The default is ``smartconnect``. It is for the compute shell only.
* The master must be 256 bits wide (the port's width): the crossing does not
  convert width, so the linker refuses other widths.
* Channels with several masters keep their SmartConnect root, which
  arbitrates. ``:DIRECT`` bindings are unchanged.
* The crossing closed timing at 200 and 250 MHz on 52 ports, with no
  register slices in front of the ports.

The IP, its packaging script and its timing constraints are in
``linker/slashkit/resources/base/common/iprepo/hbm_port_cdc``.

Reloading designs that use direct HBM ports
===========================================

A direct HBM port whose transactions are cut by a design reload can stay
wedged until the static shell is reset. Stop and drain every HBM master
before a new design is written, for example through the
:doc:`rm-drain-contract`.
