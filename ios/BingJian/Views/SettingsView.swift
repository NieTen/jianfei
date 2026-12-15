import SwiftUI

/// “我的”首页：只放身份卡和直达入口，不放说明文字；入口名称与目标页面标题一致。
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmLogout = false
    @State private var logoutContext: UUID?
    @State private var loggingOut = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                profileCard

                menuGroup {
                    settingsLink("身体档案", symbol: "person.text.rectangle", color: Palette.teal, id: "body") {
                        ProfileEditorView()
                    }
                    rowDivider
                    settingsLink("单位与餐次", symbol: "scalemass", color: Palette.purple, id: "preferences") {
                        UsagePreferencesView()
                    }
                    rowDivider
                    settingsLink("常用食物", symbol: "bookmark", color: Palette.peach, id: "favorites") {
                        FavoritesManagementView()
                    }
                    rowDivider
                    settingsLink("提醒与通知", symbol: "bell", color: Palette.peach, id: "reminders") {
                        ReminderSettingsView()
                    }
                    if model.canUseAI {
                        rowDivider
                        settingsLink("AI 与估算偏好", symbol: "sparkles", color: Palette.purple, id: "ai") {
                            AISettingsView()
                        }
                    }
                }

                menuGroup {
                    settingsLink("苹果健康", symbol: "heart", color: Palette.peach, id: "health") {
                        HealthSettingsView()
                    }
                    rowDivider
                    settingsLink("账号与隐私", symbol: "lock.shield", color: Palette.teal, id: "privacy") {
                        SecurityPrivacyView()
                    }
                    rowDivider
                    settingsLink("备份与恢复", symbol: "externaldrive", color: Palette.sage, id: "data") {
                        DataManagementView()
                    }
                }

                accountAction

                Text("并肩 " + appVersion)
                    .font(.caption2).foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("page.end.settings")
            }
            .padding(16)
            .buttonStyle(.plain)
        }
        .background(Palette.canvas)
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .alert("退出登录？", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("确认退出", role: .destructive) {
                guard !loggingOut, logoutContext == model.localDataContext, model.session != nil else { return }
                loggingOut = true
                Task {
                    defer { loggingOut = false }
                    guard logoutContext == model.localDataContext else { return }
                    await model.logout()
                }
            }
        } message: {
            Text("此设备将退出当前账号。已保存的记录会保留，重新登录后可以查看。")
        }
        .onChange(of: model.localDataContext) { _, _ in
            logoutContext = nil
            confirmLogout = false
        }
    }

    // MARK: - 身份卡：只显示头像、昵称和会员徽章

    private var profileCard: some View {
        NavigationLink {
            PersonalInfoView()
        } label: {
            Surface {
                HStack(spacing: 16) {
                    PersonalAvatarView()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.personalDisplayName)
                            .font(.title2.bold()).foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        membershipBadge
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(Palette.secondary).accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel("个人信息")
        .accessibilityValue([model.personalDisplayName, model.personalSexDisplayName, membershipLabel].joined(separator: "，"))
        .accessibilityIdentifier("settings.profile")
    }

    private var membershipLabel: String {
        if model.hasSVIPIdentity { return "SVIP 会员" }
        if model.session != nil, model.isCloudMode, model.entitlements.isEmpty { return "SVIP 身份尚未确认" }
        return "SVIP 未开通"
    }

    private var membershipBadge: some View {
        let active = model.hasSVIPIdentity
        return Label("SVIP", systemImage: active ? "crown.fill" : "crown")
            .font(.caption.weight(.bold))
            .foregroundStyle(active ? Palette.peach : Color.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(active ? Palette.warm : Color.secondary.opacity(0.12), in: Capsule())
    }

    // MARK: - 登录与退出

    @ViewBuilder
    private var accountAction: some View {
        if model.session != nil {
            Button(role: .destructive) {
                logoutContext = model.localDataContext
                confirmLogout = true
            } label: {
                Text("退出登录").font(.body.weight(.semibold)).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
            }
            .disabled(loggingOut)
            .accessibilityIdentifier("settings.logout")
        } else {
            NavigationLink { CloudAccountView() } label: {
                Text("登录或注册").font(.body.weight(.semibold)).foregroundStyle(Palette.teal)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
            }
            .accessibilityIdentifier("settings.login")
        }
    }

    // MARK: - 布局

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 73)
    }

    private func menuGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.border, lineWidth: 0.5).allowsHitTesting(false) }
    }

    private func settingsLink<Destination: View>(_ title: String, symbol: String, color: Color, id: String,
                                                 @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            SettingsRow(title: title, symbol: symbol, color: color)
                .padding(.vertical, 4).padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings." + id)
    }
}

struct ConnectionSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var discovery = ServerDiscovery()
    @State private var username = UserDefaults.standard.string(forKey: "last_username") ?? ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var registration = false
    @State private var mergeLocal = true
    @State private var recovering = false
    @State private var recoveryCode = ""
    @State private var savedRecovery = ""
    @State private var error: String?
    @State private var errorTitle = "账号操作未完成"
    @State private var accountErrors: [AccountField: String] = [:]
    @State private var submitted = false
    @State private var busy = false
    @State private var changingIdentity = false
    @State private var operationID = UUID()

    private var accountInput: AccountInput {
        AccountInput(username: username, password: password, displayName: displayName)
    }

    var body: some View {
        if model.isCloudMode { CloudAccountView() }
        else { privateServerForm }
    }

    private var privateServerForm: some View {
        AppForm {
            FormIntro(title: "连接你的记录空间", subtitle: "后台地址只需保存一次，之后可随时在这里更改。", symbol: "externaldrive", color: Palette.teal)
            Section("私有服务器") {
                NavigationLink("核验服务身份与证书指纹") { ServerPairingView() }
                FormField(title: "后台地址") {
                    TextField("http:// 或 https://服务器地址", text: $model.serverURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("保存后台地址") {
                    let address = model.serverURL
                    run(changesIdentity: true) { context in
                        defer { if context != model.localDataContext { clearPrivateCredentials() } }
                        try await model.saveServerAddress(address)
                        model.notice = "地址已保存，后续启动自动使用"
                    }
                }
                Button("测试后台连接") {
                    run(changesIdentity: true) { context in
                        defer { if context != model.localDataContext { clearPrivateCredentials() } }
                        try await model.checkConnection()
                    }
                }
                Button(discovery.searching ? "重新发现内网服务" : "发现内网服务") { discovery.start() }
                ForEach(discovery.servers) { server in Button(server.name) { model.serverURL = server.url } }
                Text("支持 HTTP 和 HTTPS。HTTP 明文传输，建议仅在可信局域网使用；HTTPS 内网证书需要在 iPhone 中建立信任。").font(.caption).foregroundStyle(.secondary)
            }
            if let session = model.session {
                Section("当前账号") {
                    LabeledContent("称呼", value: session.displayName)
                    NavigationLink("设备管理") { DeviceManagementView() }
                    NavigationLink("权限与授权") { PrivacyPermissionsView() }
                }
            } else {
                Section("登录或开户") {
                    Toggle("创建新账号", isOn: $registration).disabled(busy)
                    AccountFieldsView(username: $username, password: $password, displayName: $displayName,
                                      registration: registration, errors: accountErrors).disabled(busy)
                    Toggle("将当前未绑定的离线记录关联到此账号", isOn: $mergeLocal)
                    Button(registration ? "开户并登录" : "登录", action: authenticate).buttonStyle(FilledActionStyle()).disabled(busy)
                    if busy { ProgressView() }
                    Button("使用恢复凭据重设密码") { recovering = true }
                }
            }
            if !savedRecovery.isEmpty {
                Section("请保存恢复凭据") {
                    Text(savedRecovery).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Text("此凭据可重置账号密码，请离线妥善保管。").font(.caption).foregroundStyle(.secondary)
                    Button("复制恢复凭据") { UIPasteboard.general.string = savedRecovery }
                }
            }
        }
        .disabled(busy)
        .navigationTitle(model.session == nil ? "私有服务器登录" : "私有服务器")
        .onDisappear { discovery.stop() }
        .onChange(of: model.localDataContext) { _, _ in
            guard !(busy && changingIdentity) else { return }
            operationID = UUID(); busy = false
            username = ""; password = ""; displayName = ""; recoveryCode = ""; savedRecovery = ""
            accountErrors = [:]; submitted = false; recovering = false; error = nil
        }
        .onChange(of: accountInput) { previous, value in
            if submitted { accountErrors = value.updatedErrors(from: previous, errors: accountErrors, registration: registration) }
        }
        .onChange(of: registration) { _, _ in submitted = false; accountErrors = [:] }
        .sheet(isPresented: $recovering) {
            NavigationStack {
                AppForm {
                    FormIntro(title: "找回你的记录", subtitle: "使用开户时保存的恢复凭据重设密码。", symbol: "key", color: Palette.purple)
                    FormField(title: "用户名") { TextField("用户名", text: $username).textInputAutocapitalization(.never) }
                    FormField(title: "恢复凭据") { SecureField("恢复凭据", text: $recoveryCode) }
                    FormField(title: "新密码") { SecureField("至少 10 位", text: $password) }
                    Button("重设密码") {
                        let address = model.serverURL, name = username, code = recoveryCode, replacement = password
                        errorTitle = "重设密码未完成"
                        run { context in
                            try await model.api.configure(address)
                            try model.checkLocalContext(context)
                            let apiContext = await model.api.requestContext()
                            try model.checkLocalContext(context)
                            let response = try await model.api.send("auth/recover", method: "POST", body: [
                                "username": .string(name), "recovery_code": .string(code), "new_password": .string(replacement)
                            ], authenticated: false, expectedContext: apiContext)
                            try model.checkLocalContext(context)
                            savedRecovery = response.object?.text("recovery_code") ?? ""
                            password = ""; recoveryCode = ""; recovering = false
                        }
                    }
                }.disabled(busy).navigationTitle("恢复账号").toolbar { Button("关闭") { recovering = false }.disabled(busy) }
            }
        }
        .alert(errorTitle, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func authenticate() {
        submitted = true
        accountErrors = accountInput.validationErrors(registration: registration)
        guard accountErrors.isEmpty else { return }
        let input = accountInput, registering = registration, merge = mergeLocal
        errorTitle = registering ? "开户未完成" : "登录未完成"
        run(changesIdentity: true) { _ in
            try await model.authenticate(username: input.username, password: input.password, displayName: input.displayName,
                                         register: registering, mergeLocal: merge)
            savedRecovery = model.session?.recoveryCode ?? ""
            submitted = false; accountErrors = [:]; password = ""
        }
    }

    private func clearPrivateCredentials() {
        username = ""; password = ""; displayName = ""; recoveryCode = ""; savedRecovery = ""
        accountErrors = [:]; submitted = false; recovering = false
    }

    private func run(changesIdentity: Bool = false, _ operation: @escaping @MainActor (UUID) async throws -> Void) {
        guard !busy else { return }
        let context = model.localDataContext, token = UUID()
        operationID = token
        busy = true
        changingIdentity = changesIdentity
        error = nil
        Task {
            defer { if operationID == token { busy = false; changingIdentity = false } }
            do {
                try model.checkLocalContext(context)
                try await operation(context)
            } catch is CancellationError { }
            catch {
                guard operationID == token, changesIdentity || context == model.localDataContext else { return }
                if let apiError = error as? APIError {
                    for (key, message) in apiError.fieldErrors {
                        if let field = AccountField(rawValue: key) { accountErrors[field] = message }
                    }
                }
                if accountErrors.isEmpty { self.error = error.localizedDescription }
            }
        }
    }
}

struct DeviceManagementView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [JSONObject] = []
    @State private var loading = false
    @State private var busy = false
    @State private var loadID = UUID()
    @State private var error: String?
    @State private var selectedDevice: JSONObject?
    @State private var confirmRevoke = false
    @State private var confirmLogoutAll = false

    var body: some View {
        AppList {
            FormIntro(title: "管理已登录的设备", subtitle: "查看设备状态，移除不再使用的登录。", symbol: "iphone.gen3", color: Palette.purple)
            if model.session != nil {
                Section {
                    Text("撤销设备后，它将不能继续访问此账号。撤销当前手机会退出本次登录，本机记录仍会保留。")
                        .font(.subheadline)
                }
                ForEach(devices.indices, id: \.self) { index in
                    let device = devices[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(device.text("name")).font(.headline)
                        if device.text("id") == model.deviceId { Text("当前设备").font(.caption) }
                        Text(device["revoked_at"]?.string == nil ? "有效设备" : "已撤销").font(.caption)
                        if device["revoked_at"]?.string == nil {
                            Button("撤销此设备", role: .destructive) {
                                selectedDevice = device
                                confirmRevoke = true
                            }.disabled(busy)
                        }
                    }
                }
                Section {
                    Button("退出全部设备", role: .destructive) { confirmLogoutAll = true }.disabled(busy)
                }
            } else {
                Section { NavigationLink("登录与注册") { CloudAccountView() } }
            }
            if loading || busy { ProgressView("正在处理…") }
        }
        .navigationTitle("设备管理")
        .task(id: model.localDataContext) { await load() }
        .refreshable { await load() }
        .onChange(of: model.localDataContext) { _, _ in
            loadID = UUID(); devices = []; selectedDevice = nil
            confirmRevoke = false; confirmLogoutAll = false; error = nil
            dismiss()
        }
        .alert("撤销这台设备的登录？", isPresented: $confirmRevoke) {
            Button("确认撤销设备", role: .destructive) {
                if let selectedDevice { revoke(selectedDevice.text("id")) }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("本机记录不会被删除。") }
        .alert("退出所有设备上的登录？", isPresented: $confirmLogoutAll) {
            Button("确认退出全部设备", role: .destructive) { revoke(nil) }
            Button("取消", role: .cancel) {}
        } message: { Text("所有设备都需要重新登录，本机记录会保留。") }
        .alert("设备操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func load() async {
        let context = model.localDataContext, token = UUID()
        loadID = token
        guard model.session != nil else { devices = []; loading = false; return }
        loading = true
        defer { if loadID == token { loading = false } }
        do {
            let rows = try await model.api.send("devices").array?.compactMap(\.object) ?? []
            try model.checkLocalContext(context)
            guard loadID == token, !Task.isCancelled else { return }
            devices = rows
        } catch {
            if context == model.localDataContext, loadID == token, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func revoke(_ device: String?) {
        guard !busy else { return }
        let context = model.localDataContext
        busy = true
        Task {
            defer { if context == model.localDataContext { busy = false } }
            do {
                try model.checkLocalContext(context)
                if let device {
                    let apiContext = await model.api.requestContext()
                    try model.checkLocalContext(context)
                    _ = try await model.api.send("auth/revoke-device", method: "POST", body: ["device_id": .string(device)], expectedContext: apiContext)
                    try model.checkLocalContext(context)
                    if device == model.deviceId { await model.logout() }
                    else { await load() }
                } else {
                    try await model.logoutAll()
                }
            } catch { if context == model.localDataContext { self.error = error.localizedDescription } }
        }
    }
}

/// 只保存当前页；向前翻页使用首条边界，不积累历史页面数组。
struct LocalPageControls: View {
    var previous: Bool
    var next: Bool
    var loading: Bool
    var onPrevious: () -> Void
    var onNext: () -> Void
    var body: some View {
        HStack {
            Button("上一页", action: onPrevious).disabled(!previous || loading)
            Spacer()
            if loading { ProgressView() }
            Text("每页 50 条").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("下一页", action: onNext).disabled(!next || loading)
        }.buttonStyle(.borderless)
    }
}

struct ConflictDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conflictId: String
    @State private var conflict: SyncConflict?
    @State private var loadedContext: UUID?
    @State private var mergedText = ""
    @State private var showMerge = false
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        AppList {
            if loading { ProgressView("读取记录") }
            if let message { Text(message).foregroundStyle(.secondary) }
            if let conflict {
                Section("本机版本") {
                    versionContents(conflict.local)
                }
                Section("账号中的版本") {
                    versionContents(conflict.remote)
                }
                Section {
                    Button(conflict.remote?.deletedAt != nil || conflict.remote == nil ? "将本机内容另存为新记录" : "保留本机内容") {
                        Task { await resolve(conflict, keepLocal: true) }
                    }
                    Button(conflict.remote == nil || conflict.remote?.deletedAt != nil ? "接受删除" : "采用账号中的版本") {
                        Task { await resolve(conflict, keepLocal: false) }
                    }
                    Button("手动合并字段") {
                        mergedText = (try? Codec.json(conflict.local.payload)) ?? "{}"
                        showMerge = true
                    }.disabled(conflict.remote == nil || conflict.remote?.deletedAt != nil)
                }.disabled(loading || loadedContext != model.localDataContext)
            }
        }
        .navigationTitle("合并记录")
        .task(id: model.localDataContext) { await load() }
        .sheet(isPresented: $showMerge) {
            NavigationStack {
                AppForm {
                    FormIntro(title: "合并记录内容", subtitle: "编辑合并后的 JSON 字段，保存时会校验数据。", symbol: "square.stack.3d.up", color: Palette.peach)
                    Section("合并后的字段") {
                        TextEditor(text: $mergedText).font(.system(.caption, design: .monospaced)).frame(minHeight: 300)
                    }
                    if let message { Text(message).foregroundStyle(.red) }
                }
                .navigationTitle("字段合并")
                .toolbar {
                    Button("提交合并") {
                        Task {
                            guard let original = conflict else { return }
                            var merged = original
                            do {
                                merged.local.payload = try JSONDecoder().decode(JSONObject.self, from: Data(mergedText.utf8))
                                try RecordValidator.validate(merged.local)
                                await resolve(merged, keepLocal: true, expectedLocal: original.local)
                            } catch { message = error.localizedDescription }
                        }
                    }.disabled(loading || loadedContext != model.localDataContext)
                }
            }
        }
    }

    @ViewBuilder
    private func versionContents(_ record: AppRecord?) -> some View {
        if let record, record.deletedAt == nil {
            LabeledContent("记录日期", value: record.businessDate)
            if record.kind == "weight", let weight = record.decode(WeightEntry.self) {
                LabeledContent("体重", value: model.weightUnit.formatted(kilograms: weight.correctedWeightKg ?? weight.weightKg))
            } else if record.kind == "meal", let meal = record.decode(MealEntry.self) {
                LabeledContent("餐次", value: MealTypes.name(meal.mealType))
                if !meal.items.isEmpty { Text(meal.items.map(\.name).joined(separator: "、")) }
            }
            DisclosureGroup("查看完整内容") {
                Text((try? Codec.json(record.payload)) ?? "")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
        } else {
            Text("已删除").foregroundStyle(.secondary)
        }
    }

    private func load() async {
        let context = model.localDataContext
        conflict = nil; loadedContext = nil; showMerge = false; message = nil
        loading = true
        defer { if context == model.localDataContext { loading = false } }
        do {
            let store = try model.requireStore()
            let value = try await store.conflict(conflictId)
            try Task.checkCancellation()
            guard context == model.localDataContext, store === (try model.requireStore()) else { return }
            conflict = value
            loadedContext = context
            if value == nil { message = "这条记录已经处理好了。" }
        } catch is CancellationError {
        } catch { if context == model.localDataContext { message = error.localizedDescription } }
    }

    private func resolve(_ value: SyncConflict, keepLocal: Bool, expectedLocal: AppRecord? = nil) async {
        let context = model.localDataContext
        guard loadedContext == context else { return }
        loading = true
        defer { if context == model.localDataContext { loading = false } }
        do {
            try await model.resolveConflict(value, keepLocal: keepLocal, expectedLocal: expectedLocal)
            guard context == model.localDataContext else { return }
            showMerge = false
            dismiss()
        } catch { if context == model.localDataContext { message = error.localizedDescription } }
    }
}
