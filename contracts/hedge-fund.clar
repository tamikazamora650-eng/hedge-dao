;; title: hedge-fund
;; version: 1.0.0
;; summary: Main contract managing HedgeDAO investments, governance, and fund operations
;; description: Core hedge fund contract handling investments, proposals, voting, and profit distribution

;; ===== CONSTANTS =====
(define-constant CONTRACT-OWNER tx-sender)
(define-constant FUND-MANAGER tx-sender)
(define-constant MINIMUM-INVESTMENT u1000000) ;; 1 STX minimum
(define-constant MANAGEMENT-FEE-RATE u200)     ;; 2% in basis points
(define-constant PROPOSAL-VOTING-PERIOD u1008) ;; ~1 week in blocks
(define-constant MINIMUM-PROPOSAL-THRESHOLD u500) ;; 5% of total shares

;; Error constants
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-UNAUTHORIZED (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-FUND-INACTIVE (err u105))
(define-constant ERR-PROPOSAL-EXISTS (err u106))
(define-constant ERR-PROPOSAL-ENDED (err u107))
(define-constant ERR-ALREADY-VOTED (err u108))
(define-constant ERR-INSUFFICIENT-VOTING-POWER (err u109))
(define-constant ERR-PROPOSAL-NOT-PASSED (err u110))
(define-constant ERR-PROPOSAL-ACTIVE (err u111))

;; ===== DATA VARIABLES =====
(define-data-var fund-active bool true)
(define-data-var total-assets uint u0)
(define-data-var total-profits uint u0)
(define-data-var management-fees-collected uint u0)
(define-data-var last-performance-update uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var fund-inception-block uint stacks-block-height)

;; ===== DATA MAPS =====
;; Investment tracking
(define-map investments
  principal
  {
    amount: uint,
    timestamp: uint,
    last-profit-claim: uint
  }
)

;; Governance proposals
(define-map proposals
  uint ;; proposal-id
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    votes-for: uint,
    votes-against: uint,
    start-block: uint,
    end-block: uint,
    executed: bool,
    proposal-type: (string-ascii 30)
  }
)

;; Voting records
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool, ;; true = for, false = against
    voting-power: uint,
    timestamp: uint
  }
)

;; Performance tracking
(define-map performance-snapshots
  uint ;; block-height
  {
    total-assets: uint,
    total-profits: uint,
    profit-per-share: uint,
    timestamp: uint
  }
)

;; Profit distributions
(define-map profit-claims
  principal
  {
    total-claimed: uint,
    last-claim-block: uint
  }
)

;; ===== HELPER FUNCTIONS =====
;; Calculate shares based on investment amount
(define-private (calculate-shares (amount uint))
  ;; Simple 1:1 ratio for now - 1 STX = 1 share
  amount
)

;; Calculate profit per share
(define-private (calculate-profit-per-share)
  (let (
    (total-shares (contract-call? .investor-registry get-total-shares))
  )
    (if (and (> (var-get total-profits) u0) (> total-shares u0))
      (/ (var-get total-profits) total-shares)
      u0
    )
  )
)

;; Check if investor has minimum voting power for proposals
(define-private (has-proposal-threshold (investor principal))
  (let (
    (voting-power (unwrap-panic (contract-call? .investor-registry get-voting-power investor)))
  )
    (>= voting-power MINIMUM-PROPOSAL-THRESHOLD)
  )
)

;; ===== INVESTMENT FUNCTIONS =====
;; Invest STX into the fund
(define-public (invest (amount uint))
  (let (
    (investor tx-sender)
    (shares (calculate-shares amount))
  )
    (asserts! (var-get fund-active) ERR-FUND-INACTIVE)
    (asserts! (>= amount MINIMUM-INVESTMENT) ERR-INVALID-AMOUNT)
    
    ;; Transfer STX from investor to contract
    (try! (stx-transfer? amount investor (as-contract tx-sender)))
    
    ;; Register investor if not already registered
    (if (is-none (contract-call? .investor-registry get-investor-info investor))
      (try! (contract-call? .investor-registry register-investor))
      investor ;; Already registered
    )
    
    ;; Allocate shares
    (try! (contract-call? .investor-registry allocate-shares investor shares))
    
    ;; Update investment tracking
    (map-set investments investor
      (match (map-get? investments investor)
        existing-investment {
          amount: (+ (get amount existing-investment) amount),
          timestamp: stacks-block-height,
          last-profit-claim: (get last-profit-claim existing-investment)
        }
        {
          amount: amount,
          timestamp: stacks-block-height,
          last-profit-claim: stacks-block-height
        }
      )
    )
    
    ;; Update fund metrics
    (var-set total-assets (+ (var-get total-assets) amount))
    (try! (contract-call? .investor-registry update-investment-total investor amount))
    
    (ok { investor: investor, amount: amount, shares: shares })
  )
)

;; Withdraw investment (with potential losses)
(define-public (withdraw (shares-to-burn uint))
  (let (
    (investor tx-sender)
    (investor-shares (unwrap! (contract-call? .investor-registry get-investor-shares investor) ERR-NOT-FOUND))
    (withdrawal-amount (/ (* shares-to-burn (var-get total-assets)) 
                         (contract-call? .investor-registry get-total-shares)))
  )
    (asserts! (contract-call? .investor-registry is-active-investor investor) ERR-UNAUTHORIZED)
    (asserts! (>= investor-shares shares-to-burn) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> shares-to-burn u0) ERR-INVALID-AMOUNT)
    
    ;; Burn shares
    (try! (contract-call? .investor-registry burn-shares investor shares-to-burn))
    
    ;; Transfer STX to investor
    (try! (as-contract (stx-transfer? withdrawal-amount tx-sender investor)))
    
    ;; Update fund metrics
    (var-set total-assets (- (var-get total-assets) withdrawal-amount))
    
    ;; Update investment tracking
    (map-set investments investor
      (merge (unwrap-panic (map-get? investments investor))
        {
          amount: (if (>= (get amount (unwrap-panic (map-get? investments investor))) withdrawal-amount)
                    (- (get amount (unwrap-panic (map-get? investments investor))) withdrawal-amount)
                    u0),
          timestamp: stacks-block-height
        }
      )
    )
    
    (ok { investor: investor, shares-burned: shares-to-burn, amount-withdrawn: withdrawal-amount })
  )
)

;; ===== GOVERNANCE FUNCTIONS =====
;; Create governance proposal
(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)) (proposal-type (string-ascii 30)))
  (let (
    (proposer tx-sender)
    (proposal-id (+ (var-get proposal-counter) u1))
    (end-block (+ stacks-block-height PROPOSAL-VOTING-PERIOD))
  )
    (asserts! (contract-call? .investor-registry is-active-investor proposer) ERR-UNAUTHORIZED)
    (asserts! (has-proposal-threshold proposer) ERR-INSUFFICIENT-VOTING-POWER)
    (asserts! (is-none (map-get? proposals proposal-id)) ERR-PROPOSAL-EXISTS)
    
    (map-set proposals proposal-id {
      proposer: proposer,
      title: title,
      description: description,
      votes-for: u0,
      votes-against: u0,
      start-block: stacks-block-height,
      end-block: end-block,
      executed: false,
      proposal-type: proposal-type
    })
    
    (var-set proposal-counter proposal-id)
    (ok proposal-id)
  )
)

;; Vote on proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let (
    (voter tx-sender)
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-NOT-FOUND))
    (voting-power (unwrap! (contract-call? .investor-registry get-voting-power voter) ERR-UNAUTHORIZED))
  )
    (asserts! (contract-call? .investor-registry is-active-investor voter) ERR-UNAUTHORIZED)
    (asserts! (<= stacks-block-height (get end-block proposal)) ERR-PROPOSAL-ENDED)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: voter })) ERR-ALREADY-VOTED)
    (asserts! (> voting-power u0) ERR-INSUFFICIENT-VOTING-POWER)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: voter }
      {
        vote: vote,
        voting-power: voting-power,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals proposal-id
      (if vote
        (merge proposal { votes-for: (+ (get votes-for proposal) voting-power) })
        (merge proposal { votes-against: (+ (get votes-against proposal) voting-power) })
      )
    )
    
    (ok { proposal-id: proposal-id, voter: voter, vote: vote, voting-power: voting-power })
  )
)

;; Execute approved proposal (simplified - would need specific execution logic per type)
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-NOT-FOUND))
  )
    (asserts! (>= stacks-block-height (get end-block proposal)) ERR-PROPOSAL-ACTIVE)
    (asserts! (not (get executed proposal)) ERR-PROPOSAL-EXISTS)
    (asserts! (> (get votes-for proposal) (get votes-against proposal)) ERR-PROPOSAL-NOT-PASSED)
    
    ;; Mark as executed
    (map-set proposals proposal-id
      (merge proposal { executed: true })
    )
    
    ;; Execute based on proposal type (simplified)
    ;; In a real implementation, this would have specific logic for each type
    
    (ok proposal-id)
  )
)

;; ===== PROFIT DISTRIBUTION FUNCTIONS =====
;; Add profits to the fund (called by fund manager or automated systems)
(define-public (add-profits (amount uint))
  (begin
    (asserts! (is-eq tx-sender FUND-MANAGER) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Calculate management fee
    (let (
      (management-fee (/ (* amount MANAGEMENT-FEE-RATE) u10000))
      (net-profit (- amount management-fee))
    )
      ;; Update profit tracking
      (var-set total-profits (+ (var-get total-profits) net-profit))
      (var-set management-fees-collected (+ (var-get management-fees-collected) management-fee))
      (var-set last-performance-update stacks-block-height)
      
      ;; Record performance snapshot
      (map-set performance-snapshots stacks-block-height {
        total-assets: (var-get total-assets),
        total-profits: (var-get total-profits),
        profit-per-share: (calculate-profit-per-share),
        timestamp: stacks-block-height
      })
      
      (ok { total-profit: amount, management-fee: management-fee, net-profit: net-profit })
    )
  )
)

;; Claim profits based on share ownership
(define-public (claim-profits)
  (let (
    (investor tx-sender)
    (investor-shares (unwrap! (contract-call? .investor-registry get-investor-shares investor) ERR-NOT-FOUND))
    (total-shares (contract-call? .investor-registry get-total-shares))
    (profit-share (if (> total-shares u0)
                   (/ (* investor-shares (var-get total-profits)) total-shares)
                   u0))
    (previous-claims (default-to { total-claimed: u0, last-claim-block: u0 }
                                (map-get? profit-claims investor)))
    (claimable-amount (- profit-share (get total-claimed previous-claims)))
  )
    (asserts! (contract-call? .investor-registry is-active-investor investor) ERR-UNAUTHORIZED)
    (asserts! (> claimable-amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer profits to investor
    (try! (as-contract (stx-transfer? claimable-amount tx-sender investor)))
    
    ;; Update profit claims
    (map-set profit-claims investor {
      total-claimed: profit-share,
      last-claim-block: stacks-block-height
    })
    
    (ok { investor: investor, amount-claimed: claimable-amount })
  )
)

;; ===== ADMIN FUNCTIONS =====
;; Toggle fund active status
(define-public (toggle-fund-status)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (var-set fund-active (not (var-get fund-active)))
    (ok (var-get fund-active))
  )
)

;; Withdraw management fees
(define-public (withdraw-management-fees)
  (let (
    (fee-amount (var-get management-fees-collected))
  )
    (asserts! (is-eq tx-sender FUND-MANAGER) ERR-UNAUTHORIZED)
    (asserts! (> fee-amount u0) ERR-INVALID-AMOUNT)
    
    (try! (as-contract (stx-transfer? fee-amount tx-sender FUND-MANAGER)))
    (var-set management-fees-collected u0)
    
    (ok fee-amount)
  )
)

;; ===== READ-ONLY FUNCTIONS =====
;; Get fund status
(define-read-only (get-fund-status)
  {
    active: (var-get fund-active),
    total-assets: (var-get total-assets),
    total-profits: (var-get total-profits),
    management-fees: (var-get management-fees-collected),
    inception-block: (var-get fund-inception-block)
  }
)

;; Get investor investment details
(define-read-only (get-investment-info (investor principal))
  (map-get? investments investor)
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get vote details
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get performance snapshot
(define-read-only (get-performance-snapshot (block-height-param uint))
  (map-get? performance-snapshots block-height-param)
)

;; Get profit claims for investor
(define-read-only (get-profit-claims (investor principal))
  (map-get? profit-claims investor)
)

;; Calculate current profit per share
(define-read-only (get-current-profit-per-share)
  (calculate-profit-per-share)
)

;; Get current proposal counter
(define-read-only (get-proposal-counter)
  (var-get proposal-counter)
)

;; Check if fund is active
(define-read-only (is-fund-active)
  (var-get fund-active)
)

;; Get fund performance metrics
(define-read-only (get-fund-metrics)
  (let (
    (total-shares (contract-call? .investor-registry get-total-shares))
    (total-investors (contract-call? .investor-registry get-total-investors))
  )
    {
      total-assets: (var-get total-assets),
      total-profits: (var-get total-profits),
      total-shares: total-shares,
      total-investors: total-investors,
      profit-per-share: (calculate-profit-per-share),
      last-update: (var-get last-performance-update)
    }
  )
)

