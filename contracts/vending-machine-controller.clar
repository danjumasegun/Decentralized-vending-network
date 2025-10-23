;; Vending Machine Controller Smart Contract
;; Records all sales transactions, manages inventory alerts, coordinates restocking,
;; settles payments to operators, and prevents theft

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_MACHINE_NOT_FOUND (err u101))
(define-constant ERR_PRODUCT_NOT_FOUND (err u102))
(define-constant ERR_INSUFFICIENT_STOCK (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_INVALID_THRESHOLD (err u105))
(define-constant ERR_ALREADY_EXISTS (err u106))
(define-constant ERR_WITHDRAWAL_FAILED (err u107))

;; Machine Status
(define-constant STATUS_ACTIVE u0)
(define-constant STATUS_INACTIVE u1)
(define-constant STATUS_MAINTENANCE u2)

;; Data Variables
(define-data-var machine-nonce uint u0)
(define-data-var transaction-nonce uint u0)
(define-data-var network-fee-rate uint u50) ;; 0.5% in basis points

;; Data Maps
(define-map machines
  { machine-id: uint }
  {
    location: (string-ascii 100),
    operator: principal,
    status: uint,
    total-sales: uint,
    total-revenue: uint,
    pending-withdrawal: uint,
    installed-at: uint,
    last-maintenance: uint
  }
)

(define-map products
  { machine-id: uint, product-id: uint }
  {
    name: (string-ascii 50),
    price: uint,
    current-stock: uint,
    restock-threshold: uint,
    total-sold: uint,
    needs-restock: bool
  }
)

(define-map product-count
  { machine-id: uint }
  { count: uint }
)

(define-map transactions
  { transaction-id: uint }
  {
    machine-id: uint,
    product-id: uint,
    buyer: principal,
    amount: uint,
    timestamp: uint,
    verified: bool
  }
)

(define-map machine-stats
  { machine-id: uint }
  {
    daily-sales: uint,
    daily-revenue: uint,
    weekly-sales: uint,
    weekly-revenue: uint,
    uptime-percentage: uint
  }
)

(define-map operator-earnings
  { operator: principal }
  {
    total-machines: uint,
    total-revenue: uint,
    total-withdrawals: uint,
    pending-amount: uint
  }
)

;; Private Functions

(define-private (calculate-network-fee (amount uint))
  (/ (* amount (var-get network-fee-rate)) u10000)
)

(define-private (update-operator-earnings (operator principal) (amount uint))
  (let
    (
      (current-earnings (default-to
        { total-machines: u0, total-revenue: u0, total-withdrawals: u0, pending-amount: u0 }
        (map-get? operator-earnings { operator: operator })
      ))
    )
    (map-set operator-earnings
      { operator: operator }
      {
        total-machines: (get total-machines current-earnings),
        total-revenue: (+ (get total-revenue current-earnings) amount),
        total-withdrawals: (get total-withdrawals current-earnings),
        pending-amount: (+ (get pending-amount current-earnings) amount)
      }
    )
  )
)

;; Public Functions

;; Register a new vending machine
(define-public (register-machine (location (string-ascii 100)))
  (let
    (
      (machine-id (+ (var-get machine-nonce) u1))
    )
    (map-set machines
      { machine-id: machine-id }
      {
        location: location,
        operator: tx-sender,
        status: STATUS_ACTIVE,
        total-sales: u0,
        total-revenue: u0,
        pending-withdrawal: u0,
        installed-at: stacks-block-height,
        last-maintenance: stacks-block-height
      }
    )
    
    (map-set product-count
      { machine-id: machine-id }
      { count: u0 }
    )
    
    (map-set machine-stats
      { machine-id: machine-id }
      {
        daily-sales: u0,
        daily-revenue: u0,
        weekly-sales: u0,
        weekly-revenue: u0,
        uptime-percentage: u100
      }
    )
    
    ;; Update operator stats
    (let
      (
        (operator-stats (default-to
          { total-machines: u0, total-revenue: u0, total-withdrawals: u0, pending-amount: u0 }
          (map-get? operator-earnings { operator: tx-sender })
        ))
      )
      (map-set operator-earnings
        { operator: tx-sender }
        (merge operator-stats { total-machines: (+ (get total-machines operator-stats) u1) })
      )
    )
    
    (var-set machine-nonce machine-id)
    (ok machine-id)
  )
)

;; Add product to machine
(define-public (add-product
  (machine-id uint)
  (name (string-ascii 50))
  (price uint)
  (initial-stock uint)
  (restock-threshold uint)
)
  (let
    (
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (count-data (unwrap! (map-get? product-count { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (product-id (+ (get count count-data) u1))
    )
    (asserts! (is-eq tx-sender (get operator machine)) ERR_UNAUTHORIZED)
    (asserts! (> price u0) ERR_INVALID_AMOUNT)
    (asserts! (> initial-stock u0) ERR_INVALID_AMOUNT)
    
    (map-set products
      { machine-id: machine-id, product-id: product-id }
      {
        name: name,
        price: price,
        current-stock: initial-stock,
        restock-threshold: restock-threshold,
        total-sold: u0,
        needs-restock: false
      }
    )
    
    (map-set product-count
      { machine-id: machine-id }
      { count: product-id }
    )
    
    (ok product-id)
  )
)

;; Record a sale transaction
(define-public (record-sale (machine-id uint) (product-id uint))
  (let
    (
      (transaction-id (+ (var-get transaction-nonce) u1))
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (product (unwrap! (map-get? products { machine-id: machine-id, product-id: product-id }) ERR_PRODUCT_NOT_FOUND))
      (price (get price product))
      (network-fee (calculate-network-fee price))
      (operator-amount (- price network-fee))
      (stats (unwrap! (map-get? machine-stats { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
    )
    (asserts! (is-eq (get status machine) STATUS_ACTIVE) ERR_UNAUTHORIZED)
    (asserts! (> (get current-stock product) u0) ERR_INSUFFICIENT_STOCK)
    
    ;; Transfer payment
    (try! (stx-transfer? operator-amount tx-sender (get operator machine)))
    (try! (stx-transfer? network-fee tx-sender CONTRACT_OWNER))
    
    ;; Record transaction
    (map-set transactions
      { transaction-id: transaction-id }
      {
        machine-id: machine-id,
        product-id: product-id,
        buyer: tx-sender,
        amount: price,
        timestamp: stacks-block-height,
        verified: true
      }
    )
    
    ;; Update product inventory
    (let
      (
        (new-stock (- (get current-stock product) u1))
      )
      (map-set products
        { machine-id: machine-id, product-id: product-id }
        (merge product {
          current-stock: new-stock,
          total-sold: (+ (get total-sold product) u1),
          needs-restock: (<= new-stock (get restock-threshold product))
        })
      )
    )
    
    ;; Update machine stats
    (map-set machines
      { machine-id: machine-id }
      (merge machine {
        total-sales: (+ (get total-sales machine) u1),
        total-revenue: (+ (get total-revenue machine) price),
        pending-withdrawal: (+ (get pending-withdrawal machine) operator-amount)
      })
    )
    
    ;; Update machine statistics
    (map-set machine-stats
      { machine-id: machine-id }
      (merge stats {
        daily-sales: (+ (get daily-sales stats) u1),
        daily-revenue: (+ (get daily-revenue stats) price),
        weekly-sales: (+ (get weekly-sales stats) u1),
        weekly-revenue: (+ (get weekly-revenue stats) price)
      })
    )
    
    ;; Update operator earnings
    (update-operator-earnings (get operator machine) operator-amount)
    
    (var-set transaction-nonce transaction-id)
    (ok transaction-id)
  )
)

;; Restock product
(define-public (restock-product (machine-id uint) (product-id uint) (quantity uint))
  (let
    (
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (product (unwrap! (map-get? products { machine-id: machine-id, product-id: product-id }) ERR_PRODUCT_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get operator machine)) ERR_UNAUTHORIZED)
    (asserts! (> quantity u0) ERR_INVALID_AMOUNT)
    
    (map-set products
      { machine-id: machine-id, product-id: product-id }
      (merge product {
        current-stock: (+ (get current-stock product) quantity),
        needs-restock: false
      })
    )
    
    (ok true)
  )
)

;; Update machine status
(define-public (update-machine-status (machine-id uint) (new-status uint))
  (let
    (
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get operator machine)) ERR_UNAUTHORIZED)
    (asserts! (<= new-status STATUS_MAINTENANCE) ERR_INVALID_AMOUNT)
    
    (map-set machines
      { machine-id: machine-id }
      (merge machine {
        status: new-status,
        last-maintenance: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Withdraw earnings
(define-public (withdraw-earnings (machine-id uint))
  (let
    (
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (pending-amount (get pending-withdrawal machine))
    )
    (asserts! (is-eq tx-sender (get operator machine)) ERR_UNAUTHORIZED)
    (asserts! (> pending-amount u0) ERR_INVALID_AMOUNT)
    
    ;; Already settled in real-time during sales
    ;; This function just resets the pending counter
    (map-set machines
      { machine-id: machine-id }
      (merge machine { pending-withdrawal: u0 })
    )
    
    ;; Update operator stats
    (let
      (
        (operator-stats (unwrap! (map-get? operator-earnings { operator: tx-sender }) ERR_UNAUTHORIZED))
      )
      (map-set operator-earnings
        { operator: tx-sender }
        (merge operator-stats {
          total-withdrawals: (+ (get total-withdrawals operator-stats) pending-amount),
          pending-amount: (- (get pending-amount operator-stats) pending-amount)
        })
      )
    )
    
    (ok pending-amount)
  )
)

;; Update product price
(define-public (update-product-price (machine-id uint) (product-id uint) (new-price uint))
  (let
    (
      (machine (unwrap! (map-get? machines { machine-id: machine-id }) ERR_MACHINE_NOT_FOUND))
      (product (unwrap! (map-get? products { machine-id: machine-id, product-id: product-id }) ERR_PRODUCT_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get operator machine)) ERR_UNAUTHORIZED)
    (asserts! (> new-price u0) ERR_INVALID_AMOUNT)
    
    (map-set products
      { machine-id: machine-id, product-id: product-id }
      (merge product { price: new-price })
    )
    
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-machine (machine-id uint))
  (map-get? machines { machine-id: machine-id })
)

(define-read-only (get-product (machine-id uint) (product-id uint))
  (map-get? products { machine-id: machine-id, product-id: product-id })
)

(define-read-only (get-transaction (transaction-id uint))
  (map-get? transactions { transaction-id: transaction-id })
)

(define-read-only (get-machine-stats (machine-id uint))
  (map-get? machine-stats { machine-id: machine-id })
)

(define-read-only (get-operator-earnings (operator principal))
  (map-get? operator-earnings { operator: operator })
)

(define-read-only (get-product-count (machine-id uint))
  (map-get? product-count { machine-id: machine-id })
)

(define-read-only (get-machine-count)
  (var-get machine-nonce)
)

(define-read-only (get-transaction-count)
  (var-get transaction-nonce)
)

(define-read-only (get-network-fee-rate)
  (var-get network-fee-rate)
)

;; Admin functions

(define-public (update-network-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-fee u1000) ERR_INVALID_AMOUNT) ;; Max 10%
    (var-set network-fee-rate new-fee)
    (ok true)
  )
)

;; title: vending-machine-controller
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

