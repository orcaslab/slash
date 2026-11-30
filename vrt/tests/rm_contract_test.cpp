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

#include <gtest/gtest.h>

#include <filesystem>
#include <fstream>
#include <string>

#include <vrt/parser/rm_contract.hpp>

namespace {

std::string writeMap(const std::string& name, const std::string& body) {
    // Next to the test binary (ctest runs it in the build tree).
    const auto dir = std::filesystem::current_path() / "rm-contract-test-files";
    std::filesystem::create_directories(dir);
    const auto path = (dir / name).string();
    std::ofstream(path) << body;
    return path;
}

const char* kHead = R"(<?xml version='1.0' encoding='utf-8'?>
<SystemMap>
  <Platform>Hardware</Platform>
  <ShellType>compute</ShellType>
  <ClockFrequency>100000000</ClockFrequency>
)";

TEST(RmContract, FoldsimImage) {
    const auto path = writeMap("foldsim.xml", std::string(kHead) + R"(
  <Firewall>
    <BaseAddress>0x20207ff0000</BaseAddress>
    <Range>0x1000</Range>
  </Firewall>
  <Kernel>
    <Name>foldsim_afu_0</Name>
    <BaseAddress>0x20200000000</BaseAddress>
    <Range>0x10000</Range>
    <Drain offset="0x1000" id="0x46525354" version="1" />
    <connection port="m_axi_mem_0" target="MEM_SLR0_0" />
  </Kernel>
</SystemMap>
)");
    const vrtd_rm_contract rm = vrt::readRmContract(path, 0);
    EXPECT_EQ(rm.firewall_addr, 0x20207ff0000ull);
    EXPECT_EQ(rm.firewall_bar, 0);
    ASSERT_EQ(rm.num_drain, 1);
    EXPECT_EQ(rm.drain[0].addr, 0x20200001000ull);
    EXPECT_EQ(rm.drain[0].id, 0x46525354u);
    EXPECT_EQ(rm.drain[0].version, VRTD_RM_DRAIN_VERSION);
}

TEST(RmContract, AnImageWithoutOneDeclaresNothing) {
    const auto path = writeMap("old.xml", std::string(kHead) + R"(
  <Kernel>
    <Name>k_0</Name>
    <BaseAddress>0x20200000000</BaseAddress>
    <Range>0x10000</Range>
  </Kernel>
</SystemMap>
)");
    const vrtd_rm_contract rm = vrt::readRmContract(path, 0);
    EXPECT_EQ(rm.firewall_addr, 0u);
    EXPECT_EQ(rm.num_drain, 0);
}

TEST(RmContract, OnlyTheKernelsThatDeclareABlock) {
    const auto path = writeMap("two.xml", std::string(kHead) + R"(
  <Kernel>
    <Name>a_0</Name>
    <BaseAddress>0x20200000000</BaseAddress>
    <Range>0x10000</Range>
  </Kernel>
  <Kernel>
    <Name>b_0</Name>
    <BaseAddress>0x20200010000</BaseAddress>
    <Range>0x10000</Range>
    <Drain offset="0x40" id="0x1" version="1" />
  </Kernel>
</SystemMap>
)");
    const vrtd_rm_contract rm = vrt::readRmContract(path, 2);
    ASSERT_EQ(rm.num_drain, 1);
    EXPECT_EQ(rm.drain[0].addr, 0x20200010040ull);
    EXPECT_EQ(rm.drain[0].bar, 2);
}

TEST(RmContract, MalformedEntriesAreErrors) {
    const auto badOffset = writeMap("bad1.xml", std::string(kHead) + R"(
  <Kernel><Name>k</Name><BaseAddress>0x20200000000</BaseAddress>
    <Drain offset="0x1000z" id="0x1" version="1" /></Kernel>
</SystemMap>
)");
    EXPECT_THROW(vrt::readRmContract(badOffset, 0), std::runtime_error);
    const auto noId = writeMap("bad2.xml", std::string(kHead) + R"(
  <Kernel><Name>k</Name><BaseAddress>0x20200000000</BaseAddress>
    <Drain offset="0x1000" version="1" /></Kernel>
</SystemMap>
)");
    EXPECT_THROW(vrt::readRmContract(noId, 0), std::runtime_error);
    const auto v2 = writeMap("bad3.xml", std::string(kHead) + R"(
  <Kernel><Name>k</Name><BaseAddress>0x20200000000</BaseAddress>
    <Drain offset="0x1000" id="0x1" version="2" /></Kernel>
</SystemMap>
)");
    EXPECT_THROW(vrt::readRmContract(v2, 0), std::runtime_error);
    EXPECT_THROW(vrt::readRmContract("/nonexistent/system_map.xml", 0), std::runtime_error);
}

}  // namespace
