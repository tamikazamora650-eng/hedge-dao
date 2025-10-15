;; title: investor-registry
;; version: 1.0.0
;; summary: Contract for managing investor registrations, shares, and voting rights in HedgeDAO
;; description: This contract handles investor registration, share allocation, and voting power calculations

;; ===== CONSTANTS =====
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-INSUFFICIENT-SHARES (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-UNAUTHORIZED (err u105))

;; ===== DATA VARIABLES =====
(define-data-var total-investors uint u0)
(define-data-var total-shares uint u0)
(define-data-var registry-active bool true)

;; ===== DATA MAPS =====
;; Investor information
(define-map investors
  principal
  {
    shares: uint,
    registration-block: uint,
    is-active: bool,
    total-invested: uint,
    last-activity: uint
  }
)

;; Share history for tracking changes
(define-map share-history
  { investor: principal, block-height: uint }
  {
    shares-before: uint,
    shares-after: uint,
    transaction-type: (string-ascii 20)
  }
)

;; Authorized contracts that can modify shares
(define-map authorized-contracts principal bool)

;; ===== AUTHORIZATION FUNCTIONS =====
;; Add authorized contract
(define-public (add-authorized-contract (contract principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (ok (map-set authorized-contracts contract true))
  )
)

;; Remove authorized contract
(define-public (remove-authorized-contract (contract principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (ok (map-delete authorized-contracts contract))
  )
)

;; Check if contract is authorized
(define-private (is-authorized-contract (contract principal))
  (default-to false (map-get? authorized-contracts contract))
)

;; ===== INVESTOR MANAGEMENT FUNCTIONS =====
;; Register new investor
(define-public (register-investor)
  (let (
    (investor tx-sender)
    (current-block stacks-block-height)
  )
    (asserts! (var-get registry-active) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? investors investor)) ERR-ALREADY-EXISTS)
    
    (map-set investors investor {
      shares: u0,
      registration-block: current-block,
      is-active: true,
      total-invested: u0,
      last-activity: current-block
    })
    
    (var-set total-investors (+ (var-get total-investors) u1))
    (ok investor)
  )
)

;; Deactivate investor (can only be called by owner or authorized contracts)
(define-public (deactivate-investor (investor principal))
  (begin
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-authorized-contract tx-sender)) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? investors investor)) ERR-NOT-FOUND)
    
    (map-set investors investor
      (merge (unwrap-panic (map-get? investors investor))
        { is-active: false, last-activity: stacks-block-height }
      )
    )
    (ok true)
  )
)

;; Reactivate investor
(define-public (reactivate-investor (investor principal))
  (begin
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-authorized-contract tx-sender)) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? investors investor)) ERR-NOT-FOUND)
    
    (map-set investors investor
      (merge (unwrap-panic (map-get? investors investor))
        { is-active: true, last-activity: stacks-block-height }
      )
    )
    (ok true)
  )
)

;; ===== SHARE MANAGEMENT FUNCTIONS =====
;; Allocate shares to investor (only authorized contracts)
(define-public (allocate-shares (investor principal) (amount uint))
  (let (
    (investor-data (unwrap! (map-get? investors investor) ERR-NOT-FOUND))
    (current-shares (get shares investor-data))
    (new-shares (+ current-shares amount))
  )
    (asserts! (is-authorized-contract tx-sender) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-active investor-data) ERR-UNAUTHORIZED)
    
    ;; Record share history
    (map-set share-history
      { investor: investor, block-height: stacks-block-height }
      {
        shares-before: current-shares,
        shares-after: new-shares,
        transaction-type: "ALLOCATION"
      }
    )
    
    ;; Update investor data
    (map-set investors investor
      (merge investor-data {
        shares: new-shares,
        last-activity: stacks-block-height
      })
    )
    
    ;; Update total shares
    (var-set total-shares (+ (var-get total-shares) amount))
    (ok new-shares)
  )
)

;; Transfer shares between investors
(define-public (transfer-shares (from principal) (to principal) (amount uint))
  (let (
    (from-data (unwrap! (map-get? investors from) ERR-NOT-FOUND))
    (to-data (unwrap! (map-get? investors to) ERR-NOT-FOUND))
    (from-shares (get shares from-data))
    (to-shares (get shares to-data))
  )
    (asserts! (or (is-eq tx-sender from) (is-authorized-contract tx-sender)) ERR-UNAUTHORIZED)
    (asserts! (>= from-shares amount) ERR-INSUFFICIENT-SHARES)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-active from-data) ERR-UNAUTHORIZED)
    (asserts! (get is-active to-data) ERR-UNAUTHORIZED)
    
    ;; Record share history for both investors
    (map-set share-history
      { investor: from, block-height: stacks-block-height }
      {
        shares-before: from-shares,
        shares-after: (- from-shares amount),
        transaction-type: "TRANSFER_OUT"
      }
    )
    
    (map-set share-history
      { investor: to, block-height: stacks-block-height }
      {
        shares-before: to-shares,
        shares-after: (+ to-shares amount),
        transaction-type: "TRANSFER_IN"
      }
    )
    
    ;; Update investor data
    (map-set investors from
      (merge from-data {
        shares: (- from-shares amount),
        last-activity: stacks-block-height
      })
    )
    
    (map-set investors to
      (merge to-data {
        shares: (+ to-shares amount),
        last-activity: stacks-block-height
      })
    )
    
    (ok amount)
  )
)

;; Burn shares (reduce total supply)
(define-public (burn-shares (investor principal) (amount uint))
  (let (
    (investor-data (unwrap! (map-get? investors investor) ERR-NOT-FOUND))
    (current-shares (get shares investor-data))
  )
    (asserts! (is-authorized-contract tx-sender) ERR-UNAUTHORIZED)
    (asserts! (>= current-shares amount) ERR-INSUFFICIENT-SHARES)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Record share history
    (map-set share-history
      { investor: investor, block-height: stacks-block-height }
      {
        shares-before: current-shares,
        shares-after: (- current-shares amount),
        transaction-type: "BURN"
      }
    )
    
    ;; Update investor data
    (map-set investors investor
      (merge investor-data {
        shares: (- current-shares amount),
        last-activity: stacks-block-height
      })
    )
    
    ;; Update total shares
    (var-set total-shares (- (var-get total-shares) amount))
    (ok (- current-shares amount))
  )
)

;; Update investor investment total
(define-public (update-investment-total (investor principal) (amount uint))
  (let (
    (investor-data (unwrap! (map-get? investors investor) ERR-NOT-FOUND))
  )
    (asserts! (is-authorized-contract tx-sender) ERR-UNAUTHORIZED)
    
    (map-set investors investor
      (merge investor-data {
        total-invested: (+ (get total-invested investor-data) amount),
        last-activity: stacks-block-height
      })
    )
    (ok true)
  )
)

;; ===== ADMIN FUNCTIONS =====
;; Toggle registry active status
(define-public (toggle-registry)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (var-set registry-active (not (var-get registry-active)))
    (ok (var-get registry-active))
  )
)

;; ===== READ-ONLY FUNCTIONS =====
;; Get investor information
(define-read-only (get-investor-info (investor principal))
  (map-get? investors investor)
)

;; Get investor shares
(define-read-only (get-investor-shares (investor principal))
  (match (map-get? investors investor)
    investor-data (ok (get shares investor-data))
    ERR-NOT-FOUND
  )
)

;; Check if investor is registered and active
(define-read-only (is-active-investor (investor principal))
  (match (map-get? investors investor)
    investor-data (get is-active investor-data)
    false
  )
)

;; Get total number of investors
(define-read-only (get-total-investors)
  (var-get total-investors)
)

;; Get total shares issued
(define-read-only (get-total-shares)
  (var-get total-shares)
)

;; Calculate investor voting power (shares as percentage)
(define-read-only (get-voting-power (investor principal))
  (let (
    (investor-shares (unwrap! (get-investor-shares investor) ERR-NOT-FOUND))
    (total (var-get total-shares))
  )
    (if (> total u0)
      (ok (/ (* investor-shares u10000) total)) ;; Return basis points (10000 = 100%)
      (ok u0)
    )
  )
)

;; Get share history entry
(define-read-only (get-share-history (investor principal) (block uint))
  (map-get? share-history { investor: investor, block-height: block })
)

;; Check if contract is authorized
(define-read-only (is-contract-authorized (contract principal))
  (default-to false (map-get? authorized-contracts contract))
)

;; Check if registry is active
(define-read-only (is-registry-active)
  (var-get registry-active)
)

;; Get contract owner
(define-read-only (get-contract-owner)
  CONTRACT-OWNER
)

