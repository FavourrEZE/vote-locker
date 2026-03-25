# vote-locker

`vote-locker` implements a vote-escrow staking model for on-chain governance. Participants lock STX for a chosen duration and receive proportional voting weight — longer locks yield higher multipliers. This design, common in mature DeFi protocols, aligns long-term holders with governance outcomes and discourages short-term manipulation.

Unlike snapshot-based systems, all weight calculations happen entirely on-chain with no oracle dependency.

---

## Features

- **Duration-multiplied weight** — locks of 90, 180, or 360 days earn 1×, 1.5×, or 2× voting power
- **Proposal lifecycle** — create, vote, queue, execute with block-height-based timing
- **Weight decay** — voting power decreases linearly as the lock approaches expiry
- **Early unlock penalty** — unlocking before maturity forfeits 20% of principal to the penalty pool
- **Delegation** — lockers can assign their weight to another principal without moving tokens
- **Quorum gate** — proposals only advance if minimum participation threshold is reached

---

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                        vote-locker                          │
│                                                             │
│  lock-positions   principal → amount, unlock-height, tier  │
│  delegations      principal → delegate principal            │
│  proposals        id → author, yes/no weight, status        │
│  vote-receipts    (id, voter) → weight used                 │
└─────────────────────────────────────────────────────────────┘
```

The contract tracks weight at vote-time using the remaining lock duration. A position with 90 days remaining earns its base weight; one with 45 remaining earns half.

---

## Function Descriptions

### Staking

| Function | Description |
|---|---|
| `lock-tokens(amount, tier)` | Lock STX for tier-defined duration (0=90d, 1=180d, 2=360d) |
| `extend-lock(new-tier)` | Move to a longer-duration tier without unlocking |
| `unlock-tokens()` | Reclaim principal; penalty applied if before maturity |
| `delegate-weight(to)` | Assign voting weight to another principal |
| `undelegate()` | Remove delegation and reclaim direct control |

### Governance

| Function | Description |
|---|---|
| `create-proposal(title, action-hash)` | Open a new governance vote |
| `vote(proposal-id, support)` | Cast weighted vote using current lock position |
| `queue-proposal(proposal-id)` | Advance a passed proposal to execution queue |
| `execute-proposal(proposal-id)` | Trigger execution after timelock window |

### Queries

| Function | Description |
|---|---|
| `get-position(who)` | Full lock details for a principal |
| `current-weight(who)` | Live voting weight accounting for decay |
| `get-proposal(id)` | Proposal metadata and vote tallies |
| `voted-in(proposal-id, who)` | Whether a principal has voted on a proposal |

---

## Example Usage

```clarity
;; Lock 500 STX at maximum tier (360 days, 2× multiplier)
(contract-call? .vote-locker lock-tokens u500000000 u2)

;; Create a governance proposal
(contract-call? .vote-locker create-proposal
    u"Increase staking rewards by 5%"
    0xabcdef...)

;; Cast a supporting vote
(contract-call? .vote-locker vote u1 true)

;; After voting ends, queue and execute
(contract-call? .vote-locker queue-proposal u1)
(contract-call? .vote-locker execute-proposal u1)
```

---

## Security Considerations

- Early unlock penalty deters vote-and-exit attacks where actors lock briefly to influence a vote then immediately withdraw
- Weight decay is computed at vote time — pre-expiry gaming is structurally penalized
- `execute-proposal` has a mandatory 2-day timelock after queueing to allow community reaction
- Delegation does not transfer tokens — only voting weight is assigned
- Proposals require a minimum quorum (10% of total locked weight) to prevent minority passage

## Summary

Implements `vote-locker.clar`, a governance staking contract where voting weight is proportional to both the amount staked and the duration committed. Longer locks earn multiplied weight that decays linearly as the lock approaches expiry, creating continuous long-term alignment incentives.

## Changes Made

**Lock system:**
- Three tiers with fixed durations and multipliers computed via integer scaling (×100) to avoid Clarity's lack of floating-point
- Positions are single-entry per principal (one lock per address model)
- `extend-lock` allows tier upgrades only — no downgrading after committing

**Weight calculation:**
- `decayed-weight` = `(base × remaining_blocks) / full_duration` — weight decreases linearly as expiry approaches
- Calculated fresh at vote-time — no stale cache possible
- Delegation resolved via `resolve-voter` before weight lookup

**Governance pipeline:**
- `open` → vote window (2016 blocks) → `queue` (quorum check) → timelock (288 blocks) → `execute`
- Quorum uses cross-multiplication: `yes_weight × 10000 >= QUORUM_BPS × total_locked`

**Penalty mechanism:**
- Early unlocks forfeit 20% to `penalty-pool` (available for future redistribution governance)

## Testing Notes

- Weight at lock = full multiplied amount; weight at unlock-height = 0 ✓
- Delegation: voter A delegates to B; B's position weight used when A votes ✓
- Early unlock: 20% deducted, 80% returned, penalty-pool incremented ✓
- Queue rejected when vote window still open ✓
- Queue rejected when quorum not met ✓
- Execute rejected within timelock window ✓

## Future Improvements

- [ ] Penalty pool governance — redirect accrued penalties via proposal
- [ ] Multi-lock support per principal (track positions by ID rather than address)
- [ ] Proposal thresholds — require minimum weight to author proposals
- [ ] On-chain execution via `contract-call?` with action-hash verification
- [ ] Off-chain snapshot bridge for historical weight queries
# merit-badge

