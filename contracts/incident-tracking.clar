;; Incident Tracking Smart Contract
;; Manages neighborhood safety incidents and coordinates community response

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-already-exists (err u104))

;; Incident severity levels
(define-constant severity-low u1)
(define-constant severity-medium u2)
(define-constant severity-high u3)
(define-constant severity-critical u4)

;; Incident status codes
(define-constant status-reported u1)
(define-constant status-investigating u2)
(define-constant status-resolved u3)
(define-constant status-closed u4)

;; Data Variables
(define-data-var incident-counter uint u0)
(define-data-var alert-threshold uint u3)
(define-data-var total-incidents uint u0)

;; Data Maps
(define-map incidents
    { incident-id: uint }
    {
        reporter: principal,
        location: (string-ascii 100),
        incident-type: (string-ascii 50),
        description: (string-utf8 500),
        severity: uint,
        status: uint,
        timestamp: uint,
        resolved-at: (optional uint),
        responder: (optional principal)
    }
)

(define-map incident-updates
    { incident-id: uint, update-index: uint }
    {
        updater: principal,
        status: uint,
        notes: (string-utf8 300),
        timestamp: uint
    }
)

(define-map update-counters
    { incident-id: uint }
    { count: uint }
)

(define-map reporter-stats
    { reporter: principal }
    {
        total-reports: uint,
        active-reports: uint,
        resolved-reports: uint
    }
)

(define-map location-incidents
    { location-hash: (buff 32) }
    {
        incident-count: uint,
        last-incident: uint,
        high-severity-count: uint
    }
)

(define-map authorized-responders
    { responder: principal }
    { authorized: bool, assigned-incidents: uint }
)

(define-map community-alerts
    { alert-id: uint }
    {
        incident-id: uint,
        alert-type: (string-ascii 30),
        message: (string-utf8 200),
        timestamp: uint,
        active: bool
    }
)

(define-data-var alert-counter uint u0)

;; Public Functions

;; Report a new incident
(define-public (report-incident (location (string-ascii 100)) 
                                 (incident-type (string-ascii 50))
                                 (description (string-utf8 500))
                                 (severity uint))
    (let
        (
            (incident-id (+ (var-get incident-counter) u1))
            (location-hash (sha256 (unwrap-panic (to-consensus-buff? location))))
            (current-time stacks-block-height)
        )
        (asserts! (and (>= severity severity-low) (<= severity severity-critical)) err-invalid-status)
        
        ;; Create incident record
        (map-set incidents
            { incident-id: incident-id }
            {
                reporter: tx-sender,
                location: location,
                incident-type: incident-type,
                description: description,
                severity: severity,
                status: status-reported,
                timestamp: current-time,
                resolved-at: none,
                responder: none
            }
        )
        
        ;; Update counters
        (var-set incident-counter incident-id)
        (var-set total-incidents (+ (var-get total-incidents) u1))
        
        ;; Update reporter stats
        (update-reporter-stats tx-sender u1 1 u0)
        
        ;; Update location tracking
        (update-location-stats location-hash severity)
        
        ;; Create alert if high severity
        (if (>= severity severity-high)
            (begin 
                (try! (create-alert incident-id "HIGH_SEVERITY" u"High severity incident reported"))
                true
            )
            true
        )
        
        (ok incident-id)
    )
)

;; Assign responder to incident
(define-public (assign-responder (incident-id uint) (responder principal))
    (let
        (
            (incident (unwrap! (map-get? incidents { incident-id: incident-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-responder-authorized responder) err-unauthorized)
        
        (map-set incidents
            { incident-id: incident-id }
            (merge incident { responder: (some responder), status: status-investigating })
        )
        
        (unwrap! (add-incident-update incident-id status-investigating u"Responder assigned") err-not-found)
        
        (ok true)
    )
)

;; Update incident status
(define-public (update-incident-status (incident-id uint) 
                                        (new-status uint)
                                        (notes (string-utf8 300)))
    (let
        (
            (incident (unwrap! (map-get? incidents { incident-id: incident-id }) err-not-found))
        )
        (asserts! (or 
            (is-eq tx-sender (get reporter incident))
            (is-eq tx-sender contract-owner)
            (is-responder-authorized tx-sender)
        ) err-unauthorized)
        
        (asserts! (and (>= new-status status-reported) (<= new-status status-closed)) err-invalid-status)
        
        ;; Update incident
        (if (is-eq new-status status-resolved)
            (map-set incidents
                { incident-id: incident-id }
                (merge incident { 
                    status: new-status, 
                    resolved-at: (some stacks-block-height) 
                })
            )
            (map-set incidents
                { incident-id: incident-id }
                (merge incident { status: new-status })
            )
        )
        
        ;; Add update record
        (unwrap! (add-incident-update incident-id new-status notes) err-not-found)
        
        ;; Update reporter stats if resolved
        (if (is-eq new-status status-resolved)
            (update-reporter-stats (get reporter incident) u0 -1 u1)
            true
        )
        
        (ok true)
    )
)

;; Add authorized responder
(define-public (authorize-responder (responder principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-responders
            { responder: responder }
            { authorized: true, assigned-incidents: u0 }
        )
        (ok true)
    )
)

;; Remove responder authorization
(define-public (revoke-responder (responder principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-responders
            { responder: responder }
            { authorized: false, assigned-incidents: u0 }
        )
        (ok true)
    )
)

;; Create community alert
(define-public (create-alert (incident-id uint) 
                             (alert-type (string-ascii 30))
                             (message (string-utf8 200)))
    (let
        (
            (alert-id (+ (var-get alert-counter) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-responder-authorized tx-sender)) err-unauthorized)
        
        (map-set community-alerts
            { alert-id: alert-id }
            {
                incident-id: incident-id,
                alert-type: alert-type,
                message: message,
                timestamp: stacks-block-height,
                active: true
            }
        )
        
        (var-set alert-counter alert-id)
        (ok alert-id)
    )
)

;; Deactivate alert
(define-public (deactivate-alert (alert-id uint))
    (let
        (
            (alert (unwrap! (map-get? community-alerts { alert-id: alert-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set community-alerts
            { alert-id: alert-id }
            (merge alert { active: false })
        )
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-incident (incident-id uint))
    (map-get? incidents { incident-id: incident-id })
)

(define-read-only (get-incident-update (incident-id uint) (update-index uint))
    (map-get? incident-updates { incident-id: incident-id, update-index: update-index })
)

(define-read-only (get-reporter-stats (reporter principal))
    (map-get? reporter-stats { reporter: reporter })
)

(define-read-only (get-location-stats (location (string-ascii 100)))
    (map-get? location-incidents { location-hash: (sha256 (unwrap-panic (to-consensus-buff? location))) })
)

(define-read-only (get-alert (alert-id uint))
    (map-get? community-alerts { alert-id: alert-id })
)

(define-read-only (get-total-incidents)
    (ok (var-get total-incidents))
)

(define-read-only (is-responder-authorized (responder principal))
    (default-to false (get authorized (map-get? authorized-responders { responder: responder })))
)

;; Private functions

(define-private (add-incident-update (incident-id uint) (status uint) (notes (string-utf8 300)))
    (let
        (
            (current-count (default-to u0 (get count (map-get? update-counters { incident-id: incident-id }))))
            (new-index (+ current-count u1))
        )
        (map-set incident-updates
            { incident-id: incident-id, update-index: new-index }
            {
                updater: tx-sender,
                status: status,
                notes: notes,
                timestamp: stacks-block-height
            }
        )
        
        (map-set update-counters
            { incident-id: incident-id }
            { count: new-index }
        )
        (ok true)
    )
)

(define-private (update-reporter-stats (reporter principal) 
                                       (total-delta uint)
                                       (active-delta int)
                                       (resolved-delta uint))
    (let
        (
            (current-stats (default-to 
                { total-reports: u0, active-reports: u0, resolved-reports: u0 }
                (map-get? reporter-stats { reporter: reporter })
            ))
        )
        (map-set reporter-stats
            { reporter: reporter }
            {
                total-reports: (+ (get total-reports current-stats) total-delta),
                active-reports: (if (< active-delta 0)
                    (- (get active-reports current-stats) (to-uint (- 0 active-delta)))
                    (+ (get active-reports current-stats) (to-uint active-delta))
                ),
                resolved-reports: (+ (get resolved-reports current-stats) resolved-delta)
            }
        )
        true
    )
)

(define-private (update-location-stats (location-hash (buff 32)) (severity uint))
    (let
        (
            (current-stats (default-to
                { incident-count: u0, last-incident: u0, high-severity-count: u0 }
                (map-get? location-incidents { location-hash: location-hash })
            ))
            (high-severity-increment (if (>= severity severity-high) u1 u0))
        )
        (map-set location-incidents
            { location-hash: location-hash }
            {
                incident-count: (+ (get incident-count current-stats) u1),
                last-incident: stacks-block-height,
                high-severity-count: (+ (get high-severity-count current-stats) high-severity-increment)
            }
        )
        true
    )
)

