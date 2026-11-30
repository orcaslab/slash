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

/**
 * @file firewall.cpp
 * @brief Host control-path firewall access.
 */

#include <vrt/firewall.hpp>

#include <vrt/utils/logger.hpp>

#include <chrono>
#include <map>
#include <sstream>
#include <thread>

namespace vrt {
namespace {

// MI-side check bits of the AXI Firewall status register (PG293). Read checks start
// at bit 1, write checks at bit 17.
struct FaultBit {
    uint32_t bit;
    const char* text;
};

constexpr FaultBit kFaultBits[] = {
    {1, "read: kernel did not accept the address"},
    {2, "read: kernel did not return data"},
    {3, "read: wrong number of data beats"},
    {4, "read: data arrived with no request outstanding (late response)"},
    {5, "read: RVALID dropped before handshake"},
    {6, "read: SLVERR from kernel"},
    {7, "read: DECERR from kernel"},
    {17, "write: kernel did not accept the address"},
    {18, "write: kernel did not accept the data"},
    {19, "write: kernel did not return a response"},
    {20, "write: unexpected response (late response)"},
    {21, "write: BVALID dropped before handshake"},
    {22, "write: SLVERR from kernel"},
    {23, "write: DECERR from kernel"},
};

// How long to let a released kernel's late responses arrive before re-checking.
constexpr auto kDrainDelay = std::chrono::microseconds(100);
constexpr int kMaxClearRounds = 4;

}  // namespace

Firewall::Firewall(const vrtd::Bar& bar, uint64_t baseAddr) : bar(bar), baseAddr(baseAddr) {}

namespace {
std::mutex registryMutex;
std::map<uint64_t, std::shared_ptr<Firewall>>& registry() {
    static std::map<uint64_t, std::shared_ptr<Firewall>> firewalls;
    return firewalls;
}
}  // namespace

void Firewall::attach(const vrtd::Bar& bar, uint64_t baseAddr) {
    std::lock_guard<std::mutex> lock(registryMutex);
    auto& slot = registry()[bar.getStartAddress()];
    if (!slot || slot->baseAddr != baseAddr) {
        slot = std::make_shared<Firewall>(bar, baseAddr);
    }
}

void Firewall::detach(const vrtd::Bar& bar) {
    std::lock_guard<std::mutex> lock(registryMutex);
    registry().erase(bar.getStartAddress());
}

std::shared_ptr<Firewall> Firewall::forBar(const vrtd::Bar& bar) {
    std::lock_guard<std::mutex> lock(registryMutex);
    auto it = registry().find(bar.getStartAddress());
    return it == registry().end() ? nullptr : it->second;
}

size_t Firewall::barOffset(uint32_t offset) {
    if (!barFile || barFile->isClosed()) {
        barFile = std::make_unique<vrtd::BarFile>(bar.openBarFile());
    }
    // Same model as kernel accesses: the BAR maps a window aligned to its size.
    const uint64_t len = barFile->getLen();
    if (len == 0) {
        throw std::runtime_error("BAR length is zero");
    }
    const uint64_t off = (baseAddr + offset) % len;
    if (off + sizeof(uint32_t) > len) {
        throw std::runtime_error("Firewall register outside the BAR");
    }
    return static_cast<size_t>(off);
}

uint32_t Firewall::readReg(uint32_t offset) {
    const size_t off = barOffset(offset);
    auto ptr = barFile->getPtr<uint32_t>(vrtd::BarFile::Direction::Read, off);
    return *ptr;
}

void Firewall::writeReg(uint32_t offset, uint32_t value) {
    const size_t off = barOffset(offset);
    auto ptr = barFile->getPtr<uint32_t>(vrtd::BarFile::Direction::Write, off);
    *ptr = value;
}

uint32_t Firewall::getStatus() {
    std::lock_guard<std::mutex> lock(mutex);
    return readReg(MI_FAULT_STATUS);
}

bool Firewall::isTripped() {
    const uint32_t status = getStatus();
    // All ones means the window itself did not answer: the user region is gone
    // (not programmed, or being reconfigured). Treat it as tripped.
    return status == ERROR_READ_VALUE || (status & FAULT_MASK) != 0;
}

void Firewall::check(const std::string& context) {
    const uint32_t status = getStatus();
    if (status == ERROR_READ_VALUE) {
        throw FirewallError(context + ": the control-path firewall does not answer; the user "
                            "region is not programmed or is being reconfigured",
                            status);
    }
    if ((status & FAULT_MASK) == 0) {
        return;
    }
    std::ostringstream msg;
    msg << context << ": control-path firewall tripped (status 0x" << std::hex << status
        << "): " << describe(status)
        << ". Kernel accesses are blocked; the kernel is hung or its clock is stopped. "
           "Reprogram the device to recover, or call Device::clearFirewall() once the "
           "kernel has been reset.";
    throw FirewallError(msg.str(), status);
}

void Firewall::clear() {
    std::lock_guard<std::mutex> lock(mutex);
    uint32_t status = 0;
    for (int round = 0; round < kMaxClearRounds; ++round) {
        writeReg(MI_UNBLOCK_CTL, 1);
        std::this_thread::sleep_for(kDrainDelay);
        status = readReg(MI_FAULT_STATUS);
        if ((status & FAULT_MASK) == 0) {
            utils::Logger::log(utils::LogLevel::INFO, __PRETTY_FUNCTION__,
                               "Control-path firewall cleared after {} round(s)", round + 1);
            return;
        }
        if ((status & FAULT_MASK & ~LATE_RESPONSE_MASK) != 0) {
            break;  // a new timeout, not a late response being drained
        }
    }
    std::ostringstream msg;
    msg << "Control-path firewall did not stay clear (status 0x" << std::hex << status
        << "): " << describe(status) << ". Reprogram the device.";
    throw FirewallError(msg.str(), status);
}

std::string Firewall::describe(uint32_t status) {
    std::string out;
    for (const FaultBit& f : kFaultBits) {
        if (status & (1u << f.bit)) {
            if (!out.empty()) out += "; ";
            out += f.text;
        }
    }
    return out.empty() ? "no fault" : out;
}

}  // namespace vrt
