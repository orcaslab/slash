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
 * @file rm_state.c
 * @brief The reconfigurable module a device holds, and whether it may be replaced.
 */

#include "rm_state.h"

#include <inttypes.h>
#include <stdio.h>
#include <string.h>

static const struct vrtd_rm_contract no_contract;

void rm_state_card_reset(struct rm_state *rs)
{
    *rs = rm_state_init();
    rs->kind = RM_STATE_EMPTY;
}

void rm_state_forget(struct rm_state *rs)
{
    rs->kind = RM_STATE_UNKNOWN;
    rs->contract = no_contract;
    if (rs->writing) {
        rs->poisoned = true;
    }
}

void rm_state_write_begin(struct rm_state *rs, const struct vrtd_rm_contract *rm,
                          bool continuing)
{
    /*
     * From the moment a write is accepted the region holds neither the old
     * design nor, until the last PDI is in, the new one.
     */
    if (!continuing) {
        rs->poisoned = false;
    }
    rs->kind = RM_STATE_UNKNOWN;
    rs->contract = no_contract;
    rs->writing = true;
    rs->pending = (rm != NULL) ? *rm : no_contract;
}

void rm_state_write_completed(struct rm_state *rs, bool more_follow)
{
    if (more_follow) {
        return;
    }
    rs->writing = false;
    if (rs->poisoned) {
        rs->poisoned = false;
        rs->kind = RM_STATE_UNKNOWN;
        return;
    }
    rs->kind = RM_STATE_LOADED;
    rs->contract = rs->pending;
    rs->pending = no_contract;
}

void rm_state_write_failed(struct rm_state *rs)
{
    *rs = rm_state_init();
}

const char *rm_state_kind_name(enum rm_state_kind kind)
{
    switch (kind) {
    case RM_STATE_EMPTY:
        return "empty";
    case RM_STATE_LOADED:
        return "loaded";
    case RM_STATE_UNKNOWN:
    default:
        return "unknown";
    }
}

bool rm_contract_valid(const struct vrtd_rm_contract *rm)
{
    if (rm->num_drain > VRTD_RM_DRAIN_MAX) {
        return false;
    }
    if (rm->firewall_addr != 0 && (rm->firewall_addr % 16) != 0) {
        return false;
    }
    for (uint8_t i = 0; i < rm->num_drain; i++) {
        const struct vrtd_rm_drain_block *b = &rm->drain[i];
        if (b->version != VRTD_RM_DRAIN_VERSION || b->id == 0 || (b->addr % 16) != 0) {
            return false;
        }
    }
    return true;
}

/* Appends a decoded STATUS word to a reason. */
static void describe_status(uint32_t s, char *out, size_t len)
{
    snprintf(out, len, "0x%08" PRIx32 " (%s%s%s%s%s%s, %u ended)", s,
             (s & RM_DRAIN_STATUS_BUSY) ? "running " : "",
             (s & RM_DRAIN_STATUS_DONE) ? "DONE " : "",
             (s & RM_DRAIN_STATUS_REFUSED) ? "REFUSED " : "",
             (s & RM_DRAIN_STATUS_UNSETTLED) ? "UNSETTLED " : "",
             (s & RM_DRAIN_STATUS_DRAINED) ? "drained" : "TRANSACTIONS IN FLIGHT",
             (s & RM_DRAIN_STATUS_ISOLATED) ? " isolated" : "",
             (unsigned int)RM_DRAIN_STATUS_COUNT(s));
}

/*
 * Polls STATUS until @p done(status, arg) holds or the bound passes.
 * Returns 0 when it held, 1 on timeout, -1 when a read failed.
 */
static int poll_status(const struct rm_io *io, const struct vrtd_rm_drain_block *b,
                       uint32_t timeout_ms, bool (*done)(uint32_t, uint32_t), uint32_t arg,
                       uint32_t *status)
{
    const uint32_t polls = (timeout_ms * 1000u) / RM_DRAIN_POLL_US;
    for (uint32_t i = 0;; i++) {
        if (io->read32(io->ctx, b->bar, b->addr + RM_DRAIN_REG_STATUS, status) != 0 ||
            *status == RM_ERROR_READ_VALUE) {
            return -1;
        }
        if (done(*status, arg)) {
            return 0;
        }
        if (i >= polls) {
            return 1;
        }
        io->sleep_us(io->ctx, RM_DRAIN_POLL_US);
    }
}

static bool not_busy(uint32_t s, uint32_t unused)
{
    (void)unused;
    return (s & RM_DRAIN_STATUS_BUSY) == 0;
}

static bool sequence_ended(uint32_t s, uint32_t count0)
{
    return (s & RM_DRAIN_STATUS_BUSY) == 0 && RM_DRAIN_STATUS_COUNT(s) != count0;
}

/* Drains one block. Returns true if it may be replaced; @p why says what it reported. */
static bool drain_block(const struct rm_io *io, const struct vrtd_rm_drain_block *b,
                        uint32_t timeout_ms, char *why, size_t why_len)
{
    char st[96];
    uint32_t id = 0;
    if (io->read32(io->ctx, b->bar, b->addr + RM_DRAIN_REG_ID, &id) != 0) {
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": its ID cannot be read", b->addr);
        return false;
    }
    if (id != b->id) {
        snprintf(why, why_len,
                 "drain block at 0x%" PRIx64 ": ID reads 0x%08" PRIx32 ", not 0x%08" PRIx32
                 "%s", b->addr, id, b->id,
                 id == RM_ERROR_READ_VALUE ? " (no answer: the control port is hung or gone)"
                                           : " (the loaded kernel has no such block)");
        return false;
    }

    uint32_t s = 0;
    int ret = poll_status(io, b, timeout_ms, not_busy, 0, &s);
    if (ret != 0) {
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": %s", b->addr,
                 ret < 0 ? "STATUS does not answer" : "a sequence is still running");
        return false;
    }

    if ((s & RM_DRAIN_STATUS_ISOLATED) && (s & RM_DRAIN_STATUS_DRAINED)) {
        describe_status(s, st, sizeof(st));
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": already isolated and drained: %s",
                 b->addr, st);
        return true;
    }

    const uint32_t count0 = RM_DRAIN_STATUS_COUNT(s);
    if (io->write32(io->ctx, b->bar, b->addr + RM_DRAIN_REG_CTRL, RM_DRAIN_CTRL_START) != 0) {
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": CTRL cannot be written", b->addr);
        return false;
    }
    ret = poll_status(io, b, timeout_ms, sequence_ended, count0, &s);
    describe_status(s, st, sizeof(st));
    if (ret != 0) {
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": %s", b->addr,
                 ret < 0 ? "STATUS stopped answering during the sequence"
                         : "the sequence did not end in time");
        return false;
    }
    if ((s & RM_DRAIN_STATUS_DRAINED) &&
        (s & (RM_DRAIN_STATUS_DONE | RM_DRAIN_STATUS_ISOLATED))) {
        snprintf(why, why_len, "drain block at 0x%" PRIx64 ": drained: %s", b->addr, st);
        return true;
    }
    snprintf(why, why_len, "drain block at 0x%" PRIx64 ": not drained: %s", b->addr, st);
    return false;
}

bool rm_drain_check(const struct rm_state *rs, const struct rm_io *io, uint32_t timeout_ms,
                    char *why, size_t why_len)
{
    switch (rs->kind) {
    case RM_STATE_EMPTY:
        snprintf(why, why_len, "no design is loaded");
        return true;
    case RM_STATE_UNKNOWN:
        snprintf(why, why_len, "vrtd does not know what the user region holds "
                 "(daemon restart, failed write, or an image loaded outside vrtd)");
        return false;
    case RM_STATE_LOADED:
    default:
        break;
    }

    const struct vrtd_rm_contract *c = &rs->contract;
    if (c->num_drain == 0) {
        snprintf(why, why_len, "the loaded design declares no drain contract");
        return false;
    }

    if (c->firewall_addr != 0) {
        uint32_t fw = 0;
        if (io->read32(io->ctx, c->firewall_bar, c->firewall_addr + RM_FIREWALL_REG_STATUS,
                       &fw) != 0 || fw == RM_ERROR_READ_VALUE) {
            snprintf(why, why_len, "the control-path firewall at 0x%" PRIx64 " does not answer",
                     c->firewall_addr);
            return false;
        }
        if ((fw & RM_FIREWALL_FAULT_MASK) != 0) {
            snprintf(why, why_len,
                     "the control-path firewall tripped (status 0x%08" PRIx32 "): a kernel's "
                     "control port stopped answering", fw);
            return false;
        }
    }

    size_t used = 0;
    why[0] = '\0';
    for (uint8_t i = 0; i < c->num_drain; i++) {
        char one[256];
        const bool ok = drain_block(io, &c->drain[i], timeout_ms, one, sizeof(one));
        if (!ok) {
            snprintf(why, why_len, "%s", one);
            return false;
        }
        if (used < why_len) {
            int n = snprintf(why + used, why_len - used, "%s%s", used ? "; " : "", one);
            if (n > 0) {
                used += (size_t)n;
            }
        }
    }
    return true;
}
