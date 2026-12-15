import SwiftUI

/// 官方账号入口只使用构建时配置的服务地址，不接收用户输入的云端地址。
struct CloudAccountView: View {
    @EnvironmentObject private var model: AppModel
    @State private var mode = "login"
    @State private var email = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var emailCode = ""
    @State private var mergeLocal = false
    @State private var acceptedRules = false
    @State private var localSummary = ""
    @State private var busy = false
    @State private var changingIdentity = false
    @State private var operationID = UUID()
    @State private var message = ""
    @State private var error: String?
    @State private var deviceRecoveryNeeded = false
    @State private var deviceEmailCode = ""

    private var emailInput: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(mode: String = "login") { _mode = State(initialValue: mode) }

    private var title: String { mode == "register" ? "注册账号" : mode == "reset" ? "找回密码" : "登录与注册" }

    var body: some View {
        AppForm {
            FormIntro(title: title, subtitle: "用自己的账号保留记录，也可以继续在本机使用。", symbol: "person.crop.circle", color: Palette.teal)
            if !model.cloudServerConfigured {
                Section("官方云服务尚未启用") {
                    Text("当前版本尚未配置官方云服务。你可以继续离线记录，也可以使用已有的私有服务器。")
                    if !model.isCloudMode {
                        NavigationLink("私有服务器登录") { ConnectionSettingsView() }
                    }
                }
            } else if !model.isCloudMode || !model.cloudServerSelected {
                Section("连接官方云服务") {
                    Text("官方账号与私有服务器账号分别保存。切换后，原空间的记录仍保留在本机。")
                    Button("使用官方云账号") {
                        run(changesIdentity: true) { try await model.enterCloudAccount() }
                    }.buttonStyle(FilledActionStyle()).disabled(busy)
                }
            } else if model.session != nil {
                Section("已登录") {
                    LabeledContent("称呼", value: model.session?.displayName ?? "")
                    Text("账号登录成功，可以返回继续记录。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    NavigationLink("账号与隐私") { SecurityPrivacyView() }
                }
            } else {
                authenticationSections
            }
            if busy { Section { ProgressView("正在处理…") } }
            if !message.isEmpty { Section { Text(message).font(.subheadline) } }
        }
        .navigationTitle(title)
        .task {
            if model.isCloudMode { await model.refreshCloudAccount() }
        }
        .task(id: model.localDataContext) {
            let context = model.localDataContext
            localSummary = ""
            mergeLocal = false
            guard model.session == nil, let store = model.store,
                  let summary = try? await store.recoverySummary(), !summary.flag("bound"),
                  let count = summary.number("record_count"), count > 0, context == model.localDataContext else { return }
            localSummary = "本机有 \(Int(count)) 条未绑定记录，日期从 \(summary.text("first_day")) 到 \(summary.text("last_day"))。"
        }
        .onChange(of: model.localDataContext) { _, _ in
            // 登录、退出和切换官方服务本身会更换上下文，保留该次操作的错误回显。
            guard !(busy && changingIdentity) else { return }
            // 切换身份后，不让旧页面的输入和异步提示继续留在新账号下。
            operationID = UUID()
            busy = false
            mode = "login"
            email = ""
            password = ""
            displayName = ""
            emailCode = ""
            mergeLocal = false
            message = ""
            error = nil
            deviceRecoveryNeeded = false
            deviceEmailCode = ""
        }
        .onChange(of: email) { _, _ in deviceRecoveryNeeded = false; deviceEmailCode = "" }
        .onChange(of: mode) { _, _ in acceptedRules = false; deviceRecoveryNeeded = false; deviceEmailCode = "" }
        .alert("账号操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var authenticationSections: some View {
        Section(mode == "reset" ? "找回账号密码" : mode == "register" ? "注册账号" : "登录账号") {
            FormField(title: "邮箱") {
                TextField("用于登录和找回密码", text: $email)
                    .keyboardType(.emailAddress).textContentType(.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("cloud.email")
            }
            if mode == "register" {
                FormField(title: "称呼") {
                    TextField("你希望显示的名字", text: $displayName).textContentType(.nickname)
                }
            }
            FormField(title: mode == "reset" ? "新密码" : "密码") {
                SecureField(mode == "login" ? "请输入密码" : "至少 10 位", text: $password)
                    .textContentType(mode == "login" ? .password : .newPassword)
                    .accessibilityIdentifier("cloud.password")
            }
            if mode != "login" {
                FormField(title: "邮箱验证码") {
                    TextField("请输入验证码", text: $emailCode).textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("发送邮箱验证码") {
                    let purpose = mode == "register" ? "register" : "reset_password"
                    let destination = emailInput
                    run(success: { message = "验证码请求已受理。若该邮箱符合当前操作条件，请稍后查看收件箱。" }) {
                        try await model.sendCloudEmailCode(email: destination, purpose: purpose)
                    }
                }.disabled(emailInput.isEmpty)
            }
            if mode == "register" {
                Text("云账号使用邮箱登录和找回密码。记录先保存在本机，允许上传后才保存到账号；照片与伙伴共享分别授权。你可以随时管理授权、导出或删除数据。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("我已阅读并同意云账号与数据保存规则", isOn: $acceptedRules)
            }
            if mode != "reset", !localSummary.isEmpty {
                Text(localSummary).font(.footnote)
                Toggle("将当前未绑定的离线记录关联到此账号", isOn: $mergeLocal)
                Text("仅在确定这些离线记录属于此账号时开启。其他账号的本机记录不会自动合并。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(mode == "register" ? "注册并登录" : mode == "reset" ? "重设密码" : "登录") {
                authenticate()
            }.buttonStyle(FilledActionStyle())
                .disabled(emailInput.isEmpty || password.isEmpty || (mode != "login" && emailCode.isEmpty) || (mode == "register" && !acceptedRules))
            if mode == "login" && deviceRecoveryNeeded {
                Text("此安装保存的设备登记已失效。只有你确认要再次使用这台设备时，才通过账号邮箱验证并重新登记；原设备的撤销记录会保留。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("发送设备重新登记验证码") {
                    let destination = emailInput, enteredPassword = password
                    run(success: { message = "设备验证码请求已受理，请查看账号已验证的邮箱。" }) {
                        try await model.sendCloudDeviceRecoveryCode(email: destination, password: enteredPassword)
                    }
                }.disabled(emailInput.isEmpty || password.isEmpty)
                FormField(title: "设备重新登记验证码") {
                    TextField("请输入邮箱验证码", text: $deviceEmailCode).textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("验证邮箱并重新登记此设备") {
                    let destination = emailInput, enteredPassword = password, code = deviceEmailCode, merge = mergeLocal
                    run(changesIdentity: true, success: { deviceRecoveryNeeded = false; deviceEmailCode = "" }) {
                        try await model.recoverCloudDevice(email: destination, password: enteredPassword, code: code, mergeLocal: merge)
                    }
                }.disabled(emailInput.isEmpty || password.isEmpty || deviceEmailCode.isEmpty)
            }
            if mode == "login" {
                NavigationLink("注册新账号") { CloudAccountView(mode: "register") }
                NavigationLink("找回密码") { CloudAccountView(mode: "reset") }
            }
        }.disabled(busy)
    }

    private func authenticate() {
        let destination = emailInput, enteredPassword = password, code = emailCode
        let registering = mode == "register", resetting = mode == "reset"
        let rulesVersion = registering && acceptedRules ? "1" : nil
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines), merge = mergeLocal
        run(changesIdentity: true, success: {
            password = ""
            emailCode = ""
            if resetting { mode = "login"; message = "密码已重设，请使用新密码登录。" }
        }) {
            if resetting {
                try await model.resetCloudPassword(email: destination, code: code, newPassword: enteredPassword)
            } else {
                do {
                    try await model.authenticateCloud(email: destination, password: enteredPassword, displayName: name,
                                                      emailCode: code, register: registering, mergeLocal: merge,
                                                      acceptedRulesVersion: rulesVersion)
                } catch let error as APIError where !registering && ["DEVICE_REVOKED", "DEVICE_OWNER_CONFLICT"].contains(error.code) {
                    deviceRecoveryNeeded = true
                    throw error
                }
            }
        }
    }

    /// 网络操作不触发业务记录重载，旧身份的响应也不再改写当前页面状态。
    private func run(changesIdentity: Bool = false, success: @escaping @MainActor () -> Void = {}, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let context = model.localDataContext
        let identifier = UUID()
        operationID = identifier
        busy = true
        changingIdentity = changesIdentity
        error = nil
        message = ""
        Task { @MainActor in
            defer {
                if operationID == identifier { busy = false; changingIdentity = false }
            }
            do {
                guard context == model.localDataContext else { return }
                try await operation()
                guard operationID == identifier, changesIdentity || context == model.localDataContext else { return }
                if changesIdentity {
                    password = ""
                    emailCode = ""
                    mergeLocal = false
                }
                success()
            } catch is CancellationError { }
            catch {
                guard operationID == identifier, changesIdentity || context == model.localDataContext else { return }
                self.error = error.localizedDescription
            }
        }
    }
}
