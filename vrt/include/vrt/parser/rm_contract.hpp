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

#ifndef VRT_RM_CONTRACT_HPP
#define VRT_RM_CONTRACT_HPP

#include <cstdint>
#include <string>

#include <vrtd/wire.h>

namespace vrt {

/**
 * @brief The RM drain contract a design declares in its system map.
 *
 * Each kernel's <Drain offset=".." id=".." version=".."/> (the linker's
 * drain=<instance>:<offset>:<id>) becomes a drain block at the kernel's base
 * address plus the offset, and the control-path firewall's <BaseAddress> its
 * firewall address; all are reached through @p bar. vrtd keeps the contract
 * while the design is loaded and drains the design through it before it
 * writes another one over it (docs/howto/rm-drain-contract.rst).
 *
 * @param systemMapPath Path to system_map.xml.
 * @param bar           BAR the design's kernels are reached through.
 * @return The contract; all-zero if the design declares none.
 * @throws std::runtime_error if the file cannot be parsed, an entry is malformed,
 *         the version is unsupported or there are more than VRTD_RM_DRAIN_MAX blocks.
 */
vrtd_rm_contract readRmContract(const std::string& systemMapPath, uint8_t bar);

}  // namespace vrt

#endif  // VRT_RM_CONTRACT_HPP
