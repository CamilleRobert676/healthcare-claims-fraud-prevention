;; title: anonymised-claims-registry
;; version: 1.0.0
;; summary: Privacy-preserving healthcare claims registry for cross-organizational fraud detection
;; description: Stores anonymized claims data enabling pattern analysis without revealing patient identities

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-claim-exists (err u102))
(define-constant err-claim-not-found (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-provider-not-found (err u105))
(define-constant err-already-flagged (err u106))
(define-constant err-not-flagged (err u107))
(define-constant err-investigation-exists (err u108))

;; Status codes
(define-constant status-normal u0)
(define-constant status-flagged u1)
(define-constant status-under-investigation u2)
(define-constant status-cleared u3)

;; data vars
(define-data-var total-claims uint u0)
(define-data-var total-providers uint u0)
(define-data-var flagged-claims-count uint u0)
(define-data-var anomaly-threshold uint u100000) ;; Threshold in microtokens

;; data maps
;; Stores anonymized claim information
(define-map claims
  { claim-id: uint }
  {
    claim-hash: (buff 32),
    provider: principal,
    insurer: principal,
    amount: uint,
    timestamp: uint,
    treatment-code: (string-ascii 20),
    status: uint,
    flag-count: uint
  }
)

;; Tracks provider statistics for pattern analysis
(define-map provider-stats
  { provider: principal }
  {
    total-claims: uint,
    total-amount: uint,
    flagged-count: uint,
    first-claim-time: uint,
    last-claim-time: uint,
    average-claim-amount: uint
  }
)

;; Tracks insurer statistics
(define-map insurer-stats
  { insurer: principal }
  {
    total-claims-processed: uint,
    total-amount-processed: uint,
    claims-flagged: uint
  }
)

;; Treatment code frequency tracking for anomaly detection
(define-map treatment-frequency
  { treatment-code: (string-ascii 20), provider: principal }
  { count: uint, total-amount: uint }
)

;; Authorized organizations that can submit and flag claims
(define-map authorized-organizations
  { organization: principal }
  { authorized: bool, org-type: (string-ascii 20) }
)

;; Flagging records with reason codes
(define-map claim-flags
  { claim-id: uint, flagger: principal }
  {
    reason-code: (string-ascii 50),
    timestamp: uint,
    severity: uint
  }
)

;; Investigation tracking
(define-map investigations
  { claim-id: uint }
  {
    investigator: principal,
    opened-at: uint,
    status: (string-ascii 20),
    notes-hash: (buff 32)
  }
)

;; public functions

;; Initialize contract owner as first authorized organization
(define-public (authorize-organization (organization principal) (org-type (string-ascii 20)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-organizations
      { organization: organization }
      { authorized: true, org-type: org-type }
    ))
  )
)

;; Revoke organization authorization
(define-public (revoke-authorization (organization principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-organizations
      { organization: organization }
      { authorized: false, org-type: "" }
    ))
  )
)

;; Submit a new anonymized claim
(define-public (submit-claim 
    (claim-hash (buff 32))
    (provider principal)
    (amount uint)
    (treatment-code (string-ascii 20))
  )
  (let
    (
      (claim-id (+ (var-get total-claims) u1))
      (current-time burn-block-height)
    )
    (asserts! (is-authorized tx-sender) err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (is-none (map-get? claims { claim-id: claim-id })) err-claim-exists)
    
    ;; Store claim
    (map-set claims
      { claim-id: claim-id }
      {
        claim-hash: claim-hash,
        provider: provider,
        insurer: tx-sender,
        amount: amount,
        timestamp: current-time,
        treatment-code: treatment-code,
        status: status-normal,
        flag-count: u0
      }
    )
    
    ;; Update provider statistics
    (update-provider-stats provider amount current-time)
    
    ;; Update insurer statistics
    (update-insurer-stats tx-sender amount)
    
    ;; Update treatment frequency
    (update-treatment-frequency treatment-code provider amount)
    
    ;; Increment total claims
    (var-set total-claims claim-id)
    
    ;; Check for automatic anomaly flagging
    (if (> amount (var-get anomaly-threshold))
      (try! (flag-claim-internal claim-id "High amount anomaly" u5))
      true
    )
    
    (ok claim-id)
  )
)

;; Flag a claim as suspicious
(define-public (flag-claim (claim-id uint) (reason (string-ascii 50)) (severity uint))
  (begin
    (asserts! (is-authorized tx-sender) err-not-authorized)
    (asserts! (is-some (map-get? claims { claim-id: claim-id })) err-claim-not-found)
    (flag-claim-internal claim-id reason severity)
  )
)

;; Open an investigation
(define-public (open-investigation (claim-id uint) (notes-hash (buff 32)))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
    )
    (asserts! (is-authorized tx-sender) err-not-authorized)
    (asserts! (is-none (map-get? investigations { claim-id: claim-id })) err-investigation-exists)
    
    ;; Update claim status
    (map-set claims
      { claim-id: claim-id }
      (merge claim { status: status-under-investigation })
    )
    
    ;; Create investigation record
    (ok (map-set investigations
      { claim-id: claim-id }
      {
        investigator: tx-sender,
        opened-at: burn-block-height,
        status: "open",
        notes-hash: notes-hash
      }
    ))
  )
)

;; Clear a flagged claim
(define-public (clear-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
    )
    (asserts! (is-authorized tx-sender) err-not-authorized)
    (asserts! (> (get flag-count claim) u0) err-not-flagged)
    
    (ok (map-set claims
      { claim-id: claim-id }
      (merge claim { status: status-cleared, flag-count: u0 })
    ))
  )
)

;; Update anomaly detection threshold
(define-public (set-anomaly-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set anomaly-threshold new-threshold))
  )
)

;; read only functions

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; Get provider statistics
(define-read-only (get-provider-stats (provider principal))
  (map-get? provider-stats { provider: provider })
)

;; Get insurer statistics
(define-read-only (get-insurer-stats (insurer principal))
  (map-get? insurer-stats { insurer: insurer })
)

;; Get treatment frequency for provider
(define-read-only (get-treatment-frequency (treatment-code (string-ascii 20)) (provider principal))
  (map-get? treatment-frequency { treatment-code: treatment-code, provider: provider })
)

;; Check if organization is authorized
(define-read-only (is-authorized (organization principal))
  (default-to false
    (get authorized (map-get? authorized-organizations { organization: organization }))
  )
)

;; Get investigation details
(define-read-only (get-investigation (claim-id uint))
  (map-get? investigations { claim-id: claim-id })
)

;; Get claim flag details
(define-read-only (get-claim-flag (claim-id uint) (flagger principal))
  (map-get? claim-flags { claim-id: claim-id, flagger: flagger })
)

;; Get total system statistics
(define-read-only (get-system-stats)
  (ok {
    total-claims: (var-get total-claims),
    flagged-claims: (var-get flagged-claims-count),
    anomaly-threshold: (var-get anomaly-threshold)
  })
)

;; private functions

;; Internal function to flag a claim
(define-private (flag-claim-internal (claim-id uint) (reason (string-ascii 50)) (severity uint))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
      (new-flag-count (+ (get flag-count claim) u1))
    )
    ;; Update claim with flagged status
    (map-set claims
      { claim-id: claim-id }
      (merge claim { 
        status: status-flagged,
        flag-count: new-flag-count
      })
    )
    
    ;; Record flag details
    (map-set claim-flags
      { claim-id: claim-id, flagger: tx-sender }
      {
        reason-code: reason,
        timestamp: burn-block-height,
        severity: severity
      }
    )
    
    ;; Update flagged claims counter
    (var-set flagged-claims-count (+ (var-get flagged-claims-count) u1))
    
    (ok true)
  )
)

;; Update provider statistics
(define-private (update-provider-stats (provider principal) (amount uint) (timestamp uint))
  (let
    (
      (current-stats (default-to
        { total-claims: u0, total-amount: u0, flagged-count: u0, 
          first-claim-time: timestamp, last-claim-time: timestamp, average-claim-amount: u0 }
        (map-get? provider-stats { provider: provider })
      ))
      (new-total-claims (+ (get total-claims current-stats) u1))
      (new-total-amount (+ (get total-amount current-stats) amount))
      (new-average (/ new-total-amount new-total-claims))
    )
    (map-set provider-stats
      { provider: provider }
      {
        total-claims: new-total-claims,
        total-amount: new-total-amount,
        flagged-count: (get flagged-count current-stats),
        first-claim-time: (get first-claim-time current-stats),
        last-claim-time: timestamp,
        average-claim-amount: new-average
      }
    )
  )
)

;; Update insurer statistics
(define-private (update-insurer-stats (insurer principal) (amount uint))
  (let
    (
      (current-stats (default-to
        { total-claims-processed: u0, total-amount-processed: u0, claims-flagged: u0 }
        (map-get? insurer-stats { insurer: insurer })
      ))
    )
    (map-set insurer-stats
      { insurer: insurer }
      {
        total-claims-processed: (+ (get total-claims-processed current-stats) u1),
        total-amount-processed: (+ (get total-amount-processed current-stats) amount),
        claims-flagged: (get claims-flagged current-stats)
      }
    )
  )
)

;; Update treatment frequency tracking
(define-private (update-treatment-frequency (treatment-code (string-ascii 20)) (provider principal) (amount uint))
  (let
    (
      (current-freq (default-to
        { count: u0, total-amount: u0 }
        (map-get? treatment-frequency { treatment-code: treatment-code, provider: provider })
      ))
    )
    (map-set treatment-frequency
      { treatment-code: treatment-code, provider: provider }
      {
        count: (+ (get count current-freq) u1),
        total-amount: (+ (get total-amount current-freq) amount)
      }
    )
  )
)

