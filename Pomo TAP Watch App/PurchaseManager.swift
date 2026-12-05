//
//  PurchaseManager.swift
//  Pomo TAP Watch App
//
//  StoreKit 2 内购：一次性买断（非消耗型）解锁「专注同步到健康 · 正念」。
//

import Foundation
import StoreKit
import os

@MainActor
final class PurchaseManager: ObservableObject {
    /// 单例：`Transaction.updates` 监听必须从启动起常驻，否则会漏掉在其他设备 / 家长批准后完成的交易。
    static let shared = PurchaseManager()

    /// App Store Connect 中配置的非消耗型商品 ID（同时写在 `PomoTAP.storekit` 本地测试配置里）
    static let mindfulSyncProductID = "songquan.PomoTAP.mindfulSync"

    enum PurchaseState: Equatable {
        case idle
        case purchasing
        case pending        // 等待批准（如家人共享 “询问购买”）
        case failed(String)
    }

    @Published private(set) var isUnlocked: Bool
    @Published private(set) var product: Product?
    @Published private(set) var purchaseState: PurchaseState = .idle
    @Published private(set) var isRestoring = false

    private let logger = Logger(subsystem: "com.songquan.pomoTAP", category: "PurchaseManager")
    /// 仅作启动时的快速显示缓存；真实状态始终以 `Transaction.currentEntitlements` 校验结果为准并回写
    private let unlockedCacheKey = "mindfulSyncUnlockedCache"
    private var updatesTask: Task<Void, Never>?

    private init() {
        isUnlocked = UserDefaults.standard.bool(forKey: unlockedCacheKey)
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.handle(transactionResult: result)
            }
        }
        Task {
            await refreshEntitlements()
            await loadProduct()
        }
    }

    // MARK: - Public

    func loadProduct() async {
        do {
            product = try await Product.products(for: [Self.mindfulSyncProductID]).first
            if product == nil {
                logger.warning("未找到商品：\(Self.mindfulSyncProductID)")
            }
        } catch {
            logger.error("加载商品失败：\(error.localizedDescription)")
        }
    }

    func purchase() async {
        if product == nil { await loadProduct() }
        guard let product else {
            purchaseState = .failed(NSLocalizedString("Product_Unavailable", comment: "商品暂时无法获取"))
            return
        }

        purchaseState = .purchasing
        do {
            switch try await product.purchase() {
            case .success(let verification):
                await handle(transactionResult: verification)
                purchaseState = .idle
            case .pending:
                purchaseState = .pending
            case .userCancelled:
                purchaseState = .idle
            @unknown default:
                purchaseState = .idle
            }
        } catch {
            logger.error("购买失败：\(error.localizedDescription)")
            purchaseState = .failed(NSLocalizedString("Purchase_Failed", comment: "购买失败"))
        }
    }

    /// 恢复购买：与 App Store 同步后重新校验权益。返回是否已解锁。
    @discardableResult
    func restore() async -> Bool {
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
        } catch {
            logger.error("恢复购买失败：\(error.localizedDescription)")
        }
        await refreshEntitlements()
        return isUnlocked
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements(for: Self.mindfulSyncProductID) {
            if case .verified(let transaction) = result, transaction.revocationDate == nil {
                unlocked = true
            }
        }
        setUnlocked(unlocked)
    }

    // MARK: - Private

    private func handle(transactionResult result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else {
            logger.warning("交易校验未通过，忽略")
            return
        }
        if transaction.productID == Self.mindfulSyncProductID {
            setUnlocked(transaction.revocationDate == nil)
        }
        await transaction.finish()
    }

    private func setUnlocked(_ unlocked: Bool) {
        if isUnlocked != unlocked {
            logger.info("正念同步解锁状态：\(unlocked)")
        }
        isUnlocked = unlocked
        UserDefaults.standard.set(unlocked, forKey: unlockedCacheKey)
    }
}
