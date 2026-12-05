//
//  Pomo_TAPApp.swift
//  Pomo TAP Watch App
//
//  Created by 许宗桢 on 2024/9/22.
//

import SwiftUI
import UserNotifications
import os
import WatchKit

@main
struct Pomo_TAPApp: App {
    // 直接使用TimerModel
    @StateObject private var timerModel: TimerModel

    // 深度链接管理器
    @StateObject private var deepLinkManager: DeepLinkManager

    // 场景阶段：用于在 app 激活时消费来自控制中心控件的待处理动作
    @Environment(\.scenePhase) private var scenePhase

    // 自定义初始化器
    init() {
        // 尽早启动 StoreKit 交易监听（Transaction.updates），避免漏掉启动前完成 / 待批准的交易
        _ = PurchaseManager.shared
        let timerModel = TimerModel()
        let deepLinkManager = DeepLinkManager(timerModel: timerModel)
        // App Intents / App Shortcuts 经同一个 DeepLinkManager 执行
        TimerIntentRouter.deepLinkManager = deepLinkManager

        self._timerModel = StateObject(wrappedValue: timerModel)
        self._deepLinkManager = StateObject(wrappedValue: deepLinkManager)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(timerModel)
                .environmentObject(deepLinkManager)
                .onOpenURL { url in
                    Task {
                        let result = await deepLinkManager.handleDeepLink(url)
                        await handleDeepLinkResult(result)
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    // 控件通过 openAppWhenRun 唤起 app（不携带 URL），在激活时取出待处理动作
                    if newPhase == .active {
                        drainPendingControlAction()
                    }
                }
                // 通知权限：不在启动时索要，而是在第一次开始计时时请求（见 NotificationManager.ensureAuthorization）；
                // 若已被拒绝，只在开始计时时提示一次，不再每次启动都弹窗打扰
                .alert(NSLocalizedString("需要通知权限", comment: ""), isPresented: $timerModel.showNotificationDeniedHint) {
                    Button(NSLocalizedString("OK", comment: "确认按钮"), role: .cancel) { }
                } message: {
                    Text(NSLocalizedString("Notification_Denied_Hint", comment: "通知被拒绝时的开启指引"))
                }
                .task {
                    // 冷启动（由控件唤起）时也消费一次待处理动作
                    drainPendingControlAction()
                }
        }
    }

    // MARK: - 控制中心控件动作消费
    /// 取出控件写入 App Group 的待处理深度链接，经既有幂等的 `DeepLinkManager` 执行。
    @MainActor
    private func drainPendingControlAction() {
        guard let urlString = ControlActionBridge.takePendingAction(),
              let url = URL(string: urlString) else {
            return
        }
        Task {
            let result = await deepLinkManager.handleDeepLink(url)
            await handleDeepLinkResult(result)
        }
    }

    // MARK: - 深度链接结果处理
    @MainActor
    private func handleDeepLinkResult(_ result: DeepLinkResult) async {
        switch result {
        case .success(let message):
            print("✅ 深度链接执行成功: \(message)")

        case .duplicate(let message):
            print("🔄 深度链接重复请求: \(message)")

        case .failed(let error):
            print("❌ 深度链接执行失败: \(error)")

        case .unsupported(let action):
            print("⚠️ 不支持的深度链接操作: \(action)")
        }
    }
}
