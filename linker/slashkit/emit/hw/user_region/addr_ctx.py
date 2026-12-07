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
from typing import Dict, List
from slashkit.core.kernel import KernelInstance
from slashkit.core.port import BusType


def _align_up(x: int, a: int) -> int:
    return (x + (a - 1)) & ~(a - 1)


def _register_block_for_axilite(inst: KernelInstance, busif: str):
    """
    Find the 'register' usage addressBlock for an AXI-Lite bus interface.
    Heuristics:
      - memoryMap.name equals busif; use its first 'register' addressBlock
      - otherwise, first 'register' block in any map
    """
    k = inst.kernel
    mmaps = getattr(k, "memory_maps", []) or []

    for mm in mmaps:
        if mm.name and mm.name.lower() == busif.lower():
            for ab in mm.address_blocks:
                if (ab.usage or "").lower() == "register":
                    return ab
    for mm in mmaps:
        for ab in mm.address_blocks:
            if (ab.usage or "").lower() == "register":
                return ab

    raise ValueError(
        f"No AXI-Lite register addressBlock found in component.xml for "
        f"kernel '{k.name}' bus interface '{busif}'"
    )


def build_axilite_address_context(
    instances: Dict[str, KernelInstance],
    *,
    addr_space: str = "S_AXILITE_INI",
    base_offset: int = 0x0202_0000_0000,  # your example
    min_align: int = 0x0000_0100,  # 256Bx alignment
) -> dict:
    """
    Returns:
      {
        "axilite_addr": [
           { "inst": "...", "busif": "S_AXI_CONTROL", "segment": "<addressBlock.name>",
             "offset": 0x..., "range": 0x..., "addr_space": "S_AXILITE_INI" },
           ...
        ]
      }
    """
    # Build a stable list (sorted for determinism)
    items: List[dict] = []
    next_off = base_offset

    for iname in sorted(instances.keys()):
        inst = instances[iname]
        # For each AXI-Lite interface on this kernel
        for p in inst.kernel.ports_of_type(BusType.AXILITE):
            # Derive both segment name and range from the register addressBlock in component.xml.
            ab = _register_block_for_axilite(inst, p.name)
            rg = int(ab.range)
            if rg <= 0:
                raise ValueError(
                    f"AXI-Lite register addressBlock '{ab.name}' for kernel '{inst.kernel.name}' "
                    f"bus interface '{p.name}' has invalid range {rg}"
                )
            # Hardware address windows should be aligned to their size (and at least min_align)
            align = max(min_align, rg)
            next_off = _align_up(next_off, align)

            items.append(
                {
                    "inst": iname,
                    "busif": p.name,
                    "segment": ab.name,
                    "offset": next_off,
                    "range": rg,
                    "addr_space": addr_space,
                }
            )
            next_off += _align_up(rg, align)

    return {"axilite_addr": items}


# Register window of the host control-path firewall (ctl_firewall.tcl), in the
# last 64 KiB slot of the 128 MiB S_AXILITE_INI aperture, i.e. the top of the
# user BAR.
CTL_FIREWALL_BASE = 0x0202_07FF_0000
CTL_FIREWALL_RANGE = 0x0000_1000
# Wait limit in static_region_clk cycles: 7.2 us at its 250 MHz (5 us at the 360 MHz
# of shells before asl12), far below any PCIe completion timeout (the shortest
# range starts at 50 us).
CTL_FIREWALL_TIMEOUT_CYCLES = 1800


def build_ctl_firewall_context(axilite_addr: List[dict]) -> dict:
    """
    Context for the control-path firewall. Kernel register windows must stay
    below the firewall's window, which the host reaches without passing through
    any kernel.
    """
    for item in axilite_addr:
        if item["offset"] + item["range"] > CTL_FIREWALL_BASE:
            raise ValueError(
                f"AXI-Lite window of '{item['inst']}' ({item['offset']:#x}, {item['range']:#x} bytes) "
                f"overlaps the control-path firewall at {CTL_FIREWALL_BASE:#x}"
            )
    return {
        "ctl_firewall": {
            "base": CTL_FIREWALL_BASE,
            "range": CTL_FIREWALL_RANGE,
            "timeout_cycles": CTL_FIREWALL_TIMEOUT_CYCLES,
        }
    }
