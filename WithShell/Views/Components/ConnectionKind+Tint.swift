import SwiftUI

extension ConnectionKind {
    /// 목록과 연결 카드에서 쓰는 아이콘 색
    var tint: Color {
        switch self {
        case .ssh: .green
        case .rdp: .blue
        case .serial: .orange
        }
    }
}
