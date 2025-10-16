;; crisis-campaign
;; Smart contract for managing crisis relief campaigns with verification and transparency

;; constants
(define-constant CONTRACT_ADMIN tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u200))
(define-constant ERR_CAMPAIGN_NOT_FOUND (err u201))
(define-constant ERR_CAMPAIGN_EXPIRED (err u202))
(define-constant ERR_CAMPAIGN_INACTIVE (err u203))
(define-constant ERR_INVALID_STATUS (err u204))
(define-constant ERR_INSUFFICIENT_VERIFICATION (err u205))
(define-constant ERR_INVALID_AMOUNT (err u206))
(define-constant ERR_ALREADY_EXISTS (err u207))
(define-constant CAMPAIGN_STATUS_PENDING u0)
(define-constant CAMPAIGN_STATUS_ACTIVE u1)
(define-constant CAMPAIGN_STATUS_COMPLETED u2)
(define-constant CAMPAIGN_STATUS_CANCELLED u3)
(define-constant CAMPAIGN_STATUS_EXPIRED u4)
(define-constant MIN_CAMPAIGN_DURATION u86400) ;; 1 day in seconds
(define-constant MAX_CAMPAIGN_DURATION u31536000) ;; 1 year in seconds

;; data vars
(define-data-var next-campaign-id uint u1)
(define-data-var total-active-campaigns uint u0)
(define-data-var verification-threshold uint u3) ;; Minimum verifications needed
(define-data-var admin-fee-rate uint u50) ;; 5% admin fee in basis points

;; data maps
;; Campaign metadata and status
(define-map campaigns
  { campaign-id: uint }
  {
    organizer: principal,
    title: (string-utf8 200),
    description: (string-utf8 1000),
    category: (string-utf8 50),
    location: (string-utf8 100),
    target-amount: uint,
    current-amount: uint,
    deadline: uint,
    created-at: uint,
    status: uint,
    verification-count: uint,
    evidence-hash: (string-utf8 128),
    beneficiary-address: principal,
    emergency-level: uint
  })

;; Campaign verification by trusted validators
(define-map campaign-verifications
  { campaign-id: uint, verifier: principal }
  {
    verified: bool,
    verification-time: uint,
    notes: (string-utf8 500),
    trust-score: uint
  })

;; Trusted verifiers list
(define-map trusted-verifiers
  { verifier: principal }
  {
    is-active: bool,
    verification-count: uint,
    trust-rating: uint,
    added-by: principal,
    added-at: uint
  })

;; Campaign updates and progress reports
(define-map campaign-updates
  { campaign-id: uint, update-id: uint }
  {
    update-text: (string-utf8 1000),
    media-hash: (optional (string-utf8 128)),
    timestamp: uint,
    amount-used: uint,
    beneficiaries-helped: uint
  })

;; Emergency response tracking
(define-map emergency-responses
  { campaign-id: uint }
  {
    response-time: uint,
    priority-level: uint,
    resources-deployed: uint,
    coordinator: principal,
    status: uint
  })

;; Impact metrics tracking
(define-map impact-metrics
  { campaign-id: uint }
  {
    people-helped: uint,
    resources-distributed: uint,
    recovery-percentage: uint,
    follow-up-needed: bool,
    success-rating: uint
  })

;; public functions

;; Create a new crisis relief campaign
(define-public (create-campaign 
  (title (string-utf8 200))
  (description (string-utf8 1000))
  (category (string-utf8 50))
  (location (string-utf8 100))
  (target-amount uint)
  (duration uint)
  (evidence-hash (string-utf8 128))
  (beneficiary-address principal)
  (emergency-level uint))
  (let (
    (campaign-id (var-get next-campaign-id))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (deadline (+ current-time duration))
  )
    (asserts! (> target-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (and (>= duration MIN_CAMPAIGN_DURATION) (<= duration MAX_CAMPAIGN_DURATION)) ERR_INVALID_AMOUNT)
    (asserts! (<= emergency-level u5) ERR_INVALID_AMOUNT) ;; Emergency level 1-5
    
    ;; Create the campaign
    (map-set campaigns
      { campaign-id: campaign-id }
      {
        organizer: tx-sender,
        title: title,
        description: description,
        category: category,
        location: location,
        target-amount: target-amount,
        current-amount: u0,
        deadline: deadline,
        created-at: current-time,
        status: CAMPAIGN_STATUS_PENDING,
        verification-count: u0,
        evidence-hash: evidence-hash,
        beneficiary-address: beneficiary-address,
        emergency-level: emergency-level
      })
    
    ;; Initialize impact metrics
    (map-set impact-metrics
      { campaign-id: campaign-id }
      {
        people-helped: u0,
        resources-distributed: u0,
        recovery-percentage: u0,
        follow-up-needed: true,
        success-rating: u0
      })
    
    ;; Update campaign counter
    (var-set next-campaign-id (+ campaign-id u1))
    
    (ok campaign-id)))

;; Verify a campaign (only trusted verifiers)
(define-public (verify-campaign (campaign-id uint) (notes (string-utf8 500)))
  (let (
    (campaign-data (unwrap! (map-get? campaigns { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    (verifier-data (unwrap! (map-get? trusted-verifiers { verifier: tx-sender }) ERR_NOT_AUTHORIZED))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (get is-active verifier-data) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status campaign-data) CAMPAIGN_STATUS_PENDING) ERR_INVALID_STATUS)
    
    ;; Record verification
    (map-set campaign-verifications
      { campaign-id: campaign-id, verifier: tx-sender }
      {
        verified: true,
        verification-time: current-time,
        notes: notes,
        trust-score: (get trust-rating verifier-data)
      })
    
    ;; Update campaign verification count
    (let (
      (new-verification-count (+ (get verification-count campaign-data) u1))
    )
      (map-set campaigns
        { campaign-id: campaign-id }
        (merge campaign-data {
          verification-count: new-verification-count,
          status: (if (>= new-verification-count (var-get verification-threshold))
                     CAMPAIGN_STATUS_ACTIVE
                     CAMPAIGN_STATUS_PENDING)
        }))
      
      ;; Update active campaign count if newly activated
      (if (and (>= new-verification-count (var-get verification-threshold))
               (is-eq (get status campaign-data) CAMPAIGN_STATUS_PENDING))
        (var-set total-active-campaigns (+ (var-get total-active-campaigns) u1))
        true)
      
      ;; Update verifier stats
      (map-set trusted-verifiers
        { verifier: tx-sender }
        (merge verifier-data {
          verification-count: (+ (get verification-count verifier-data) u1)
        }))
      
      (ok new-verification-count))))

;; Add a trusted verifier (admin only)
(define-public (add-trusted-verifier (verifier principal) (trust-rating uint))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_NOT_AUTHORIZED)
    (asserts! (<= trust-rating u100) ERR_INVALID_AMOUNT) ;; Trust rating 0-100
    
    (map-set trusted-verifiers
      { verifier: verifier }
      {
        is-active: true,
        verification-count: u0,
        trust-rating: trust-rating,
        added-by: tx-sender,
        added-at: current-time
      })
    
    (ok true)))

;; Update campaign progress
(define-public (update-campaign-progress 
  (campaign-id uint)
  (update-text (string-utf8 1000))
  (media-hash (optional (string-utf8 128)))
  (amount-used uint)
  (beneficiaries-helped uint)
  (update-id uint))
  (let (
    (campaign-data (unwrap! (map-get? campaigns { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender (get organizer campaign-data)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status campaign-data) CAMPAIGN_STATUS_ACTIVE) ERR_CAMPAIGN_INACTIVE)
    
    ;; Add campaign update
    (map-set campaign-updates
      { campaign-id: campaign-id, update-id: update-id }
      {
        update-text: update-text,
        media-hash: media-hash,
        timestamp: current-time,
        amount-used: amount-used,
        beneficiaries-helped: beneficiaries-helped
      })
    
    ;; Update impact metrics
    (let (
      (current-metrics (unwrap! (map-get? impact-metrics { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    )
      (map-set impact-metrics
        { campaign-id: campaign-id }
        (merge current-metrics {
          people-helped: (+ (get people-helped current-metrics) beneficiaries-helped),
          resources-distributed: (+ (get resources-distributed current-metrics) amount-used)
        }))
      
      (ok true))))

;; Complete a campaign
(define-public (complete-campaign (campaign-id uint) (success-rating uint))
  (let (
    (campaign-data (unwrap! (map-get? campaigns { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get organizer campaign-data)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status campaign-data) CAMPAIGN_STATUS_ACTIVE) ERR_CAMPAIGN_INACTIVE)
    (asserts! (<= success-rating u100) ERR_INVALID_AMOUNT)
    
    ;; Update campaign status
    (map-set campaigns
      { campaign-id: campaign-id }
      (merge campaign-data { status: CAMPAIGN_STATUS_COMPLETED }))
    
    ;; Update impact metrics with final rating
    (let (
      (current-metrics (unwrap! (map-get? impact-metrics { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    )
      (map-set impact-metrics
        { campaign-id: campaign-id }
        (merge current-metrics {
          success-rating: success-rating,
          recovery-percentage: (if (> (get current-amount campaign-data) u0)
                                 (/ (* (get current-amount campaign-data) u100) (get target-amount campaign-data))
                                 u0),
          follow-up-needed: (< success-rating u80)
        }))
      
      ;; Update active campaign count
      (var-set total-active-campaigns (- (var-get total-active-campaigns) u1))
      
      (ok true))))

;; Cancel a campaign (organizer only)
(define-public (cancel-campaign (campaign-id uint))
  (let (
    (campaign-data (unwrap! (map-get? campaigns { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get organizer campaign-data)) ERR_NOT_AUTHORIZED)
    (asserts! (not (is-eq (get status campaign-data) CAMPAIGN_STATUS_COMPLETED)) ERR_INVALID_STATUS)
    
    ;; Update campaign status
    (map-set campaigns
      { campaign-id: campaign-id }
      (merge campaign-data { status: CAMPAIGN_STATUS_CANCELLED }))
    
    ;; Update active campaign count if it was active
    (if (is-eq (get status campaign-data) CAMPAIGN_STATUS_ACTIVE)
      (var-set total-active-campaigns (- (var-get total-active-campaigns) u1))
      true)
    
    (ok true)))

;; read only functions

;; Get campaign details
(define-read-only (get-campaign (campaign-id uint))
  (map-get? campaigns { campaign-id: campaign-id }))

;; Get campaign verification details
(define-read-only (get-campaign-verification (campaign-id uint) (verifier principal))
  (map-get? campaign-verifications { campaign-id: campaign-id, verifier: verifier }))

;; Get trusted verifier info
(define-read-only (get-verifier-info (verifier principal))
  (map-get? trusted-verifiers { verifier: verifier }))

;; Get campaign update
(define-read-only (get-campaign-update (campaign-id uint) (update-id uint))
  (map-get? campaign-updates { campaign-id: campaign-id, update-id: update-id }))

;; Get campaign impact metrics
(define-read-only (get-impact-metrics (campaign-id uint))
  (map-get? impact-metrics { campaign-id: campaign-id }))

;; Get total active campaigns
(define-read-only (get-total-active-campaigns)
  (var-get total-active-campaigns))

;; Check if campaign is active
(define-read-only (is-campaign-active (campaign-id uint))
  (match (map-get? campaigns { campaign-id: campaign-id })
    campaign-data
    (let (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      (and 
        (is-eq (get status campaign-data) CAMPAIGN_STATUS_ACTIVE)
        (< current-time (get deadline campaign-data))))
    false))

;; Get campaign funding percentage
(define-read-only (get-funding-percentage (campaign-id uint))
  (match (map-get? campaigns { campaign-id: campaign-id })
    campaign-data
    (if (> (get target-amount campaign-data) u0)
      (/ (* (get current-amount campaign-data) u100) (get target-amount campaign-data))
      u0)
    u0))

;; Check if campaign needs emergency response
(define-read-only (needs-emergency-response (campaign-id uint))
  (match (map-get? campaigns { campaign-id: campaign-id })
    campaign-data
    (and 
      (>= (get emergency-level campaign-data) u4)
      (is-eq (get status campaign-data) CAMPAIGN_STATUS_ACTIVE))
    false))

;; Get verification threshold
(define-read-only (get-verification-threshold)
  (var-get verification-threshold))

;; private functions

;; Helper to check if campaign is expired
(define-private (is-expired (campaign-id uint))
  (match (map-get? campaigns { campaign-id: campaign-id })
    campaign-data
    (let (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      (> current-time (get deadline campaign-data)))
    true))

;; Helper to calculate campaign progress
(define-private (calculate-progress (current uint) (target uint))
  (if (> target u0)
    (let ((progress (/ (* current u100) target)))
      (if (> progress u100) u100 progress))
    u0))

