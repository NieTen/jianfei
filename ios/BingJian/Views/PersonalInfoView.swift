import SwiftUI
import PhotosUI

/// 主卡和资料页共用头像；图片始终读取当前本机账号空间。
struct PersonalAvatarView: View {
    @EnvironmentObject private var model: AppModel
    var size: CGFloat = 64

    var body: some View {
        PersonalAvatarImage(data: model.personalAvatarData, name: model.personalDisplayName, size: size)
            .accessibilityLabel("个人头像")
    }
}

private struct PersonalAvatarImage: View {
    let data: Data?
    let name: String
    let size: CGFloat
    @State private var decodedData: Data?
    @State private var decodedImage: UIImage?

    var body: some View {
        Group {
            if data == decodedData, let image = decodedImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Palette.teal.opacity(0.12)
                    Text(String(name.prefix(1))).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(Palette.teal)
                }
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .onChange(of: data, initial: true) { _, value in
            guard decodedData != value else { return }
            decodedData = value
            decodedImage = value.flatMap { UIImage(data: $0) }
        }
    }
}

struct PersonalInfoView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var sex = "unspecified"
    @State private var avatar: Data?
    @State private var avatarChanged = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photoLoadID = UUID()
    @State private var editingContext: UUID?
    @State private var loadingPhoto = false
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        AppForm {
            Section {
                HStack(spacing: 20) {
                    PersonalAvatarImage(data: avatar, name: displayName.isEmpty ? model.personalDisplayName : displayName, size: 80)
                    VStack(alignment: .leading, spacing: 12) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label(loadingPhoto ? "正在处理照片" : "更换头像", systemImage: "photo")
                        }.accessibilityIdentifier("personal.avatar.select")
                        if avatar != nil {
                            Button("移除头像", role: .destructive) {
                                photoLoadID = UUID(); avatar = nil; avatarChanged = true; selectedPhoto = nil
                            }.accessibilityIdentifier("personal.avatar.remove")
                        }
                    }
                }.padding(.vertical, 8)
                Text("头像与个人性别仅保存在此设备的当前账号空间。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("个人资料") {
                FormField(title: "昵称") {
                    TextField("你希望显示的名字", text: $displayName)
                        .textContentType(.nickname).accessibilityIdentifier("personal.nickname")
                }
                Picker("性别", selection: $sex) {
                    ForEach(PersonalSex.allCases) { value in Text(value.title).tag(value.rawValue) }
                }.accessibilityIdentifier("personal.sex")
            }
            if model.hasSVIPIdentity, let expiry = TimeFormat.parse(model.entitlements.text("valid_until")) {
                Section("会员身份") {
                    LabeledContent("SVIP 有效期至", value: expiry.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
        .disabled(saving || loadingPhoto)
        .navigationTitle("个人信息")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "保存中" : "保存") { Task { await save() } }
                    .disabled(saving || loadingPhoto || editingContext == nil)
                    .accessibilityIdentifier("personal.save")
            }
        }
        .task {
            guard editingContext == nil else { return }
            editingContext = model.localDataContext
            displayName = model.personalDisplayName
            sex = model.personalSex
            avatar = model.personalAvatarData
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item, let context = editingContext else { return }
            let operation = UUID(); photoLoadID = operation; loadingPhoto = true
            Task {
                defer { if photoLoadID == operation { loadingPhoto = false } }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self), data.count <= 25 * 1024 * 1024 else {
                        throw APIError(code: "INVALID_IMAGE", message: "请选择小于 25 MB 的图片")
                    }
                    let resized = try await ImageProcessor.jpeg(data, maximumSide: 512)
                    try model.checkLocalContext(context)
                    guard photoLoadID == operation else { return }
                    avatar = resized; avatarChanged = true
                } catch {
                    if context == model.localDataContext, photoLoadID == operation { message = error.localizedDescription }
                }
            }
        }
        .onChange(of: model.localDataContext) { _, _ in photoLoadID = UUID(); dismiss() }
        .onDisappear {
            photoLoadID = UUID()
            loadingPhoto = false
            selectedPhoto = nil
        }
        .alert("个人资料未保存", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func save() async {
        guard let context = editingContext else { return }
        saving = true
        defer { saving = false }
        do {
            try await model.savePersonalInformation(displayName: displayName, sex: sex, avatarData: avatar,
                                                    avatarChanged: avatarChanged, expectedContext: context)
            dismiss()
        } catch { if context == model.localDataContext { message = error.localizedDescription } }
    }
}
