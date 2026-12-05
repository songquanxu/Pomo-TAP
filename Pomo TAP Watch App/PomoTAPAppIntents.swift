//
//  PomoTAPAppIntents.swift
//  Pomo TAP Watch App
//
//  App Intents + App Shortcuts：让 Siri、快捷指令、Apple Watch Ultra 操作按钮可以直接开始专注 / 休息、
//  开始或暂停、跳过阶段。意图定义在 app 目标内、以前台模式运行，统一经过幂等的 DeepLinkManager，
//  与小组件 / 控制中心走同一条路径（不在意图里另写一套计时逻辑）。
//

import AppIntents
import Foundation

// MARK: - 路由

/// 意图 → DeepLinkManager 的桥。app 已启动时直接执行；冷启动时 app 尚未建好管理器，
/// 则写入 App Group 待处理动作，由 `Pomo_TAPApp` 在 `.task` / 激活时取出执行（与控制中心控件同一机制）。
@MainActor
enum TimerIntentRouter {
    static weak var deepLinkManager: DeepLinkManager?

    static func route(_ urlString: String) async {
        if let manager = deepLinkManager, let url = URL(string: urlString) {
            _ = await manager.handleDeepLink(url)
        } else {
            ControlActionBridge.setPendingAction(urlString)
        }
    }
}

// MARK: - 意图

// 计时器在 app 进程内运行，且后台运行会话只能在前台申请，所以所有意图都以前台模式立即执行
// （`supportedModes` 必须是字面量常量，供 App Intents 元数据提取）。

struct StartFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent_Start_Focus"
    static let description = IntentDescription("Intent_Start_Focus_Desc")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await TimerIntentRouter.route("pomoTAP://startWork")
        return .result()
    }
}

struct StartBreakIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent_Start_Break"
    static let description = IntentDescription("Intent_Start_Break_Desc")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await TimerIntentRouter.route("pomoTAP://startBreak")
        return .result()
    }
}

struct ToggleTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent_Toggle_Timer"
    static let description = IntentDescription("Intent_Toggle_Timer_Desc")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await TimerIntentRouter.route(ControlActionBridge.toggleURLString)
        return .result()
    }
}

struct SkipPhaseIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent_Skip_Phase"
    static let description = IntentDescription("Intent_Skip_Phase_Desc")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await TimerIntentRouter.route("pomoTAP://skipPhase")
        return .result()
    }
}

// MARK: - App Shortcuts（无需用户配置即可被 Siri / 快捷指令 / 操作按钮使用）

struct PomoTAPShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartFocusIntent(),
            phrases: [
                "用\(.applicationName)开始专注",
                "\(.applicationName)开始专注"
            ],
            shortTitle: "Intent_Start_Focus",
            systemImageName: "brain.head.profile"
        )
        AppShortcut(
            intent: StartBreakIntent(),
            phrases: [
                "用\(.applicationName)开始休息",
                "\(.applicationName)开始休息"
            ],
            shortTitle: "Intent_Start_Break",
            systemImageName: "cup.and.saucer"
        )
        AppShortcut(
            intent: ToggleTimerIntent(),
            phrases: [
                "\(.applicationName)开始或暂停",
                "暂停\(.applicationName)"
            ],
            shortTitle: "Intent_Toggle_Timer",
            systemImageName: "playpause"
        )
        AppShortcut(
            intent: SkipPhaseIntent(),
            phrases: [
                "\(.applicationName)跳过当前阶段"
            ],
            shortTitle: "Intent_Skip_Phase",
            systemImageName: "forward.end"
        )
    }
}
