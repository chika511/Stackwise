;; ============================================================
;; Stackwise Protocol - Bitcoin-Backed Lending on Stacks
;; ============================================================
;; Users deposit STX as collateral and borrow USDA (or track
;; debt in micro-USD). The protocol enforces a minimum
;; collateral ratio, accrues interest per block, and allows
;; liquidation of under-collateralised positions.
;; ============================================================

;; -------------------------------------------------------
;; Constants
;; -------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER              (err u100))
(define-constant ERR-NOT-AUTHORIZED         (err u101))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u102))
(define-constant ERR-POSITION-NOT-FOUND     (err u103))
(define-constant ERR-ZERO-AMOUNT            (err u104))
(define-constant ERR-REPAY-EXCEEDS-DEBT     (err u105))
(define-constant ERR-PROTOCOL-PAUSED        (err u106))
(define-constant ERR-ALREADY-LIQUIDATED     (err u107))
(define-constant ERR-BELOW-MIN-COLLATERAL   (err u108))
(define-constant ERR-ORACLE-STALE           (err u109))
(define-constant ERR-INVALID-PARAMETER      (err u110))

;; Precision: all ratios use 6 decimal places (1_000_000 = 100%)
(define-constant PRECISION u1000000)

;; Minimum collateral ratio: 150% -> 1_500_000
(define-constant MIN-COLLATERAL-RATIO u1500000)

;; Liquidation threshold: 120% -> 1_200_000
(define-constant LIQUIDATION-THRESHOLD u1200000)

;; Liquidation bonus for liquidators: 10% -> 1_100_000
(define-constant LIQUIDATION-BONUS u1100000)

;; Annual interest rate: 5% expressed as per-block rate
;; ~52,560 blocks/year on Stacks -> 5% / 52560 ~ 95 (scaled by 1e9)
(define-constant INTEREST-RATE-PER-BLOCK u95)
(define-constant INTEREST-PRECISION u1000000000)

;; Minimum deposit: 1 STX = 1_000_000 micro-STX
(define-constant MIN-DEPOSIT u1000000)

;; -------------------------------------------------------
;; Data Variables
;; -------------------------------------------------------

(define-data-var protocol-paused bool false)
(define-data-var total-collateral uint u0)   ;; total STX locked (micro-STX)
(define-data-var total-debt      uint u0)    ;; total debt outstanding (micro-USD)
(define-data-var treasury-fees   uint u0)    ;; accumulated protocol fees (micro-USD)

;; Oracle: price of 1 STX in micro-USD (e.g. u2000000 = $2.00)
(define-data-var stx-price-micro-usd uint u2000000)
(define-data-var oracle-last-block   uint u0)
;; Price is considered stale after 144 blocks (~24 hours)
(define-data-var oracle-staleness-threshold uint u144)

;; -------------------------------------------------------
;; Data Maps
;; -------------------------------------------------------

;; One position per user
(define-map positions
  { user: principal }
  {
    collateral:          uint,   ;; micro-STX deposited
    debt:                uint,   ;; micro-USD borrowed
    last-interest-block: uint,   ;; block at which interest was last accrued
    is-liquidated:       bool
  }
)

;; Whitelist for oracle updaters
(define-map oracle-updaters { updater: principal } { active: bool })

;; -------------------------------------------------------
;; Private Helpers
;; -------------------------------------------------------

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-paused)
  (var-get protocol-paused)
)

;; Accrue interest on a position's debt since last-interest-block.
;; Returns updated debt amount.
(define-private (accrue-interest (debt uint) (last-block uint))
  (let (
    (blocks-elapsed (- block-height last-block))
    (interest (/ (* (* debt INTEREST-RATE-PER-BLOCK) blocks-elapsed) INTEREST-PRECISION))
  )
    (+ debt interest)
  )
)

;; Compute the collateral ratio scaled by PRECISION.
;; collateral-value-usd = collateral * price / 1e6 (both in micro units)
;; ratio = collateral-value / debt * PRECISION
(define-private (get-collateral-ratio (collateral uint) (debt uint) (price uint))
  (if (is-eq debt u0)
    ;; No debt -> effectively infinite ratio; return max uint sentinel
    u999999999999
    (/ (* (* collateral price) PRECISION) (* debt PRECISION))
  )
)

;; Returns (ok true) if oracle is fresh, ERR-ORACLE-STALE otherwise.
(define-private (check-oracle-freshness)
  (if (<= (- block-height (var-get oracle-last-block)) (var-get oracle-staleness-threshold))
    (ok true)
    ERR-ORACLE-STALE
  )
)

;; -------------------------------------------------------
;; Read-Only Functions
;; -------------------------------------------------------

(define-read-only (get-position (user principal))
  (map-get? positions { user: user })
)

(define-read-only (get-current-debt (user principal))
  (match (map-get? positions { user: user })
    pos (ok (accrue-interest (get debt pos) (get last-interest-block pos)))
    (err ERR-POSITION-NOT-FOUND)
  )
)

(define-read-only (get-health-factor (user principal))
  (match (map-get? positions { user: user })
    pos
      (let (
        (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
        (price (var-get stx-price-micro-usd))
      )
        (ok (get-collateral-ratio (get collateral pos) updated-debt price))
      )
    (err ERR-POSITION-NOT-FOUND)
  )
)

(define-read-only (get-max-borrow (user principal))
  (match (map-get? positions { user: user })
    pos
      (let (
        (collateral-usd (/ (* (get collateral pos) (var-get stx-price-micro-usd)) PRECISION))
        (max-debt (/ (* collateral-usd PRECISION) MIN-COLLATERAL-RATIO))
        (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
      )
        (ok (if (> max-debt updated-debt) (- max-debt updated-debt) u0))
      )
    (err ERR-POSITION-NOT-FOUND)
  )
)

(define-read-only (get-protocol-stats)
  {
    total-collateral: (var-get total-collateral),
    total-debt:       (var-get total-debt),
    treasury-fees:    (var-get treasury-fees),
    stx-price:        (var-get stx-price-micro-usd),
    paused:           (var-get protocol-paused)
  }
)

(define-read-only (is-liquidatable (user principal))
  (match (map-get? positions { user: user })
    pos
      (let (
        (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
        (ratio (get-collateral-ratio (get collateral pos) updated-debt (var-get stx-price-micro-usd)))
      )
        (ok (< ratio LIQUIDATION-THRESHOLD))
      )
    (err ERR-POSITION-NOT-FOUND)
  )
)

;; -------------------------------------------------------
;; Oracle Management
;; -------------------------------------------------------

(define-public (set-oracle-updater (updater principal) (active bool))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (map-set oracle-updaters { updater: updater } { active: active })
    (ok true)
  )
)

(define-public (update-price (new-price uint))
  (begin
    (asserts!
      (or
        (is-owner)
        (default-to false (get active (map-get? oracle-updaters { updater: tx-sender })))
      )
      ERR-NOT-AUTHORIZED
    )
    (asserts! (> new-price u0) ERR-INVALID-PARAMETER)
    (var-set stx-price-micro-usd new-price)
    (var-set oracle-last-block block-height)
    (ok new-price)
  )
)

;; -------------------------------------------------------
;; Core Protocol: Deposit Collateral
;; -------------------------------------------------------

(define-public (deposit-collateral (amount uint))
  (begin
    (asserts! (not (is-paused)) ERR-PROTOCOL-PAUSED)
    (asserts! (>= amount MIN-DEPOSIT) ERR-ZERO-AMOUNT)

    ;; Transfer STX from user to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    ;; Update or create position
    (match (map-get? positions { user: tx-sender })
      existing-pos
        (begin
          (let ((updated-debt (accrue-interest (get debt existing-pos) (get last-interest-block existing-pos))))
            (map-set positions { user: tx-sender }
              {
                collateral:          (+ (get collateral existing-pos) amount),
                debt:                updated-debt,
                last-interest-block: block-height,
                is-liquidated:       false
              }
            )
          )
        )
      ;; New position
      (map-set positions { user: tx-sender }
        {
          collateral:          amount,
          debt:                u0,
          last-interest-block: block-height,
          is-liquidated:       false
        }
      )
    )

    (var-set total-collateral (+ (var-get total-collateral) amount))
    (print { event: "deposit", user: tx-sender, amount: amount })
    (ok amount)
  )
)

;; -------------------------------------------------------
;; Core Protocol: Borrow
;; -------------------------------------------------------

(define-public (borrow (amount uint))
  (begin
    (asserts! (not (is-paused)) ERR-PROTOCOL-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (check-oracle-freshness))

    (let (
      (pos (unwrap! (map-get? positions { user: tx-sender }) ERR-POSITION-NOT-FOUND))
      (price (var-get stx-price-micro-usd))
      (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
      (new-debt (+ updated-debt amount))
      (ratio (get-collateral-ratio (get collateral pos) new-debt price))
    )
      (asserts! (not (get is-liquidated pos)) ERR-ALREADY-LIQUIDATED)
      (asserts! (>= ratio MIN-COLLATERAL-RATIO) ERR-INSUFFICIENT-COLLATERAL)

      (map-set positions { user: tx-sender }
        {
          collateral:          (get collateral pos),
          debt:                new-debt,
          last-interest-block: block-height,
          is-liquidated:       false
        }
      )

      (var-set total-debt (+ (var-get total-debt) amount))

      ;; NOTE: In production this would mint a stablecoin to the user.
      ;; Here we emit an event representing the credit issued.
      (print { event: "borrow", user: tx-sender, amount: amount, new-debt: new-debt, ratio: ratio })
      (ok amount)
    )
  )
)

;; -------------------------------------------------------
;; Core Protocol: Repay
;; -------------------------------------------------------

(define-public (repay (amount uint))
  (begin
    (asserts! (not (is-paused)) ERR-PROTOCOL-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)

    (let (
      (pos (unwrap! (map-get? positions { user: tx-sender }) ERR-POSITION-NOT-FOUND))
      (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
      ;; Allow repaying up to full debt
      (repay-amount (if (> amount updated-debt) updated-debt amount))
      (new-debt (- updated-debt repay-amount))
      ;; Fee = 10% of accrued interest
      (interest-accrued (- updated-debt (get debt pos)))
      (fee-portion (/ (* interest-accrued u100000) PRECISION))
    )
      (map-set positions { user: tx-sender }
        {
          collateral:          (get collateral pos),
          debt:                new-debt,
          last-interest-block: block-height,
          is-liquidated:       (get is-liquidated pos)
        }
      )

      (var-set total-debt    (if (> (var-get total-debt) repay-amount) (- (var-get total-debt) repay-amount) u0))
      (var-set treasury-fees (+ (var-get treasury-fees) fee-portion))

      (print { event: "repay", user: tx-sender, repaid: repay-amount, remaining-debt: new-debt })
      (ok repay-amount)
    )
  )
)

;; -------------------------------------------------------
;; Core Protocol: Withdraw Collateral
;; -------------------------------------------------------

(define-public (withdraw-collateral (amount uint))
  (begin
    (asserts! (not (is-paused)) ERR-PROTOCOL-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (check-oracle-freshness))

    (let (
      (pos (unwrap! (map-get? positions { user: tx-sender }) ERR-POSITION-NOT-FOUND))
      (price (var-get stx-price-micro-usd))
      (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
      (new-collateral (- (get collateral pos) amount))
      (ratio (get-collateral-ratio new-collateral updated-debt price))
    )
      (asserts! (not (get is-liquidated pos)) ERR-ALREADY-LIQUIDATED)
      (asserts! (<= amount (get collateral pos)) ERR-INSUFFICIENT-COLLATERAL)
      ;; Only allow withdrawal if position remains safe (or debt is zero)
      (asserts! (or (is-eq updated-debt u0) (>= ratio MIN-COLLATERAL-RATIO)) ERR-BELOW-MIN-COLLATERAL)

      ;; Return STX to user
      (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))

      (map-set positions { user: tx-sender }
        {
          collateral:          new-collateral,
          debt:                updated-debt,
          last-interest-block: block-height,
          is-liquidated:       (get is-liquidated pos)
        }
      )

      (var-set total-collateral (- (var-get total-collateral) amount))
      (print { event: "withdraw", user: tx-sender, amount: amount })
      (ok amount)
    )
  )
)

;; -------------------------------------------------------
;; Core Protocol: Liquidate
;; -------------------------------------------------------
;; Anyone can liquidate an under-collateralised position.
;; The liquidator receives the user's collateral at a bonus discount.

(define-public (liquidate (user principal))
  (begin
    (asserts! (not (is-paused)) ERR-PROTOCOL-PAUSED)
    (asserts! (not (is-eq user tx-sender)) ERR-NOT-AUTHORIZED) ;; can't self-liquidate
    (try! (check-oracle-freshness))

    (let (
      (pos (unwrap! (map-get? positions { user: user }) ERR-POSITION-NOT-FOUND))
      (price (var-get stx-price-micro-usd))
      (updated-debt (accrue-interest (get debt pos) (get last-interest-block pos)))
      (ratio (get-collateral-ratio (get collateral pos) updated-debt price))
    )
      (asserts! (not (get is-liquidated pos)) ERR-ALREADY-LIQUIDATED)
      (asserts! (< ratio LIQUIDATION-THRESHOLD) ERR-INSUFFICIENT-COLLATERAL)

      (let (
        (debt-in-stx (/ (* updated-debt PRECISION) price))
        (bonus-stx   (/ (* debt-in-stx LIQUIDATION-BONUS) PRECISION))
        ;; Cap at available collateral
        (collateral-to-liquidator (if (> bonus-stx (get collateral pos)) (get collateral pos) bonus-stx))
        (remaining-collateral     (- (get collateral pos) collateral-to-liquidator))
      )
        ;; Transfer seized collateral to liquidator
        (try! (as-contract (stx-transfer? collateral-to-liquidator tx-sender tx-sender)))

        ;; Return any dust collateral to the original user
        (if (> remaining-collateral u0)
          (try! (as-contract (stx-transfer? remaining-collateral tx-sender user)))
          true
        )

        ;; Mark position as liquidated
        (map-set positions { user: user }
          {
            collateral:          u0,
            debt:                u0,
            last-interest-block: block-height,
            is-liquidated:       true
          }
        )

        (var-set total-collateral (if (> (var-get total-collateral) (get collateral pos))
          (- (var-get total-collateral) (get collateral pos)) u0))
        (var-set total-debt (if (> (var-get total-debt) updated-debt)
          (- (var-get total-debt) updated-debt) u0))

        (print {
          event:                 "liquidate",
          liquidator:            tx-sender,
          user:                  user,
          debt-cleared:          updated-debt,
          collateral-seized:     collateral-to-liquidator,
          remaining-to-user:     remaining-collateral
        })
        (ok collateral-to-liquidator)
      )
    )
  )
)

;; -------------------------------------------------------
;; Admin Functions
;; -------------------------------------------------------

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set protocol-paused paused)
    (print { event: "pause-toggle", paused: paused })
    (ok paused)
  )
)

(define-public (set-staleness-threshold (blocks uint))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (> blocks u0) ERR-INVALID-PARAMETER)
    (var-set oracle-staleness-threshold blocks)
    (ok blocks)
  )
)

(define-public (withdraw-fees (recipient principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (let ((fees (var-get treasury-fees)))
      (asserts! (> fees u0) ERR-ZERO-AMOUNT)
      (var-set treasury-fees u0)
      (print { event: "fee-withdrawal", recipient: recipient, amount: fees })
      (ok fees)
    )
  )
)

(define-public (transfer-ownership (new-owner principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (print { event: "ownership-transfer-requested", new-owner: new-owner })
    (ok new-owner)
  )
)