;; Clear Eclipse ID - Zero-Knowledge Identity & Reputation System
;; A simplified implementation for identity anchors and reputation management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-insufficient-reputation (err u105))

;; Data Variables
(define-data-var reputation-decay-rate uint u5) ;; 5% decay per period
(define-data-var min-verifier-stake uint u1000000) ;; 1 STX minimum

;; Data Maps
;; Identity Anchors - maps principal to their identity commitment
(define-map identity-anchors
    principal
    {
        commitment: (buff 32),
        reputation-score: uint,
        created-at: uint,
        last-updated: uint,
        is-active: bool
    }
)

;; Verifiers - authorized entities that can issue credentials
(define-map verifiers
    principal
    {
        stake-amount: uint,
        credentials-issued: uint,
        is-active: bool,
        registered-at: uint
    }
)

;; Credentials - verifiable attestations
(define-map credentials
    uint ;; credential-id
    {
        issuer: principal,
        subject: principal,
        credential-type: (string-ascii 50),
        merkle-root: (buff 32),
        issued-at: uint,
        expires-at: uint,
        is-revoked: bool
    }
)

;; Reputation Stakes - locked reputation for services
(define-map reputation-stakes
    {staker: principal, stake-id: uint}
    {
        amount: uint,
        locked-until: uint,
        is-active: bool
    }
)

;; Counter for credential IDs
(define-data-var credential-counter uint u0)
(define-data-var stake-counter uint u0)

;; Read-only functions

(define-read-only (get-identity-anchor (user principal))
    (ok (map-get? identity-anchors user))
)

(define-read-only (get-reputation-score (user principal))
    (ok (get reputation-score (default-to 
        {commitment: 0x00, reputation-score: u0, created-at: u0, last-updated: u0, is-active: false}
        (map-get? identity-anchors user)
    )))
)

(define-read-only (get-credential (credential-id uint))
    (ok (map-get? credentials credential-id))
)

(define-read-only (is-verifier (address principal))
    (ok (is-some (map-get? verifiers address)))
)

(define-read-only (get-verifier-info (address principal))
    (ok (map-get? verifiers address))
)

;; Public functions

;; Create identity anchor with cryptographic commitment
(define-public (create-identity-anchor (commitment (buff 32)))
    (let
        (
            (caller tx-sender)
            (current-block block-height)
        )
        (asserts! (is-none (map-get? identity-anchors caller)) err-already-exists)
        (ok (map-set identity-anchors caller {
            commitment: commitment,
            reputation-score: u0,
            created-at: current-block,
            last-updated: current-block,
            is-active: true
        }))
    )
)

;; Register as a verifier (requires stake)
(define-public (register-verifier (stake-amount uint))
    (let
        (
            (caller tx-sender)
        )
        (asserts! (>= stake-amount (var-get min-verifier-stake)) err-invalid-amount)
        (asserts! (is-none (map-get? verifiers caller)) err-already-exists)
        (try! (stx-transfer? stake-amount caller (as-contract tx-sender)))
        (ok (map-set verifiers caller {
            stake-amount: stake-amount,
            credentials-issued: u0,
            is-active: true,
            registered-at: block-height
        }))
    )
)

;; Issue credential (verifiers only)
(define-public (issue-credential 
    (subject principal)
    (credential-type (string-ascii 50))
    (merkle-root (buff 32))
    (validity-period uint))
    (let
        (
            (caller tx-sender)
            (credential-id (+ (var-get credential-counter) u1))
            (verifier-data (unwrap! (map-get? verifiers caller) err-unauthorized))
            (current-block block-height)
        )
        (asserts! (get is-active verifier-data) err-unauthorized)
        (asserts! (is-some (map-get? identity-anchors subject)) err-not-found)
        
        ;; Create credential
        (map-set credentials credential-id {
            issuer: caller,
            subject: subject,
            credential-type: credential-type,
            merkle-root: merkle-root,
            issued-at: current-block,
            expires-at: (+ current-block validity-period),
            is-revoked: false
        })
        
        ;; Update verifier stats
        (map-set verifiers caller 
            (merge verifier-data {credentials-issued: (+ (get credentials-issued verifier-data) u1)})
        )
        
        ;; Increment counter
        (var-set credential-counter credential-id)
        
        (ok credential-id)
    )
)

;; Add reputation to user (verifiers only)
(define-public (add-reputation (user principal) (amount uint))
    (let
        (
            (caller tx-sender)
            (verifier-data (unwrap! (map-get? verifiers caller) err-unauthorized))
            (user-data (unwrap! (map-get? identity-anchors user) err-not-found))
            (new-score (+ (get reputation-score user-data) amount))
        )
        (asserts! (get is-active verifier-data) err-unauthorized)
        (asserts! (get is-active user-data) err-not-found)
        
        (ok (map-set identity-anchors user 
            (merge user-data {
                reputation-score: new-score,
                last-updated: block-height
            })
        ))
    )
)

;; Stake reputation for access/services
(define-public (stake-reputation (amount uint) (lock-period uint))
    (let
        (
            (caller tx-sender)
            (stake-id (+ (var-get stake-counter) u1))
            (user-data (unwrap! (map-get? identity-anchors caller) err-not-found))
            (current-score (get reputation-score user-data))
        )
        (asserts! (get is-active user-data) err-not-found)
        (asserts! (>= current-score amount) err-insufficient-reputation)
        
        ;; Deduct reputation
        (map-set identity-anchors caller 
            (merge user-data {
                reputation-score: (- current-score amount),
                last-updated: block-height
            })
        )
        
        ;; Create stake
        (map-set reputation-stakes {staker: caller, stake-id: stake-id} {
            amount: amount,
            locked-until: (+ block-height lock-period),
            is-active: true
        })
        
        (var-set stake-counter stake-id)
        (ok stake-id)
    )
)

;; Unstake reputation after lock period
(define-public (unstake-reputation (stake-id uint))
    (let
        (
            (caller tx-sender)
            (stake-data (unwrap! (map-get? reputation-stakes {staker: caller, stake-id: stake-id}) err-not-found))
            (user-data (unwrap! (map-get? identity-anchors caller) err-not-found))
        )
        (asserts! (get is-active stake-data) err-not-found)
        (asserts! (>= block-height (get locked-until stake-data)) err-unauthorized)
        
        ;; Return reputation
        (map-set identity-anchors caller 
            (merge user-data {
                reputation-score: (+ (get reputation-score user-data) (get amount stake-data)),
                last-updated: block-height
            })
        )
        
        ;; Deactivate stake
        (map-set reputation-stakes {staker: caller, stake-id: stake-id}
            (merge stake-data {is-active: false})
        )
        
        (ok true)
    )
)

;; Revoke credential (issuer only)
(define-public (revoke-credential (credential-id uint))
    (let
        (
            (caller tx-sender)
            (credential-data (unwrap! (map-get? credentials credential-id) err-not-found))
        )
        (asserts! (is-eq caller (get issuer credential-data)) err-unauthorized)
        (asserts! (not (get is-revoked credential-data)) err-not-found)
        
        (ok (map-set credentials credential-id 
            (merge credential-data {is-revoked: true})
        ))
    )
)

;; Admin: Update decay rate
(define-public (set-decay-rate (new-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (var-set reputation-decay-rate new-rate))
    )
)

;; Admin: Update minimum verifier stake
(define-public (set-min-verifier-stake (new-amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (var-set min-verifier-stake new-amount))
    )
)
