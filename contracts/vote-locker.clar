;; vote-locker.clar
;; Time-weighted governance staking with duration multipliers, decay, and proposal lifecycle.
;; Longer locks earn higher voting power; early exits are penalized.

;; STORAGE

(define-map lock-positions
    { holder: principal }
    {
        amount: uint,
        tier: uint,              ;; 0 = 90d | 1 = 180d | 2 = 360d
        unlock-height: uint,
        lock-height: uint
    }
)

(define-map delegations
    { from: principal }
    { to: principal }
)

(define-map proposals
    { pid: uint }
    {
        author: principal,
        title: (string-utf8 120),
        action-hash: (buff 32),
        yes-weight: uint,
        no-weight: uint,
        created-at: uint,
        queued-at: uint,
        status: (string-ascii 10)  ;; open | passed | defeated | queued | executed
    }
)

(define-map vote-receipts
    { pid: uint, voter: principal }
    { weight-used: uint, support: bool }
)

(define-data-var proposal-counter uint u0)
(define-data-var total-locked uint u0)
(define-data-var penalty-pool uint u0)

;; CONSTANTS

(define-constant BLOCKS-PER-DAY    u144)
(define-constant TIER-BLOCKS-0     u12960)   
(define-constant TIER-BLOCKS-1     u25920)   
(define-constant TIER-BLOCKS-2     u51840)   
(define-constant MULTIPLIER-0      u100)     
(define-constant MULTIPLIER-1      u150) 
(define-constant MULTIPLIER-2      u200)     
(define-constant EARLY-EXIT-BPS    u2000)    
(define-constant QUORUM-BPS        u1000)    
(define-constant VOTE-WINDOW       u2016)    
(define-constant TIMELOCK-BLOCKS   u288)     
(define-constant CONTRACT          (as-contract tx-sender))

(define-constant ERR-ALREADY-LOCKED   u10)
(define-constant ERR-NO-POSITION      u11)
(define-constant ERR-BAD-TIER         u12)
(define-constant ERR-VOTE-CLOSED      u13)
(define-constant ERR-ALREADY-VOTED    u14)
(define-constant ERR-NO-WEIGHT        u15)
(define-constant ERR-NO-PROPOSAL      u16)
(define-constant ERR-WRONG-STATUS     u17)
(define-constant ERR-QUORUM-UNMET     u18)
(define-constant ERR-TIMELOCK-ACTIVE  u19)
(define-constant ERR-TRANSFER-FAIL    u20)
(define-constant ERR-DOWNGRADE        u21)
(define-constant ERR-ZERO-AMOUNT      u22)

;; PRIVATE HELPERS

(define-private (tier-duration (t uint))
    (if (is-eq t u0) TIER-BLOCKS-0
    (if (is-eq t u1) TIER-BLOCKS-1
    TIER-BLOCKS-2))
)

(define-private (tier-multiplier (t uint))
    (if (is-eq t u0) MULTIPLIER-0
    (if (is-eq t u1) MULTIPLIER-1
    MULTIPLIER-2))
)

;; Weight decays linearly with remaining lock time
(define-private (decayed-weight (amount uint) (tier uint) (unlock-height uint))
    (let (
        (full-dur (tier-duration tier))
        (remaining (if (> unlock-height block-height) (- unlock-height block-height) u0))
        (base (/ (* amount (tier-multiplier tier)) u100))
    )
        (/ (* base remaining) full-dur)
    )
)

(define-private (resolve-voter (who principal))
    (match (map-get? delegations { from: who })
        d (get to d)
        who
    )
)

;; STAKING

(define-public (lock-tokens (amount uint) (tier uint))
    (begin
        (asserts! (> amount u0) (err ERR-ZERO-AMOUNT))
        (asserts! (<= tier u2) (err ERR-BAD-TIER))
        (asserts! (is-none (map-get? lock-positions { holder: tx-sender })) (err ERR-ALREADY-LOCKED))

        (unwrap! (stx-transfer? amount tx-sender CONTRACT) (err ERR-TRANSFER-FAIL))

        (map-set lock-positions { holder: tx-sender }
            {
                amount: amount,
                tier: tier,
                unlock-height: (+ block-height (tier-duration tier)),
                lock-height: block-height
            }
        )
        (var-set total-locked (+ (var-get total-locked) amount))
        (ok true)
    )
)

(define-public (extend-lock (new-tier uint))
    (let ((pos (unwrap! (map-get? lock-positions { holder: tx-sender }) (err ERR-NO-POSITION))))
        (asserts! (<= new-tier u2) (err ERR-BAD-TIER))
        (asserts! (> new-tier (get tier pos)) (err ERR-DOWNGRADE))
        (map-set lock-positions { holder: tx-sender }
            (merge pos {
                tier: new-tier,
                unlock-height: (+ block-height (tier-duration new-tier))
            })
        )
        (ok true)
    )
)

(define-public (unlock-tokens)
    (let ((pos (unwrap! (map-get? lock-positions { holder: tx-sender }) (err ERR-NO-POSITION))))
        (let (
            (early (< block-height (get unlock-height pos)))
            (penalty (if early (/ (* (get amount pos) EARLY-EXIT-BPS) u10000) u0))
            (payout (- (get amount pos) penalty))
        )
            (map-delete lock-positions { holder: tx-sender })
            (var-set total-locked (- (var-get total-locked) (get amount pos)))
            (var-set penalty-pool (+ (var-get penalty-pool) penalty))

            (unwrap! (as-contract (stx-transfer? payout CONTRACT tx-sender)) (err ERR-TRANSFER-FAIL))
            (ok payout)
        )
    )
)

(define-public (delegate-weight (to principal))
    (begin
        (asserts! (is-some (map-get? lock-positions { holder: tx-sender })) (err ERR-NO-POSITION))
        (map-set delegations { from: tx-sender } { to: to })
        (ok true)
    )
)

(define-public (undelegate)
    (begin
        (map-delete delegations { from: tx-sender })
        (ok true)
    )
)

;; GOVERNANCE

(define-public (create-proposal (title (string-utf8 120)) (action-hash (buff 32)))
    (begin
        (asserts! (is-some (map-get? lock-positions { holder: tx-sender })) (err ERR-NO-POSITION))

        (let ((pid (+ (var-get proposal-counter) u1)))
            (map-set proposals { pid: pid }
                {
                    author: tx-sender,
                    title: title,
                    action-hash: action-hash,
                    yes-weight: u0,
                    no-weight: u0,
                    created-at: block-height,
                    queued-at: u0,
                    status: "open"
                }
            )
            (var-set proposal-counter pid)
            (ok pid)
        )
    )
)

(define-public (vote (pid uint) (support bool))
    (begin
        (asserts! (is-none (map-get? vote-receipts { pid: pid, voter: tx-sender })) (err ERR-ALREADY-VOTED))

        (let (
            (prop (unwrap! (map-get? proposals { pid: pid }) (err ERR-NO-PROPOSAL)))
            (effective-voter (resolve-voter tx-sender))
            (pos (unwrap! (map-get? lock-positions { holder: effective-voter }) (err ERR-NO-WEIGHT)))
            (w (decayed-weight (get amount pos) (get tier pos) (get unlock-height pos)))
        )
            (asserts! (is-eq (get status prop) "open") (err ERR-VOTE-CLOSED))
            (asserts! (< block-height (+ (get created-at prop) VOTE-WINDOW)) (err ERR-VOTE-CLOSED))
            (asserts! (> w u0) (err ERR-NO-WEIGHT))

            (map-set vote-receipts { pid: pid, voter: tx-sender } { weight-used: w, support: support })
            (map-set proposals { pid: pid }
                (merge prop {
                    yes-weight: (if support (+ (get yes-weight prop) w) (get yes-weight prop)),
                    no-weight:  (if support (get no-weight prop) (+ (get no-weight prop) w))
                })
            )
            (ok w)
        )
    )
)

(define-public (queue-proposal (pid uint))
    (let ((prop (unwrap! (map-get? proposals { pid: pid }) (err ERR-NO-PROPOSAL))))
        (asserts! (is-eq (get status prop) "open") (err ERR-WRONG-STATUS))
        (asserts! (>= block-height (+ (get created-at prop) VOTE-WINDOW)) (err ERR-VOTE-CLOSED))
        (asserts! (> (get yes-weight prop) (get no-weight prop)) (err ERR-WRONG-STATUS))
        (asserts!
            (>= (* (get yes-weight prop) u10000) (* QUORUM-BPS (var-get total-locked)))
            (err ERR-QUORUM-UNMET))

        (map-set proposals { pid: pid }
            (merge prop { status: "queued", queued-at: block-height })
        )
        (ok true)
    )
)

(define-public (execute-proposal (pid uint))
    (let ((prop (unwrap! (map-get? proposals { pid: pid }) (err ERR-NO-PROPOSAL))))
        (asserts! (is-eq (get status prop) "queued") (err ERR-WRONG-STATUS))
        (asserts! (>= block-height (+ (get queued-at prop) TIMELOCK-BLOCKS)) (err ERR-TIMELOCK-ACTIVE))

        (map-set proposals { pid: pid } (merge prop { status: "executed" }))
        (ok true)
    )
)

;; ---------------------------------------------
;; READ-ONLY

(define-read-only (get-position (who principal))
    (match (map-get? lock-positions { holder: who })
        p (ok p) (err ERR-NO-POSITION)
    )
)

(define-read-only (current-weight (who principal))
    (match (map-get? lock-positions { holder: who })
        p (ok (decayed-weight (get amount p) (get tier p) (get unlock-height p)))
        (ok u0)
    )
)

(define-read-only (get-proposal (pid uint))
    (match (map-get? proposals { pid: pid })
        p (ok p) (err ERR-NO-PROPOSAL)
    )
)

(define-read-only (voted-in (pid uint) (who principal))
    (is-some (map-get? vote-receipts { pid: pid, voter: who }))
)

(define-read-only (get-total-locked)
    (var-get total-locked)
)