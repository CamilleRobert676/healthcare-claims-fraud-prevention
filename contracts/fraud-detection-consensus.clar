;; title: fraud-detection-consensus
;; version: 1.0.0
;; summary: Multi-organization consensus mechanism for healthcare fraud validation
;; description: Coordinates fraud detection across healthcare organizations with investigator networks and recovery mechanisms

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-authorized (err u201))
(define-constant err-case-exists (err u202))
(define-constant err-case-not-found (err u203))
(define-constant err-already-voted (err u204))
(define-constant err-case-closed (err u205))
(define-constant err-insufficient-votes (err u206))
(define-constant err-invalid-amount (err u207))
(define-constant err-not-investigator (err u208))
(define-constant err-appeal-exists (err u209))
(define-constant err-no-appeal (err u210))
(define-constant err-invalid-whistleblower (err u211))

;; Case status constants
(define-constant status-open u0)
(define-constant status-under-review u1)
(define-constant status-confirmed-fraud u2)
(define-constant status-dismissed u3)
(define-constant status-appealed u4)
(define-constant status-referred-prosecution u5)

;; Vote types
(define-constant vote-fraud u1)
(define-constant vote-legitimate u2)
(define-constant vote-needs-more-info u3)

;; Consensus thresholds
(define-constant min-votes-required u3)
(define-constant consensus-threshold u66) ;; 66% agreement required

;; data vars
(define-data-var total-cases uint u0)
(define-data-var confirmed-fraud-cases uint u0)
(define-data-var total-recovered-amount uint u0)
(define-data-var whistleblower-reward-pool uint u0)
(define-data-var min-reward-amount uint u1000)

;; data maps

;; Fraud investigation cases
(define-map fraud-cases
  { case-id: uint }
  {
    claim-id: uint,
    reporter: principal,
    suspect-provider: principal,
    alleged-amount: uint,
    evidence-hash: (buff 32),
    opened-at: uint,
    status: uint,
    vote-count: uint,
    fraud-votes: uint,
    legitimate-votes: uint
  }
)

;; Investigator registry
(define-map investigators
  { investigator: principal }
  {
    authorized: bool,
    cases-handled: uint,
    successful-cases: uint,
    organization: (string-ascii 50),
    registered-at: uint
  }
)

;; Organization participation tracking
(define-map organizations
  { organization: principal }
  {
    name: (string-ascii 50),
    cases-submitted: uint,
    votes-cast: uint,
    is-active: bool
  }
)

;; Vote records
(define-map case-votes
  { case-id: uint, voter: principal }
  {
    vote-type: uint,
    timestamp: uint,
    justification-hash: (buff 32)
  }
)

;; Evidence submissions
(define-map case-evidence
  { case-id: uint, submitter: principal, sequence: uint }
  {
    evidence-hash: (buff 32),
    description: (string-ascii 100),
    submitted-at: uint
  }
)

;; Appeals tracking
(define-map appeals
  { case-id: uint }
  {
    appellant: principal,
    filed-at: uint,
    reason-hash: (buff 32),
    status: (string-ascii 20),
    reviewed-by: (optional principal)
  }
)

;; Prosecution referrals
(define-map prosecution-referrals
  { case-id: uint }
  {
    referred-at: uint,
    authority: (string-ascii 50),
    case-file-hash: (buff 32),
    status: (string-ascii 20)
  }
)

;; Whistleblower rewards
(define-map whistleblower-rewards
  { case-id: uint }
  {
    whistleblower: principal,
    reward-amount: uint,
    paid-at: uint,
    case-value: uint
  }
)

;; Recovery tracking
(define-map recovery-records
  { case-id: uint }
  {
    recovered-amount: uint,
    recovery-date: uint,
    method: (string-ascii 50),
    distributed: bool
  }
)

;; public functions

;; Register as an investigator
(define-public (register-investigator (organization-name (string-ascii 50)))
  (begin
    (asserts! (is-none (map-get? investigators { investigator: tx-sender })) err-case-exists)
    (ok (map-set investigators
      { investigator: tx-sender }
      {
        authorized: true,
        cases-handled: u0,
        successful-cases: u0,
        organization: organization-name,
        registered-at: burn-block-height
      }
    ))
  )
)

;; Register an organization
(define-public (register-organization (name (string-ascii 50)))
  (begin
    (ok (map-set organizations
      { organization: tx-sender }
      {
        name: name,
        cases-submitted: u0,
        votes-cast: u0,
        is-active: true
      }
    ))
  )
)

;; Open a fraud investigation case
(define-public (open-case
    (claim-id uint)
    (suspect-provider principal)
    (alleged-amount uint)
    (evidence-hash (buff 32))
  )
  (let
    (
      (case-id (+ (var-get total-cases) u1))
    )
    (asserts! (> alleged-amount u0) err-invalid-amount)
    (asserts! (is-investigator tx-sender) err-not-investigator)
    
    ;; Create case
    (map-set fraud-cases
      { case-id: case-id }
      {
        claim-id: claim-id,
        reporter: tx-sender,
        suspect-provider: suspect-provider,
        alleged-amount: alleged-amount,
        evidence-hash: evidence-hash,
        opened-at: burn-block-height,
        status: status-open,
        vote-count: u0,
        fraud-votes: u0,
        legitimate-votes: u0
      }
    )
    
    ;; Update total cases
    (var-set total-cases case-id)
    
    ;; Update organization stats
    (update-org-cases-submitted tx-sender)
    
    (ok case-id)
  )
)

;; Submit additional evidence
(define-public (submit-evidence
    (case-id uint)
    (evidence-hash (buff 32))
    (description (string-ascii 100))
  )
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
    )
    (asserts! (is-investigator tx-sender) err-not-investigator)
    (asserts! (< (get status case-data) status-confirmed-fraud) err-case-closed)
    
    ;; Store evidence (using vote-count as sequence number for simplicity)
    (ok (map-set case-evidence
      { case-id: case-id, submitter: tx-sender, sequence: (get vote-count case-data) }
      {
        evidence-hash: evidence-hash,
        description: description,
        submitted-at: burn-block-height
      }
    ))
  )
)

;; Vote on a fraud case
(define-public (vote-on-case
    (case-id uint)
    (vote-type uint)
    (justification-hash (buff 32))
  )
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
      (has-voted (is-some (map-get? case-votes { case-id: case-id, voter: tx-sender })))
    )
    (asserts! (is-investigator tx-sender) err-not-investigator)
    (asserts! (not has-voted) err-already-voted)
    (asserts! (< (get status case-data) status-confirmed-fraud) err-case-closed)
    
    ;; Record vote
    (map-set case-votes
      { case-id: case-id, voter: tx-sender }
      {
        vote-type: vote-type,
        timestamp: burn-block-height,
        justification-hash: justification-hash
      }
    )
    
    ;; Update case vote counts
    (let
      (
        (new-vote-count (+ (get vote-count case-data) u1))
        (new-fraud-votes (if (is-eq vote-type vote-fraud) 
                           (+ (get fraud-votes case-data) u1)
                           (get fraud-votes case-data)))
        (new-legitimate-votes (if (is-eq vote-type vote-legitimate)
                                (+ (get legitimate-votes case-data) u1)
                                (get legitimate-votes case-data)))
      )
      (map-set fraud-cases
        { case-id: case-id }
        (merge case-data {
          vote-count: new-vote-count,
          fraud-votes: new-fraud-votes,
          legitimate-votes: new-legitimate-votes,
          status: status-under-review
        })
      )
      
      ;; Check if consensus reached
      (if (>= new-vote-count min-votes-required)
        (try! (evaluate-consensus case-id new-vote-count new-fraud-votes new-legitimate-votes))
        true
      )
    )
    
    ;; Update organization vote count
    (update-org-votes-cast tx-sender)
    
    (ok true)
  )
)

;; File an appeal
(define-public (file-appeal (case-id uint) (reason-hash (buff 32)))
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
    )
    (asserts! (is-eq tx-sender (get suspect-provider case-data)) err-not-authorized)
    (asserts! (is-eq (get status case-data) status-confirmed-fraud) err-case-closed)
    (asserts! (is-none (map-get? appeals { case-id: case-id })) err-appeal-exists)
    
    ;; Create appeal
    (map-set appeals
      { case-id: case-id }
      {
        appellant: tx-sender,
        filed-at: burn-block-height,
        reason-hash: reason-hash,
        status: "pending",
        reviewed-by: none
      }
    )
    
    ;; Update case status
    (ok (map-set fraud-cases
      { case-id: case-id }
      (merge case-data { status: status-appealed })
    ))
  )
)

;; Refer case to prosecution
(define-public (refer-to-prosecution
    (case-id uint)
    (authority (string-ascii 50))
    (case-file-hash (buff 32))
  )
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
    )
    (asserts! (is-investigator tx-sender) err-not-investigator)
    (asserts! (is-eq (get status case-data) status-confirmed-fraud) err-case-closed)
    
    (map-set prosecution-referrals
      { case-id: case-id }
      {
        referred-at: burn-block-height,
        authority: authority,
        case-file-hash: case-file-hash,
        status: "referred"
      }
    )
    
    (ok (map-set fraud-cases
      { case-id: case-id }
      (merge case-data { status: status-referred-prosecution })
    ))
  )
)

;; Record recovery of fraudulent funds
(define-public (record-recovery
    (case-id uint)
    (recovered-amount uint)
    (method (string-ascii 50))
  )
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status case-data) status-confirmed-fraud) err-case-closed)
    
    (map-set recovery-records
      { case-id: case-id }
      {
        recovered-amount: recovered-amount,
        recovery-date: burn-block-height,
        method: method,
        distributed: false
      }
    )
    
    ;; Update total recovered
    (var-set total-recovered-amount (+ (var-get total-recovered-amount) recovered-amount))
    
    ;; Calculate and set aside whistleblower reward (10% of recovered amount)
    (let ((reward (/ recovered-amount u10)))
      (if (> reward (var-get min-reward-amount))
        (begin
          (var-set whistleblower-reward-pool (+ (var-get whistleblower-reward-pool) reward))
          (try! (process-whistleblower-reward case-id reward))
        )
        true
      )
    )
    
    (ok true)
  )
)

;; read only functions

;; Get case details
(define-read-only (get-case (case-id uint))
  (map-get? fraud-cases { case-id: case-id })
)

;; Get investigator info
(define-read-only (get-investigator (investigator principal))
  (map-get? investigators { investigator: investigator })
)

;; Get organization info
(define-read-only (get-organization (organization principal))
  (map-get? organizations { organization: organization })
)

;; Get vote details
(define-read-only (get-vote (case-id uint) (voter principal))
  (map-get? case-votes { case-id: case-id, voter: voter })
)

;; Get appeal details
(define-read-only (get-appeal (case-id uint))
  (map-get? appeals { case-id: case-id })
)

;; Get recovery record
(define-read-only (get-recovery (case-id uint))
  (map-get? recovery-records { case-id: case-id })
)

;; Get whistleblower reward
(define-read-only (get-whistleblower-reward (case-id uint))
  (map-get? whistleblower-rewards { case-id: case-id })
)

;; Check if address is investigator
(define-read-only (is-investigator (address principal))
  (default-to false
    (get authorized (map-get? investigators { investigator: address }))
  )
)

;; Get system statistics
(define-read-only (get-system-stats)
  (ok {
    total-cases: (var-get total-cases),
    confirmed-fraud: (var-get confirmed-fraud-cases),
    total-recovered: (var-get total-recovered-amount),
    reward-pool: (var-get whistleblower-reward-pool)
  })
)

;; private functions

;; Evaluate if consensus is reached
(define-private (evaluate-consensus (case-id uint) (total-votes uint) (fraud-votes uint) (legitimate-votes uint))
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
      (fraud-percentage (/ (* fraud-votes u100) total-votes))
      (legitimate-percentage (/ (* legitimate-votes u100) total-votes))
    )
    (if (>= fraud-percentage consensus-threshold)
      ;; Consensus for fraud
      (begin
        (map-set fraud-cases
          { case-id: case-id }
          (merge case-data { status: status-confirmed-fraud })
        )
        (var-set confirmed-fraud-cases (+ (var-get confirmed-fraud-cases) u1))
        (ok true)
      )
      (if (>= legitimate-percentage consensus-threshold)
        ;; Consensus for legitimate
        (begin
          (map-set fraud-cases
            { case-id: case-id }
            (merge case-data { status: status-dismissed })
          )
          (ok true)
        )
        ;; No consensus yet
        (ok false)
      )
    )
  )
)

;; Update organization case submission count
(define-private (update-org-cases-submitted (org principal))
  (let
    (
      (org-data (default-to
        { name: "", cases-submitted: u0, votes-cast: u0, is-active: true }
        (map-get? organizations { organization: org })
      ))
    )
    (map-set organizations
      { organization: org }
      (merge org-data { cases-submitted: (+ (get cases-submitted org-data) u1) })
    )
  )
)

;; Update organization votes cast
(define-private (update-org-votes-cast (org principal))
  (let
    (
      (org-data (default-to
        { name: "", cases-submitted: u0, votes-cast: u0, is-active: true }
        (map-get? organizations { organization: org })
      ))
    )
    (map-set organizations
      { organization: org }
      (merge org-data { votes-cast: (+ (get votes-cast org-data) u1) })
    )
  )
)

;; Process whistleblower reward
(define-private (process-whistleblower-reward (case-id uint) (reward-amount uint))
  (let
    (
      (case-data (unwrap! (map-get? fraud-cases { case-id: case-id }) err-case-not-found))
      (whistleblower (get reporter case-data))
    )
    (map-set whistleblower-rewards
      { case-id: case-id }
      {
        whistleblower: whistleblower,
        reward-amount: reward-amount,
        paid-at: burn-block-height,
        case-value: (get alleged-amount case-data)
      }
    )
    (ok true)
  )
)

