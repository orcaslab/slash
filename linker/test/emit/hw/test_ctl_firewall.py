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

import pytest

from slashkit.emit.hw.user_region.addr_ctx import (
    CTL_FIREWALL_BASE,
    CTL_FIREWALL_RANGE,
    build_ctl_firewall_context,
)


def _window(offset, rng=0x10000):
    return {"inst": "k", "busif": "s_axi_control", "segment": "Reg",
            "offset": offset, "range": rng, "addr_space": "S_AXILITE_INI"}


def test_firewall_window_is_in_last_slot_of_user_bar():
    # The user BAR maps the 128 MiB S_AXILITE_INI aperture at 0x202_0000_0000, and
    # kernel windows are allocated upward from its base in 64 KiB slots.
    bar_end = 0x0202_0000_0000 + 128 * 1024 * 1024
    assert CTL_FIREWALL_BASE == bar_end - 0x10000
    assert CTL_FIREWALL_BASE + CTL_FIREWALL_RANGE <= bar_end


def test_context_for_kernels_below_firewall():
    ctx = build_ctl_firewall_context(
        [_window(0x0202_0000_0000), _window(0x0202_0001_0000)])
    assert ctx["ctl_firewall"]["base"] == CTL_FIREWALL_BASE
    assert ctx["ctl_firewall"]["timeout_cycles"] > 0


def test_kernel_overlapping_firewall_is_rejected():
    with pytest.raises(ValueError, match="overlaps the control-path firewall"):
        build_ctl_firewall_context([_window(CTL_FIREWALL_BASE - 0x8000)])
