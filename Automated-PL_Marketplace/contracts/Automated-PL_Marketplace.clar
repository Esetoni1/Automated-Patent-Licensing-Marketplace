;; Automated Patent Licensing Marketplace Smart Contract
;; Enables patent owners to list their patents and license them automatically

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-price (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-expired (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-self-license (err u108))
(define-constant err-already-licensed (err u109))

;; Data Variables
(define-data-var next-patent-id uint u1)
(define-data-var next-license-id uint u1)
(define-data-var platform-fee-percent uint u250) ;; 2.5%
(define-data-var dispute-resolution-period uint u144) ;; ~1 day in blocks

;; Patent Status
(define-constant status-active u1)
(define-constant status-expired u2)
(define-constant status-suspended u3)

;; License Status  
(define-constant license-active u1)
(define-constant license-expired u2)
(define-constant license-disputed u3)
(define-constant license-terminated u4)

;; Helper function to get current block height
(define-read-only (get-current-block-height)
  stacks-block-height
)

;; Data Maps
(define-map patents 
  uint 
  {
    owner: principal,
    title: (string-ascii 256),
    description: (string-ascii 1024),
    patent-number: (string-ascii 64),
    filing-date: uint,
    expiry-date: uint,
    license-price: uint,
    royalty-rate: uint, ;; basis points (e.g., 500 = 5%)
    exclusive: bool,
    status: uint,
    created-at: uint
  }
)

(define-map licenses
  uint
  {
    patent-id: uint,
    licensee: principal,
    licensor: principal,
    license-fee: uint,
    royalty-rate: uint,
    start-date: uint,
    end-date: uint,
    exclusive: bool,
    status: uint,
    total-royalties-paid: uint,
    created-at: uint
  }
)

(define-map patent-licenses 
  {patent-id: uint, licensee: principal}
  uint ;; license-id
)

(define-map user-patents principal (list 100 uint))
(define-map user-licenses principal (list 100 uint))
(define-map royalty-payments 
  {license-id: uint, payment-id: uint}
  {
    amount: uint,
    timestamp: uint,
    block-height: uint
  }
)

(define-map disputes
  uint ;; license-id
  {
    initiator: principal,
    reason: (string-ascii 512),
    status: uint,
    created-at: uint,
    resolved-at: (optional uint)
  }
)

;; Revenue tracking
(define-map platform-revenue principal uint)

;; Read-only functions
(define-read-only (get-patent (patent-id uint))
  (map-get? patents patent-id)
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses license-id)
)

(define-read-only (get-user-patents (user principal))
  (default-to (list) (map-get? user-patents user))
)

(define-read-only (get-user-licenses (user principal))
  (default-to (list) (map-get? user-licenses user))
)

(define-read-only (get-patent-license (patent-id uint) (licensee principal))
  (map-get? patent-licenses {patent-id: patent-id, licensee: licensee})
)

(define-read-only (get-platform-fee-percent)
  (var-get platform-fee-percent)
)

(define-read-only (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-percent)) u10000)
)

(define-read-only (get-dispute (license-id uint))
  (map-get? disputes license-id)
)

;; Check if patent is expired
(define-read-only (is-patent-expired (patent-id uint))
  (match (map-get? patents patent-id)
    patent (<= (get expiry-date patent) stacks-block-height)
    true ;; Patent not found, consider expired
  )
)

;; Check if license is expired
(define-read-only (is-license-expired (license-id uint))
  (match (map-get? licenses license-id)
    license (<= (get end-date license) stacks-block-height)
    true ;; License not found, consider expired
  )
)

;; Patent Management Functions
(define-public (register-patent 
  (title (string-ascii 256))
  (description (string-ascii 1024))
  (patent-number (string-ascii 64))
  (filing-date uint)
  (expiry-date uint)
  (license-price uint)
  (royalty-rate uint)
  (exclusive bool)
)
  (let 
    (
      (patent-id (var-get next-patent-id))
      (current-patents (get-user-patents tx-sender))
      (current-height stacks-block-height)
    )
    (asserts! (> license-price u0) err-invalid-price)
    (asserts! (<= royalty-rate u10000) err-invalid-price) ;; Max 100%
    (asserts! (> expiry-date current-height) err-expired)
    
    (map-set patents patent-id
      {
        owner: tx-sender,
        title: title,
        description: description,
        patent-number: patent-number,
        filing-date: filing-date,
        expiry-date: expiry-date,
        license-price: license-price,
        royalty-rate: royalty-rate,
        exclusive: exclusive,
        status: status-active,
        created-at: current-height
      }
    )
    
    (map-set user-patents tx-sender 
      (unwrap! (as-max-len? (append current-patents patent-id) u100) err-not-found)
    )
    
    (var-set next-patent-id (+ patent-id u1))
    (ok patent-id)
  )
)

(define-public (update-patent-price (patent-id uint) (new-price uint))
  (let ((patent (unwrap! (map-get? patents patent-id) err-not-found)))
    (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-price)
    (asserts! (is-eq (get status patent) status-active) err-invalid-status)
    
    (map-set patents patent-id 
      (merge patent {license-price: new-price})
    )
    (ok true)
  )
)

(define-public (suspend-patent (patent-id uint))
  (let ((patent (unwrap! (map-get? patents patent-id) err-not-found)))
    (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
    
    (map-set patents patent-id 
      (merge patent {status: status-suspended})
    )
    (ok true)
  )
)

(define-public (reactivate-patent (patent-id uint))
  (let ((patent (unwrap! (map-get? patents patent-id) err-not-found)))
    (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
    (asserts! (is-eq (get status patent) status-suspended) err-invalid-status)
    (asserts! (> (get expiry-date patent) stacks-block-height) err-expired)
    
    (map-set patents patent-id 
      (merge patent {status: status-active})
    )
    (ok true)
  )
)

;; Licensing Functions
(define-public (purchase-license (patent-id uint) (duration-blocks uint))
  (let 
    (
      (patent (unwrap! (map-get? patents patent-id) err-not-found))
      (license-id (var-get next-license-id))
      (license-fee (get license-price patent))
      (platform-fee (calculate-platform-fee license-fee))
      (licensor-payment (- license-fee platform-fee))
      (current-height stacks-block-height)
      (end-date (+ current-height duration-blocks))
      (current-licenses (get-user-licenses tx-sender))
      (existing-license (get-patent-license patent-id tx-sender))
    )
    
    ;; Validation checks
    (asserts! (is-eq (get status patent) status-active) err-invalid-status)
    (asserts! (> (get expiry-date patent) current-height) err-expired)
    (asserts! (not (is-eq tx-sender (get owner patent))) err-self-license)
    (asserts! (is-none existing-license) err-already-licensed)
    (asserts! (> duration-blocks u0) err-invalid-price)
    (asserts! (>= (stx-get-balance tx-sender) license-fee) err-insufficient-funds)
    
    ;; Transfer payment
    (try! (stx-transfer? licensor-payment tx-sender (get owner patent)))
    (try! (stx-transfer? platform-fee tx-sender contract-owner))
    
    ;; Create license
    (map-set licenses license-id
      {
        patent-id: patent-id,
        licensee: tx-sender,
        licensor: (get owner patent),
        license-fee: license-fee,
        royalty-rate: (get royalty-rate patent),
        start-date: current-height,
        end-date: end-date,
        exclusive: (get exclusive patent),
        status: license-active,
        total-royalties-paid: u0,
        created-at: current-height
      }
    )
    
    ;; Update mappings
    (map-set patent-licenses 
      {patent-id: patent-id, licensee: tx-sender} 
      license-id
    )
    
    (map-set user-licenses tx-sender 
      (unwrap! (as-max-len? (append current-licenses license-id) u100) err-not-found)
    )
    
    (var-set next-license-id (+ license-id u1))
    (ok license-id)
  )
)

(define-public (pay-royalty (license-id uint) (amount uint))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
      (platform-fee (calculate-platform-fee amount))
      (licensor-payment (- amount platform-fee))
    )
    
    (asserts! (is-eq tx-sender (get licensee license)) err-unauthorized)
    (asserts! (is-eq (get status license) license-active) err-invalid-status)
    (asserts! (> (get end-date license) stacks-block-height) err-expired)
    (asserts! (>= (stx-get-balance tx-sender) amount) err-insufficient-funds)
    
    ;; Transfer royalty payment
    (try! (stx-transfer? licensor-payment tx-sender (get licensor license)))
    (try! (stx-transfer? platform-fee tx-sender contract-owner))
    
    ;; Update license with total royalties paid
    (map-set licenses license-id 
      (merge license 
        {total-royalties-paid: (+ (get total-royalties-paid license) amount)}
      )
    )
    
    (ok true)
  )
)

(define-public (renew-license (license-id uint) (additional-blocks uint))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
      (patent (unwrap! (map-get? patents (get patent-id license)) err-not-found))
      (renewal-fee (get license-price patent))
      (platform-fee (calculate-platform-fee renewal-fee))
      (licensor-payment (- renewal-fee platform-fee))
      (new-end-date (+ (get end-date license) additional-blocks))
    )
    
    (asserts! (is-eq tx-sender (get licensee license)) err-unauthorized)
    (asserts! (is-eq (get status license) license-active) err-invalid-status)
    (asserts! (< new-end-date (get expiry-date patent)) err-expired)
    (asserts! (>= (stx-get-balance tx-sender) renewal-fee) err-insufficient-funds)
    
    ;; Transfer renewal payment
    (try! (stx-transfer? licensor-payment tx-sender (get licensor license)))
    (try! (stx-transfer? platform-fee tx-sender contract-owner))
    
    ;; Update license end date
    (map-set licenses license-id 
      (merge license {end-date: new-end-date})
    )
    
    (ok true)
  )
)

;; Dispute Resolution
(define-public (initiate-dispute (license-id uint) (reason (string-ascii 512)))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
    )
    
    (asserts! 
      (or 
        (is-eq tx-sender (get licensee license))
        (is-eq tx-sender (get licensor license))
      ) 
      err-unauthorized
    )
    (asserts! (is-eq (get status license) license-active) err-invalid-status)
    (asserts! (is-none (map-get? disputes license-id)) err-already-exists)
    
    ;; Update license status to disputed
    (map-set licenses license-id 
      (merge license {status: license-disputed})
    )
    
    ;; Create dispute record
    (map-set disputes license-id
      {
        initiator: tx-sender,
        reason: reason,
        status: license-disputed,
        created-at: stacks-block-height,
        resolved-at: none
      }
    )
    
    (ok true)
  )
)

(define-public (resolve-dispute (license-id uint) (resolution uint))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
      (dispute (unwrap! (map-get? disputes license-id) err-not-found))
    )
    
    ;; Only contract owner can resolve disputes
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status license) license-disputed) err-invalid-status)
    
    ;; Update license status based on resolution
    (map-set licenses license-id 
      (merge license {status: resolution})
    )
    
    ;; Mark dispute as resolved
    (map-set disputes license-id
      (merge dispute 
        {
          status: resolution,
          resolved-at: (some stacks-block-height)
        }
      )
    )
    
    (ok true)
  )
)

;; Administrative Functions
(define-public (set-platform-fee (new-fee-percent uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee-percent u1000) err-invalid-price) ;; Max 10%
    (var-set platform-fee-percent new-fee-percent)
    (ok true)
  )
)

(define-public (withdraw-platform-revenue)
  (let 
    (
      (contract-balance (stx-get-balance (as-contract tx-sender)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> contract-balance u0) err-insufficient-funds)
    
    (try! (as-contract (stx-transfer? contract-balance tx-sender contract-owner)))
    (ok contract-balance)
  )
)

;; Emergency functions
(define-public (emergency-suspend-license (license-id uint))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set licenses license-id 
      (merge license {status: license-terminated})
    )
    (ok true)
  )
)

;; Automated expiry check (can be called by anyone)
(define-public (expire-license (license-id uint))
  (let 
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
    )
    (asserts! (is-eq (get status license) license-active) err-invalid-status)
    (asserts! (<= (get end-date license) stacks-block-height) err-invalid-status)
    
    (map-set licenses license-id 
      (merge license {status: license-expired})
    )
    (ok true)
  )
)

(define-public (expire-patent (patent-id uint))
  (let 
    (
      (patent (unwrap! (map-get? patents patent-id) err-not-found))
    )
    (asserts! (is-eq (get status patent) status-active) err-invalid-status)
    (asserts! (<= (get expiry-date patent) stacks-block-height) err-invalid-status)
    
    (map-set patents patent-id 
      (merge patent {status: status-expired})
    )
    (ok true)
  )
)

;; Initialize contract
(begin
  (var-set next-patent-id u1)
  (var-set next-license-id u1)
)