import Foundation

/// 用户主动填写的个人性别，不参与消耗公式，也不从旧档案公式参数推断。
enum PersonalSex: String, CaseIterable, Identifiable {
    case unspecified, male, female, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .unspecified: return "未填写"
        case .male: return "男"
        case .female: return "女"
        case .other: return "其他"
        }
    }
}

struct LocalPersonalInformation: Sendable {
    var avatarData: Data?
    var sex = "unspecified"
    var revision = ""
}
