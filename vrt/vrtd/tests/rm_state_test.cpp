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

/**
 * The RM record and the drain contract's rules (rm_state.c), against a model of
 * a kernel's drain-then-reset block. No card, no daemon.
 */

#include <gtest/gtest.h>

#include <cstdint>
#include <map>
#include <string>
#include <vector>

extern "C" {
#include "rm_state.h"
}

namespace {

constexpr uint64_t kA = 0x0202'0000'1000ull;
constexpr uint64_t kB = 0x0202'0001'1000ull;
constexpr uint64_t kFw = 0x0202'07FF'0000ull;
constexpr uint32_t kId = 0x46525354u;

/* A kernel's drain block: its sequence takes `seqPolls` STATUS reads to end. */
struct Block {
    uint32_t id = kId;
    uint32_t status = RM_DRAIN_STATUS_DRAINED;
    uint32_t outcome = RM_DRAIN_STATUS_DONE | RM_DRAIN_STATUS_DRAINED;
    int busyPolls = 0;   /* STATUS reads that still show a sequence running */
    int seqPolls = 0;    /* reads a started sequence stays BUSY */
    bool dead = false;   /* the control port answers nothing (reads all ones) */
    int starts = 0;
};

struct Model {
    std::map<uint64_t, Block> blocks;
    uint32_t firewall = 0;
    bool firewallDead = false;
    uint64_t slept = 0;
    std::vector<std::string> log;

    static int read32(void* ctx, uint8_t bar, uint64_t addr, uint32_t* v) {
        auto* m = static_cast<Model*>(ctx);
        if (bar != 0) {
            return -1;
        }
        if (addr == kFw) {
            *v = m->firewallDead ? RM_ERROR_READ_VALUE : m->firewall;
            return 0;
        }
        for (auto& [base, b] : m->blocks) {
            if (addr == base + RM_DRAIN_REG_ID) {
                *v = b.dead ? RM_ERROR_READ_VALUE : b.id;
                return 0;
            }
            if (addr == base + RM_DRAIN_REG_STATUS) {
                if (b.dead) {
                    *v = RM_ERROR_READ_VALUE;
                } else if (b.busyPolls > 0) {
                    b.busyPolls--;
                    *v = b.status | RM_DRAIN_STATUS_BUSY;
                } else {
                    *v = b.status;
                }
                return 0;
            }
        }
        return -1;
    }

    static int write32(void* ctx, uint8_t, uint64_t addr, uint32_t v) {
        auto* m = static_cast<Model*>(ctx);
        for (auto& [base, b] : m->blocks) {
            if (addr == base + RM_DRAIN_REG_CTRL && v == RM_DRAIN_CTRL_START) {
                b.starts++;
                m->log.push_back("start");
                const uint32_t count = RM_DRAIN_STATUS_COUNT(b.status) + 1;
                b.status = b.outcome | (count << 16);
                b.busyPolls = b.seqPolls;
                return 0;
            }
        }
        return -1;
    }

    static void sleepUs(void* ctx, uint32_t us) { static_cast<Model*>(ctx)->slept += us; }

    struct rm_io io() {
        return rm_io{this, read32, write32, sleepUs};
    }
};

struct vrtd_rm_contract contract(std::vector<uint64_t> addrs, bool firewall = true) {
    struct vrtd_rm_contract c {};
    c.firewall_addr = firewall ? kFw : 0;
    c.num_drain = static_cast<uint8_t>(addrs.size());
    for (size_t i = 0; i < addrs.size(); i++) {
        c.drain[i].addr = addrs[i];
        c.drain[i].id = kId;
        c.drain[i].version = VRTD_RM_DRAIN_VERSION;
    }
    return c;
}

struct rm_state loaded(const struct vrtd_rm_contract& c) {
    struct rm_state rs = rm_state_init();
    rm_state_write_begin(&rs, &c, false);
    rm_state_write_completed(&rs, false);
    return rs;
}

bool check(const struct rm_state& rs, Model& m, std::string* why = nullptr,
           uint32_t timeoutMs = RM_DRAIN_TIMEOUT_MS) {
    char buf[640];
    struct rm_io io = m.io();
    bool ok = rm_drain_check(&rs, &io, timeoutMs, buf, sizeof(buf));
    if (why != nullptr) {
        *why = buf;
    }
    return ok;
}

/* ---- The record -------------------------------------------------------------------- */

TEST(RmState, StartsUnknownAndAResetEmptiesIt) {
    struct rm_state rs = rm_state_init();
    EXPECT_EQ(rs.kind, RM_STATE_UNKNOWN);
    rm_state_card_reset(&rs);
    EXPECT_EQ(rs.kind, RM_STATE_EMPTY);
}

TEST(RmState, AWriteIsUnknownUntilItsLastPdiCompletes) {
    auto c = contract({kA});
    struct rm_state rs = rm_state_init();
    rm_state_card_reset(&rs);
    rm_state_write_begin(&rs, &c, false);
    EXPECT_EQ(rs.kind, RM_STATE_UNKNOWN);
    rm_state_write_completed(&rs, true);
    EXPECT_EQ(rs.kind, RM_STATE_UNKNOWN);
    rm_state_write_begin(&rs, &c, true);
    rm_state_write_completed(&rs, false);
    EXPECT_EQ(rs.kind, RM_STATE_LOADED);
    EXPECT_EQ(rs.contract.num_drain, 1);
    EXPECT_EQ(rs.contract.drain[0].addr, kA);
}

TEST(RmState, AForgetDuringAWritePoisonsItsCompletion) {
    auto c = contract({kA});
    struct rm_state rs = rm_state_init();
    rm_state_write_begin(&rs, &c, false);
    rm_state_forget(&rs);
    rm_state_write_completed(&rs, false);
    EXPECT_EQ(rs.kind, RM_STATE_UNKNOWN);
    /* The next design starts clean. */
    rm_state_write_begin(&rs, &c, false);
    rm_state_write_completed(&rs, false);
    EXPECT_EQ(rs.kind, RM_STATE_LOADED);
}

TEST(RmState, ANewDesignClearsAnAbandonedPoison) {
    auto c = contract({kA});
    struct rm_state rs = rm_state_init();
    rm_state_write_begin(&rs, &c, false);
    rm_state_forget(&rs);           /* poisoned, then its writer left */
    rm_state_write_begin(&rs, &c, false);
    rm_state_write_completed(&rs, false);
    EXPECT_EQ(rs.kind, RM_STATE_LOADED);
}

TEST(RmState, AFailedWriteIsUnknown) {
    auto rs = loaded(contract({kA}));
    rm_state_write_failed(&rs);
    EXPECT_EQ(rs.kind, RM_STATE_UNKNOWN);
}

TEST(RmState, ContractValidation) {
    auto two = contract({kA, kB});
    EXPECT_TRUE(rm_contract_valid(&two));
    auto c = contract({kA});
    c.drain[0].addr += 8;
    EXPECT_FALSE(rm_contract_valid(&c));
    c = contract({kA});
    c.drain[0].id = 0;
    EXPECT_FALSE(rm_contract_valid(&c));
    c = contract({kA});
    c.drain[0].version = 2;
    EXPECT_FALSE(rm_contract_valid(&c));
    c = contract({kA});
    c.num_drain = VRTD_RM_DRAIN_MAX + 1;
    EXPECT_FALSE(rm_contract_valid(&c));
    struct vrtd_rm_contract none {};
    EXPECT_TRUE(rm_contract_valid(&none));
}

/* ---- The check ------------------------------------------------------------------- */

TEST(RmDrainCheck, EmptyYesUnknownNoNoContractNo) {
    Model m;
    struct rm_state rs = rm_state_init();
    EXPECT_FALSE(check(rs, m));
    rm_state_card_reset(&rs);
    EXPECT_TRUE(check(rs, m));
    struct vrtd_rm_contract none {};
    EXPECT_FALSE(check(loaded(none), m));
    EXPECT_TRUE(m.log.empty());
}

TEST(RmDrainCheck, StartsASequenceAndAcceptsDone) {
    Model m;
    m.blocks[kA].seqPolls = 5;
    std::string why;
    EXPECT_TRUE(check(loaded(contract({kA})), m, &why)) << why;
    EXPECT_EQ(m.blocks[kA].starts, 1);
    EXPECT_NE(why.find("drained"), std::string::npos);
}

TEST(RmDrainCheck, WaitsForARunningSequenceFirst) {
    Model m;
    m.blocks[kA].busyPolls = 3;  /* the runtime's own sequence is still running */
    EXPECT_TRUE(check(loaded(contract({kA})), m));
    EXPECT_EQ(m.blocks[kA].starts, 1);
    EXPECT_GE(m.slept, 3u * RM_DRAIN_POLL_US);
}

TEST(RmDrainCheck, IsolatedAndDrainedNeedsNoSequence) {
    Model m;
    m.blocks[kA].status = RM_DRAIN_STATUS_ISOLATED | RM_DRAIN_STATUS_DRAINED;
    EXPECT_TRUE(check(loaded(contract({kA})), m));
    EXPECT_EQ(m.blocks[kA].starts, 0);
}

TEST(RmDrainCheck, RefusedIsNotSafe) {
    Model m;
    m.blocks[kA].outcome = RM_DRAIN_STATUS_REFUSED | RM_DRAIN_STATUS_ISOLATED;
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA})), m, &why));
    EXPECT_NE(why.find("REFUSED"), std::string::npos) << why;
    EXPECT_NE(why.find("TRANSACTIONS IN FLIGHT"), std::string::npos) << why;
}

TEST(RmDrainCheck, UnsettledButIsolatedAndDrainedIsSafe) {
    Model m;
    m.blocks[kA].outcome =
        RM_DRAIN_STATUS_UNSETTLED | RM_DRAIN_STATUS_ISOLATED | RM_DRAIN_STATUS_DRAINED;
    EXPECT_TRUE(check(loaded(contract({kA})), m));
}

TEST(RmDrainCheck, DoneButTransactionsInFlightIsNotSafe) {
    Model m;
    m.blocks[kA].outcome = RM_DRAIN_STATUS_DONE;
    EXPECT_FALSE(check(loaded(contract({kA})), m));
}

TEST(RmDrainCheck, ASequenceThatNeverEndsTimesOut) {
    Model m;
    m.blocks[kA].seqPolls = 1 << 30;
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA})), m, &why, 50));
    EXPECT_NE(why.find("did not end"), std::string::npos) << why;
    /* Bounded: about the timeout, in polls. */
    EXPECT_LE(m.slept, 51u * 1000u);
}

TEST(RmDrainCheck, AWrongIdIsAKernelWithoutTheBlock) {
    Model m;
    m.blocks[kA].id = 0x00666f6c;
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA})), m, &why));
    EXPECT_NE(why.find("no such block"), std::string::npos) << why;
    EXPECT_EQ(m.blocks[kA].starts, 0);
}

TEST(RmDrainCheck, ADeadControlPortIsNotSafe) {
    Model m;
    m.blocks[kA].dead = true;
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA})), m, &why));
    EXPECT_NE(why.find("hung or gone"), std::string::npos) << why;
}

TEST(RmDrainCheck, TheFirewallIsReadFirst) {
    Model m;
    m.firewall = 1u << 19;  /* a write never got its response */
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA})), m, &why));
    EXPECT_NE(why.find("tripped"), std::string::npos) << why;
    EXPECT_EQ(m.blocks[kA].starts, 0);

    Model silent;
    silent.firewallDead = true;
    EXPECT_FALSE(check(loaded(contract({kA})), silent, &why));
    EXPECT_NE(why.find("does not answer"), std::string::npos) << why;

    /* Without a firewall in the contract, nothing is read there. */
    Model none;
    none.firewallDead = true;
    none.blocks[kA];
    EXPECT_TRUE(check(loaded(contract({kA}, false)), none));
}

TEST(RmDrainCheck, EveryBlockMustDrain) {
    Model m;
    m.blocks[kB].outcome = RM_DRAIN_STATUS_REFUSED;
    m.blocks[kA];
    std::string why;
    EXPECT_FALSE(check(loaded(contract({kA, kB})), m, &why));
    EXPECT_EQ(m.blocks[kA].starts, 1);
    EXPECT_EQ(m.blocks[kB].starts, 1);
    EXPECT_NE(why.find("0x20200011000"), std::string::npos) << why;
}

TEST(RmDrainCheck, TheCountWraps) {
    Model m;
    m.blocks[kA].status = RM_DRAIN_STATUS_DRAINED | (0xFFFFu << 16);
    EXPECT_TRUE(check(loaded(contract({kA})), m));
    EXPECT_EQ(RM_DRAIN_STATUS_COUNT(m.blocks[kA].status), 0u);
}

}  // namespace
