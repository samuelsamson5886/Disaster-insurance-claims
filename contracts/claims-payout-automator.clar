;; Claims Payout Automator
;; Automated parametric insurance for natural disasters

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-policy (err u103))
(define-constant err-policy-expired (err u104))
(define-constant err-claim-exists (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-invalid-trigger (err u107))
(define-constant err-policy-inactive (err u108))

;; Data Variables
(define-data-var policy-nonce uint u0)
(define-data-var claim-nonce uint u0)
(define-data-var pool-balance uint u0)
(define-data-var reserve-ratio uint u20) ;; 20% reserve requirement

;; Policy Structure
(define-map policies
  { policy-id: uint }
  {
    holder: principal,
    coverage-amount: uint,
    premium-paid: uint,
    start-block: uint,
    end-block: uint,
    coverage-type: (string-ascii 20),
    geographic-zone: (string-ascii 50),
    is-active: bool,
    trigger-threshold: uint
  }
)

;; Claims Structure
(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    trigger-value: uint,
    trigger-block: uint,
    payout-amount: uint,
    is-settled: bool,
    oracle-verified: bool,
    settlement-block: uint
  }
)

;; Pool Contributions
(define-map pool-contributors
  { contributor: principal }
  { total-contributed: uint, share-percentage: uint }
)

;; Oracle Data
(define-map oracle-data
  { data-id: uint }
  {
    data-type: (string-ascii 30),
    value: uint,
    timestamp-block: uint,
    source: principal,
    verified: bool
  }
)

;; Oracle Authorization
(define-map authorized-oracles
  { oracle: principal }
  { is-authorized: bool }
)

(define-data-var oracle-nonce uint u0)

;; Read-only functions

(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (get-pool-balance)
  (ok (var-get pool-balance))
)

(define-read-only (get-oracle-data (data-id uint))
  (map-get? oracle-data { data-id: data-id })
)

(define-read-only (is-oracle-authorized (oracle principal))
  (default-to false (get is-authorized (map-get? authorized-oracles { oracle: oracle })))
)

(define-read-only (calculate-payout (policy-id uint) (trigger-value uint))
  (match (map-get? policies { policy-id: policy-id })
    policy
      (let
        (
          (threshold (get trigger-threshold policy))
          (coverage (get coverage-amount policy))
        )
        (if (>= trigger-value threshold)
          (ok coverage)
          (ok u0)
        )
      )
    err-not-found
  )
)

;; Private functions

(define-private (record-oracle-data (data-type (string-ascii 30)) (value uint) (source principal))
  (let
    (
      (data-id (var-get oracle-nonce))
    )
    (map-set oracle-data
      { data-id: data-id }
      {
        data-type: data-type,
        value: value,
        timestamp-block: stacks-block-height,
        source: source,
        verified: true
      }
    )
    (var-set oracle-nonce (+ data-id u1))
    data-id
  )
)

;; Public functions

(define-public (authorize-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles
      { oracle: oracle }
      { is-authorized: true }
    )
    (ok true)
  )
)

(define-public (contribute-to-pool (amount uint))
  (let
    (
      (current-contribution (default-to { total-contributed: u0, share-percentage: u0 } 
        (map-get? pool-contributors { contributor: tx-sender })))
    )
    (map-set pool-contributors
      { contributor: tx-sender }
      { 
        total-contributed: (+ (get total-contributed current-contribution) amount),
        share-percentage: u0 ;; Would calculate based on total pool
      }
    )
    (var-set pool-balance (+ (var-get pool-balance) amount))
    (ok true)
  )
)

(define-public (purchase-policy 
  (coverage-amount uint) 
  (premium uint) 
  (duration-blocks uint)
  (coverage-type (string-ascii 20))
  (geographic-zone (string-ascii 50))
  (trigger-threshold uint))
  (let
    (
      (policy-id (var-get policy-nonce))
    )
    (asserts! (> coverage-amount u0) err-invalid-policy)
    (asserts! (> premium u0) err-invalid-policy)
    (asserts! (> duration-blocks u0) err-invalid-policy)
    (map-set policies
      { policy-id: policy-id }
      {
        holder: tx-sender,
        coverage-amount: coverage-amount,
        premium-paid: premium,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        coverage-type: coverage-type,
        geographic-zone: geographic-zone,
        is-active: true,
        trigger-threshold: trigger-threshold
      }
    )
    (var-set policy-nonce (+ policy-id u1))
    (var-set pool-balance (+ (var-get pool-balance) premium))
    (ok policy-id)
  )
)

(define-public (submit-oracle-data (data-type (string-ascii 30)) (value uint))
  (begin
    (asserts! (is-oracle-authorized tx-sender) err-unauthorized)
    (ok (record-oracle-data data-type value tx-sender))
  )
)

(define-public (trigger-claim (policy-id uint) (trigger-value uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      (claim-id (var-get claim-nonce))
      (payout (unwrap! (calculate-payout policy-id trigger-value) err-invalid-trigger))
    )
    (asserts! (is-eq tx-sender (get holder policy)) err-unauthorized)
    (asserts! (get is-active policy) err-policy-inactive)
    (asserts! (<= stacks-block-height (get end-block policy)) err-policy-expired)
    (asserts! (>= trigger-value (get trigger-threshold policy)) err-invalid-trigger)
    (asserts! (<= payout (var-get pool-balance)) err-insufficient-funds)
    
    (map-set claims
      { claim-id: claim-id }
      {
        policy-id: policy-id,
        trigger-value: trigger-value,
        trigger-block: stacks-block-height,
        payout-amount: payout,
        is-settled: false,
        oracle-verified: false,
        settlement-block: u0
      }
    )
    (var-set claim-nonce (+ claim-id u1))
    (ok claim-id)
  )
)

(define-public (verify-and-settle-claim (claim-id uint) (oracle-data-id uint))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
      (oracle-info (unwrap! (map-get? oracle-data { data-id: oracle-data-id }) err-not-found))
      (policy (unwrap! (map-get? policies { policy-id: (get policy-id claim) }) err-not-found))
    )
    (asserts! (is-oracle-authorized tx-sender) err-unauthorized)
    (asserts! (not (get is-settled claim)) err-claim-exists)
    (asserts! (get verified oracle-info) err-invalid-trigger)
    (asserts! (>= (get value oracle-info) (get trigger-value claim)) err-invalid-trigger)
    
    ;; Update claim as verified and settled
    (map-set claims
      { claim-id: claim-id }
      (merge claim { 
        is-settled: true, 
        oracle-verified: true,
        settlement-block: stacks-block-height 
      })
    )
    
    ;; Deduct from pool
    (var-set pool-balance (- (var-get pool-balance) (get payout-amount claim)))
    
    ;; Mark policy as inactive after claim
    (map-set policies
      { policy-id: (get policy-id claim) }
      (merge policy { is-active: false })
    )
    
    (ok (get payout-amount claim))
  )
)

(define-public (cancel-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get holder policy)) err-unauthorized)
    (asserts! (get is-active policy) err-policy-inactive)
    (map-set policies
      { policy-id: policy-id }
      (merge policy { is-active: false })
    )
    (ok true)
  )
)

(define-public (update-trigger-threshold (policy-id uint) (new-threshold uint))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get holder policy)) err-unauthorized)
    (asserts! (get is-active policy) err-policy-inactive)
    (asserts! (> new-threshold u0) err-invalid-trigger)
    (map-set policies
      { policy-id: policy-id }
      (merge policy { trigger-threshold: new-threshold })
    )
    (ok true)
  )
)

(define-public (emergency-withdraw (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount (var-get pool-balance)) err-insufficient-funds)
    (var-set pool-balance (- (var-get pool-balance) amount))
    (ok amount)
  )
)

;; title: claims-payout-automator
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

