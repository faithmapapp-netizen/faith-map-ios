import StoreKit
import WebKit

/// Faith Map StoreKit 2 manager — handles Plus subscriptions and lifetime purchase,
/// plus the one-time "extras" products (Gift Plus, Sponsor a Seeker, support tiers,
/// Streak Savers, extra Family Seat, custom badges) for the App Store IAP program
/// (owner-approved 2026-12-15, app-store-iap/PLAN.md).
/// Product IDs match App Store Connect:
///   faithmap_plus_monthly  ($7.99/mo)
///   faithmap_plus_yearly   ($59.99/yr)
///   faithmap_plus_lifetime ($149.99 one-time)
///
/// Extras purchases use DEFERRED FINISH: purchaseItem() reports the transaction
/// to the web app WITHOUT finishing it; the web app verifies with the server
/// (/api/apple/purchase grants the item) and only then sends finishTransaction.
/// A finished consumable is never redelivered, so finishing first could take a
/// payment and grant nothing, unrecoverably. Plus purchases keep the shipped
/// finish-immediately behavior (their entitlements are resolvable server-side
/// via the App Store Server API and Transaction.currentEntitlements).
@available(iOS 15.0, *)
class StoreKitManager: NSObject, ObservableObject {
    static let shared = StoreKitManager()

    static let plusProductIDs = [
        "faithmap_plus_monthly",
        "faithmap_plus_yearly",
        "faithmap_plus_lifetime",
    ]

    /// One-time extras products (app/store-catalog.ts SKUs). The Advent
    /// pack SKU (faithmap_pack_advent2026) is deliberately absent: its
    /// App Store product creation is deferred (owner decision D3,
    /// 2026-12-15), so StoreKit is never asked to load it.
    static let extrasProductIDs = [
        "faithmap_gift_12mo",
        "faithmap_gift_lifetime",
        "faithmap_sponsor_month",
        "faithmap_sponsor_year",
        "faithmap_support_3",
        "faithmap_support_10",
        "faithmap_support_25",
        "faithmap_savers_3pack",
        "faithmap_family_seat",
        "faithmap_badge_aurora",
        "faithmap_badge_mountain_dawn",
        "faithmap_badge_ocean_wave",
        "faithmap_badge_olive_branch",
        "faithmap_badge_lantern_light",
        "faithmap_badge_comet",
        "faithmap_badge_desert_star",
        "faithmap_badge_river_stone",
        "faithmap_badge_bundle",
    ]

    static let productIDs = plusProductIDs + extrasProductIDs

    @Published var products: [Product] = []
    @Published var purchasedProductIDs: Set<String> = []

    private var updateListenerTask: Task<Void, Error>?

    private weak var webView: WKWebView?

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    override init() {
        super.init()
        updateListenerTask = listenForTransactions()
        Task {
            await requestProducts()
            await updatePurchasedProducts()
        }
    }

    deinit {
        updateListenerTask?.cancel()
    }

    /// Fetch products from the App Store.
    func requestProducts() async {
        do {
            let storeProducts = try await Product.products(for: Self.productIDs)
            await MainActor.run {
                self.products = storeProducts.sorted { $0.price < $1.price }
            }
        } catch {
            print("[StoreKit] Failed to fetch products: \(error)")
        }
    }

    /// Purchase a product by ID. Called from the JS bridge.
    func purchase(productID: String) async {
        guard let product = products.first(where: { $0.id == productID }) else {
            notifyWeb(type: "purchaseFailed", productID: productID, message: "Product not found")
            return
        }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await updatePurchasedProducts()
                await transaction.finish()
                // Send the transaction info to the web app for backend verification
                notifyWeb(type: "purchaseSucceeded", productID: productID,
                          message: String(transaction.id))
            case .userCancelled:
                notifyWeb(type: "purchaseCancelled", productID: productID, message: "")
            case .pending:
                notifyWeb(type: "purchasePending", productID: productID, message: "")
            @unknown default:
                notifyWeb(type: "purchaseFailed", productID: productID, message: "Unknown result")
            }
        } catch {
            notifyWeb(type: "purchaseFailed", productID: productID, message: error.localizedDescription)
        }
    }

    /// Purchase an extras (one-time) product by ID, WITHOUT finishing the
    /// transaction. The web app verifies the transaction with the server
    /// and sends finishTransaction once the grant is confirmed; a refused
    /// or lost verify leaves the transaction unfinished (refundable, and
    /// re-listed by listUnfinishedItems on the next restore pass).
    func purchaseItem(productID: String) async {
        // A Plus product arriving on the extras path keeps the shipped
        // Plus behavior — defense in depth; the web coordinator only
        // routes catalog extras here.
        if Self.plusProductIDs.contains(productID) {
            await purchase(productID: productID)
            return
        }
        guard let product = products.first(where: { $0.id == productID }) else {
            notifyWeb(type: "itemPurchaseFailed", productID: productID, message: "Product not found")
            return
        }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                // NO finish here — deferred finish is the whole point.
                notifyWeb(type: "itemPurchaseSucceeded", productID: productID,
                          message: String(transaction.id))
            case .userCancelled:
                notifyWeb(type: "itemPurchaseCancelled", productID: productID, message: "")
            case .pending:
                notifyWeb(type: "itemPurchasePending", productID: productID, message: "")
            @unknown default:
                notifyWeb(type: "itemPurchaseFailed", productID: productID, message: "Unknown result")
            }
        } catch {
            notifyWeb(type: "itemPurchaseFailed", productID: productID, message: error.localizedDescription)
        }
    }

    /// Finish a transaction by ID — called by the web app ONLY after the
    /// server has confirmed the grant for it. Looks the transaction up in
    /// Transaction.unfinished (a finished transaction is no longer there,
    /// so a duplicate finish request is a harmless no-op).
    func finishTransaction(transactionID: String) async {
        for await result in Transaction.unfinished {
            do {
                let transaction = try checkVerified(result)
                if String(transaction.id) == transactionID {
                    await transaction.finish()
                    notifyWeb(type: "transactionFinished", productID: transaction.productID,
                              message: transactionID)
                    return
                }
            } catch {
                print("[StoreKit] Unverified unfinished transaction: \(error)")
            }
        }
    }

    /// Report every unfinished EXTRAS transaction to the web app so it can
    /// re-verify (and finish) each one — the restore path for purchases
    /// whose original verify response was lost. Plus transactions are not
    /// reported here; their restore is AppStore.sync + currentEntitlements.
    func listUnfinishedItems() async {
        var count = 0
        for await result in Transaction.unfinished {
            do {
                let transaction = try checkVerified(result)
                if Self.extrasProductIDs.contains(transaction.productID),
                   transaction.revocationDate == nil {
                    count += 1
                    notifyWeb(type: "itemTransactionPending", productID: transaction.productID,
                              message: String(transaction.id))
                }
            } catch {
                print("[StoreKit] Unverified unfinished transaction: \(error)")
            }
        }
        notifyWeb(type: "itemTransactionsListed", productID: "", message: String(count))
    }

    /// Restore previous purchases.
    func restore() async {
        do {
            try await AppStore.sync()
            await updatePurchasedProducts()
            notifyWeb(type: "restoreCompleted", productID: "", message: "")
        } catch {
            notifyWeb(type: "purchaseFailed", productID: "", message: error.localizedDescription)
        }
    }

    /// Check current entitlements.
    func updatePurchasedProducts() async {
        var purchased: Set<String> = []
        for await result in Transaction.currentEntitlements {
            do {
                let transaction = try checkVerified(result)
                if transaction.revocationDate == nil {
                    purchased.insert(transaction.productID)
                }
            } catch {
                print("[StoreKit] Unverified transaction: \(error)")
            }
        }
        await MainActor.run {
            self.purchasedProductIDs = purchased
        }
        // Notify web of current Plus status. Plus ONLY: now that the
        // extras products load too, currentEntitlements can contain a
        // non-consumable badge — a badge owner is not a Plus member,
        // so the old "any purchase at all" test would be wrong.
        let hasPlus = !purchased.intersection(Set(Self.plusProductIDs)).isEmpty
        notifyWeb(type: "entitlementsUpdated", productID: "", message: hasPlus ? "plus" : "free")
    }

    func listenForTransactions() -> Task<Void, Error> {
        return Task.detached {
            for await result in Transaction.updates {
                do {
                    let transaction = try await self.checkVerified(result)
                    await self.updatePurchasedProducts()
                    if Self.extrasProductIDs.contains(transaction.productID) {
                        // Extras: deferred finish applies here too. Do NOT
                        // finish — hand the transaction to the web app,
                        // which verifies with the server and finishes it
                        // via finishTransaction once granted.
                        if transaction.revocationDate == nil {
                            self.notifyWeb(type: "itemTransactionPending",
                                           productID: transaction.productID,
                                           message: String(transaction.id))
                        }
                    } else {
                        await transaction.finish()
                    }
                } catch {
                    print("[StoreKit] Transaction failed verification: \(error)")
                }
            }
        }
    }

    func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreKitError.unverified
        case .verified(let safe):
            return safe
        }
    }

    enum StoreKitError: Error {
        case unverified
    }

    /// Send a message back to the web app via JS.
    private func notifyWeb(type: String, productID: String, message: String) {
        let escaped = message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
        let js = "window.dispatchEvent(new CustomEvent('faithmap-storekit', {detail:{type:'\(type)',productID:'\(productID)',message:'\(escaped)'}}))"
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    /// Handle messages from the web app JS bridge.
    func handleJSMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "getProducts":
            Task { await requestProducts()
                let ids = products.map { $0.id }.joined(separator: ",")
                notifyWeb(type: "productsLoaded", productID: "", message: ids)
            }
        case "purchase":
            if let productID = body["productID"] as? String {
                Task { await purchase(productID: productID) }
            }
        case "getCapabilities":
            // Extras capability probe (web: ios-item-purchase.tsx). The
            // feature token 'extras1' means: full product list loaded
            // above + deferred finish for one-time items. Older shells
            // never answer, and the web side treats silence as "not
            // capable" and keeps the web-only surfaces.
            notifyWeb(type: "capabilities", productID: "", message: "extras1")
        case "purchaseItem":
            if let productID = body["productID"] as? String {
                Task { await purchaseItem(productID: productID) }
            }
        case "finishTransaction":
            if let transactionID = body["transactionID"] as? String {
                Task { await finishTransaction(transactionID: transactionID) }
            }
        case "listUnfinishedItems":
            Task { await listUnfinishedItems() }
        case "restore":
            Task { await restore() }
        case "checkEntitlements":
            Task { await updatePurchasedProducts() }
        default:
            break
        }
    }
}
