//
//  SettingsView.swift
//  Pomo TAP Watch App
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var timerModel: TimerModel
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @State private var restoreMessage: String?

    var body: some View {
        NavigationStack {
            List {
                // 心流模式开关
                Toggle(isOn: $timerModel.isInfiniteMode) {
                    HStack {
                        Image(systemName: "infinity")
                            .foregroundStyle(.yellow)
                        Text(NSLocalizedString("Flow_Mode", comment: ""))
                    }
                }

                // 重复提醒开关
                Toggle(isOn: $timerModel.enableRepeatNotifications) {
                    HStack {
                        Image(systemName: "bell.badge")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(NSLocalizedString("Repeat_Notifications", comment: ""))
                            Text(NSLocalizedString("Repeat_Notifications_Desc", comment: ""))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Toggle(isOn: $timerModel.enableFinalCountdownHaptics) {
                    HStack {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(NSLocalizedString("Final_Countdown_Haptics", comment: ""))
                            Text(NSLocalizedString("Final_Countdown_Haptics_Desc", comment: ""))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // 付费功能：专注同步到健康 · 正念
                Section {
                    if purchaseManager.isUnlocked {
                        MindfulSyncToggle(mindfulSync: timerModel.mindfulSync)
                    } else {
                        unlockRows
                    }
                } header: {
                    Text(NSLocalizedString("Health_Section", comment: "设置分组：健康"))
                }
            }
            .navigationTitle(NSLocalizedString("Settings", comment: ""))
        }
    }
}

private extension SettingsView {
    @ViewBuilder
    var unlockRows: some View {
        Button {
            Task { await purchaseManager.purchase() }
        } label: {
            HStack {
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Mindful_Sync_Unlock", comment: "解锁正念同步"))
                    Text(NSLocalizedString("Mindful_Sync_Desc", comment: "专注时段记入健康 App 的正念分钟"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    statusLine
                }
                Spacer(minLength: 4)
                if purchaseManager.purchaseState == .purchasing {
                    ProgressView()
                        .frame(width: 20)
                } else if let price = purchaseManager.product?.displayPrice {
                    Text(price)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.mint)
                }
            }
        }
        .disabled(purchaseManager.purchaseState == .purchasing)

        Button {
            Task {
                let unlocked = await purchaseManager.restore()
                restoreMessage = unlocked ? nil : NSLocalizedString("Restore_None", comment: "没有可恢复的购买")
            }
        } label: {
            HStack {
                Text(NSLocalizedString("Restore_Purchases", comment: "恢复购买"))
                if purchaseManager.isRestoring {
                    Spacer()
                    ProgressView()
                        .frame(width: 20)
                }
            }
        }
        .disabled(purchaseManager.isRestoring)

        if let restoreMessage {
            Text(restoreMessage)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var statusLine: some View {
        switch purchaseManager.purchaseState {
        case .pending:
            Text(NSLocalizedString("Purchase_Pending", comment: "等待批准"))
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.red)
        case .idle, .purchasing:
            EmptyView()
        }
    }
}

/// 已解锁后的开关；单独成视图以便观察 `MindfulnessSyncManager` 的变化
private struct MindfulSyncToggle: View {
    @ObservedObject var mindfulSync: MindfulnessSyncManager

    var body: some View {
        Toggle(isOn: $mindfulSync.isEnabled) {
            HStack {
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Mindful_Sync", comment: "同步到正念"))
                    Text(NSLocalizedString("Mindful_Sync_Desc", comment: "专注时段记入健康 App 的正念分钟"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if mindfulSync.isEnabled && mindfulSync.authorizationState == .denied {
                        Text(NSLocalizedString("Mindful_Sync_Denied", comment: "健康写入权限被拒绝"))
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .onAppear { mindfulSync.refreshAuthorizationState() }
    }
}

#Preview {
    SettingsView()
        .environmentObject(TimerModel())
}
