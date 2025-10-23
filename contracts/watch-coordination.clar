;; Watch Coordination Smart Contract
;; Coordinates community watch activities and volunteer scheduling

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-already-registered (err u203))
(define-constant err-invalid-status (err u204))
(define-constant err-route-conflict (err u205))

;; Volunteer status
(define-constant status-active u1)
(define-constant status-inactive u2)
(define-constant status-suspended u3)

;; Patrol status
(define-constant patrol-scheduled u1)
(define-constant patrol-in-progress u2)
(define-constant patrol-completed u3)
(define-constant patrol-cancelled u4)

;; Data Variables
(define-data-var volunteer-counter uint u0)
(define-data-var route-counter uint u0)
(define-data-var patrol-counter uint u0)
(define-data-var reward-pool uint u0)
(define-data-var base-reward uint u100)

;; Data Maps
(define-map volunteers
    { volunteer-id: uint }
    {
        address: principal,
        name: (string-utf8 100),
        joined-at: uint,
        status: uint,
        total-patrols: uint,
        completed-patrols: uint,
        reputation-score: uint,
        rewards-earned: uint
    }
)

(define-map volunteer-addresses
    { address: principal }
    { volunteer-id: uint }
)

(define-map patrol-routes
    { route-id: uint }
    {
        route-name: (string-ascii 50),
        start-location: (string-ascii 100),
        end-location: (string-ascii 100),
        waypoints: (string-utf8 500),
        estimated-duration: uint,
        difficulty-level: uint,
        active: bool,
        created-by: principal
    }
)

(define-map patrol-assignments
    { patrol-id: uint }
    {
        volunteer-id: uint,
        route-id: uint,
        scheduled-start: uint,
        actual-start: (optional uint),
        actual-end: (optional uint),
        status: uint,
        assigned-by: principal
    }
)

(define-map patrol-logs
    { patrol-id: uint, log-index: uint }
    {
        timestamp: uint,
        location: (string-ascii 100),
        observation: (string-utf8 300),
        logged-by: principal
    }
)

(define-map log-counters
    { patrol-id: uint }
    { count: uint }
)

(define-map availability-schedule
    { volunteer-id: uint, time-slot: uint }
    {
        available: bool,
        preference-level: uint
    }
)

(define-map volunteer-communications
    { message-id: uint }
    {
        sender: principal,
        recipient: (optional principal),
        message: (string-utf8 300),
        timestamp: uint,
        broadcast: bool
    }
)

(define-data-var message-counter uint u0)

(define-map reward-claims
    { volunteer-id: uint, claim-id: uint }
    {
        amount: uint,
        claimed-at: uint,
        patrol-id: uint
    }
)

(define-map claim-counters
    { volunteer-id: uint }
    { count: uint }
)

;; Public Functions

;; Register as volunteer
(define-public (register-volunteer (name (string-utf8 100)))
    (let
        (
            (volunteer-id (+ (var-get volunteer-counter) u1))
            (existing (map-get? volunteer-addresses { address: tx-sender }))
        )
        (asserts! (is-none existing) err-already-registered)
        
        (map-set volunteers
            { volunteer-id: volunteer-id }
            {
                address: tx-sender,
                name: name,
                joined-at: stacks-block-height,
                status: status-active,
                total-patrols: u0,
                completed-patrols: u0,
                reputation-score: u100,
                rewards-earned: u0
            }
        )
        
        (map-set volunteer-addresses
            { address: tx-sender }
            { volunteer-id: volunteer-id }
        )
        
        (var-set volunteer-counter volunteer-id)
        (ok volunteer-id)
    )
)

;; Create patrol route
(define-public (create-route (route-name (string-ascii 50))
                             (start-location (string-ascii 100))
                             (end-location (string-ascii 100))
                             (waypoints (string-utf8 500))
                             (estimated-duration uint)
                             (difficulty-level uint))
    (let
        (
            (route-id (+ (var-get route-counter) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-volunteer-active tx-sender)) err-unauthorized)
        
        (map-set patrol-routes
            { route-id: route-id }
            {
                route-name: route-name,
                start-location: start-location,
                end-location: end-location,
                waypoints: waypoints,
                estimated-duration: estimated-duration,
                difficulty-level: difficulty-level,
                active: true,
                created-by: tx-sender
            }
        )
        
        (var-set route-counter route-id)
        (ok route-id)
    )
)

;; Assign patrol to volunteer
(define-public (assign-patrol (volunteer-id uint) 
                              (route-id uint)
                              (scheduled-start uint))
    (let
        (
            (patrol-id (+ (var-get patrol-counter) u1))
            (volunteer (unwrap! (map-get? volunteers { volunteer-id: volunteer-id }) err-not-found))
            (route (unwrap! (map-get? patrol-routes { route-id: route-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get status volunteer) status-active) err-invalid-status)
        (asserts! (get active route) err-not-found)
        
        (map-set patrol-assignments
            { patrol-id: patrol-id }
            {
                volunteer-id: volunteer-id,
                route-id: route-id,
                scheduled-start: scheduled-start,
                actual-start: none,
                actual-end: none,
                status: patrol-scheduled,
                assigned-by: tx-sender
            }
        )
        
        ;; Update volunteer stats
        (map-set volunteers
            { volunteer-id: volunteer-id }
            (merge volunteer { total-patrols: (+ (get total-patrols volunteer) u1) })
        )
        
        (var-set patrol-counter patrol-id)
        (ok patrol-id)
    )
)

;; Start patrol
(define-public (start-patrol (patrol-id uint))
    (let
        (
            (patrol (unwrap! (map-get? patrol-assignments { patrol-id: patrol-id }) err-not-found))
            (volunteer (unwrap! (map-get? volunteers { volunteer-id: (get volunteer-id patrol) }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get address volunteer)) err-unauthorized)
        (asserts! (is-eq (get status patrol) patrol-scheduled) err-invalid-status)
        
        (map-set patrol-assignments
            { patrol-id: patrol-id }
            (merge patrol { 
                status: patrol-in-progress,
                actual-start: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

;; Log patrol observation
(define-public (log-observation (patrol-id uint)
                                (location (string-ascii 100))
                                (observation (string-utf8 300)))
    (let
        (
            (patrol (unwrap! (map-get? patrol-assignments { patrol-id: patrol-id }) err-not-found))
            (volunteer (unwrap! (map-get? volunteers { volunteer-id: (get volunteer-id patrol) }) err-not-found))
            (current-count (default-to u0 (get count (map-get? log-counters { patrol-id: patrol-id }))))
            (new-index (+ current-count u1))
        )
        (asserts! (is-eq tx-sender (get address volunteer)) err-unauthorized)
        (asserts! (is-eq (get status patrol) patrol-in-progress) err-invalid-status)
        
        (map-set patrol-logs
            { patrol-id: patrol-id, log-index: new-index }
            {
                timestamp: stacks-block-height,
                location: location,
                observation: observation,
                logged-by: tx-sender
            }
        )
        
        (map-set log-counters
            { patrol-id: patrol-id }
            { count: new-index }
        )
        
        (ok new-index)
    )
)

;; Complete patrol
(define-public (complete-patrol (patrol-id uint))
    (let
        (
            (patrol (unwrap! (map-get? patrol-assignments { patrol-id: patrol-id }) err-not-found))
            (volunteer (unwrap! (map-get? volunteers { volunteer-id: (get volunteer-id patrol) }) err-not-found))
            (reward-amount (var-get base-reward))
        )
        (asserts! (is-eq tx-sender (get address volunteer)) err-unauthorized)
        (asserts! (is-eq (get status patrol) patrol-in-progress) err-invalid-status)
        
        (map-set patrol-assignments
            { patrol-id: patrol-id }
            (merge patrol { 
                status: patrol-completed,
                actual-end: (some stacks-block-height)
            })
        )
        
        ;; Update volunteer stats
        (map-set volunteers
            { volunteer-id: (get volunteer-id patrol) }
            (merge volunteer {
                completed-patrols: (+ (get completed-patrols volunteer) u1),
                reputation-score: (+ (get reputation-score volunteer) u10),
                rewards-earned: (+ (get rewards-earned volunteer) reward-amount)
            })
        )
        
        ;; Record reward claim
        (unwrap! (record-reward-claim (get volunteer-id patrol) patrol-id reward-amount) err-not-found)
        
        (ok reward-amount)
    )
)

;; Send message to volunteers
(define-public (send-message (recipient (optional principal))
                             (message (string-utf8 300))
                             (broadcast bool))
    (let
        (
            (message-id (+ (var-get message-counter) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-volunteer-active tx-sender)) err-unauthorized)
        
        (map-set volunteer-communications
            { message-id: message-id }
            {
                sender: tx-sender,
                recipient: recipient,
                message: message,
                timestamp: stacks-block-height,
                broadcast: broadcast
            }
        )
        
        (var-set message-counter message-id)
        (ok message-id)
    )
)

;; Update volunteer status
(define-public (update-volunteer-status (volunteer-id uint) (new-status uint))
    (let
        (
            (volunteer (unwrap! (map-get? volunteers { volunteer-id: volunteer-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (and (>= new-status status-active) (<= new-status status-suspended)) err-invalid-status)
        
        (map-set volunteers
            { volunteer-id: volunteer-id }
            (merge volunteer { status: new-status })
        )
        
        (ok true)
    )
)

;; Set availability
(define-public (set-availability (time-slot uint) (available bool) (preference uint))
    (let
        (
            (volunteer-record (unwrap! (map-get? volunteer-addresses { address: tx-sender }) err-not-found))
        )
        (map-set availability-schedule
            { volunteer-id: (get volunteer-id volunteer-record), time-slot: time-slot }
            {
                available: available,
                preference-level: preference
            }
        )
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-volunteer (volunteer-id uint))
    (map-get? volunteers { volunteer-id: volunteer-id })
)

(define-read-only (get-volunteer-by-address (address principal))
    (match (map-get? volunteer-addresses { address: address })
        record (map-get? volunteers { volunteer-id: (get volunteer-id record) })
        none
    )
)

(define-read-only (get-route (route-id uint))
    (map-get? patrol-routes { route-id: route-id })
)

(define-read-only (get-patrol (patrol-id uint))
    (map-get? patrol-assignments { patrol-id: patrol-id })
)

(define-read-only (get-patrol-log (patrol-id uint) (log-index uint))
    (map-get? patrol-logs { patrol-id: patrol-id, log-index: log-index })
)

(define-read-only (get-message (message-id uint))
    (map-get? volunteer-communications { message-id: message-id })
)

(define-read-only (get-availability (volunteer-id uint) (time-slot uint))
    (map-get? availability-schedule { volunteer-id: volunteer-id, time-slot: time-slot })
)

(define-read-only (is-volunteer-active (address principal))
    (match (map-get? volunteer-addresses { address: address })
        record (match (map-get? volunteers { volunteer-id: (get volunteer-id record) })
            volunteer (is-eq (get status volunteer) status-active)
            false
        )
        false
    )
)

(define-read-only (get-total-volunteers)
    (ok (var-get volunteer-counter))
)

(define-read-only (get-total-patrols)
    (ok (var-get patrol-counter))
)

;; Private functions

(define-private (record-reward-claim (volunteer-id uint) (patrol-id uint) (amount uint))
    (let
        (
            (current-count (default-to u0 (get count (map-get? claim-counters { volunteer-id: volunteer-id }))))
            (new-claim-id (+ current-count u1))
        )
        (map-set reward-claims
            { volunteer-id: volunteer-id, claim-id: new-claim-id }
            {
                amount: amount,
                claimed-at: stacks-block-height,
                patrol-id: patrol-id
            }
        )
        
        (map-set claim-counters
            { volunteer-id: volunteer-id }
            { count: new-claim-id }
        )
        (ok true)
    )
)

