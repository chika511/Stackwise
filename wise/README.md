# Stackwise Protocol

> Bitcoin-backed lending on Stacks — borrow against your STX, stay on-chain.

Stackwise is a decentralised lending protocol built on the [Stacks blockchain](https://stacks.co) using [Clarity](https://docs.stacks.co/clarity/overview). Users deposit STX as collateral and receive credit against it, while the protocol enforces collateralisation ratios, accrues interest per block, and allows third-party liquidation of unhealthy positions — all transparently on-chain.

---

## How It Works
```
User deposits STX
      │
      ▼
 Collateral is locked in the contract
      │
      ▼
 User borrows up to 66% of collateral value (150% min ratio)
      │
      ├─── Interest accrues per Stacks block (~5% APR)
      │
      ├─── User repays debt + interest to unlock collateral
      │
      └─── If ratio drops below 120%, anyone can liquidate
                and receive a 10% bonus on seized collateral
```

**Borrow limit example:**
- Deposit 1000 STX @ $2.00 = $2,000 collateral value
- Maximum borrow = $2,000 / 1.5 = **$1,333**
- If STX price drops to $1.20, position value = $1,200 → ratio = 90% → **liquidatable**

---

## Key Parameters

| Parameter | Value | Description |
|-----------|-------|-------------|
| Min collateral ratio | 150% | Minimum ratio to open/maintain a borrow |
| Liquidation threshold | 120% | Below this ratio, position can be liquidated |
| Liquidation bonus | 10% | Extra collateral reward for liquidators |
| Annual interest rate | ~5% | Accrued per Stacks block |
| Min deposit | 1 STX | Minimum collateral deposit |
| Oracle staleness | 144 blocks | ~24 hours before price is considered stale |

---

## Contract Architecture
```
contracts/
└── stackwise.clar

    ├── Data Stores
    │   ├── positions        (map)  — per-user collateral & debt state
    │   └── oracle-updaters  (map)  — whitelisted price feed addresses
    │
    ├── Oracle
    │   ├── update-price           — push new STX/USD price
    │   └── set-oracle-updater     — admin: whitelist oracle wallets
    │
    ├── Core Actions
    │   ├── deposit-collateral     — lock STX into the protocol
    │   ├── borrow                 — draw debt against collateral
    │   ├── repay                  — reduce debt, accrue fees
    │   ├── withdraw-collateral    — retrieve unlocked STX
    │   └── liquidate              — seize under-collateralised position
    │
    └── Admin
        ├── set-paused             — emergency circuit breaker
        ├── set-staleness-threshold
        ├── withdraw-fees          — collect protocol revenue
        └── transfer-ownership
```

---

## Getting Started

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) ≥ 2.0
- [Node.js](https://nodejs.org) ≥ 18 (for test scripts)
- [Stacks CLI](https://docs.hiro.so/stacks-cli) (optional, for mainnet deployment)

### Install Clarinet
```bash
# macOS
brew install clarinet

# Or via cargo
cargo install clarinet
```

### Clone and Setup
```bash
git clone https://github.com/chika511/Stackwise.git
cd stackwise-protocol
clarinet check
```

### Project Structure
```
stackwise-protocol/
├── contracts/
│   └── stackwise.clar
├── tests/
│   └── stackwise_test.ts
├── settings/
│   ├── Devnet.toml
│   ├── Testnet.toml
│   └── Mainnet.toml
├── Clarinet.toml
└── README.md
```

### Example REPL Session
```clarity
(contract-call? .stackwise update-price u2000000)
;; → (ok u2000000)

(contract-call? .stackwise deposit-collateral u10000000)
;; → (ok u10000000)  [deposited 10 STX]

(contract-call? .stackwise borrow u5000000)
;; → (ok u5000000)   [borrowed $5 of credit]

(contract-call? .stackwise get-health-factor tx-sender)
;; → (ok u4000000)   [400% — healthy position]

(contract-call? .stackwise repay u5000000)
;; → (ok u5000000)

(contract-call? .stackwise withdraw-collateral u10000000)
;; → (ok u10000000)
```

---

## Deployment

### Devnet (local)
```bash
clarinet integrate
```

## Roadmap

- [ ] Core collateral, borrow, repay, withdraw, liquidate logic
- [ ] Per-block interest accrual
- [ ] Emergency pause mechanism
- [ ] Oracle freshness check
- [ ] Stablecoin (USDA / sBTC) integration
- [ ] Decentralised oracle integration (Pyth / Redstone)
- [ ] Stability reserve pool
- [ ] Multi-collateral support (sBTC, xBTC)
- [ ] Governance token & DAO voting
- [ ] Frontend dApp (React + Stacks.js)
- [ ] Third-party security audit