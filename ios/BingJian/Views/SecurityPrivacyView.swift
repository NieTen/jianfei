import SwiftUI

/// 账号操作与数据授权分开呈现，不展示后台同步过程。
struct SecurityPrivacyView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        AppList {
            Section("账号") {
                if model.session != nil {
                    if model.isCloudMode && model.cloudServerSelected {
                        NavigationLink("修改密码") { CloudPasswordChangeView() }
                        NavigationLink("修改邮箱") { CloudEmailChangeView() }
                    }
                    NavigationLink("设备管理") { DeviceManagementView() }
                } else {
                    NavigationLink("登录与注册") { CloudAccountView() }
                }
                if !model.isCloudMode {
                    NavigationLink(model.session == nil ? "私有服务器登录" : "私有服务器") { ConnectionSettingsView() }
                }
            }
            Section("隐私") {
                NavigationLink("权限与授权") { PrivacyPermissionsView() }
            }
            Section("自己的记录") {
                NavigationLink("备份、恢复与删除") { DataManagementView() }
            }
            Section {
                Text("记录先保存在手机。是否上传、与谁共享、是否允许照片处理，都由你分别决定。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("账号与隐私")
        .task(id: model.localDataContext) {
            if model.isCloudMode && model.session != nil { await model.refreshCloudAccount() }
        }
    }
}

struct PrivacyPermissionsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        AppForm {
            Section("个人记录") {
                Toggle("允许上传个人记录", isOn: $model.syncEnabled)
                Text("开启后，登录时会将本机属于该账号的记录保存到账号。关闭后仍可在手机记录，已经保存到账号的内容不会自动删除。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("餐食照片仍按每餐的照片许可处理，允许上传记录不会自动向伙伴共享。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.session != nil {
                Section("伙伴共享") {
                    NavigationLink("伙伴共享授权") { SharingCenterView() }
                }
            }
            // 即使权益过期，用户仍能撤回之前给出的照片授权。
            if (!model.isCloudMode && model.canUseAI) || model.cloudConsent.flag("allowed") || model.cloudAIRevocationPending {
                Section("照片") {
                    NavigationLink("照片处理授权") { PhotoProcessingPrivacyView() }
                }
            }
        }
        .navigationTitle("权限与授权")
        .task(id: model.localDataContext) {
            if model.isCloudMode && model.session != nil { await model.refreshCloudAccount() }
        }
    }
}

struct PhotoProcessingPrivacyView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var message = ""
    @State private var error: String?

    var body: some View {
        AppForm {
            if model.isCloudMode {
                Section("已给出的照片授权") {
                    Text(model.cloudAIRevocationPending
                         ? "本机已停止新的照片识别。撤回请求尚待服务器确认，重新联网后会继续尝试。"
                         : model.cloudConsent.flag("allowed") ? "已允许披露的处理方接收你选择的餐食照片。你可以随时撤回。" : "当前未授权处理餐食照片。")
                        .font(.subheadline)
                    if model.cloudConsent.flag("allowed") || model.cloudAIRevocationPending {
                        Button(model.cloudAIRevocationPending ? "重试撤回照片处理授权" : "撤回照片处理授权", role: .destructive) {
                            let context = model.localDataContext
                            Task { await revoke(context: context) }
                        }.disabled(busy)
                    }
                }
            } else {
                Section("外部照片处理") {
                    Toggle("允许所选接口处理餐食照片", isOn: $model.externalAIConsent)
                    Text("只对你配置的接口生效。更换处理方后，需要重新确认。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if busy { ProgressView("正在撤回…") }
            if !message.isEmpty { Text(message).font(.subheadline) }
        }
        .navigationTitle("照片处理授权")
        .onChange(of: model.localDataContext) { _, _ in dismiss() }
        .alert("授权操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func revoke(context: UUID) async {
        guard !busy else { return }
        guard context == model.localDataContext else { return }
        busy = true
        defer { if context == model.localDataContext { busy = false } }
        do {
            try await model.setCloudAIConsent(false)
            try model.checkLocalContext(context)
            message = "照片处理授权已撤回。"
        } catch { if context == model.localDataContext { self.error = error.localizedDescription } }
    }
}

struct CloudPasswordChangeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        AppForm {
            Section {
                FormField(title: "当前密码") { SecureField("请输入当前密码", text: $currentPassword).textContentType(.password) }
                FormField(title: "新密码") { SecureField("至少 10 位", text: $newPassword).textContentType(.newPassword) }
                Text("修改密码后需要重新登录。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("确认修改密码") {
                    let context = model.localDataContext
                    Task { await save(context: context) }
                }
                    .buttonStyle(FilledActionStyle())
                    .disabled(busy || currentPassword.isEmpty || newPassword.isEmpty)
            }.disabled(busy)
            if busy { ProgressView("正在保存…") }
        }
        .navigationTitle("修改密码")
        .onChange(of: model.localDataContext) { _, _ in currentPassword = ""; newPassword = ""; dismiss() }
        .alert("密码修改未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func save(context: UUID) async {
        guard !busy else { return }
        guard context == model.localDataContext else { return }
        let current = currentPassword, replacement = newPassword
        busy = true
        defer { if context == model.localDataContext { busy = false } }
        do {
            try await model.changeCloudPassword(currentPassword: current, newPassword: replacement)
            // 该操作成功会退出账号，模型负责在退出前核对原身份。
            currentPassword = ""; newPassword = ""
            dismiss()
        } catch { if context == model.localDataContext { self.error = error.localizedDescription } }
    }
}

struct CloudEmailChangeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword = ""
    @State private var email = ""
    @State private var code = ""
    @State private var busy = false
    @State private var message = ""
    @State private var error: String?

    private var destination: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        AppForm {
            Section {
                LabeledContent("当前邮箱", value: model.cloudAccount.text("email", fallback: "尚未绑定邮箱"))
                FormField(title: "当前密码") { SecureField("请输入当前密码", text: $currentPassword).textContentType(.password) }
                FormField(title: "新邮箱") {
                    TextField("请输入新的邮箱", text: $email).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("向新邮箱发送验证码") {
                    let context = model.localDataContext
                    Task { await submit(sendCode: true, context: context) }
                }
                    .disabled(currentPassword.isEmpty || destination.isEmpty)
                FormField(title: "新邮箱验证码") {
                    TextField("请输入验证码", text: $code).textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("确认修改邮箱") {
                    let context = model.localDataContext
                    Task { await submit(sendCode: false, context: context) }
                }
                    .buttonStyle(FilledActionStyle())
                    .disabled(currentPassword.isEmpty || destination.isEmpty || code.isEmpty)
            }.disabled(busy)
            if busy { ProgressView("正在处理…") }
            if !message.isEmpty { Text(message).font(.subheadline) }
        }
        .navigationTitle("修改邮箱")
        .onChange(of: email) { _, _ in code = ""; message = "" }
        .onChange(of: model.localDataContext) { _, _ in currentPassword = ""; email = ""; code = ""; dismiss() }
        .alert("邮箱修改未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func submit(sendCode: Bool, context: UUID) async {
        guard !busy else { return }
        guard context == model.localDataContext else { return }
        let current = currentPassword, address = destination, verification = code
        busy = true; message = ""
        defer { if context == model.localDataContext { busy = false } }
        do {
            if sendCode {
                try await model.sendCloudEmailChangeCode(email: address, currentPassword: current)
                try model.checkLocalContext(context)
                message = "验证码请求已受理，请稍后查看新邮箱。"
            } else {
                try await model.changeCloudEmail(email: address, code: verification, currentPassword: current)
                try model.checkLocalContext(context)
                currentPassword = ""; code = ""
                message = "邮箱已修改。"
            }
        } catch { if context == model.localDataContext { self.error = error.localizedDescription } }
    }
}
