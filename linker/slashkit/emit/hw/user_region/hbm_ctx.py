# ##################################################################################################
#  The MIT License (MIT)
#  Copyright (c) 2025-2026 Advanced Micro Devices, Inc. All rights reserved.
#
#  Permission is hereby granted, free of charge, to any person obtaining a copy of this software
#  and associated documentation files (the "Software"), to deal in the Software without restriction,
#  including without limitation the rights to use, copy, modify, merge, publish, distribute,
#  sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
#  furnished to do so, subject to the following conditions:
#
#  The above copyright notice and this permission notice shall be included in all copies or
#  substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
# NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
# DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
# ##################################################################################################

from __future__ import annotations
from collections import defaultdict
from typing import Dict, List, Optional
from slashkit.core.kernel import KernelInstance
from slashkit.core.port import BusType
from slashkit.core.bd_ports import BlockDesignPorts


# HBM_AXI_<k> ports of the static shell: AXI4, 64-bit address, 256-bit data.
HBM_PORT_DATA_WIDTH = 256


def _to_int_or_none(v: Optional[object]) -> Optional[int]:
    if v is None:
        return None
    if isinstance(v, int):
        return v
    s = str(v).strip()
    if s == "":
        return None
    try:
        return int(s, 0)
    except ValueError:
        return None


def build_hbm_smartconnect_context(
    instances: Dict[str, KernelInstance],
    bd: BlockDesignPorts,
    *,
    max_si: int = 16,
    base_name: str = "hbm_sc",
    root: str = "smartconnect",
) -> dict:
    """
    Instantiate per-HBM-channel SmartConnect ONLY if that channel has ≥1 AXI4FULL writers.
    Otherwise leave the HBM port unused so the generic terminator can handle it.

    root="cdc": a channel with a single master is rooted by an hbm_port_cdc clock
    crossing (hbm_cdc_<k>) instead of a 1:1 SmartConnect; that master must be 256
    bits wide (the crossing does not convert width). Channels with several masters
    keep their SmartConnect root.
    """
    if root not in ("smartconnect", "cdc"):
        raise ValueError(f"unknown HBM root '{root}': use smartconnect or cdc")

    # Gather AXI4FULL kernel pins targeting HBM<i>
    by_hbm: Dict[int, List[str]] = defaultdict(list)
    direct: Dict[int, bool] = {}
    widths: Dict[str, Optional[int]] = {}

    for inst in instances.values():
        mem_sp = inst.params.get("mem_sp", {})
        for k_port, tgt in mem_sp.items():
            # Only care about AXI4FULL ports
            try:
                if inst.kernel.port(k_port).ptype != BusType.AXI4FULL:
                    continue
            except KeyError:
                continue

            dom = str(tgt.get("domain", "")).upper()
            if dom != "HBM":
                continue

            idx = _to_int_or_none(tgt.get("index"))
            if idx is None:
                # HBM requires an index; skip malformed entries
                continue

            by_hbm[idx].append(f"{inst.name}/{k_port}")
            widths[f"{inst.name}/{k_port}"] = inst.kernel.port(k_port).width
            if tgt.get("direct"):
                direct[idx] = True

    hbm_reduce_nodes: List[dict] = []
    hbm_root_create: List[dict] = []
    hbm_root_in: List[dict] = []
    hbm_root_out: List[dict] = []

    for h_idx in sorted(by_hbm.keys()):
        sources = by_hbm[h_idx]
        if not sources:
            continue

        # Destination BD port name (HBM_AXI_XX)
        dst_bd = bd.mem("HBM", h_idx)
        dst_port = dst_bd.rtl_name or dst_bd.name

        # sp=...:HBM<k>:DIRECT: the kernel master already presents the port's
        # width and clock (a clk= binding to the static region clock): wired
        # straight to HBM_AXI_<k>, no SmartConnect. One master a channel.
        if direct.get(h_idx):
            if len(sources) != 1:
                raise ValueError(
                    f"HBM{h_idx}: a DIRECT binding takes one master; {len(sources)} map there: {sources}")
            hbm_root_out.append({"src_pin": sources[0], "dst_port": dst_port})
            continue

        cdc = root == "cdc" and len(sources) == 1
        if cdc:
            mismatched = [s for s in sources if widths.get(
                s) not in (None, HBM_PORT_DATA_WIDTH)]
            if mismatched:
                raise ValueError(
                    f"HBM{h_idx}: hbm_port_root=cdc needs a {HBM_PORT_DATA_WIDTH}-bit master (the HBM "
                    f"port's width; the clock crossing does not convert width): "
                    + ", ".join(f"{s} is {widths[s]}" for s in mismatched))

        clk0 = "user_clk"
        clk1 = "[get_bd_ports static_region_clk]"
        rst = "ilreduced_logic_0/Res"

        if cdc:
            # Single master -> hbm_port_cdc (kernel clock -> static clock) -> HBM port
            cdc_name = f"hbm_cdc_{h_idx:02d}"
            hbm_root_create.append(
                {"name": cdc_name, "idx": h_idx, "kind": "cdc", "src": sources[0],
                 "clk0": clk0, "clk1": clk1, "rst": rst})
            hbm_root_in.append(
                {"src_pin": sources[0], "dst_pin": f"{cdc_name}/s_axi"})
            hbm_root_out.append(
                {"src_pin": f"{cdc_name}/m_axi", "dst_port": dst_port})
            continue

        # Root SC config: 2 clocks (aclk, aclk1), 1 SI, 1 MI
        root_name = f"{base_name}_{h_idx:02d}"

        hbm_root_create.append(
            {
                "name": root_name,
                "idx": h_idx,
                "kind": "smartconnect",
                "clk0": clk0,
                "clk1": clk1,
                "rst": rst,
            }
        )

        if len(sources) == 1:
            # Single writer → feed root directly
            hbm_root_in.append(
                {
                    "src_pin": sources[0],
                    "dst_pin": f"{root_name}/S00_AXI",
                }
            )
        else:
            # Reduction tree → last MI feeds root
            level = 0
            current = [{"src": s} for s in sources]
            while len(current) > 1:
                groups = [
                    current[i: i + max_si] for i in range(0, len(current), max_si)
                ]
                next_level = []
                for g_idx, group in enumerate(groups):
                    scn = f"{base_name}_{h_idx:02d}_L{level}_{g_idx}"
                    hbm_reduce_nodes.append(
                        {
                            "name": scn,
                            "num_si": len(group),
                            "si": [
                                {"slot": i, "src": g["src"]}
                                for i, g in enumerate(group)
                            ],
                            "clk": clk0,
                            "rst": rst,
                        }
                    )
                    next_level.append({"src": f"{scn}/M00_AXI"})
                current = next_level
                level += 1

            hbm_root_in.append(
                {
                    "src_pin": current[0]["src"],
                    "dst_pin": f"{root_name}/S00_AXI",
                }
            )

        # Root MI -> real HBM port
        hbm_root_out.append(
            {
                "src_pin": f"{root_name}/M00_AXI",
                "dst_port": dst_port,
            }
        )

    return {
        "hbm_reduce_nodes": hbm_reduce_nodes,
        "hbm_root_create": hbm_root_create,
        "hbm_root_in": hbm_root_in,
        "hbm_root_out": hbm_root_out,
    }
