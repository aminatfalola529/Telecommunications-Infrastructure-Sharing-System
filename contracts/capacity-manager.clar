;; Capacity Manager Contract
;; Handles capacity allocation, usage tracking, and availability management

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INSUFFICIENT-CAPACITY (err u201))
(define-constant ERR-ALLOCATION-NOT-FOUND (err u202))
(define-constant ERR-INVALID-INPUT (err u203))
(define-constant ERR-ASSET-NOT-FOUND (err u204))

;; Data Variables
(define-data-var next-allocation-id uint u1)

;; Data Maps
(define-map capacity-allocations
  { allocation-id: uint }
  {
    asset-id: uint,
    operator: principal,
    allocated-capacity: uint,
    start-time: uint,
    end-time: uint,
    usage-rate: uint,
    status: (string-ascii 20)
  }
)

(define-map asset-capacity-usage
  { asset-id: uint }
  {
    total-capacity: uint,
    allocated-capacity: uint,
    available-capacity: uint,
    peak-usage: uint,
    current-usage: uint
  }
)

(define-map operator-allocations
  { operator: principal }
  { allocation-ids: (list 50 uint) }
)

(define-map usage-records
  { asset-id: uint, operator: principal, period: uint }
  {
    capacity-used: uint,
    duration: uint,
    efficiency-score: uint,
    timestamp: uint
  }
)

;; Public Functions

;; Initialize asset capacity
(define-public (initialize-asset-capacity (asset-id uint) (total-capacity uint))
  (begin
    (asserts! (> total-capacity u0) ERR-INVALID-INPUT)

    (map-set asset-capacity-usage
      { asset-id: asset-id }
      {
        total-capacity: total-capacity,
        allocated-capacity: u0,
        available-capacity: total-capacity,
        peak-usage: u0,
        current-usage: u0
      }
    )
    (ok true)
  )
)

;; Allocate capacity to operator
(define-public (allocate-capacity
  (asset-id uint)
  (operator principal)
  (requested-capacity uint)
  (duration uint))
  (let ((allocation-id (var-get next-allocation-id))
        (capacity-info (unwrap! (map-get? asset-capacity-usage { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))

    (asserts! (> requested-capacity u0) ERR-INVALID-INPUT)
    (asserts! (> duration u0) ERR-INVALID-INPUT)
    (asserts! (>= (get available-capacity capacity-info) requested-capacity) ERR-INSUFFICIENT-CAPACITY)

    ;; Create allocation record
    (map-set capacity-allocations
      { allocation-id: allocation-id }
      {
        asset-id: asset-id,
        operator: operator,
        allocated-capacity: requested-capacity,
        start-time: block-height,
        end-time: (+ block-height duration),
        usage-rate: u0,
        status: "active"
      }
    )

    ;; Update capacity usage
    (map-set asset-capacity-usage
      { asset-id: asset-id }
      (merge capacity-info {
        allocated-capacity: (+ (get allocated-capacity capacity-info) requested-capacity),
        available-capacity: (- (get available-capacity capacity-info) requested-capacity)
      })
    )

    ;; Update operator allocations
    (let ((current-allocations (default-to (list) (get allocation-ids (map-get? operator-allocations { operator: operator })))))
      (map-set operator-allocations
        { operator: operator }
        { allocation-ids: (unwrap! (as-max-len? (append current-allocations allocation-id) u50) ERR-INVALID-INPUT) }
      )
    )

    (var-set next-allocation-id (+ allocation-id u1))
    (ok allocation-id)
  )
)

;; Record usage for an allocation
(define-public (record-usage
  (allocation-id uint)
  (capacity-used uint)
  (efficiency-score uint))
  (let ((allocation (unwrap! (map-get? capacity-allocations { allocation-id: allocation-id }) ERR-ALLOCATION-NOT-FOUND)))
    (asserts! (is-eq (get operator allocation) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (<= capacity-used (get allocated-capacity allocation)) ERR-INVALID-INPUT)
    (asserts! (<= efficiency-score u100) ERR-INVALID-INPUT)

    ;; Update allocation usage rate
    (let ((usage-rate (/ (* capacity-used u100) (get allocated-capacity allocation))))
      (map-set capacity-allocations
        { allocation-id: allocation-id }
        (merge allocation { usage-rate: usage-rate })
      )
    )

    ;; Record usage history
    (map-set usage-records
      {
        asset-id: (get asset-id allocation),
        operator: (get operator allocation),
        period: block-height
      }
      {
        capacity-used: capacity-used,
        duration: u1,
        efficiency-score: efficiency-score,
        timestamp: block-height
      }
    )

    ;; Update current usage for asset
    (let ((capacity-info (unwrap! (map-get? asset-capacity-usage { asset-id: (get asset-id allocation) }) ERR-ASSET-NOT-FOUND)))
      (map-set asset-capacity-usage
        { asset-id: (get asset-id allocation) }
        (merge capacity-info {
          current-usage: capacity-used,
          peak-usage: (if (> capacity-used (get peak-usage capacity-info))
                         capacity-used
                         (get peak-usage capacity-info))
        })
      )
    )

    (ok true)
  )
)

;; Release capacity allocation
(define-public (release-allocation (allocation-id uint))
  (let ((allocation (unwrap! (map-get? capacity-allocations { allocation-id: allocation-id }) ERR-ALLOCATION-NOT-FOUND))
        (capacity-info (unwrap! (map-get? asset-capacity-usage { asset-id: (get asset-id allocation) }) ERR-ASSET-NOT-FOUND)))

    (asserts! (is-eq (get operator allocation) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status allocation) "active") ERR-INVALID-INPUT)

    ;; Update allocation status
    (map-set capacity-allocations
      { allocation-id: allocation-id }
      (merge allocation { status: "released" })
    )

    ;; Return capacity to available pool
    (map-set asset-capacity-usage
      { asset-id: (get asset-id allocation) }
      (merge capacity-info {
        allocated-capacity: (- (get allocated-capacity capacity-info) (get allocated-capacity allocation)),
        available-capacity: (+ (get available-capacity capacity-info) (get allocated-capacity allocation))
      })
    )

    (ok true)
  )
)

;; Extend allocation duration
(define-public (extend-allocation (allocation-id uint) (additional-duration uint))
  (let ((allocation (unwrap! (map-get? capacity-allocations { allocation-id: allocation-id }) ERR-ALLOCATION-NOT-FOUND)))
    (asserts! (is-eq (get operator allocation) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> additional-duration u0) ERR-INVALID-INPUT)

    (map-set capacity-allocations
      { allocation-id: allocation-id }
      (merge allocation { end-time: (+ (get end-time allocation) additional-duration) })
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get allocation details
(define-read-only (get-allocation (allocation-id uint))
  (map-get? capacity-allocations { allocation-id: allocation-id })
)

;; Get asset capacity information
(define-read-only (get-asset-capacity (asset-id uint))
  (map-get? asset-capacity-usage { asset-id: asset-id })
)

;; Get operator allocations
(define-read-only (get-operator-allocations (operator principal))
  (map-get? operator-allocations { operator: operator })
)

;; Get usage record
(define-read-only (get-usage-record (asset-id uint) (operator principal) (period uint))
  (map-get? usage-records { asset-id: asset-id, operator: operator, period: period })
)

;; Calculate capacity utilization rate
(define-read-only (get-utilization-rate (asset-id uint))
  (let ((capacity-info (map-get? asset-capacity-usage { asset-id: asset-id })))
    (match capacity-info
      info (if (> (get total-capacity info) u0)
             (some (/ (* (get allocated-capacity info) u100) (get total-capacity info)))
             (some u0))
      none
    )
  )
)

;; Check if allocation is expired
(define-read-only (is-allocation-expired (allocation-id uint))
  (let ((allocation (map-get? capacity-allocations { allocation-id: allocation-id })))
    (match allocation
      alloc (> block-height (get end-time alloc))
      false
    )
  )
)

;; Get available capacity for asset
(define-read-only (get-available-capacity (asset-id uint))
  (let ((capacity-info (map-get? asset-capacity-usage { asset-id: asset-id })))
    (match capacity-info
      info (some (get available-capacity info))
      none
    )
  )
)
