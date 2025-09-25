;; Blockchain-Based Whistleblowing System
;; A secure, anonymous platform for reporting misconduct with encrypted submissions and reward distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-verified (err u105))
(define-constant err-invalid-reward (err u106))
(define-constant err-report-expired (err u107))
(define-constant err-invalid-verifier (err u108))
(define-constant err-contract-paused (err u109))
(define-constant err-invalid-severity (err u110))
(define-constant err-already-registered (err u111))
(define-constant err-invalid-threshold (err u112))

;; Report Status Constants
(define-constant status-pending u0)
(define-constant status-under-review u1)
(define-constant status-verified u2)
(define-constant status-rejected u3)
(define-constant status-rewarded u4)

;; Reward and Fee Constants
(define-constant base-reward u1000000) ;; 1 STX in microSTX
(define-constant verification-fee u100000) ;; 0.1 STX
(define-constant min-stake u500000) ;; 0.5 STX minimum stake for verifiers
(define-constant max-report-age u144) ;; blocks (approximately 24 hours)

;; Data Variables
(define-data-var report-counter uint u0)
(define-data-var total-reward-pool uint u0)
(define-data-var contract-paused bool false)
(define-data-var verification-threshold uint u3)

;; Data Maps
(define-map reports 
  uint 
  {
    submitter: principal,
    content-hash: (buff 32),
    category: (string-ascii 50),
    timestamp: uint,
    status: uint,
    reward-amount: uint,
    verification-count: uint,
    rejection-count: uint,
    encrypted-content: (buff 1024),
    severity-level: uint
  }
)

(define-map verifiers 
  principal 
  {
    stake: uint,
    reputation-score: uint,
    total-verifications: uint,
    successful-verifications: uint,
    is-active: bool,
    registration-block: uint
  }
)

(define-map report-verifications 
  {report-id: uint, verifier: principal} 
  {
    decision: bool,
    timestamp: uint,
    notes-hash: (buff 32)
  }
)

(define-map reward-claims 
  {report-id: uint, claimer: principal} 
  {
    amount: uint,
    claimed-at: uint,
    claim-approved: bool
  }
)

(define-map report-categories 
  (string-ascii 50) 
  {
    is-active: bool,
    min-severity: uint,
    base-reward-multiplier: uint
  }
)

;; Private Functions

(define-private (is-contract-owner (user principal))
  (is-eq user contract-owner)
)

(define-private (is-authorized-verifier (verifier principal))
  (match (map-get? verifiers verifier)
    verifier-data (get is-active verifier-data)
    false
  )
)

(define-private (calculate-reward (severity uint) (category (string-ascii 50)))
  (let (
    (category-data (default-to {is-active: true, min-severity: u1, base-reward-multiplier: u1} 
                               (map-get? report-categories category)))
    (multiplier (get base-reward-multiplier category-data))
  )
    (* base-reward (* severity multiplier))
  )
)

(define-private (update-verifier-reputation (verifier principal) (successful bool))
  (match (map-get? verifiers verifier)
    verifier-data 
    (let (
      (current-score (get reputation-score verifier-data))
      (total-verifs (get total-verifications verifier-data))
      (successful-verifs (get successful-verifications verifier-data))
      (new-successful (if successful (+ successful-verifs u1) successful-verifs))
      (new-total (+ total-verifs u1))
      (new-score (if successful (+ current-score u10) (- current-score u5)))
    )
      (map-set verifiers verifier 
        (merge verifier-data {
          reputation-score: new-score,
          total-verifications: new-total,
          successful-verifications: new-successful
        })
      )
    )
    false
  )
)

(define-private (is-report-expired (report-id uint))
  (match (map-get? reports report-id)
    report-data 
    (let (
      (report-timestamp (get timestamp report-data))
      (current-block block-height)
    )
      (>= (- current-block report-timestamp) max-report-age)
    )
    false
  )
)

;; Read-Only Functions

(define-read-only (get-report (report-id uint))
  (ok (map-get? reports report-id))
)

(define-read-only (get-verifier-info (verifier principal))
  (ok (map-get? verifiers verifier))
)

(define-read-only (get-report-verification (report-id uint) (verifier principal))
  (ok (map-get? report-verifications {report-id: report-id, verifier: verifier}))
)

(define-read-only (get-contract-stats)
  (ok {
    total-reports: (var-get report-counter),
    total-reward-pool: (var-get total-reward-pool),
    contract-paused: (var-get contract-paused),
    verification-threshold: (var-get verification-threshold)
  })
)

(define-read-only (get-report-status (report-id uint))
  (match (map-get? reports report-id)
    report-data (ok (get status report-data))
    (err err-not-found)
  )
)

;; Public Functions

(define-public (submit-report 
  (content-hash (buff 32)) 
  (category (string-ascii 50)) 
  (encrypted-content (buff 1024)) 
  (severity-level uint)
)
  (let (
    (report-id (+ (var-get report-counter) u1))
    (reward-amount (calculate-reward severity-level category))
  )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (and (>= severity-level u1) (<= severity-level u10)) err-invalid-severity)
    
    (try! (stx-transfer? verification-fee tx-sender (as-contract tx-sender)))
    
    (map-set reports report-id {
      submitter: tx-sender,
      content-hash: content-hash,
      category: category,
      timestamp: block-height,
      status: status-pending,
      reward-amount: reward-amount,
      verification-count: u0,
      rejection-count: u0,
      encrypted-content: encrypted-content,
      severity-level: severity-level
    })
    
    (var-set report-counter report-id)
    (var-set total-reward-pool (+ (var-get total-reward-pool) verification-fee))
    
    (ok report-id)
  )
)

(define-public (register-verifier (stake-amount uint))
  (begin
    (asserts! (>= stake-amount min-stake) err-insufficient-funds)
    (asserts! (is-none (map-get? verifiers tx-sender)) err-already-registered)
    
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    (map-set verifiers tx-sender {
      stake: stake-amount,
      reputation-score: u100,
      total-verifications: u0,
      successful-verifications: u0,
      is-active: true,
      registration-block: block-height
    })
    
    (ok true)
  )
)

(define-public (verify-report (report-id uint) (decision bool) (notes-hash (buff 32)))
  (let (
    (report-data (unwrap! (map-get? reports report-id) (err err-not-found)))
    (current-status (get status report-data))
    (verification-count (get verification-count report-data))
    (rejection-count (get rejection-count report-data))
  )
    (asserts! (is-authorized-verifier tx-sender) (err err-unauthorized))
    (asserts! (is-eq current-status status-pending) (err err-invalid-status))
    (asserts! (not (is-report-expired report-id)) (err err-report-expired))
    (asserts! (is-none (map-get? report-verifications {report-id: report-id, verifier: tx-sender})) 
              (err err-already-verified))
    
    (map-set report-verifications 
      {report-id: report-id, verifier: tx-sender}
      {
        decision: decision,
        timestamp: block-height,
        notes-hash: notes-hash
      }
    )
    
    (let (
      (new-verification-count (if decision (+ verification-count u1) verification-count))
      (new-rejection-count (if decision rejection-count (+ rejection-count u1)))
      (threshold (var-get verification-threshold))
      (new-status 
        (if (>= new-verification-count threshold) 
          status-verified
          (if (>= new-rejection-count threshold) 
            status-rejected 
            current-status)
        )
      )
    )
      (map-set reports report-id 
        (merge report-data {
          verification-count: new-verification-count,
          rejection-count: new-rejection-count,
          status: new-status
        })
      )
      
      (update-verifier-reputation tx-sender (is-eq new-status status-verified))
      
      (ok new-status)
    )
  )
)

(define-public (claim-reward (report-id uint))
  (let (
    (report-data (unwrap! (map-get? reports report-id) (err err-not-found)))
    (submitter (get submitter report-data))
    (status (get status report-data))
    (reward-amount (get reward-amount report-data))
  )
    (asserts! (is-eq tx-sender submitter) (err err-unauthorized))
    (asserts! (is-eq status status-verified) (err err-invalid-status))
    (asserts! (is-none (map-get? reward-claims {report-id: report-id, claimer: tx-sender})) 
              (err err-already-verified))
    
    (map-set reward-claims 
      {report-id: report-id, claimer: tx-sender}
      {
        amount: reward-amount,
        claimed-at: block-height,
        claim-approved: true
      }
    )
    
    (map-set reports report-id 
      (merge report-data {status: status-rewarded})
    )
    
    (ok reward-amount)
  )
)

;; Admin Functions

(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) (err err-owner-only))
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) (err err-owner-only))
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (update-verification-threshold (new-threshold uint))
  (begin
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    (asserts! (and (>= new-threshold u1) (<= new-threshold u10)) err-invalid-threshold)
    (var-set verification-threshold new-threshold)
    (ok true)
  )
)

(define-public (add-report-category 
  (category (string-ascii 50)) 
  (min-severity uint) 
  (multiplier uint)
)
  (begin
    (asserts! (is-contract-owner tx-sender) (err err-owner-only))
    (map-set report-categories category {
      is-active: true,
      min-severity: min-severity,
      base-reward-multiplier: multiplier
    })
    (ok true)
  )
)
