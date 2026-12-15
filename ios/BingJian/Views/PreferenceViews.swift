import SwiftUI

struct UsagePreferencesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        AppList {
            Section {
                Picker("体重单位", selection: Binding(get: { model.weightUnit }, set: { model.setWeightUnit($0) })) {
                    ForEach(WeightUnit.allCases) { Text($0.title).tag($0) }
                }
                NavigationLink("餐次与统计习惯") { RecordingPreferencesView() }
            }
            // 常用食物、提醒与通知、AI 设置已移到“我的”首页直达，这里只保留单位与餐次。
        }
        .navigationTitle("单位与餐次")
    }
}

private struct RecordingPreferencesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var meals: [String] = []
    @State private var energyUnit = "kcal"
    @State private var timezone = TimeZone.current.identifier
    @State private var startMinutes = 0
    @State private var loadedContext: UUID?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        AppForm {
            Section {
                ForEach(MealTypes.all, id: \.self) { meal in
                    Toggle(MealTypes.name(meal), isOn: Binding(get: { meals.contains(meal) }, set: { selected in
                        meals.removeAll { $0 == meal }
                        if selected { meals.append(meal) }
                    }))
                }
            } header: { Text("常规餐次") } footer: { Text("餐次调整从下一个统计日生效。") }
            Section {
                Picker("能量单位", selection: $energyUnit) { Text("千卡").tag("kcal"); Text("千焦").tag("kJ") }
                Picker("统计时区", selection: $timezone) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
                }
                Picker("一天开始时间", selection: $startMinutes) {
                    ForEach(0..<24, id: \.self) { hour in Text(String(format: "%02d:00", hour)).tag(hour * 60) }
                }
            }
        }
        .navigationTitle("餐次与统计习惯")
        .onAppear {
            guard loadedContext == nil else { return }
            loadedContext = model.localDataContext
            let profile = model.editableProfile
            meals = profile.routineMeals
            timezone = profile.timezone
            startMinutes = profile.dayStartMinutes
            energyUnit = profile.energyUnit
        }
        .onChange(of: model.localDataContext) { _, _ in dismiss() }
        .toolbar {
            Button("保存") {
                guard loadedContext == model.localDataContext, !saving else { return }
                saving = true
                Task {
                    defer { saving = false }
                    guard loadedContext == model.localDataContext else { return }
                    var profile = model.editableProfile
                    profile.routineMeals = MealTypes.all.filter { meals.contains($0) }
                    profile.timezone = timezone
                    profile.dayStartMinutes = startMinutes
                    profile.energyUnit = energyUnit
                    do {
                        try await model.saveProfile(profile)
                        if loadedContext == model.localDataContext { dismiss() }
                    } catch {
                        if loadedContext == model.localDataContext { message = error.localizedDescription }
                    }
                }
            }.disabled(saving || meals.isEmpty)
        }
        .alert("偏好未保存", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}

struct AISettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var weightMultiplier: Double = 1
    @State private var calorieMultiplier: Double = 1
    @State private var saving = false
    @State private var error: String?
    var body: some View {
        AppForm {
            if model.canUseAI {
                FormIntro(title: "更了解你的每一餐", subtitle: "核对照片处理授权，也可以保存自己的份量与热量偏好。", symbol: "sparkles", color: Palette.purple)
                if model.isCloudMode {
                    Section("云端识别") {
                        NavigationLink("云端模型与照片处理授权") { AIConnectionEditorView() }
                        LabeledContent("处理方", value: model.cloudAI.text("provider_name", fallback: "尚未配置"))
                        LabeledContent("当前模型", value: model.cloudAI.text("model_id", fallback: "未选择"))
                        Text("餐食识别由云端执行，接口与密钥由云端统一管理。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section("识别方式") {
                        NavigationLink("设置 AI 接口、密钥与模型") { AIConnectionEditorView() }
                        Picker("默认模式", selection: $model.aiMode) {
                            Text("本机 Vision 分类").tag("device")
                            Text("Responses API 服务").tag("server")
                        }
                        let ai = model.capabilities["ai"]?.object ?? [:]
                        LabeledContent("服务地址", value: model.aiConfiguration.configured ? model.aiConfiguration.baseUrl : ai.text("host", fallback: "尚未配置"))
                        LabeledContent("模型", value: model.aiConfiguration.model.isEmpty ? ai.text("model", fallback: "未指定") : model.aiConfiguration.model)
                        Text(model.aiConfiguration.external ? "该服务会将照片发送到外部处理方" : "使用配置的内网 AI 服务")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("允许已披露的外部 AI 处理照片", isOn: $model.externalAIConsent)
                        Text("提供方变更后应重新核对授权。照片上传默认去除 EXIF 定位及无关元数据。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("个人估算偏好") {
                    FormField(title: "食物名称") { TextField("匹配同名候选", text: $name) }
                    VStack(alignment: .leading) {
                        Text("份量倍率 \(weightMultiplier.concise)")
                        Slider(value: $weightMultiplier, in: 0.25...3, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("热量倍率 \(calorieMultiplier.concise)")
                        Slider(value: $calorieMultiplier, in: 0.25...3, step: 0.05)
                    }
                    Button("保存个人偏好", action: savePreference).disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("偏好用于以后同名食物的候选估算，最终仍由你确认。").font(.caption).foregroundStyle(.secondary)
                }
                Section("已保存偏好") {
                    ForEach(model.recordIndex.byKind["food_preference"] ?? []) { record in
                        HStack {
                            Text(record.payload.text("food_name"))
                            Spacer()
                            Text("份量 ×\(record.payload.number("weight_multiplier")?.concise ?? "1")")
                                .font(.caption).foregroundStyle(.secondary)
                        }.swipeActions {
                            Button("删除", role: .destructive) {
                                let context = model.localDataContext
                                Task {
                                    guard context == model.localDataContext, model.canUseAI else { return }
                                    do { try await model.deleteRecord(record) }
                                    catch { if context == model.localDataContext { self.error = error.localizedDescription } }
                                }
                            }
                        }
                    }
                }
            } else {
                Section("当前账号未开放 AI") {
                    Text(model.aiAccessMessage)
                    Text("手动记录和已保存的饮食明细仍可使用。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle("AI 与估算偏好")
            .task { if model.isCloudMode { await model.refreshCloudAccount() } }
            .onChange(of: model.localDataContext) { _, _ in
                name = ""
                weightMultiplier = 1
                calorieMultiplier = 1
                saving = false
                error = nil
            }
            .alert("偏好未保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(error ?? "") }
    }

    private func savePreference() {
        guard !saving, model.canUseAI else { return }
        let context = model.localDataContext
        let value = FoodPreference(foodName: name.trimmingCharacters(in: .whitespaces),
                                   weightMultiplier: weightMultiplier, calorieMultiplier: calorieMultiplier)
        saving = true
        Task {
            defer { if context == model.localDataContext { saving = false } }
            do {
                guard context == model.localDataContext, model.canUseAI else { return }
                try await model.saveFoodPreference(value)
                guard context == model.localDataContext else { return }
                name = ""
            } catch { if context == model.localDataContext { self.error = error.localizedDescription } }
        }
    }
}

struct ReminderSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var reminders: ReminderManager
    @State private var remote = false
    var body: some View {
        AppForm {
            FormIntro(title: "给日常一点小提醒", subtitle: "按自己的作息设置，慢慢养成记录习惯。", symbol: "bell.badge", color: Palette.peach)
            Section("本机提醒") {
                Toggle("启用每日提醒", isOn: $reminders.enabled)
                hourPicker("称重提醒", selection: $reminders.weightHour)
                hourPicker("饮食记录提醒", selection: $reminders.mealHour)
                hourPicker("挑战打卡提醒", selection: $reminders.challengeHour)
                Button("保存提醒") { model.perform { try await reminders.save(); model.notice = "提醒设置已保存" } }
            }
            Section("伙伴远程提醒") {
                Toggle("接收新鼓励提醒", isOn: $remote)
                Button("应用远程提醒设置") {
                    model.perform {
                        if remote { try await reminders.enableRemote() }
                        else { _ = try await model.api.send("devices/push", method: "POST", body: ["token": .string(""), "enabled": .bool(false)]) }
                        UserDefaults.standard.set(remote, forKey: "remote_push_enabled")
                    }
                }.disabled(model.session == nil)
                if !model.capabilities.flag("push_available") {
                    Text("当前未提供推送通知，仍可在伙伴页面查看新动态。").font(.caption).foregroundStyle(.secondary)
                }
                Text("通知默认只提示新动态，不包含体重、食物或健康明细。").font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("提醒与通知")
            .task { remote = UserDefaults.standard.bool(forKey: "remote_push_enabled") }
    }

    private func hourPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
        }
    }
}

struct FavoritesManagementView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editing: FoodItem?
    @State private var recordId: String?
    var body: some View {
        AppList {
            FormIntro(title: "常吃的，下次更好记", subtitle: "收藏常用食物，记录时可以直接选用。", symbol: "bookmark", color: Palette.peach)
            ForEach(model.records.filter { $0.kind == "favorite" && $0.deletedAt == nil }) { record in
                if let favorite = record.decode(FavoriteFood.self) {
                    Button {
                        recordId = record.id
                        editing = favorite.food
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(favorite.name)
                            Text(favorite.food.kcal.map { "\($0.concise) kcal" } ?? "营养待补充").font(.caption).foregroundStyle(.secondary)
                        }
                    }.swipeActions { Button("删除", role: .destructive) { model.perform { try await model.deleteRecord(record) } } }
                }
            }
        }.navigationTitle("常用食物")
            .toolbar { Button("添加", systemImage: "plus") { recordId = nil; editing = FoodItem(name: "") } }
            .sheet(item: $editing) { food in
                NavigationStack {
                    FoodEditorView(food: food) { value in
                        model.perform {
                            let record = try AppRecord(kind: "favorite", day: model.day,
                                value: FavoriteFood(name: value.name, food: value), id: recordId ?? UUID().uuidString.lowercased())
                            try await model.saveRecord(record)
                        }
                    }
                }
            }
    }
}
