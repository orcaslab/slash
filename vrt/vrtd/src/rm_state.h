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
 * @file rm_state.h
 * @brief The reconfigurable module a device holds, and whether it may be replaced.
 *
 * A design write replaces the reconfigurable module (RM) in the user region.  If
 * the old RM still has AXI transactions in flight on the NoC, or its control port
 * no longer answers, the reconfiguration can leave a host access without a PCIe
 * completion, which resets hosts with firmware-first error handling.  vrtd writes
 * a design only over an RM that is known to be drained (the RM drain contract,
 * docs/howto/rm-drain-contract.rst), unless the user forces it.
 *
 * This module records what the user region holds:
 *
 *   - EMPTY: vrtd reset the card into its shell; the region holds the shell's
 *     own module, which runs no kernel.
 *   - LOADED: a design vrtd wrote, with the drain contract its writer sent
 *     (possibly none).
 *   - UNKNOWN: anything else: since vrtd started, from the moment a write is
 *     accepted until it completes, after a failed write, after a forget (an
 *     image loaded outside vrtd).
 *
 * and decides, through the contract, whether a loaded RM is drained
 * (rm_drain_check).  It does its I/O through the caller's rm_io, so the rules
 * are tested without a card.
 */

#ifndef VRTD_RM_STATE_H
#define VRTD_RM_STATE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "vrtd/wire.h"

/** @brief Register offsets and STATUS bits of a drain block (contract version 1). */
#define RM_DRAIN_REG_ID          0x00u
#define RM_DRAIN_REG_CTRL        0x04u
#define RM_DRAIN_REG_STATUS      0x08u
#define RM_DRAIN_CTRL_START      (1u << 0)
#define RM_DRAIN_STATUS_BUSY     (1u << 0)
#define RM_DRAIN_STATUS_DONE     (1u << 1)
#define RM_DRAIN_STATUS_REFUSED  (1u << 2)
#define RM_DRAIN_STATUS_UNSETTLED (1u << 3)
#define RM_DRAIN_STATUS_DRAINED  (1u << 5)
#define RM_DRAIN_STATUS_ISOLATED (1u << 7)
#define RM_DRAIN_STATUS_COUNT(s) (((s) >> 16) & 0xFFFFu)

/** @brief Control-path firewall (PG293) status register and its fault bits. */
#define RM_FIREWALL_REG_STATUS   0x000u
#define RM_FIREWALL_FAULT_MASK   0x01FE01FEu

/** @brief What a read returns when nothing answered it with data. */
#define RM_ERROR_READ_VALUE      0xFFFFFFFFu

enum rm_state_kind {
    RM_STATE_UNKNOWN = 0,
    RM_STATE_EMPTY,
    RM_STATE_LOADED,
};

/**
 * @brief The RM of one device. The zero value is UNKNOWN.
 */
struct rm_state {
    enum rm_state_kind kind;
    /** @brief Contract of the LOADED design (num_drain 0: none). */
    struct vrtd_rm_contract contract;
    /** @brief A design is being written; its contract, to record when it completes. */
    bool writing;
    struct vrtd_rm_contract pending;
    /** @brief A forget arrived while @c writing: its completion records UNKNOWN. */
    bool poisoned;
};

/** @brief Register access to the card, as the caller provides it. */
struct rm_io {
    void *ctx;
    /** @return 0 on success, -1 if the access could not be made. */
    int (*read32)(void *ctx, uint8_t bar, uint64_t addr, uint32_t *value);
    int (*write32)(void *ctx, uint8_t bar, uint64_t addr, uint32_t value);
    void (*sleep_us)(void *ctx, uint32_t usec);
};

/** @brief Polling period and bound of a drain-then-reset sequence. */
#define RM_DRAIN_POLL_US     1000u
#define RM_DRAIN_TIMEOUT_MS  2000u

static inline
struct rm_state rm_state_init(void)
{
    return (struct rm_state) { .kind = RM_STATE_UNKNOWN };
}

/** @brief The card was reset into its shell: the region holds no design. */
void rm_state_card_reset(struct rm_state *rs);

/** @brief The fabric may have changed outside a design write. */
void rm_state_forget(struct rm_state *rs);

/**
 * @brief A design write was accepted.
 * @param rm         Contract the request carried, or NULL for none.
 * @param continuing The write is a later PDI of the design the same client is writing.
 */
void rm_state_write_begin(struct rm_state *rs, const struct vrtd_rm_contract *rm,
                          bool continuing);

/**
 * @brief A design write completed.
 * @param more_follow More PDIs of this design follow: the design is not complete yet.
 */
void rm_state_write_completed(struct rm_state *rs, bool more_follow);

/** @brief A design write failed, or its result cannot be confirmed. */
void rm_state_write_failed(struct rm_state *rs);

/** @brief Name of a kind, for logs. */
const char *rm_state_kind_name(enum rm_state_kind kind);

/**
 * @brief Check a contract a client sent: counts, versions and 16-byte alignment.
 * @return true if vrtd can use it.
 */
bool rm_contract_valid(const struct vrtd_rm_contract *rm);

/**
 * @brief Decide whether the RM may be replaced, draining it through its contract.
 *
 * EMPTY: yes.  UNKNOWN, or LOADED without a contract: no.  LOADED with a
 * contract: reads the control-path firewall's status if there is one (a tripped
 * or silent firewall: no), then for each drain block checks its ID, waits for a
 * running sequence to end, and unless the masters are already isolated and
 * drained, starts a sequence and waits for it to end.  Yes if every block then
 * reports DRAINED, and DONE or ISOLATED.
 *
 * @param rs         The device's RM.
 * @param io         Register access.
 * @param timeout_ms Bound on each wait for a sequence.
 * @param why        Receives the reason (always set).
 * @param why_len    Size of @p why.
 * @return true if the RM may be replaced.
 */
bool rm_drain_check(const struct rm_state *rs, const struct rm_io *io, uint32_t timeout_ms,
                    char *why, size_t why_len);

#endif /* VRTD_RM_STATE_H */
