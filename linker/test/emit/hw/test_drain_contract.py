# ##################################################################################################
#  The MIT License (MIT)
#  Copyright (c) 2026 Advanced Micro Devices, Inc. All rights reserved.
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

"""The SLASH RM drain contract in the linker: drain=<inst>:<offset>:<id> to system_map.xml."""

import textwrap
from pathlib import Path

import pytest

from slashkit.core.kernel import Kernel
from slashkit.core.port import BusType, Port
from slashkit.emit.metadata.system_map_ctx import build_drain_entry, build_system_map_context
from slashkit.parser.config_parser import (
    _parse_drain_value,
    apply_config_to_instances,
    parse_connectivity_file,
)

BASE = 0x0202_0000_0000


def _kernel(name="foldsim_afu"):
    ports = {
        "s_axi_control": Port(name="s_axi_control", ptype=BusType.AXILITE, width=32),
        "m_axi_mem_0": Port(name="m_axi_mem_0", ptype=BusType.AXI4FULL, width=512),
    }
    return Kernel(name=name, component_xml_path=Path(), ports=ports)


def _cfg(tmp_path, body):
    p = tmp_path / "link.cfg"
    p.write_text(textwrap.dedent(body))
    return parse_connectivity_file(p)


def test_parse_drain_value():
    d = _parse_drain_value("foldsim_afu_0:0x1000:0x46525354")
    assert (d.inst, d.offset, d.ident) == ("foldsim_afu_0", 0x1000, 0x46525354)


@pytest.mark.parametrize("val, msg", [
    ("foldsim_afu_0:0x1000", "Expected"),
    ("foldsim_afu_0:0x1004:0x1", "16-byte aligned"),
    ("foldsim_afu_0:0x1000:0", "non-zero"),
    ("foldsim_afu_0:0x1000:0x100000000", "non-zero 32-bit"),
    ("foldsim_afu_0:x:0x1", "integers"),
])
def test_parse_drain_value_rejects(val, msg):
    with pytest.raises(ValueError, match=msg):
        _parse_drain_value(val)


def test_drain_reaches_instance_params(tmp_path):
    cfg = _cfg(tmp_path, """
        [connectivity]
        nk=foldsim_afu:1:foldsim_afu_0
        drain=foldsim_afu_0:0x1000:0x46525354
    """)
    (inst,) = apply_config_to_instances(cfg, [_kernel()])
    assert inst.params["drain"] == {"offset": 0x1000, "ident": 0x46525354}


def test_drain_unknown_instance(tmp_path):
    cfg = _cfg(tmp_path, """
        [connectivity]
        nk=foldsim_afu:1:foldsim_afu_0
        drain=nope_0:0x1000:0x46525354
    """)
    with pytest.raises(KeyError, match="unknown instance"):
        apply_config_to_instances(cfg, [_kernel()])


def test_drain_given_twice(tmp_path):
    cfg = _cfg(tmp_path, """
        [connectivity]
        nk=foldsim_afu:1:foldsim_afu_0
        drain=foldsim_afu_0:0x1000:0x46525354
        drain=foldsim_afu_0:0x2000:0x46525354
    """)
    with pytest.raises(ValueError, match="twice"):
        apply_config_to_instances(cfg, [_kernel()])


def test_drain_entry():
    e = build_drain_entry("k", BASE, 0x10000, {
                          "offset": 0x1000, "ident": 0x46525354})
    assert e == {"offset": "0x1000", "id": "0x46525354", "version": 1}


def test_drain_entry_must_fit_window():
    with pytest.raises(ValueError, match="does not fit"):
        build_drain_entry("k", BASE, 0x1000, {"offset": 0x1000, "ident": 1})


@pytest.mark.parametrize("offset", [0x40, 0x30, 0xB0])
def test_drain_entry_refuses_msix_shadow(offset):
    # A block anywhere in 0x40-0xBF of the user BAR is answered by the CPM's MSI-X table.
    with pytest.raises(ValueError, match="MSI-X"):
        build_drain_entry("k", BASE, 0x10000, {"offset": offset, "ident": 1})


def test_drain_entry_msix_shadow_only_at_bar_start():
    # The same offsets in a kernel further up the BAR are ordinary registers.
    e = build_drain_entry("k", BASE + 0x10000, 0x10000,
                          {"offset": 0x40, "ident": 1})
    assert e["offset"] == "0x40"


def test_system_map_context_and_template(tmp_path):
    from slashkit.emit.render import render_template

    cfg = _cfg(tmp_path, """
        [connectivity]
        nk=foldsim_afu:2:a_0 b_0
        drain=a_0:0x1000:0x46525354
    """)
    instances = {i.name: i for i in apply_config_to_instances(cfg, [
                                                              _kernel()])}
    axilite = [
        {"inst": "a_0", "busif": "s_axi_control",
            "segment": "Reg", "offset": BASE, "range": 0x10000},
        {"inst": "b_0", "busif": "s_axi_control", "segment": "Reg", "offset": BASE + 0x10000,
         "range": 0x10000},
    ]
    ctx = build_system_map_context(instances, axilite, clock_hz=100_000_000)
    by_name = {k["name"]: k for k in ctx["kernels"]}
    assert by_name["a_0"]["drain"]["offset"] == "0x1000"
    assert "drain" not in by_name["b_0"]

    out = tmp_path / "system_map.xml"
    render_template(template="system_map.xml", out_path=out, context=ctx)
    xml = out.read_text()
    assert '<Drain offset="0x1000" id="0x46525354" version="1" />' in xml
    assert xml.count("<Drain ") == 1
