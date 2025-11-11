;; 340B Drug Pricing Compliance Manager Contract
;; Manages patient eligibility, covered entity tracking, duplicate discount prevention, and compliance auditing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-entity-not-found (err u101))
(define-constant err-patient-not-found (err u102))
(define-constant err-entity-already-exists (err u103))
(define-constant err-patient-already-exists (err u104))
(define-constant err-invalid-eligibility-status (err u105))
(define-constant err-certification-expired (err u106))
(define-constant err-claim-not-found (err u107))
(define-constant err-duplicate-claim-detected (err u108))
(define-constant err-claim-already-processed (err u109))
(define-constant err-audit-not-found (err u110))
(define-constant err-invalid-audit-status (err u111))

;; Data Variables
(define-data-var entity-nonce uint u0)
(define-data-var patient-nonce uint u0)
(define-data-var claim-nonce uint u0)
(define-data-var audit-nonce uint u0)

;; Data Maps

;; Covered Entities - Healthcare organizations eligible for 340B pricing
(define-map covered-entities
  { entity-id: uint }
  {
    entity-name: (string-ascii 100),
    entity-type: (string-ascii 50),
    administrator: principal,
    certification-date: uint,
    certification-expiry: uint,
    is-active: bool,
    compliance-status: (string-ascii 20),
    registered-at: uint
  }
)

;; Patients - Individuals eligible for 340B discounts
(define-map patients
  { patient-id: uint }
  {
    entity-id: uint,
    patient-hash: (buff 32),
    eligibility-status: (string-ascii 20),
    registered-by: principal,
    registered-at: uint,
    last-verified: uint,
    is-active: bool
  }
)

;; Claims - 340B discount claims submitted
(define-map claims
  { claim-id: uint }
  {
    entity-id: uint,
    patient-id: uint,
    prescription-hash: (buff 32),
    claim-amount: uint,
    ndc-code: (string-ascii 20),
    submitted-by: principal,
    submitted-at: uint,
    processed-at: (optional uint),
    status: (string-ascii 20),
    is-duplicate: bool
  }
)

;; Audits - Compliance audits for covered entities
(define-map audits
  { audit-id: uint }
  {
    entity-id: uint,
    auditor: principal,
    audit-type: (string-ascii 50),
    started-at: uint,
    completed-at: (optional uint),
    findings: (string-ascii 200),
    status: (string-ascii 20),
    compliance-score: uint
  }
)

;; Tracking maps
(define-map entity-claim-count { entity-id: uint } { count: uint })
(define-map patient-claim-count { patient-id: uint } { count: uint })
(define-map prescription-claims { prescription-hash: (buff 32) } { claim-id: uint, claimed: bool })

;; Private Functions

(define-private (is-entity-admin (entity-id uint) (caller principal))
  (match (map-get? covered-entities { entity-id: entity-id })
    entity (is-eq (get administrator entity) caller)
    false
  )
)

(define-private (is-entity-certified (entity-id uint))
  (match (map-get? covered-entities { entity-id: entity-id })
    entity 
      (and 
        (get is-active entity)
        (> (get certification-expiry entity) stacks-block-height)
      )
    false
  )
)

(define-private (increment-entity-claims (entity-id uint))
  (let
    (
      (current-count (default-to { count: u0 } (map-get? entity-claim-count { entity-id: entity-id })))
    )
    (map-set entity-claim-count 
      { entity-id: entity-id } 
      { count: (+ (get count current-count) u1) }
    )
  )
)

(define-private (increment-patient-claims (patient-id uint))
  (let
    (
      (current-count (default-to { count: u0 } (map-get? patient-claim-count { patient-id: patient-id })))
    )
    (map-set patient-claim-count 
      { patient-id: patient-id } 
      { count: (+ (get count current-count) u1) }
    )
  )
)

;; Public Functions - Covered Entity Management

(define-public (register-covered-entity 
  (entity-name (string-ascii 100))
  (entity-type (string-ascii 50))
  (administrator principal)
  (certification-expiry uint)
  )
  (let
    (
      (new-entity-id (+ (var-get entity-nonce) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-none (map-get? covered-entities { entity-id: new-entity-id })) err-entity-already-exists)
    
    (map-set covered-entities
      { entity-id: new-entity-id }
      {
        entity-name: entity-name,
        entity-type: entity-type,
        administrator: administrator,
        certification-date: stacks-block-height,
        certification-expiry: certification-expiry,
        is-active: true,
        compliance-status: "compliant",
        registered-at: stacks-block-height
      }
    )
    (var-set entity-nonce new-entity-id)
    (ok new-entity-id)
  )
)

(define-public (update-entity-status (entity-id uint) (new-status (string-ascii 20)))
  (let
    (
      (entity (unwrap! (map-get? covered-entities { entity-id: entity-id }) err-entity-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set covered-entities
      { entity-id: entity-id }
      (merge entity { compliance-status: new-status })
    )
    (ok true)
  )
)

(define-public (update-entity-certification (entity-id uint) (new-expiry uint))
  (let
    (
      (entity (unwrap! (map-get? covered-entities { entity-id: entity-id }) err-entity-not-found))
    )
    (asserts! 
      (or 
        (is-eq tx-sender contract-owner)
        (is-eq tx-sender (get administrator entity))
      ) 
      err-unauthorized
    )
    
    (map-set covered-entities
      { entity-id: entity-id }
      (merge entity { 
        certification-date: stacks-block-height,
        certification-expiry: new-expiry 
      })
    )
    (ok true)
  )
)

;; Public Functions - Patient Management

(define-public (register-patient 
  (entity-id uint)
  (patient-hash (buff 32))
  (eligibility-status (string-ascii 20))
  )
  (let
    (
      (new-patient-id (+ (var-get patient-nonce) u1))
      (entity (unwrap! (map-get? covered-entities { entity-id: entity-id }) err-entity-not-found))
    )
    (asserts! (is-entity-admin entity-id tx-sender) err-unauthorized)
    (asserts! (is-entity-certified entity-id) err-certification-expired)
    
    (map-set patients
      { patient-id: new-patient-id }
      {
        entity-id: entity-id,
        patient-hash: patient-hash,
        eligibility-status: eligibility-status,
        registered-by: tx-sender,
        registered-at: stacks-block-height,
        last-verified: stacks-block-height,
        is-active: true
      }
    )
    (var-set patient-nonce new-patient-id)
    (ok new-patient-id)
  )
)

(define-public (update-patient-eligibility 
  (patient-id uint) 
  (new-status (string-ascii 20))
  )
  (let
    (
      (patient (unwrap! (map-get? patients { patient-id: patient-id }) err-patient-not-found))
      (entity-id (get entity-id patient))
    )
    (asserts! (is-entity-admin entity-id tx-sender) err-unauthorized)
    
    (map-set patients
      { patient-id: patient-id }
      (merge patient { 
        eligibility-status: new-status,
        last-verified: stacks-block-height
      })
    )
    (ok true)
  )
)

(define-public (verify-patient-eligibility (patient-id uint))
  (let
    (
      (patient (unwrap! (map-get? patients { patient-id: patient-id }) err-patient-not-found))
      (entity-id (get entity-id patient))
    )
    (asserts! (is-entity-admin entity-id tx-sender) err-unauthorized)
    
    (map-set patients
      { patient-id: patient-id }
      (merge patient { last-verified: stacks-block-height })
    )
    (ok (get eligibility-status patient))
  )
)

;; Public Functions - Claims Processing

(define-public (submit-claim
  (entity-id uint)
  (patient-id uint)
  (prescription-hash (buff 32))
  (claim-amount uint)
  (ndc-code (string-ascii 20))
  )
  (let
    (
      (new-claim-id (+ (var-get claim-nonce) u1))
      (patient (unwrap! (map-get? patients { patient-id: patient-id }) err-patient-not-found))
      (entity (unwrap! (map-get? covered-entities { entity-id: entity-id }) err-entity-not-found))
      (existing-claim (map-get? prescription-claims { prescription-hash: prescription-hash }))
    )
    (asserts! (is-entity-admin entity-id tx-sender) err-unauthorized)
    (asserts! (is-entity-certified entity-id) err-certification-expired)
    (asserts! (is-eq (get entity-id patient) entity-id) err-unauthorized)
    (asserts! (get is-active patient) err-invalid-eligibility-status)
    (asserts! (is-none existing-claim) err-duplicate-claim-detected)
    
    (map-set claims
      { claim-id: new-claim-id }
      {
        entity-id: entity-id,
        patient-id: patient-id,
        prescription-hash: prescription-hash,
        claim-amount: claim-amount,
        ndc-code: ndc-code,
        submitted-by: tx-sender,
        submitted-at: stacks-block-height,
        processed-at: none,
        status: "submitted",
        is-duplicate: false
      }
    )
    
    (map-set prescription-claims
      { prescription-hash: prescription-hash }
      { claim-id: new-claim-id, claimed: true }
    )
    
    (increment-entity-claims entity-id)
    (increment-patient-claims patient-id)
    (var-set claim-nonce new-claim-id)
    (ok new-claim-id)
  )
)

(define-public (process-claim (claim-id uint) (approved bool))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-eq (get status claim) "submitted") err-claim-already-processed)
    
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        processed-at: (some stacks-block-height),
        status: (if approved "approved" "denied")
      })
    )
    (ok true)
  )
)

(define-public (check-duplicate-claim (prescription-hash (buff 32)))
  (ok (is-some (map-get? prescription-claims { prescription-hash: prescription-hash })))
)

;; Public Functions - Audit Management

(define-public (create-audit
  (entity-id uint)
  (audit-type (string-ascii 50))
  )
  (let
    (
      (new-audit-id (+ (var-get audit-nonce) u1))
      (entity (unwrap! (map-get? covered-entities { entity-id: entity-id }) err-entity-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set audits
      { audit-id: new-audit-id }
      {
        entity-id: entity-id,
        auditor: tx-sender,
        audit-type: audit-type,
        started-at: stacks-block-height,
        completed-at: none,
        findings: "",
        status: "in-progress",
        compliance-score: u0
      }
    )
    (var-set audit-nonce new-audit-id)
    (ok new-audit-id)
  )
)

(define-public (record-audit-finding
  (audit-id uint)
  (findings (string-ascii 200))
  )
  (let
    (
      (audit (unwrap! (map-get? audits { audit-id: audit-id }) err-audit-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-eq (get status audit) "in-progress") err-invalid-audit-status)
    
    (map-set audits
      { audit-id: audit-id }
      (merge audit { findings: findings })
    )
    (ok true)
  )
)

(define-public (resolve-audit
  (audit-id uint)
  (compliance-score uint)
  )
  (let
    (
      (audit (unwrap! (map-get? audits { audit-id: audit-id }) err-audit-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-eq (get status audit) "in-progress") err-invalid-audit-status)
    
    (map-set audits
      { audit-id: audit-id }
      (merge audit {
        completed-at: (some stacks-block-height),
        status: "completed",
        compliance-score: compliance-score
      })
    )
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-entity-info (entity-id uint))
  (ok (map-get? covered-entities { entity-id: entity-id }))
)

(define-read-only (get-patient-info (patient-id uint))
  (ok (map-get? patients { patient-id: patient-id }))
)

(define-read-only (get-claim-details (claim-id uint))
  (ok (map-get? claims { claim-id: claim-id }))
)

(define-read-only (get-audit-info (audit-id uint))
  (ok (map-get? audits { audit-id: audit-id }))
)

(define-read-only (get-entity-claim-count (entity-id uint))
  (ok (default-to { count: u0 } (map-get? entity-claim-count { entity-id: entity-id })))
)

(define-read-only (get-patient-claim-history (patient-id uint))
  (ok (default-to { count: u0 } (map-get? patient-claim-count { patient-id: patient-id })))
)

(define-read-only (get-contract-owner)
  (ok contract-owner)
)

(define-read-only (get-entity-nonce)
  (ok (var-get entity-nonce))
)

(define-read-only (get-patient-nonce)
  (ok (var-get patient-nonce))
)

(define-read-only (get-claim-nonce)
  (ok (var-get claim-nonce))
)

(define-read-only (get-audit-nonce)
  (ok (var-get audit-nonce))
)

;; title: 340b-compliance-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

