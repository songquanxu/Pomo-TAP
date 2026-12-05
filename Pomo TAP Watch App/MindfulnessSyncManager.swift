//
//  MindfulnessSyncManager.swift
//  Pomo TAP Watch App
//
//  付费功能：把专注（Work）阶段中真实计时的时段写入「健康」的正念（mindfulSession）。
//
//  记录模型：专注阶段每一段 “运行中” 的区间 = 一个专注片段。
//  - `beginFocusSegment` 在专注阶段开始 / 继续计时时调用（已开启片段时只更新预计结束时间，
//    例如倒计时归零后进入心流正计时，片段连续不断开）。
//  - `endFocusSegment` 在暂停 / 重置 / 跳过 / 自然完成 / 心流停止等所有停止路径调用（幂等）。
//    倒计时片段的结束时间取 `min(现在, 预计结束时间)`，即使 app 晚些才处理完成也不会多记。
//  - 打开的片段持久化到 UserDefaults；app 被系统终止后，下次启动用最后存活时间补记。
//  - 写入失败的片段进入待重试队列，下次写入 / 启动时补写；`HKMetadataKeySyncIdentifier` 保证不重复。
//

import Foundation
import HealthKit
import os

@MainActor
final class MindfulnessSyncManager: ObservableObject {
    enum AuthorizationState: Equatable {
        case unknown
        case authorized
        case denied
        case unavailable
    }

    /// 用户开关（需已解锁才生效）
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            if isEnabled && !oldValue {
                Task { await requestAuthorization() }
            }
        }
    }
    @Published private(set) var authorizationState: AuthorizationState = .unknown

    /// 不足 1 分钟的片段不写入，避免误触产生的噪声数据
    private let minimumSegmentDuration: TimeInterval = 60
    /// 待重试队列上限（例如长期未授权时），只保留最近的片段
    private let maxPendingSegments = 200

    private let healthStore: HKHealthStore? = HKHealthStore.isHealthDataAvailable() ? HKHealthStore() : nil
    private let mindfulType = HKCategoryType(.mindfulSession)
    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "com.songquan.pomoTAP", category: "MindfulnessSync")

    private enum Keys {
        static let enabled = "mindfulSyncEnabled"
        static let openStart = "mindfulOpenSegmentStart"
        static let openExpectedEnd = "mindfulOpenSegmentExpectedEnd"
        static let lastAlive = "mindfulOpenSegmentLastAlive"
        static let pending = "mindfulPendingSegments"
    }

    private struct Segment: Codable {
        let start: Date
        let end: Date
    }

    /// 是否应当写入：已购买 + 开关开启 + 设备支持
    var isActive: Bool {
        PurchaseManager.shared.isUnlocked && isEnabled && healthStore != nil
    }

    init() {
        isEnabled = defaults.bool(forKey: Keys.enabled)
        refreshAuthorizationState()
        recoverOrphanedSegment()
        Task { await flushPendingSegments() }
    }

    // MARK: - Authorization

    func requestAuthorization() async {
        guard let healthStore else {
            authorizationState = .unavailable
            return
        }
        do {
            try await healthStore.requestAuthorization(toShare: [mindfulType], read: [])
        } catch {
            logger.error("请求健康授权失败：\(error.localizedDescription)")
        }
        refreshAuthorizationState()
        if authorizationState == .authorized {
            await flushPendingSegments()
        }
    }

    func refreshAuthorizationState() {
        guard let healthStore else {
            authorizationState = .unavailable
            return
        }
        switch healthStore.authorizationStatus(for: mindfulType) {
        case .sharingAuthorized: authorizationState = .authorized
        case .sharingDenied: authorizationState = .denied
        case .notDetermined: authorizationState = .unknown
        @unknown default: authorizationState = .unknown
        }
    }

    // MARK: - Focus segments

    /// 专注阶段开始 / 继续计时。
    /// - Parameter expectedEnd: 倒计时的预计结束时间；心流正计时传 nil。
    func beginFocusSegment(expectedEnd: Date?) {
        let now = Date()
        if defaults.object(forKey: Keys.openStart) == nil {
            defaults.set(now, forKey: Keys.openStart)
            logger.info("专注片段开始")
        }
        defaults.set(expectedEnd, forKey: Keys.openExpectedEnd)
        defaults.set(now, forKey: Keys.lastAlive)
    }

    /// 计时运行中定期调用，记录最后存活时间（供 app 被终止后补记心流片段）。
    func heartbeat() {
        guard defaults.object(forKey: Keys.openStart) != nil else { return }
        defaults.set(Date(), forKey: Keys.lastAlive)
    }

    /// 结束当前专注片段（幂等：没有打开的片段时不做任何事）。
    func endFocusSegment() {
        guard let start = defaults.object(forKey: Keys.openStart) as? Date else { return }
        let expectedEnd = defaults.object(forKey: Keys.openExpectedEnd) as? Date
        let now = Date()
        let end = expectedEnd.map { min(now, $0) } ?? now
        clearOpenSegment()
        record(Segment(start: start, end: end))
    }

    // MARK: - Private

    private func clearOpenSegment() {
        defaults.removeObject(forKey: Keys.openStart)
        defaults.removeObject(forKey: Keys.openExpectedEnd)
        defaults.removeObject(forKey: Keys.lastAlive)
    }

    /// 上次运行时片段未正常结束（app 被系统终止）：以预计结束 / 最后存活时间补记。
    private func recoverOrphanedSegment() {
        guard let start = defaults.object(forKey: Keys.openStart) as? Date else { return }
        let expectedEnd = defaults.object(forKey: Keys.openExpectedEnd) as? Date
        let lastAlive = defaults.object(forKey: Keys.lastAlive) as? Date ?? start
        let end = min(Date(), expectedEnd ?? lastAlive)
        clearOpenSegment()
        logger.info("补记上次未结束的专注片段")
        record(Segment(start: start, end: end))
    }

    private func record(_ segment: Segment) {
        let duration = segment.end.timeIntervalSince(segment.start)
        guard duration >= minimumSegmentDuration else {
            logger.debug("专注片段过短（\(Int(duration)) 秒），不写入")
            return
        }
        guard isActive else { return }
        Task {
            await save(segment)
            await flushPendingSegments()
        }
    }

    private func save(_ segment: Segment) async {
        guard let healthStore else { return }
        // 以开始时间作为同步标识：重试或重复保存同一片段时由 HealthKit 去重
        let syncID = "PomoTAP.focus.\(Int(segment.start.timeIntervalSince1970))"
        let sample = HKCategorySample(
            type: mindfulType,
            value: HKCategoryValue.notApplicable.rawValue,
            start: segment.start,
            end: segment.end,
            metadata: [
                HKMetadataKeySyncIdentifier: syncID,
                HKMetadataKeySyncVersion: 1
            ]
        )
        do {
            try await healthStore.save(sample)
            logger.info("已写入正念：\(Int(segment.end.timeIntervalSince(segment.start)) / 60) 分钟")
        } catch {
            logger.error("写入正念失败，加入重试队列：\(error.localizedDescription)")
            var pending = loadPending()
            pending.append(segment)
            storePending(Array(pending.suffix(maxPendingSegments)))
        }
    }

    private func flushPendingSegments() async {
        guard isActive, authorizationState == .authorized else { return }
        let pending = loadPending()
        guard !pending.isEmpty else { return }
        storePending([])
        for segment in pending {
            await save(segment)  // 失败会再次入队
        }
    }

    private func loadPending() -> [Segment] {
        guard let data = defaults.data(forKey: Keys.pending),
              let segments = try? JSONDecoder().decode([Segment].self, from: data) else { return [] }
        return segments
    }

    private func storePending(_ segments: [Segment]) {
        if segments.isEmpty {
            defaults.removeObject(forKey: Keys.pending)
        } else if let data = try? JSONEncoder().encode(segments) {
            defaults.set(data, forKey: Keys.pending)
        }
    }
}
