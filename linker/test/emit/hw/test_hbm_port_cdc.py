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
"""[user_region] hbm_port_root=cdc: an hbm_port_cdc clock crossing roots every HBM channel
that has a single master, in place of a 1:1 SmartConnect (compute shell)."""

import re
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

from slashkit.core.bd_ports import generate_bd_port_lines, load_bd_ports_from_lines
from slashkit.core.command_config import LinkerConfiguration, Platform
from slashkit.core.kernel import Kernel
from slashkit.core.port import BusType, Port
from slashkit.emit.hw.tcl_gen import generate_tcl
from slashkit.parser.config_parser import (
    apply_config_to_instances,
    parse_connectivity_file,
)

IPREPO = Path(__file__).resolve(
).parents[3] / "slashkit" / "resources" / "base" / "common" / "iprepo"
CDC_DIR = IPREPO / "hbm_port_cdc"


def _kernel(n, width=256):
    ports = {"ap_clk": Port("ap_clk", BusType.CLOCK), "hbm_clk": Port("hbm_clk", BusType.CLOCK),
             "ap_rst_n": Port("ap_rst_n", BusType.RESET),
             "m_axi_mem_0": Port("m_axi_mem_0", BusType.AXI4FULL, width=512)}
    for k in range(n):
        ports[f"m_axi_hbm_{k}"] = Port(
            f"m_axi_hbm_{k}", BusType.AXI4FULL, width=width)
    return Kernel(name="bw", component_xml_path=Path("component.xml"), ports=ports, vlnv="x:y:bw:1.0")


def _conf(tmp_path, body, kernel):
    cfg_file = tmp_path / "link.cfg"
    cfg_file.write_text(body)
    cfg = parse_connectivity_file(cfg_file)
    conf = LinkerConfiguration.__new__(LinkerConfiguration)
    conf._configuration = cfg
    conf._kernels = [kernel]
    conf._kernel_instances = apply_config_to_instances(cfg, [kernel])
    conf._bd_ports = load_bd_ports_from_lines(
        generate_bd_port_lines(num_ddr=12, num_virt=0))
    conf._build_dir = tmp_path
    conf._project_name = "cdc"
    conf._clock_hz = 200_000_000
    conf._platform = Platform("hw")
    return conf


def _cfg(sps, root=None, shell="compute", extra=(), user_region=()):
    lines = ["[connectivity]",
             f"shell={shell}", "nk=bw:1:bw_0", "sp=bw_0.m_axi_mem_0:MEM", *extra]
    lines += [f"sp=bw_0.m_axi_hbm_{k}:{t}" for k, t in enumerate(sps)]
    ur = ([f"hbm_port_root={root}"]
          if root is not None else []) + list(user_region)
    if ur:
        lines += ["[user_region]", *ur]
    return "\n".join(lines) + "\n"


def _render(tmp_path, body, kernel):
    generate_tcl(_conf(tmp_path, body, kernel))
    tcl = re.sub(r"\\\n\s*", " ", (tmp_path / "slash.tcl").read_text())
    return re.sub(r"[ \t]+", " ", tcl)


@pytest.mark.parametrize("v,want", [("cdc", "cdc"), ("CDC", "cdc"), ("smartconnect", "smartconnect")])
def test_parse(tmp_path, v, want):
    f = tmp_path / "c.cfg"
    f.write_text(_cfg([], root=v))
    assert parse_connectivity_file(f).user_region.hbm_port_root == want


def test_parse_default_and_bad_value(tmp_path):
    f = tmp_path / "c.cfg"
    f.write_text(_cfg([]))
    assert parse_connectivity_file(
        f).user_region.hbm_port_root == "smartconnect"
    f.write_text(_cfg([], root="fifo"))
    with pytest.raises(ValueError, match="hbm_port_root"):
        parse_connectivity_file(f)


def test_default_keeps_smartconnect_roots(tmp_path):
    t = _render(tmp_path, _cfg(["HBM16", "HBM18"]), _kernel(2))
    assert "hbm_port_cdc:1.0" not in t and "hbm_port_cdc.xdc" not in t
    assert len(re.findall(r"smartconnect:1.0 hbm_sc_(16|18) ", t)) == 2


def test_cdc_roots_every_single_master_channel(tmp_path):
    hbm = [16, 17, 18, 33]
    t = _render(tmp_path, _cfg(
        [f"HBM{h}" for h in hbm], root="cdc"), _kernel(len(hbm)))
    assert not re.search(r"smartconnect:1.0 hbm_sc_\d+ ", t)
    assert len(re.findall(
        r"create_bd_cell -type ip -vlnv user.org:user:hbm_port_cdc:1.0 hbm_cdc_\d+", t)) == len(hbm)
    for k, h in enumerate(hbm):
        c = f"hbm_cdc_{h}"
        assert f"set _idw [get_property CONFIG.ID_WIDTH [get_bd_intf_pins bw_0/m_axi_hbm_{k}]]" in t
        assert f"connect_bd_net [get_bd_pins {c}/s_aclk] [get_bd_pins user_clk]" in t
        assert f"connect_bd_net [get_bd_pins {c}/m_aclk] [get_bd_ports static_region_clk]" in t
        assert f"connect_bd_net [get_bd_pins {c}/aresetn] [get_bd_pins ilreduced_logic_0/Res]" in t
        assert f"connect_bd_intf_net [get_bd_intf_pins bw_0/m_axi_hbm_{k}] [get_bd_intf_pins {c}/s_axi]" in t
        assert f"connect_bd_intf_net [get_bd_intf_pins {c}/m_axi] [get_bd_intf_ports HBM_AXI_{h}]" in t
    xdc = tmp_path / "iprepo" / "slash_base" / "hbm_port_cdc" / "hbm_port_cdc.xdc"
    assert t.count(f"import_files -fileset constrs_1 -norecurse {xdc}") == 1


def test_several_masters_keep_their_smartconnect(tmp_path):
    t = _render(tmp_path, _cfg(
        ["HBM16", "HBM16", "HBM18"], root="cdc"), _kernel(3))
    assert "smartconnect:1.0 hbm_sc_16 " in t
    assert "hbm_sc_16/M00_AXI] [get_bd_intf_ports HBM_AXI_16]" in t
    assert re.findall(r"hbm_port_cdc:1.0 (\S+)", t) == ["hbm_cdc_18"]


def test_direct_bindings_and_no_root_get_no_crossing(tmp_path):
    t = _render(tmp_path, _cfg(["HBM0:DIRECT"], root="cdc", extra=[
                "clk=bw_0.hbm_clk:STATIC"]), _kernel(1))
    assert "connect_bd_intf_net [get_bd_intf_pins bw_0/m_axi_hbm_0] [get_bd_intf_ports HBM_AXI_00]" in t
    assert "hbm_port_cdc:1.0" not in t and "hbm_port_cdc.xdc" not in t


def test_wide_master_is_refused(tmp_path):
    with pytest.raises(ValueError, match=r"HBM16: hbm_port_root=cdc needs a 256-bit master.*is 512"):
        _render(tmp_path, _cfg(["HBM16"], root="cdc"), _kernel(1, width=512))


def test_service_shell_is_refused(tmp_path):
    with pytest.raises(ValueError, match="shell=compute only"):
        generate_tcl(_conf(tmp_path, _cfg(
            ["HBM16"], root="cdc", shell="service"), _kernel(1)))


def test_packaged_ip_matches_the_template_and_source():
    ns = {"spirit": "http://www.spiritconsortium.org/XMLSchema/SPIRIT/1685-2009"}
    root = ET.parse(CDC_DIR / "component.xml").getroot()
    vlnv = ":".join(root.find(f"spirit:{k}", ns).text for k in (
        "vendor", "library", "name", "version"))
    assert vlnv == "user.org:user:hbm_port_cdc:1.0"
    files = [e.text for e in root.iter(
        f"{{{ns['spirit']}}}name") if e.text and e.text.endswith(".v")]
    assert files and all(f == "src/hbm_port_cdc.v" for f in files)
    buses = {b.find("spirit:name", ns).text for b in root.iter(
        f"{{{ns['spirit']}}}busInterface")}
    assert {"s_axi", "m_axi", "s_aclk", "m_aclk", "aresetn"} <= buses
    params = {p.find("spirit:name", ns).text for p in root.find(
        "spirit:parameters", ns)}
    assert "ID_WIDTH" in params
    src = (CDC_DIR / "src" / "hbm_port_cdc.v").read_text()
    assert re.search(r"^module hbm_port_cdc #\(", src, re.MULTILINE)
    # The XDC finds the crossings the linker names hbm_cdc_<k>, and the registers it names exist.
    xdc = (CDC_DIR / "hbm_port_cdc.xdc").read_text()
    assert "*hbm_cdc_*" in xdc and "hbm_sc_" not in xdc
    for reg in ("wgray", "w2r", "rgray", "r2w", "mem", "u_srst", "u_mrst"):
        assert reg in src, reg


def test_exported_ip_repository_has_the_crossing(tmp_path):
    from slashkit.emit.render import export_package
    export_package("slashkit.resources.base.common.iprepo",
                   tmp_path / "slash_base")
    for f in ("component.xml", "hbm_port_cdc.xdc", "src/hbm_port_cdc.v", "xgui/hbm_port_cdc_v1_0.tcl"):
        assert (tmp_path / "slash_base" / "hbm_port_cdc" / f).is_file(), f
