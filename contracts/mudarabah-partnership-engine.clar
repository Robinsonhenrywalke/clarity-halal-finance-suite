;; title: mudarabah-partnership-engine
;; version: 1.0.0
;; summary: Islamic finance Mudarabah partnership engine for profit-sharing investments
;; description: Implements Shariah-compliant profit-sharing partnerships between capital providers
;;              (Rab al-Maal) and managers (Mudarib) with transparent risk allocation

;; ============================================
;; Constants - Error Codes
;; ============================================

(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-POOL-NOT-FOUND (err u101))
(define-constant ERR-POOL-EXISTS (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-INVALID-RATIO (err u104))
(define-constant ERR-POOL-ACTIVE (err u105))
(define-constant ERR-POOL-INACTIVE (err u106))
(define-constant ERR-NOT-PARTNER (err u107))
(define-constant ERR-INVALID-AMOUNT (err u108))
(define-constant ERR-NEGATIVE-PROFIT (err u109))
(define-constant ERR-POOL-LOCKED (err u110))
(define-constant ERR-MINIMUM-CAPITAL (err u111))
(define-constant ERR-WITHDRAWAL-LIMIT (err u112))

;; ============================================
;; Constants - Business Rules
;; ============================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MINIMUM-POOL-CAPITAL u1000000) ;; 1 STX in microSTX
(define-constant PROFIT-RATIO-DENOMINATOR u10000) ;; Basis points for precision
(define-constant MAX-PARTNERS-PER-POOL u100)

;; ============================================
;; Data Variables
;; ============================================

(define-data-var pool-nonce uint u0)
(define-data-var total-pools-created uint u0)
(define-data-var total-capital-deployed uint u0)

;; ============================================
;; Data Maps - Investment Pools
;; ============================================

;; Main pool registry
(define-map investment-pools
  { pool-id: uint }
  {
    manager: principal,
    total-capital: uint,
    available-capital: uint,
    total-profit: uint,
    manager-profit-ratio: uint, ;; In basis points (e.g., 3000 = 30%)
    capital-provider-ratio: uint, ;; In basis points (e.g., 7000 = 70%)
    active: bool,
    locked: bool,
    created-at: uint,
    partner-count: uint
  }
)

;; Partner capital contributions per pool
(define-map partner-capital
  { pool-id: uint, partner: principal }
  {
    capital-contributed: uint,
    profit-withdrawn: uint,
    capital-withdrawn: uint,
    joined-at: uint
  }
)

;; Partner profit balances
(define-map partner-profits
  { pool-id: uint, partner: principal }
  { available-profit: uint }
)

;; Manager records per pool
(define-map manager-records
  { pool-id: uint }
  {
    total-managed: uint,
    profit-earned: uint,
    cycles-completed: uint
  }
)

;; Pool activity log counter
(define-map pool-activity-counter
  { pool-id: uint }
  { activity-count: uint }
)

;; ============================================
;; Private Functions
;; ============================================

;; Calculate profit share for a partner
(define-private (calculate-partner-profit-share
  (pool-id uint)
  (partner principal)
  (total-profit uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) u0))
      (partner-data (unwrap! (map-get? partner-capital { pool-id: pool-id, partner: partner }) u0))
      (partner-contribution (get capital-contributed partner-data))
      (total-capital (get total-capital pool))
      (capital-provider-ratio (get capital-provider-ratio pool))
    )
    (if (is-eq total-capital u0)
      u0
      (let
        (
          (capital-share (/ (* total-profit capital-provider-ratio) PROFIT-RATIO-DENOMINATOR))
          (partner-percentage (/ (* partner-contribution u10000) total-capital))
        )
        (/ (* capital-share partner-percentage) u10000)
      )
    )
  )
)

;; Validate profit ratios sum to 100%
(define-private (validate-profit-ratios (manager-ratio uint) (capital-ratio uint))
  (is-eq (+ manager-ratio capital-ratio) PROFIT-RATIO-DENOMINATOR)
)

;; Increment activity counter
(define-private (increment-activity (pool-id uint))
  (let
    (
      (current (default-to { activity-count: u0 } 
        (map-get? pool-activity-counter { pool-id: pool-id })))
    )
    (map-set pool-activity-counter
      { pool-id: pool-id }
      { activity-count: (+ (get activity-count current) u1) }
    )
    true
  )
)

;; ============================================
;; Public Functions - Pool Management
;; ============================================

;; Create a new investment pool
(define-public (create-investment-pool
  (manager-profit-ratio uint)
  (capital-provider-ratio uint))
  (let
    (
      (new-pool-id (+ (var-get pool-nonce) u1))
    )
    ;; Validate profit ratios
    (asserts! (validate-profit-ratios manager-profit-ratio capital-provider-ratio) ERR-INVALID-RATIO)
    
    ;; Create the pool
    (map-set investment-pools
      { pool-id: new-pool-id }
      {
        manager: tx-sender,
        total-capital: u0,
        available-capital: u0,
        total-profit: u0,
        manager-profit-ratio: manager-profit-ratio,
        capital-provider-ratio: capital-provider-ratio,
        active: true,
        locked: false,
        created-at: stacks-block-height,
        partner-count: u0
      }
    )
    
    ;; Initialize manager record
    (map-set manager-records
      { pool-id: new-pool-id }
      {
        total-managed: u0,
        profit-earned: u0,
        cycles-completed: u0
      }
    )
    
    ;; Update counters
    (var-set pool-nonce new-pool-id)
    (var-set total-pools-created (+ (var-get total-pools-created) u1))
    
    (ok new-pool-id)
  )
)

;; Contribute capital to a pool
(define-public (contribute-capital (pool-id uint) (amount uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (existing-partner (map-get? partner-capital { pool-id: pool-id, partner: tx-sender }))
    )
    ;; Validations
    (asserts! (get active pool) ERR-POOL-INACTIVE)
    (asserts! (not (get locked pool)) ERR-POOL-LOCKED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= amount MINIMUM-POOL-CAPITAL) ERR-MINIMUM-CAPITAL)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update partner capital
    (match existing-partner
      partner-data
      ;; Existing partner - add to contribution
      (map-set partner-capital
        { pool-id: pool-id, partner: tx-sender }
        {
          capital-contributed: (+ (get capital-contributed partner-data) amount),
          profit-withdrawn: (get profit-withdrawn partner-data),
          capital-withdrawn: (get capital-withdrawn partner-data),
          joined-at: (get joined-at partner-data)
        }
      )
      ;; New partner - create record
      (begin
        (map-set partner-capital
          { pool-id: pool-id, partner: tx-sender }
          {
            capital-contributed: amount,
            profit-withdrawn: u0,
            capital-withdrawn: u0,
            joined-at: stacks-block-height
          }
        )
        (map-set investment-pools
          { pool-id: pool-id }
          (merge pool { partner-count: (+ (get partner-count pool) u1) })
        )
      )
    )
    
    ;; Update pool totals
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool {
        total-capital: (+ (get total-capital pool) amount),
        available-capital: (+ (get available-capital pool) amount)
      })
    )
    
    ;; Update global counter
    (var-set total-capital-deployed (+ (var-get total-capital-deployed) amount))
    
    (increment-activity pool-id)
    (ok true)
  )
)

;; Distribute profits to the pool
(define-public (distribute-profit (pool-id uint) (profit-amount uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (manager-records-data (unwrap! (map-get? manager-records { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
    )
    ;; Only manager can distribute profits
    (asserts! (is-eq tx-sender (get manager pool)) ERR-NOT-AUTHORIZED)
    (asserts! (get active pool) ERR-POOL-INACTIVE)
    (asserts! (> profit-amount u0) ERR-INVALID-AMOUNT)
    
    ;; Calculate profit splits
    (let
      (
        (manager-share (/ (* profit-amount (get manager-profit-ratio pool)) PROFIT-RATIO-DENOMINATOR))
        (capital-providers-share (/ (* profit-amount (get capital-provider-ratio pool)) PROFIT-RATIO-DENOMINATOR))
      )
      ;; Update pool
      (map-set investment-pools
        { pool-id: pool-id }
        (merge pool {
          total-profit: (+ (get total-profit pool) profit-amount),
          available-capital: (+ (get available-capital pool) profit-amount)
        })
      )
      
      ;; Update manager records
      (map-set manager-records
        { pool-id: pool-id }
        {
          total-managed: (get total-managed manager-records-data),
          profit-earned: (+ (get profit-earned manager-records-data) manager-share),
          cycles-completed: (+ (get cycles-completed manager-records-data) u1)
        }
      )
      
      (increment-activity pool-id)
      (ok { manager-share: manager-share, capital-providers-share: capital-providers-share })
    )
  )
)

;; Withdraw profit
(define-public (withdraw-profit (pool-id uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (partner-data (unwrap! (map-get? partner-capital { pool-id: pool-id, partner: tx-sender }) ERR-NOT-PARTNER))
    )
    (asserts! (get active pool) ERR-POOL-INACTIVE)
    
    ;; Calculate available profit
    (let
      (
        (profit-share (calculate-partner-profit-share pool-id tx-sender (get total-profit pool)))
        (already-withdrawn (get profit-withdrawn partner-data))
        (available-profit (if (> profit-share already-withdrawn) 
                            (- profit-share already-withdrawn) 
                            u0))
      )
      (asserts! (> available-profit u0) ERR-INSUFFICIENT-FUNDS)
      
      ;; Transfer profit to partner
      (try! (as-contract (stx-transfer? available-profit tx-sender (unwrap-panic (some tx-sender)))))
      
      ;; Update partner record
      (map-set partner-capital
        { pool-id: pool-id, partner: tx-sender }
        (merge partner-data {
          profit-withdrawn: (+ already-withdrawn available-profit)
        })
      )
      
      ;; Update pool available capital
      (map-set investment-pools
        { pool-id: pool-id }
        (merge pool {
          available-capital: (- (get available-capital pool) available-profit)
        })
      )
      
      (increment-activity pool-id)
      (ok available-profit)
    )
  )
)

;; Withdraw manager profit
(define-public (withdraw-manager-profit (pool-id uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (manager-data (unwrap! (map-get? manager-records { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get manager pool)) ERR-NOT-AUTHORIZED)
    (asserts! (get active pool) ERR-POOL-INACTIVE)
    
    (let
      (
        (profit-earned (get profit-earned manager-data))
      )
      (asserts! (> profit-earned u0) ERR-INSUFFICIENT-FUNDS)
      
      ;; Transfer profit to manager
      (try! (as-contract (stx-transfer? profit-earned tx-sender (unwrap-panic (some tx-sender)))))
      
      ;; Reset manager profit
      (map-set manager-records
        { pool-id: pool-id }
        (merge manager-data { profit-earned: u0 })
      )
      
      ;; Update pool available capital
      (map-set investment-pools
        { pool-id: pool-id }
        (merge pool {
          available-capital: (- (get available-capital pool) profit-earned)
        })
      )
      
      (increment-activity pool-id)
      (ok profit-earned)
    )
  )
)

;; Partner exit - withdraw capital and profits
(define-public (exit-pool (pool-id uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
      (partner-data (unwrap! (map-get? partner-capital { pool-id: pool-id, partner: tx-sender }) ERR-NOT-PARTNER))
    )
    (asserts! (not (get locked pool)) ERR-POOL-LOCKED)
    
    (let
      (
        (capital-contributed (get capital-contributed partner-data))
        (capital-already-withdrawn (get capital-withdrawn partner-data))
        (remaining-capital (- capital-contributed capital-already-withdrawn))
      )
      (asserts! (> remaining-capital u0) ERR-INSUFFICIENT-FUNDS)
      
      ;; Transfer remaining capital back to partner
      (try! (as-contract (stx-transfer? remaining-capital tx-sender (unwrap-panic (some tx-sender)))))
      
      ;; Update partner record
      (map-set partner-capital
        { pool-id: pool-id, partner: tx-sender }
        (merge partner-data {
          capital-withdrawn: capital-contributed
        })
      )
      
      ;; Update pool
      (map-set investment-pools
        { pool-id: pool-id }
        (merge pool {
          total-capital: (- (get total-capital pool) remaining-capital),
          available-capital: (- (get available-capital pool) remaining-capital)
        })
      )
      
      (increment-activity pool-id)
      (ok remaining-capital)
    )
  )
)

;; Toggle pool active status (manager only)
(define-public (toggle-pool-status (pool-id uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get manager pool)) ERR-NOT-AUTHORIZED)
    
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool { active: (not (get active pool)) })
    )
    
    (ok (not (get active pool)))
  )
)

;; Lock/unlock pool (manager only)
(define-public (toggle-pool-lock (pool-id uint))
  (let
    (
      (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR-POOL-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get manager pool)) ERR-NOT-AUTHORIZED)
    
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool { locked: (not (get locked pool)) })
    )
    
    (ok (not (get locked pool)))
  )
)

;; ============================================
;; Read-Only Functions
;; ============================================

;; Get pool details
(define-read-only (get-pool-info (pool-id uint))
  (map-get? investment-pools { pool-id: pool-id })
)

;; Get partner capital info
(define-read-only (get-partner-info (pool-id uint) (partner principal))
  (map-get? partner-capital { pool-id: pool-id, partner: partner })
)

;; Get manager records
(define-read-only (get-manager-info (pool-id uint))
  (map-get? manager-records { pool-id: pool-id })
)

;; Calculate partner's available profit
(define-read-only (get-partner-available-profit (pool-id uint) (partner principal))
  (match (map-get? investment-pools { pool-id: pool-id })
    pool
    (match (map-get? partner-capital { pool-id: pool-id, partner: partner })
      partner-data
      (let
        (
          (profit-share (calculate-partner-profit-share pool-id partner (get total-profit pool)))
          (already-withdrawn (get profit-withdrawn partner-data))
        )
        (ok (if (> profit-share already-withdrawn) (- profit-share already-withdrawn) u0))
      )
      ERR-NOT-PARTNER
    )
    ERR-POOL-NOT-FOUND
  )
)

;; Get total pools created
(define-read-only (get-total-pools)
  (ok (var-get total-pools-created))
)

;; Get total capital deployed
(define-read-only (get-total-capital-deployed)
  (ok (var-get total-capital-deployed))
)

;; Get current pool nonce
(define-read-only (get-pool-nonce)
  (ok (var-get pool-nonce))
)

;; Get pool activity count
(define-read-only (get-pool-activity-count (pool-id uint))
  (ok (get activity-count 
    (default-to { activity-count: u0 } 
      (map-get? pool-activity-counter { pool-id: pool-id }))))
)

