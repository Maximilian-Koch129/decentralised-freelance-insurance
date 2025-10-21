;; risk-pooling
;; Facilitates peer-to-peer risk sharing among freelancers with transparent premium calculation
;; Manages claim processing, payout distribution, and community governance

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INVALID_AMOUNT (err u201))
(define-constant ERR_POOL_NOT_FOUND (err u202))
(define-constant ERR_INSUFFICIENT_FUNDS (err u203))
(define-constant ERR_CLAIM_NOT_FOUND (err u204))
(define-constant ERR_INVALID_STATUS (err u205))
(define-constant ERR_ALREADY_VOTED (err u206))
(define-constant ERR_VOTING_PERIOD_ENDED (err u207))
(define-constant ERR_MINIMUM_PARTICIPANTS_NOT_MET (err u208))
(define-constant ERR_POOL_ALREADY_EXISTS (err u209))

;; Pool types
(define-constant POOL_INCOME u1)
(define-constant POOL_HEALTH u2)
(define-constant POOL_DISABILITY u3)
(define-constant POOL_LIABILITY u4)

;; Claim status
(define-constant STATUS_PENDING u0)
(define-constant STATUS_APPROVED u1)
(define-constant STATUS_DENIED u2)
(define-constant STATUS_VOTING u3)

;; Vote types
(define-constant VOTE_APPROVE u1)
(define-constant VOTE_DENY u2)

;; Data Maps
(define-map risk-pools
  { pool-id: uint }
  {
    pool-type: uint,
    total-funds: uint,
    participant-count: uint,
    min-participants: uint,
    creation-block: uint,
    active: bool,
    risk-multiplier: uint
  }
)

(define-map pool-participants
  { pool-id: uint, participant: principal }
  {
    contribution: uint,
    join-block: uint,
    claim-count: uint,
    risk-score: uint,
    active: bool
  }
)

(define-map user-pool-memberships
  { user: principal }
  { pool-ids: (list 20 uint), total-pools: uint }
)

(define-map pool-claims
  { claim-id: uint }
  {
    pool-id: uint,
    claimant: principal,
    amount: uint,
    submitted-at: uint,
    voting-deadline: uint,
    status: uint,
    approve-votes: uint,
    deny-votes: uint,
    total-eligible-voters: uint,
    evidence-hash: (string-ascii 64),
    payout-processed: bool
  }
)

(define-map claim-votes
  { claim-id: uint, voter: principal }
  { vote: uint, voted-at: uint, weight: uint }
)

(define-map pool-statistics
  { pool-id: uint }
  {
    total-claims-submitted: uint,
    total-claims-approved: uint,
    total-payouts: uint,
    average-claim-amount: uint,
    risk-assessment: uint
  }
)

(define-map member-history
  { user: principal, pool-id: uint }
  {
    total-contributions: uint,
    claims-submitted: uint,
    claims-approved: uint,
    reputation-score: uint,
    last-activity: uint
  }
)

;; Data Variables
(define-data-var pool-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var governance-threshold uint u66) ;; 66% approval needed
(define-data-var voting-period uint u1440) ;; ~1 day in blocks
(define-data-var emergency-pause bool false)
(define-data-var total-pools-value uint u0)

;; Private Functions

(define-private (calculate-risk-score (user principal) (pool-id uint))
  (let (
    (history (default-to { total-contributions: u0, claims-submitted: u0, claims-approved: u0, reputation-score: u100, last-activity: u0 }
                         (map-get? member-history { user: user, pool-id: pool-id })))
    (base-score (get reputation-score history))
    (claim-ratio (if (> (get claims-submitted history) u0)
                     (/ (* (get claims-approved history) u100) (get claims-submitted history))
                     u100))
  )
    ;; Adjust score based on claim success ratio and activity
    (/ (+ base-score claim-ratio) u2)
  )
)

(define-private (calculate-voting-weight (voter principal) (pool-id uint))
  (let (
    (participation (default-to { contribution: u0, join-block: u0, claim-count: u0, risk-score: u100, active: false }
                               (map-get? pool-participants { pool-id: pool-id, participant: voter })))
    (contribution-weight (/ (get contribution participation) u1000)) ;; Base weight from contribution
    (risk-bonus (/ (get risk-score participation) u10)) ;; Bonus from risk score
  )
    (+ contribution-weight risk-bonus)
  )
)

(define-private (is-eligible-voter (voter principal) (pool-id uint))
  (match (map-get? pool-participants { pool-id: pool-id, participant: voter })
    participant (and (get active participant)
                     (> (get contribution participant) u0))
    false
  )
)

(define-private (update-pool-statistics (pool-id uint) (claim-amount uint) (approved bool))
  (let (
    (current-stats (default-to { total-claims-submitted: u0, total-claims-approved: u0, total-payouts: u0, average-claim-amount: u0, risk-assessment: u100 }
                               (map-get? pool-statistics { pool-id: pool-id })))
    (new-submitted (+ (get total-claims-submitted current-stats) u1))
    (new-approved (if approved (+ (get total-claims-approved current-stats) u1) (get total-claims-approved current-stats)))
    (new-payouts (if approved (+ (get total-payouts current-stats) claim-amount) (get total-payouts current-stats)))
    (new-average (if (> new-approved u0) (/ new-payouts new-approved) u0))
  )
    (map-set pool-statistics
      { pool-id: pool-id }
      {
        total-claims-submitted: new-submitted,
        total-claims-approved: new-approved,
        total-payouts: new-payouts,
        average-claim-amount: new-average,
        risk-assessment: (calculate-pool-risk pool-id)
      }
    )
  )
)

(define-private (calculate-pool-risk (pool-id uint))
  (let (
    (stats (default-to { total-claims-submitted: u0, total-claims-approved: u0, total-payouts: u0, average-claim-amount: u0, risk-assessment: u100 }
                       (map-get? pool-statistics { pool-id: pool-id })))
    (approval-rate (if (> (get total-claims-submitted stats) u0)
                      (/ (* (get total-claims-approved stats) u100) (get total-claims-submitted stats))
                      u0))
  )
    ;; Risk increases with higher approval rates
    (if (> approval-rate u80) u150
        (if (> approval-rate u60) u120
            (if (> approval-rate u40) u100 u80)))
  )
)

(define-private (add-user-to-pool-membership (user principal) (pool-id uint))
  (let (
    (current-memberships (default-to { pool-ids: (list), total-pools: u0 }
                                     (map-get? user-pool-memberships { user: user })))
    (updated-ids (unwrap-panic (as-max-len? (append (get pool-ids current-memberships) pool-id) u20)))
  )
    (map-set user-pool-memberships
      { user: user }
      {
        pool-ids: updated-ids,
        total-pools: (+ (get total-pools current-memberships) u1)
      }
    )
  )
)

;; Public Functions

(define-public (create-risk-pool (pool-type uint) (min-participants uint) (risk-multiplier uint))
  (let (
    (pool-id (+ (var-get pool-counter) u1))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> min-participants u2) ERR_MINIMUM_PARTICIPANTS_NOT_MET)
    (asserts! (<= risk-multiplier u200) ERR_INVALID_AMOUNT)
    (asserts! (is-none (map-get? risk-pools { pool-id: pool-id })) ERR_POOL_ALREADY_EXISTS)
    
    ;; Create pool
    (map-set risk-pools
      { pool-id: pool-id }
      {
        pool-type: pool-type,
        total-funds: u0,
        participant-count: u0,
        min-participants: min-participants,
        creation-block: stacks-block-height,
        active: true,
        risk-multiplier: risk-multiplier
      }
    )
    
    ;; Initialize statistics
    (map-set pool-statistics
      { pool-id: pool-id }
      { total-claims-submitted: u0, total-claims-approved: u0, total-payouts: u0, average-claim-amount: u0, risk-assessment: u100 }
    )
    
    (var-set pool-counter pool-id)
    (ok pool-id)
  )
)

(define-public (join-pool (pool-id uint) (contribution uint))
  (let (
    (pool (unwrap! (map-get? risk-pools { pool-id: pool-id }) ERR_POOL_NOT_FOUND))
    (risk-score (calculate-risk-score tx-sender pool-id))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (get active pool) ERR_POOL_NOT_FOUND)
    (asserts! (> contribution u0) ERR_INVALID_AMOUNT)
    (asserts! (>= (stx-get-balance tx-sender) contribution) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer contribution to contract
    (try! (stx-transfer? contribution tx-sender (as-contract tx-sender)))
    
    ;; Add or update participant
    (map-set pool-participants
      { pool-id: pool-id, participant: tx-sender }
      {
        contribution: contribution,
        join-block: stacks-block-height,
        claim-count: u0,
        risk-score: risk-score,
        active: true
      }
    )
    
    ;; Update pool totals
    (map-set risk-pools
      { pool-id: pool-id }
      (merge pool {
        total-funds: (+ (get total-funds pool) contribution),
        participant-count: (+ (get participant-count pool) u1)
      })
    )
    
    ;; Update user memberships
    (add-user-to-pool-membership tx-sender pool-id)
    
    ;; Initialize member history
    (map-set member-history
      { user: tx-sender, pool-id: pool-id }
      { total-contributions: contribution, claims-submitted: u0, claims-approved: u0, reputation-score: risk-score, last-activity: stacks-block-height }
    )
    
    (var-set total-pools-value (+ (var-get total-pools-value) contribution))
    (ok true)
  )
)

(define-public (submit-pool-claim (pool-id uint) (amount uint) (evidence-hash (string-ascii 64)))
  (let (
    (pool (unwrap! (map-get? risk-pools { pool-id: pool-id }) ERR_POOL_NOT_FOUND))
    (participant (unwrap! (map-get? pool-participants { pool-id: pool-id, participant: tx-sender }) ERR_UNAUTHORIZED))
    (claim-id (+ (var-get claim-counter) u1))
    (voting-deadline (+ stacks-block-height (var-get voting-period)))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (get active pool) ERR_POOL_NOT_FOUND)
    (asserts! (get active participant) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (<= amount (get total-funds pool)) ERR_INSUFFICIENT_FUNDS)
    
    ;; Create claim
    (map-set pool-claims
      { claim-id: claim-id }
      {
        pool-id: pool-id,
        claimant: tx-sender,
        amount: amount,
        submitted-at: stacks-block-height,
        voting-deadline: voting-deadline,
        status: STATUS_VOTING,
        approve-votes: u0,
        deny-votes: u0,
        total-eligible-voters: (get participant-count pool),
        evidence-hash: evidence-hash,
        payout-processed: false
      }
    )
    
    ;; Update participant claim count
    (map-set pool-participants
      { pool-id: pool-id, participant: tx-sender }
      (merge participant { claim-count: (+ (get claim-count participant) u1) })
    )
    
    (var-set claim-counter claim-id)
    (ok claim-id)
  )
)

(define-public (vote-on-claim (claim-id uint) (vote uint))
  (let (
    (claim (unwrap! (map-get? pool-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
    (voting-weight (calculate-voting-weight tx-sender (get pool-id claim)))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (is-eligible-voter tx-sender (get pool-id claim)) ERR_UNAUTHORIZED)
    (asserts! (<= stacks-block-height (get voting-deadline claim)) ERR_VOTING_PERIOD_ENDED)
    (asserts! (is-eq (get status claim) STATUS_VOTING) ERR_INVALID_STATUS)
    (asserts! (or (is-eq vote VOTE_APPROVE) (is-eq vote VOTE_DENY)) ERR_INVALID_STATUS)
    (asserts! (is-none (map-get? claim-votes { claim-id: claim-id, voter: tx-sender })) ERR_ALREADY_VOTED)
    
    ;; Record vote
    (map-set claim-votes
      { claim-id: claim-id, voter: tx-sender }
      { vote: vote, voted-at: stacks-block-height, weight: voting-weight }
    )
    
    ;; Update claim vote counts
    (if (is-eq vote VOTE_APPROVE)
        (map-set pool-claims
          { claim-id: claim-id }
          (merge claim { approve-votes: (+ (get approve-votes claim) voting-weight) })
        )
        (map-set pool-claims
          { claim-id: claim-id }
          (merge claim { deny-votes: (+ (get deny-votes claim) voting-weight) })
        )
    )
    
    (ok true)
  )
)

(define-public (process-claim (claim-id uint))
  (let (
    (claim (unwrap! (map-get? pool-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
    (pool (unwrap! (map-get? risk-pools { pool-id: (get pool-id claim) }) ERR_POOL_NOT_FOUND))
    (total-votes (+ (get approve-votes claim) (get deny-votes claim)))
    (approval-percentage (if (> total-votes u0) (/ (* (get approve-votes claim) u100) total-votes) u0))
    (approved (>= approval-percentage (var-get governance-threshold)))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (> stacks-block-height (get voting-deadline claim)) ERR_VOTING_PERIOD_ENDED)
    (asserts! (is-eq (get status claim) STATUS_VOTING) ERR_INVALID_STATUS)
    (asserts! (not (get payout-processed claim)) ERR_INVALID_STATUS)
    
    ;; Update claim status
    (map-set pool-claims
      { claim-id: claim-id }
      (merge claim {
        status: (if approved STATUS_APPROVED STATUS_DENIED),
        payout-processed: true
      })
    )
    
    ;; Process payout if approved
    (if approved
        (begin
          ;; Transfer funds to claimant
          (try! (as-contract (stx-transfer? (get amount claim) tx-sender (get claimant claim))))
          
          ;; Update pool funds
          (map-set risk-pools
            { pool-id: (get pool-id claim) }
            (merge pool { total-funds: (- (get total-funds pool) (get amount claim)) })
          )
          
          ;; Update member history
          (let (
            (member-hist (default-to { total-contributions: u0, claims-submitted: u0, claims-approved: u0, reputation-score: u100, last-activity: u0 }
                                     (map-get? member-history { user: (get claimant claim), pool-id: (get pool-id claim) })))
          )
            (map-set member-history
              { user: (get claimant claim), pool-id: (get pool-id claim) }
              (merge member-hist {
                claims-submitted: (+ (get claims-submitted member-hist) u1),
                claims-approved: (+ (get claims-approved member-hist) u1),
                last-activity: stacks-block-height
              })
            )
          )
          
          (var-set total-pools-value (- (var-get total-pools-value) (get amount claim)))
        )
        ;; If denied, just update member history
        (let (
          (member-hist (default-to { total-contributions: u0, claims-submitted: u0, claims-approved: u0, reputation-score: u100, last-activity: u0 }
                                   (map-get? member-history { user: (get claimant claim), pool-id: (get pool-id claim) })))
        )
          (map-set member-history
            { user: (get claimant claim), pool-id: (get pool-id claim) }
            (merge member-hist {
              claims-submitted: (+ (get claims-submitted member-hist) u1),
              last-activity: stacks-block-height
            })
          )
        )
    )
    
    ;; Update pool statistics
    (update-pool-statistics (get pool-id claim) (get amount claim) approved)
    
    (ok approved)
  )
)

;; Read-only functions

(define-read-only (get-pool (pool-id uint))
  (map-get? risk-pools { pool-id: pool-id })
)

(define-read-only (get-pool-participant (pool-id uint) (participant principal))
  (map-get? pool-participants { pool-id: pool-id, participant: participant })
)

(define-read-only (get-pool-claim (claim-id uint))
  (map-get? pool-claims { claim-id: claim-id })
)

(define-read-only (get-user-memberships (user principal))
  (map-get? user-pool-memberships { user: user })
)

(define-read-only (get-pool-statistics (pool-id uint))
  (map-get? pool-statistics { pool-id: pool-id })
)

(define-read-only (get-member-history (user principal) (pool-id uint))
  (map-get? member-history { user: user, pool-id: pool-id })
)

(define-read-only (get-contract-stats)
  {
    total-pools: (var-get pool-counter),
    total-claims: (var-get claim-counter),
    total-pools-value: (var-get total-pools-value),
    governance-threshold: (var-get governance-threshold),
    voting-period: (var-get voting-period),
    emergency-pause: (var-get emergency-pause)
  }
)

;; Admin functions

(define-public (set-governance-threshold (threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= threshold u100) ERR_INVALID_AMOUNT)
    (asserts! (>= threshold u50) ERR_INVALID_AMOUNT)
    (var-set governance-threshold threshold)
    (ok threshold)
  )
)

(define-public (set-voting-period (period uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (>= period u144) ERR_INVALID_AMOUNT) ;; At least 1 day
    (var-set voting-period period)
    (ok period)
  )
)

(define-public (toggle-emergency-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set emergency-pause (not (var-get emergency-pause)))
    (ok (var-get emergency-pause))
  )
)

