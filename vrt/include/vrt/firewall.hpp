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

#ifndef VRT_FIREWALL_HPP
#define VRT_FIREWALL_HPP

#include <cstdint>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>

#include <vrtd/bar.hpp>
#include <vrtd/bar_file.hpp>

namespace vrt {

/**
 * @brief Thrown when a kernel access failed because the control-path firewall tripped.
 */
class FirewallError : public std::runtime_error {
    uint32_t status;

   public:
    FirewallError(const std::string& message, uint32_t status)
        : std::runtime_error(message), status(status) {}

    /**
     * @brief Raw MI-side fault status register at the time of the error.
     */
    uint32_t getStatus() const noexcept { return status; }
};

/**
 * @brief Host control-path firewall in front of the kernels' AXI-Lite ports.
 *
 * Images linked for the compute shell route every host register access through an
 * AXI Firewall (PG293). A kernel that does not answer within a few microseconds gets
 * an error response instead of leaving the host's PCIe read without a completion,
 * and the firewall then blocks kernel traffic in that direction (reads or writes)
 * until it is cleared. Its register window sits in the user BAR next to the kernels
 * but is reached without passing through any kernel, so it can always be read.
 */
class Firewall {
   public:
    static constexpr uint32_t MI_FAULT_STATUS = 0x000;  ///< Fault status (read)
    static constexpr uint32_t MI_UNBLOCK_CTL = 0x008;   ///< Write 1 to unblock
    static constexpr uint32_t IP_VERSION = 0x010;       ///< Firewall IP version

    /// Status bits that record a fault; bits 0 and 16 only report traffic in flight.
    static constexpr uint32_t FAULT_MASK = 0x01FE01FE;
    /// Faults raised by a response that arrives after its request already timed out.
    static constexpr uint32_t LATE_RESPONSE_MASK = 0x00100010;
    /// Data a host read returns when the firewall answered it with an error.
    static constexpr uint32_t ERROR_READ_VALUE = 0xFFFFFFFF;
    /// Data the firewall itself puts on a read it answers with SLVERR.
    static constexpr uint32_t FIREWALL_READ_VALUE = 0xDEADFA11;

    /**
     * @brief Constructor.
     * @param bar User BAR the kernels are mapped through.
     * @param baseAddr Absolute address of the firewall register window.
     */
    Firewall(const vrtd::Bar& bar, uint64_t baseAddr);

    /**
     * @brief Reads the raw MI-side fault status register.
     */
    uint32_t getStatus();

    /**
     * @brief Returns true if the firewall has tripped and is blocking kernel traffic.
     */
    bool isTripped();

    /**
     * @brief Throws FirewallError if the firewall has tripped.
     * @param context What the caller was doing, for the error message.
     */
    void check(const std::string& context);

    /**
     * @brief Unblocks the firewall.
     *
     * A kernel that answers after its request timed out re-trips the firewall with a
     * late-response fault once it is unblocked, so this unblocks until the status
     * stays clear. It only helps once the kernel has recovered or been reset; a
     * kernel that is still hung trips the firewall again on its next access.
     * Reprogramming the device is the reliable recovery.
     *
     * @throws FirewallError if the firewall does not stay clear.
     */
    void clear();

    /**
     * @brief Human-readable list of the faults recorded in @p status.
     */
    static std::string describe(uint32_t status);

    /**
     * @brief True if @p value is what a read the firewall rejected returns to the host.
     */
    static bool isErrorReadValue(uint32_t value) {
        return value == ERROR_READ_VALUE || value == FIREWALL_READ_VALUE;
    }

    /**
     * @brief Records that the image on @p bar has a firewall at @p baseAddr.
     *
     * Firewalls are kept in a registry keyed by the BAR's physical address instead of in
     * Device or Kernel, whose layouts are part of libvrt's ABI.
     */
    static void attach(const vrtd::Bar& bar, uint64_t baseAddr);

    /**
     * @brief Records that the image on @p bar has no firewall.
     */
    static void detach(const vrtd::Bar& bar);

    /**
     * @brief The firewall of the image on @p bar, or nullptr if it has none.
     */
    static std::shared_ptr<Firewall> forBar(const vrtd::Bar& bar);

   private:
    uint32_t readReg(uint32_t offset);
    void writeReg(uint32_t offset, uint32_t value);
    size_t barOffset(uint32_t offset);

    vrtd::Bar bar;
    uint64_t baseAddr;
    std::unique_ptr<vrtd::BarFile> barFile;
    std::mutex mutex;
};

}  // namespace vrt

#endif  // VRT_FIREWALL_HPP
