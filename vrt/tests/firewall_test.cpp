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

#include <gtest/gtest.h>
#include <vrt/firewall.hpp>

// Status words observed in simulation of the firewall block (ctl_firewall.tcl).
TEST(FirewallTest, DescribeReadTimeout) {
    EXPECT_EQ(vrt::Firewall::describe(0x00000004), "read: kernel did not return data");
}

TEST(FirewallTest, DescribeWriteTimeoutAndLateRead) {
    EXPECT_EQ(vrt::Firewall::describe(0x00080010),
              "read: data arrived with no request outstanding (late response); "
              "write: kernel did not return a response");
}

TEST(FirewallTest, BusyBitsAreNotFaults) {
    EXPECT_EQ(0x00010001u & vrt::Firewall::FAULT_MASK, 0u);
    EXPECT_EQ(vrt::Firewall::describe(0x00010001), "no fault");
}

TEST(FirewallTest, LateResponsesAreFaults) {
    EXPECT_EQ(vrt::Firewall::LATE_RESPONSE_MASK & ~vrt::Firewall::FAULT_MASK, 0u);
}

TEST(FirewallTest, ErrorReadValues) {
    EXPECT_TRUE(vrt::Firewall::isErrorReadValue(0xFFFFFFFF));
    EXPECT_TRUE(vrt::Firewall::isErrorReadValue(0xDEADFA11));
    EXPECT_FALSE(vrt::Firewall::isErrorReadValue(0));
}
