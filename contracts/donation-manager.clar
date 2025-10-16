;; donation-manager
;; Smart contract for managing crisis relief donations with transparency and accountability

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INVALID_AMOUNT (err u101))
(define-constant ERR_CAMPAIGN_NOT_FOUND (err u102))
(define-constant ERR_CAMPAIGN_CLOSED (err u103))
(define-constant ERR_INSUFFICIENT_FUNDS (err u104))
(define-constant ERR_REFUND_NOT_ELIGIBLE (err u105))
(define-constant ERR_ALREADY_REFUNDED (err u106))
(define-constant MIN_DONATION_AMOUNT u1000) ;; Minimum donation of 0.001 STX

;; data vars
(define-data-var total-donations uint u0)
(define-data-var total-campaigns uint u0)
(define-data-var contract-fee-rate uint u25) ;; 2.5% fee in basis points

;; data maps
;; Campaign donation tracking
(define-map campaign-donations
  { campaign-id: uint }
  { 
    total-raised: uint,
    donor-count: uint,
    is-active: bool,
    organizer: principal,
    goal-amount: uint,
    deadline: uint,
    withdrawn-amount: uint
  })

;; Individual donor contributions per campaign
(define-map donor-contributions
  { donor: principal, campaign-id: uint }
  {
    amount: uint,
    donation-time: uint,
    is-refunded: bool
  })

;; Donor donation history
(define-map donor-history
  { donor: principal }
  {
    total-donated: uint,
    campaign-count: uint,
    last-donation-time: uint
  })

;; Campaign organizer tracking
(define-map organizer-campaigns
  { organizer: principal, campaign-id: uint }
  {
    is-verified: bool,
    creation-time: uint
  })

;; Withdrawal requests
(define-map withdrawal-requests
  { campaign-id: uint, request-id: uint }
  {
    amount: uint,
    requester: principal,
    is-approved: bool,
    request-time: uint,
    approval-time: (optional uint)
  })

;; public functions

;; Create a new donation campaign
(define-public (create-campaign (goal-amount uint) (deadline uint) (description (string-utf8 500)))
  (let (
    (campaign-id (+ (var-get total-campaigns) u1))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (> goal-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> deadline current-time) ERR_INVALID_AMOUNT)
    
    ;; Initialize campaign donation tracking
    (map-set campaign-donations
      { campaign-id: campaign-id }
      {
        total-raised: u0,
        donor-count: u0,
        is-active: true,
        organizer: tx-sender,
        goal-amount: goal-amount,
        deadline: deadline,
        withdrawn-amount: u0
      })
    
    ;; Track organizer campaign
    (map-set organizer-campaigns
      { organizer: tx-sender, campaign-id: campaign-id }
      {
        is-verified: false,
        creation-time: current-time
      })
    
    ;; Update total campaigns
    (var-set total-campaigns campaign-id)
    
    (ok campaign-id)))

;; Make a donation to a specific campaign
(define-public (donate-to-campaign (campaign-id uint) (amount uint))
  (let (
    (campaign-data (unwrap! (map-get? campaign-donations { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-contribution (default-to { amount: u0, donation-time: u0, is-refunded: false }
                                       (map-get? donor-contributions { donor: tx-sender, campaign-id: campaign-id })))
    (donor-data (default-to { total-donated: u0, campaign-count: u0, last-donation-time: u0 }
                           (map-get? donor-history { donor: tx-sender })))
  )
    (asserts! (>= amount MIN_DONATION_AMOUNT) ERR_INVALID_AMOUNT)
    (asserts! (get is-active campaign-data) ERR_CAMPAIGN_CLOSED)
    (asserts! (< current-time (get deadline campaign-data)) ERR_CAMPAIGN_CLOSED)
    
    ;; Transfer STX from donor to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update campaign donation data
    (map-set campaign-donations
      { campaign-id: campaign-id }
      (merge campaign-data {
        total-raised: (+ (get total-raised campaign-data) amount),
        donor-count: (if (is-eq (get amount existing-contribution) u0)
                        (+ (get donor-count campaign-data) u1)
                        (get donor-count campaign-data))
      }))
    
    ;; Update or create donor contribution record
    (map-set donor-contributions
      { donor: tx-sender, campaign-id: campaign-id }
      {
        amount: (+ (get amount existing-contribution) amount),
        donation-time: current-time,
        is-refunded: false
      })
    
    ;; Update donor history
    (map-set donor-history
      { donor: tx-sender }
      {
        total-donated: (+ (get total-donated donor-data) amount),
        campaign-count: (if (is-eq (get amount existing-contribution) u0)
                           (+ (get campaign-count donor-data) u1)
                           (get campaign-count donor-data)),
        last-donation-time: current-time
      })
    
    ;; Update total donations
    (var-set total-donations (+ (var-get total-donations) amount))
    
    (ok amount)))

;; Request refund for failed or expired campaign
(define-public (request-refund (campaign-id uint))
  (let (
    (campaign-data (unwrap! (map-get? campaign-donations { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    (contribution-data (unwrap! (map-get? donor-contributions { donor: tx-sender, campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (> (get amount contribution-data) u0) ERR_CAMPAIGN_NOT_FOUND)
    (asserts! (not (get is-refunded contribution-data)) ERR_ALREADY_REFUNDED)
    
    ;; Check if refund is eligible (campaign failed to reach goal or expired)
    (asserts! (or 
                (> current-time (get deadline campaign-data))
                (not (get is-active campaign-data)))
              ERR_REFUND_NOT_ELIGIBLE)
    
    ;; Calculate refund amount (minus any already withdrawn by organizer)
    (let (
      (refund-amount (get amount contribution-data))
    )
      ;; Transfer refund back to donor
      (try! (as-contract (stx-transfer? refund-amount tx-sender tx-sender)))
      
      ;; Mark contribution as refunded
      (map-set donor-contributions
        { donor: tx-sender, campaign-id: campaign-id }
        (merge contribution-data { is-refunded: true }))
      
      (ok refund-amount))))

;; Withdraw funds for campaign organizer
(define-public (withdraw-funds (campaign-id uint) (amount uint))
  (let (
    (campaign-data (unwrap! (map-get? campaign-donations { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get organizer campaign-data)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active campaign-data) ERR_CAMPAIGN_CLOSED)
    (asserts! (<= amount (- (get total-raised campaign-data) (get withdrawn-amount campaign-data))) ERR_INSUFFICIENT_FUNDS)
    
    ;; Calculate fee
    (let (
      (fee-amount (/ (* amount (var-get contract-fee-rate)) u1000))
      (net-amount (- amount fee-amount))
    )
      ;; Transfer net amount to organizer
      (try! (as-contract (stx-transfer? net-amount tx-sender (get organizer campaign-data))))
      
      ;; Transfer fee to contract owner
      (try! (as-contract (stx-transfer? fee-amount tx-sender CONTRACT_OWNER)))
      
      ;; Update withdrawn amount
      (map-set campaign-donations
        { campaign-id: campaign-id }
        (merge campaign-data {
          withdrawn-amount: (+ (get withdrawn-amount campaign-data) amount)
        }))
      
      (ok net-amount))))

;; Close a campaign (only organizer)
(define-public (close-campaign (campaign-id uint))
  (let (
    (campaign-data (unwrap! (map-get? campaign-donations { campaign-id: campaign-id }) ERR_CAMPAIGN_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get organizer campaign-data)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active campaign-data) ERR_CAMPAIGN_CLOSED)
    
    ;; Mark campaign as inactive
    (map-set campaign-donations
      { campaign-id: campaign-id }
      (merge campaign-data { is-active: false }))
    
    (ok true)))

;; read only functions

;; Get campaign donation details
(define-read-only (get-campaign-details (campaign-id uint))
  (map-get? campaign-donations { campaign-id: campaign-id }))

;; Get donor contribution for specific campaign
(define-read-only (get-donor-contribution (donor principal) (campaign-id uint))
  (map-get? donor-contributions { donor: donor, campaign-id: campaign-id }))

;; Get donor history
(define-read-only (get-donor-history (donor principal))
  (map-get? donor-history { donor: donor }))

;; Get total donations across all campaigns
(define-read-only (get-total-donations)
  (var-get total-donations))

;; Get total number of campaigns
(define-read-only (get-total-campaigns)
  (var-get total-campaigns))

;; Get campaign progress percentage
(define-read-only (get-campaign-progress (campaign-id uint))
  (match (map-get? campaign-donations { campaign-id: campaign-id })
    campaign-data 
    (let (
      (progress (/ (* (get total-raised campaign-data) u100) (get goal-amount campaign-data)))
    )
      (if (> progress u100) u100 progress))
    u0))

;; Check if campaign is active and within deadline
(define-read-only (is-campaign-active (campaign-id uint))
  (match (map-get? campaign-donations { campaign-id: campaign-id })
    campaign-data
    (let (
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      (and (get is-active campaign-data) (< current-time (get deadline campaign-data))))
    false))

;; Get available withdrawal amount for organizer
(define-read-only (get-available-withdrawal (campaign-id uint))
  (match (map-get? campaign-donations { campaign-id: campaign-id })
    campaign-data
    (- (get total-raised campaign-data) (get withdrawn-amount campaign-data))
    u0))

;; private functions

;; Helper function to calculate fees
(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get contract-fee-rate)) u1000))

