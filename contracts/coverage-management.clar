;; coverage-management
;; Manages flexible insurance coverage that adapts to freelancer income fluctuations
;; Handles income protection, health coverage, disability insurance, and professional liability

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_AMOUNT (err u101))
(define-constant ERR_POLICY_NOT_FOUND (err u102))
(define-constant ERR_INSUFFICIENT_FUNDS (err u103))
(define-constant ERR_POLICY_EXPIRED (err u104))
(define-constant ERR_INVALID_COVERAGE_TYPE (err u105))
(define-constant ERR_CLAIM_ALREADY_EXISTS (err u106))
(define-constant ERR_INVALID_RISK_LEVEL (err u107))

;; Coverage types
(define-constant COVERAGE_INCOME u1)
(define-constant COVERAGE_HEALTH u2)
(define-constant COVERAGE_DISABILITY u3)
(define-constant COVERAGE_LIABILITY u4)

;; Risk levels
(define-constant RISK_LOW u1)
(define-constant RISK_MEDIUM u2)
(define-constant RISK_HIGH u3)

;; Data Maps
(define-map policies
  { policy-id: uint }
  {
    owner: principal,
    coverage-types: (list 10 uint),
    monthly-income: uint,
    premium-amount: uint,
    coverage-amount: uint,
    start-block: uint,
    end-block: uint,
    risk-level: uint,
    active: bool
  }
)

(define-map user-policies
  { user: principal }
  { policy-ids: (list 50 uint), total-policies: uint }
)

(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    claimant: principal,
    coverage-type: uint,
    claim-amount: uint,
    submitted-at: uint,
    status: uint,
    evidence-hash: (string-ascii 64)
  }
)

(define-map income-history
  { user: principal, month: uint }
  { reported-income: uint, verified: bool }
)

(define-map coverage-limits
  { coverage-type: uint }
  { min-amount: uint, max-amount: uint, base-premium-rate: uint }
)

;; Data Variables
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var contract-balance uint u0)
(define-data-var emergency-pause bool false)

;; Private Functions

(define-private (calculate-premium (income uint) (coverage-types (list 10 uint)) (risk-level uint))
  (let (
    (base-rate (/ income u100))
    (risk-multiplier (if (is-eq risk-level RISK_LOW) u80
                     (if (is-eq risk-level RISK_MEDIUM) u100 u130)))
    (coverage-multiplier (len coverage-types))
  )
    (/ (* base-rate risk-multiplier coverage-multiplier) u100)
  )
)

(define-private (calculate-coverage-amount (income uint) (coverage-type uint))
  (if (is-eq coverage-type COVERAGE_INCOME) (/ (* income u70) u100)
      (if (is-eq coverage-type COVERAGE_HEALTH) (/ (* income u50) u100)
          (if (is-eq coverage-type COVERAGE_DISABILITY) (/ (* income u80) u100)
              (if (is-eq coverage-type COVERAGE_LIABILITY) (/ (* income u30) u100)
                  u0))))
)

(define-private (is-valid-coverage-type (coverage-type uint))
  (or (is-eq coverage-type COVERAGE_INCOME)
      (or (is-eq coverage-type COVERAGE_HEALTH)
          (or (is-eq coverage-type COVERAGE_DISABILITY)
              (is-eq coverage-type COVERAGE_LIABILITY))))
)

(define-private (is-valid-risk-level (risk-level uint))
  (or (is-eq risk-level RISK_LOW)
      (or (is-eq risk-level RISK_MEDIUM)
          (is-eq risk-level RISK_HIGH)))
)

(define-private (is-policy-active (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (and (get active policy)
                (>= stacks-block-height (get start-block policy))
                (<= stacks-block-height (get end-block policy)))
    false
  )
)

(define-private (update-user-policies (user principal) (policy-id uint))
  (let (
    (current-data (default-to { policy-ids: (list), total-policies: u0 }
                               (map-get? user-policies { user: user })))
    (updated-ids (unwrap-panic (as-max-len? (append (get policy-ids current-data) policy-id) u50)))
  )
    (map-set user-policies
      { user: user }
      {
        policy-ids: updated-ids,
        total-policies: (+ (get total-policies current-data) u1)
      }
    )
  )
)

(define-private (validate-coverage-types (coverage-types (list 10 uint)))
  (let (
    (valid-types (filter is-valid-coverage-type coverage-types))
  )
    (is-eq (len valid-types) (len coverage-types))
  )
)

;; Public Functions

(define-public (create-policy (coverage-types (list 10 uint)) (monthly-income uint) (risk-level uint))
  (let (
    (policy-id (+ (var-get policy-counter) u1))
    (premium (calculate-premium monthly-income coverage-types risk-level))
    (max-coverage (fold + coverage-types u0))
    (policy-end (+ stacks-block-height u52560))  ;; ~1 year in blocks
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (> monthly-income u0) ERR_INVALID_AMOUNT)
    (asserts! (validate-coverage-types coverage-types) ERR_INVALID_COVERAGE_TYPE)
    (asserts! (is-valid-risk-level risk-level) ERR_INVALID_RISK_LEVEL)
    (asserts! (>= (stx-get-balance tx-sender) premium) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer premium to contract
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    ;; Create policy record
    (map-set policies
      { policy-id: policy-id }
      {
        owner: tx-sender,
        coverage-types: coverage-types,
        monthly-income: monthly-income,
        premium-amount: premium,
        coverage-amount: max-coverage,
        start-block: stacks-block-height,
        end-block: policy-end,
        risk-level: risk-level,
        active: true
      }
    )
    
    ;; Update user policies
    (update-user-policies tx-sender policy-id)
    
    ;; Update counters
    (var-set policy-counter policy-id)
    (var-set contract-balance (+ (var-get contract-balance) premium))
    
    (ok policy-id)
  )
)

(define-public (update-income (policy-id uint) (new-income uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id }) ERR_POLICY_NOT_FOUND))
    (new-premium (calculate-premium new-income (get coverage-types policy) (get risk-level policy)))
    (premium-diff (if (> new-premium (get premium-amount policy))
                     (- new-premium (get premium-amount policy))
                     u0))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get owner policy) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (get active policy) ERR_POLICY_EXPIRED)
    (asserts! (> new-income u0) ERR_INVALID_AMOUNT)
    
    ;; If premium increased, collect additional payment
    (if (> premium-diff u0)
        (try! (stx-transfer? premium-diff tx-sender (as-contract tx-sender)))
        true)
    
    ;; Update policy
    (map-set policies
      { policy-id: policy-id }
      (merge policy {
        monthly-income: new-income,
        premium-amount: new-premium,
        coverage-amount: (fold + (get coverage-types policy) u0)
      })
    )
    
    ;; Record income history
    (map-set income-history
      { user: tx-sender, month: (/ stacks-block-height u4320) } ;; ~monthly blocks
      { reported-income: new-income, verified: false }
    )
    
    (var-set contract-balance (+ (var-get contract-balance) premium-diff))
    (ok true)
  )
)

(define-public (submit-claim (policy-id uint) (coverage-type uint) (claim-amount uint) (evidence-hash (string-ascii 64)))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id }) ERR_POLICY_NOT_FOUND))
    (claim-id (+ (var-get claim-counter) u1))
    (max-coverage (calculate-coverage-amount (get monthly-income policy) coverage-type))
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get owner policy) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-policy-active policy-id) ERR_POLICY_EXPIRED)
    (asserts! (is-valid-coverage-type coverage-type) ERR_INVALID_COVERAGE_TYPE)
    (asserts! (<= claim-amount max-coverage) ERR_INVALID_AMOUNT)
    (asserts! (is-none (map-get? claims { claim-id: claim-id })) ERR_CLAIM_ALREADY_EXISTS)
    
    ;; Create claim record
    (map-set claims
      { claim-id: claim-id }
      {
        policy-id: policy-id,
        claimant: tx-sender,
        coverage-type: coverage-type,
        claim-amount: claim-amount,
        submitted-at: stacks-block-height,
        status: u0, ;; 0=pending, 1=approved, 2=denied
        evidence-hash: evidence-hash
      }
    )
    
    (var-set claim-counter claim-id)
    (ok claim-id)
  )
)

(define-public (cancel-policy (policy-id uint))
  (let (
    (policy (unwrap! (map-get? policies { policy-id: policy-id }) ERR_POLICY_NOT_FOUND))
    (refund-amount (/ (get premium-amount policy) u2)) ;; 50% refund
  )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get owner policy) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (get active policy) ERR_POLICY_EXPIRED)
    (asserts! (<= refund-amount (var-get contract-balance)) ERR_INSUFFICIENT_FUNDS)
    
    ;; Deactivate policy
    (map-set policies
      { policy-id: policy-id }
      (merge policy { active: false })
    )
    
    ;; Process refund
    (try! (as-contract (stx-transfer? refund-amount tx-sender (get owner policy))))
    (var-set contract-balance (- (var-get contract-balance) refund-amount))
    
    (ok refund-amount)
  )
)

;; Read-only functions

(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

(define-read-only (get-user-policies (user principal))
  (map-get? user-policies { user: user })
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (calculate-premium-quote (income uint) (coverage-types (list 10 uint)) (risk-level uint))
  (calculate-premium income coverage-types risk-level)
)

(define-read-only (get-contract-stats)
  {
    total-policies: (var-get policy-counter),
    total-claims: (var-get claim-counter),
    contract-balance: (var-get contract-balance),
    emergency-pause: (var-get emergency-pause)
  }
)

;; Admin functions

(define-public (toggle-emergency-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set emergency-pause (not (var-get emergency-pause)))
    (ok (var-get emergency-pause))
  )
)

(define-public (set-coverage-limits (coverage-type uint) (min-amount uint) (max-amount uint) (base-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-valid-coverage-type coverage-type) ERR_INVALID_COVERAGE_TYPE)
    (asserts! (< min-amount max-amount) ERR_INVALID_AMOUNT)
    
    (map-set coverage-limits
      { coverage-type: coverage-type }
      {
        min-amount: min-amount,
        max-amount: max-amount,
        base-premium-rate: base-rate
      }
    )
    (ok true)
  )
)

