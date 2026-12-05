import SwiftUI
import UserNotifications
import os

// MARK: - 通知管理
@MainActor
class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    // MARK: - Private Properties
    private let logger = Logger(subsystem: "com.songquan.pomoTAP", category: "NotificationManager")
    weak var timerModel: TimerModel?

    // MARK: - Notification Identifiers
    /// 通用阶段完成 category：仅 “立即开始”
    nonisolated static let phaseCompletedCategory = "PHASE_COMPLETED"
    /// 下一阶段为长休息时的 category：“立即开始” + “改为休息5分钟”
    nonisolated static let longBreakNextCategory = "PHASE_COMPLETED_LONG_BREAK"
    nonisolated static let startNextPhaseAction = "START_NEXT_PHASE"
    nonisolated static let shortenLongBreakAction = "SHORTEN_LONG_BREAK"
    /// “改为休息5分钟” 对应的休息时长（秒）
    nonisolated static let shortenedLongBreakDuration = 5 * 60
    private let repeatManager = NotificationRepeatManager()  // 重复通知管理器

    // MARK: - Initialization
    init(timerModel: TimerModel? = nil) {
        self.timerModel = timerModel
        super.init()
        UNUserNotificationCenter.current().delegate = self
        // 关键：通知 category 不会跨启动持久化，必须在每次启动时无条件注册，
        // 否则用户授权后的后续启动里 “立即开始下一阶段” 动作按钮会消失。
        registerNotificationCategories()
    }

    // MARK: - Public Methods
    /// 确保通知已授权：首次（未决定）时在此刻请求——即用户第一次开始计时时，而不是启动时（HIG：在需要时再索要权限）。
    /// 已被拒绝时通知 TimerModel 给出一次性提示。
    func ensureAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                logger.info("通知权限请求结果: \(granted)")
                return granted
            } catch {
                logger.error("请求通知权限时出错: \(error.localizedDescription)")
                return false
            }
        case .denied:
            timerModel?.notificationsDenied()
            return false
        @unknown default:
            return false
        }
    }

    /// 安排阶段完成通知。
    /// - Parameters:
    ///   - currentPhaseDurationSeconds: 当前阶段剩余时间（**秒**），用作触发器间隔。
    ///   - nextPhaseDurationMinutes: 下一阶段时长（**分钟**），仅用于通知正文展示。
    func sendNotification(for event: NotificationEvent, currentPhaseDurationSeconds: Int, nextPhaseDurationMinutes: Int) {
        Task {
            do {
                // 检查 / 按需请求权限
                guard await ensureAuthorization() else {
                    logger.warning("通知权限未获得，无法发送通知")
                    return
                }

                // 验证参数
                guard currentPhaseDurationSeconds > 0, nextPhaseDurationMinutes > 0 else {
                    logger.error("无效的阶段持续时间: 当前=\(currentPhaseDurationSeconds)秒, 下一个=\(nextPhaseDurationMinutes)分")
                    return
                }

                // 创建通知内容
                let content = UNMutableNotificationContent()
                content.sound = .default
                content.interruptionLevel = .timeSensitive
                content.relevanceScore = 0.8  // 高相关性评分，提升 Smart Stack 和通知优先级
                content.threadIdentifier = "PomoTAP_Notifications"

                // 标记此通知对应的“正在倒计时的阶段”索引：响应时据此精确判断是否需要推进，
                // 消除 “remainingTime == totalTime” 启发式在 reset/skip/快捷启动后的阶段误判。
                let scheduledPhaseIndex = timerModel?.currentPhaseIndex ?? 0
                content.userInfo = ["scheduledPhaseIndex": scheduledPhaseIndex]

                switch event {
                case .phaseCompleted:
                    content.title = NSLocalizedString("Great_Job", comment: "")

                    // 获取下一个阶段的名称
                    let nextPhaseIndex = ((timerModel?.currentPhaseIndex ?? 0) + 1) % (timerModel?.phases.count ?? 4)
                    let nextPhaseName = timerModel?.phases[nextPhaseIndex].name ?? "Work"
                    let nextPhaseType = localizedPhaseDisplayName(for: nextPhaseName)

                    // 下一阶段是长休息时，额外提供 “改为休息5分钟” 按钮
                    content.categoryIdentifier = nextPhaseName == "Long Break"
                        ? Self.longBreakNextCategory
                        : Self.phaseCompletedCategory

                    content.body = String(
                        format: NSLocalizedString("Notification_Body", comment: "通知内容：%d = 持续时间（分钟），%@ = 阶段类型"),
                        nextPhaseDurationMinutes,
                        nextPhaseType
                    )
                }

                // 创建触发器 - 使用剩余时间（秒）
                let trigger = UNTimeIntervalNotificationTrigger(
                    timeInterval: TimeInterval(currentPhaseDurationSeconds),  // 直接使用秒数
                    repeats: false
                )

                // 创建通知请求 - 使用更具描述性的标识符
                let requestIdentifier = "PomoTAP_\(String(describing: event))_\(Date().timeIntervalSince1970)"
                let request = UNNotificationRequest(
                    identifier: requestIdentifier,
                    content: content,
                    trigger: trigger
                )

                // 移除之前的通知
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()

                // 添加新通知
                try await UNUserNotificationCenter.current().add(request)
                logger.info("通知已安排: \(requestIdentifier), \(currentPhaseDurationSeconds)秒后触发")

                // 如果启用了重复提醒，调度重复通知
                if let timerModel = timerModel, timerModel.enableRepeatNotifications {
                    await repeatManager.scheduleRepeatNotifications(
                        initialDelay: TimeInterval(currentPhaseDurationSeconds),
                        title: content.title,
                        body: content.body,
                        scheduledPhaseIndex: scheduledPhaseIndex,
                        categoryIdentifier: content.categoryIdentifier
                    )
                    logger.info("已启用重复提醒功能")
                }

            } catch {
                logger.error("发送通知失败: \(error.localizedDescription)")
            }
        }
    }

    /// 取消所有重复通知
    func cancelRepeatNotifications() async {
        await repeatManager.cancelAllRepeatNotifications()
    }

    // MARK: - UNUserNotificationCenterDelegate
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        guard actionIdentifier == Self.startNextPhaseAction || actionIdentifier == Self.shortenLongBreakAction else {
            completionHandler()
            return
        }
        // 在 nonisolated 上下文同步取出 Sendable 的值，避免把非 Sendable 的 userInfo 字典捕获进 @MainActor Task
        let scheduledPhaseIndex = response.notification.request.content.userInfo["scheduledPhaseIndex"] as? Int
        let longBreakOverride = actionIdentifier == Self.shortenLongBreakAction
            ? Self.shortenedLongBreakDuration
            : nil
        Task(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            await self.timerModel?.handleNotificationResponse(
                scheduledPhaseIndex: scheduledPhaseIndex,
                longBreakDurationOverride: longBreakOverride
            )
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // watchOS 26 通知展示：前台也使用 list + sound（部署下限 26，无需版本判断，避免已废弃的 .alert）
        completionHandler([.list, .sound])
    }

    // MARK: - Private Methods
    private func localizedPhaseDisplayName(for phaseName: String) -> String {
        switch phaseName.lowercased() {
        case "work", "专注":
            return NSLocalizedString("Phase_Work", comment: "阶段类型：专注")
        case "short break", "短休息":
            return NSLocalizedString("Phase_Short_Break", comment: "阶段类型：短休息")
        case "long break", "长休息":
            return NSLocalizedString("Phase_Long_Break", comment: "阶段类型：长休息")
        default:
            return NSLocalizedString("Phase_Work", comment: "阶段类型：专注默认值")
        }
    }

    /// 注册通知 category（“立即开始下一阶段”，以及长休息前的 “改为休息5分钟”）。
    /// 必须在每次启动时调用——category 不会被系统跨进程/跨启动持久化。
    private func registerNotificationCategories() {
        let nextPhaseAction = UNNotificationAction(
            identifier: Self.startNextPhaseAction,
            title: NSLocalizedString("Start_Immediately", comment: "通知动作：立即开始下一阶段"),
            options: [.foreground, .authenticationRequired]
        )

        let shortenLongBreakAction = UNNotificationAction(
            identifier: Self.shortenLongBreakAction,
            title: NSLocalizedString("Shorten_Long_Break_5_Min", comment: "通知动作：把即将开始的长休息改为 5 分钟并开始"),
            options: [.foreground, .authenticationRequired]
        )

        let category = UNNotificationCategory(
            identifier: Self.phaseCompletedCategory,
            actions: [nextPhaseAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        let longBreakCategory = UNNotificationCategory(
            identifier: Self.longBreakNextCategory,
            actions: [nextPhaseAction, shortenLongBreakAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        UNUserNotificationCenter.current().setNotificationCategories([category, longBreakCategory])
        logger.info("通知 category 已注册（PHASE_COMPLETED / PHASE_COMPLETED_LONG_BREAK）")
    }
}
