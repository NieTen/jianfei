import Charts
import SwiftUI

struct HealthDetailView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var healthManager: HealthManager
    private var health: HealthDay? {
        (model.recordIndex.byDay[model.day] ?? []).filter { $0.kind == "health_day" }
            .max { $0.updatedAt < $1.updatedAt }?.decode(HealthDay.self)
    }
    private var workouts: [WorkoutEntry] {
        (model.recordIndex.byDay[model.day] ?? []).filter { $0.kind == "workout" }
            .compactMap { $0.decode(WorkoutEntry.self) }.filter { !$0.sourceDeleted }
    }
    private var recentSleep: [Double] {
        let end = model.displayDate
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: model.profile.timezone) ?? .current
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: end) else { return nil }
            let day = TimeFormat.day(date, timezone: model.profile.timezone)
            return (model.recordIndex.byDay[day] ?? []).filter { $0.kind == "health_day" }
                .max { $0.updatedAt < $1.updatedAt }?.decode(HealthDay.self)?.sleepHours
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                PageHeading(title: "身体的日常，也值得看见", subtitle: "活动、休息与消耗，一起了解自己的节奏。", artwork: .health)
                DateStrip()
                Surface {
                    Text("活动与消耗").font(.headline)
                    HStack {
                        MetricView(title: "步数", value: health?.steps, unit: "步", color: Palette.teal)
                        MetricView(title: "活动能量", value: health?.activeKcal, unit: "kcal", color: Palette.peach)
                    }
                    HStack {
                        MetricView(title: "静息能量", value: health?.restingKcal, unit: "kcal", color: Palette.teal)
                        MetricView(title: "距离", value: health?.distanceKm, unit: "km", color: Palette.teal)
                    }
                    HintLabel(text: "运动记录用于查看类型和时长，能量已包含在活动能量中时不重复叠加。")
                }
                Surface {
                    Text("心率与睡眠").font(.headline)
                    HStack {
                        MetricView(title: "平均心率", value: health?.heartRate, unit: "次/分", color: Palette.peach)
                        MetricView(title: "静息心率", value: health?.restingHeartRate, unit: "次/分", color: Palette.peach)
                    }
                    HStack {
                        MetricView(title: "睡眠记录", value: health?.sleepHours, unit: "小时", color: Palette.purple)
                        MetricView(title: "近 7 日有效记录均值", value: recentSleep.isEmpty ? nil : recentSleep.reduce(0, +) / Double(recentSleep.count), unit: "小时", color: Palette.purple)
                    }
                    Text("近 7 日有 \(recentSleep.count) 个有效睡眠记录日。重叠睡眠区间按并集合计，缺失日期不补零。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Surface {
                    Text("运动记录").font(.headline)
                    if workouts.isEmpty { Text("暂无可读取运动记录").foregroundStyle(.secondary) }
                    ForEach(workouts, id: \.sourceId) { workout in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(workout.activityType)
                                Text(workout.sourceName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("\(workout.durationMinutes.concise) 分钟")
                                if let energy = workout.energyKcal { Text("\(energy.concise) kcal").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                Surface {
                    Text(healthManager.status).font(.subheadline)
                    if healthManager.refreshing { ProgressView(value: healthManager.progress) }
                    if let updated = health?.updatedAt, let date = TimeFormat.parse(updated) {
                        Text("最近读取 \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("刷新健康数据") { model.perform { try await model.refreshHealth() } }.disabled(healthManager.refreshing || healthManager.accessIssue != nil)
                    NavigationLink("苹果健康设置") { HealthSettingsView() }
                }
                PrivacyNote()
            }.padding(16)
        }.background(Palette.canvas).navigationTitle("健康数据")
    }
}

struct HealthSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var health: HealthManager
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    var body: some View {
        AppForm {
            if let issue = health.accessIssue {
                Section("健康数据暂不可用") {
                    Label("需要重新签名安装", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(issue).font(.subheadline)
                    Button("重新检查") { model.perform { try await model.authorizeHealth() } }
                }
            }
            Section {
                // 打开开关即请求系统授权并立即读取；系统不会告知应用读取权限被拒绝，只能引导用户去系统设置核对。
                Toggle("读取苹果健康数据", isOn: Binding(get: { model.healthEnabled }, set: { enabled in
                    if enabled { model.perform { try await model.authorizeHealth() } }
                    else { model.healthEnabled = false }
                }))
                .disabled(health.accessIssue != nil)
                Button("立即读取") { model.perform { try await model.refreshHealth() } }
                    .disabled(!model.healthEnabled || health.refreshing || health.accessIssue != nil)
                if health.refreshing { ProgressView(value: health.progress) }
                Text(health.status).font(.caption).foregroundStyle(.secondary)
            } footer: {
                Text("没有步数或运动数据？打开 iPhone“设置 → 健康 → 数据访问与设备 → 并肩”，开启所有类别。")
            }
            Section {
                DatePicker("从这天开始", selection: $startDate, in: ...Date(), displayedComponents: .date)
                Button("补取历史数据") {
                    model.perform {
                        try await model.requireStore().setMetadata("health_disabled_after_delete", value: nil)
                        try await model.refreshHealth(from: startDate)
                    }
                }.disabled(!model.healthEnabled || health.refreshing || health.accessIssue != nil)
            } header: { Text("历史数据") } footer: {
                Text("默认只读取开启当天起的数据，需要更早的记录时在这里补取。")
            }
        }.navigationTitle("苹果健康")
    }
}
