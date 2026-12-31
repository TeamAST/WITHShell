import Foundation

enum SerialParity: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, odd, even, mark, space

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "없음 (None)"
        case .odd: "홀수 (Odd)"
        case .even: "짝수 (Even)"
        case .mark: "마크 (Mark)"
        case .space: "스페이스 (Space)"
        }
    }

    var letter: String {
        switch self {
        case .none: "N"
        case .odd: "O"
        case .even: "E"
        case .mark: "M"
        case .space: "S"
        }
    }
}

enum SerialStopBits: String, Codable, CaseIterable, Identifiable, Sendable {
    case one = "1"
    case onePointFive = "1.5"
    case two = "2"

    var id: String { rawValue }
}

enum SerialFlowControl: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, xonXoff, rtsCts, dtrDsr

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "없음"
        case .xonXoff: "소프트웨어 (XON/XOFF)"
        case .rtsCts: "하드웨어 (RTS/CTS)"
        case .dtrDsr: "하드웨어 (DTR/DSR)"
        }
    }
}

enum SerialNewline: String, Codable, CaseIterable, Identifiable, Sendable {
    case cr, lf, crlf

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cr: "CR (\\r)"
        case .lf: "LF (\\n)"
        case .crlf: "CR+LF (\\r\\n)"
        }
    }

    var bytes: [UInt8] {
        switch self {
        case .cr: [0x0D]
        case .lf: [0x0A]
        case .crlf: [0x0D, 0x0A]
        }
    }
}

/// 받은 줄바꿈을 화면에 표시하기 전에 바꾸는 방법
enum SerialReceiveNewline: String, Codable, CaseIterable, Identifiable, Sendable {
    case asIs, lfToCRLF, crToCRLF

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .asIs: "그대로"
        case .lfToCRLF: "LF → CR+LF"
        case .crToCRLF: "CR → CR+LF"
        }
    }
}

enum SerialBackspace: String, Codable, CaseIterable, Identifiable, Sendable {
    case delete, backspace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .delete: "DEL (0x7F)"
        case .backspace: "BS (0x08, ^H)"
        }
    }
}

/// 시리얼 세션 설정. `SessionProfile`에는 JSON으로 저장한다.
struct SerialSettings: Codable, Hashable, Sendable {
    // 회선
    var baudRate = 115_200
    var dataBits = 8
    var parity: SerialParity = .none
    var stopBits: SerialStopBits = .one
    var flowControl: SerialFlowControl = .none

    // 신호
    var assertDTROnOpen = true
    var assertRTSOnOpen = true
    var dropDTROnClose = true
    var breakMilliseconds = 250

    // 입출력
    var sendNewline: SerialNewline = .cr
    var receiveNewline: SerialReceiveNewline = .asIs
    var backspace: SerialBackspace = .delete
    var localEcho = false
    var hexDisplay = false
    var characterDelayMilliseconds = 0
    var lineDelayMilliseconds = 0

    // 장치
    var exclusiveAccess = true
    var autoReconnect = true
    var discardParityErrors = false
    var lowLatency = false

    init() {}

    static let commonBaudRates = [
        300, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 74880, 115_200,
        230_400, 250_000, 460_800, 500_000, 921_600, 1_000_000, 1_500_000, 2_000_000, 3_000_000,
    ]
    static let baudRateRange = 50...12_000_000
    static let delayRange = 0...10_000
    static let breakRange = 1...10_000

    /// 예: `115200 8N1`
    var summary: String {
        "\(baudRate) \(dataBits)\(parity.letter)\(stopBits.rawValue)"
    }

    var availableParities: [SerialParity] {
        dataBits == 8 ? [.none, .odd, .even, .mark] : SerialParity.allCases
    }

    var availableStopBits: [SerialStopBits] {
        if dataBits == 5 { return [.one, .onePointFive] }
        if dataBits == 8 && parity == .mark { return [.one] }
        return [.one, .two]
    }

    /// 함께 쓸 수 없는 데이터 비트·패리티·정지 비트 조합을 가능한 값으로 맞춘다.
    func normalized() -> SerialSettings {
        var copy = self
        if !copy.availableParities.contains(copy.parity) { copy.parity = .none }
        if !copy.availableStopBits.contains(copy.stopBits) {
            copy.stopBits = copy.dataBits == 5 ? .onePointFive : copy.stopBits == .onePointFive && copy.availableStopBits.contains(.two) ? .two : .one
        }
        return copy
    }

    /// 설정이 잘못되었을 때 보여 줄 메시지
    var validationMessage: String? {
        if !Self.baudRateRange.contains(baudRate) { return "속도는 50–12,000,000bps 사이여야 합니다." }
        if !(5...8).contains(dataBits) { return "데이터 비트는 5–8이어야 합니다." }
        if stopBits == .onePointFive && dataBits != 5 { return "정지 비트 1.5는 데이터 비트 5에서만 쓸 수 있습니다." }
        if stopBits == .two && dataBits == 5 { return "데이터 비트 5에서는 정지 비트 1 또는 1.5만 쓸 수 있습니다." }
        if dataBits == 8 && parity == .space { return "8비트 스페이스 패리티는 macOS에서 지원하지 않습니다." }
        if dataBits == 8 && parity == .mark && stopBits != .one { return "8비트 마크 패리티는 정지 비트 1만 쓸 수 있습니다." }
        if !Self.delayRange.contains(characterDelayMilliseconds) || !Self.delayRange.contains(lineDelayMilliseconds) {
            return "전송 지연은 0–10,000ms 사이여야 합니다."
        }
        if !Self.breakRange.contains(breakMilliseconds) { return "Break 길이는 1–10,000ms 사이여야 합니다." }
        return nil
    }

    /// 드라이버에 실제로 설정할 프레임.
    /// macOS에는 마크·스페이스 패리티가 없어서, 데이터 비트를 하나 늘리고 그 비트를 고정해 같은 신호를 만든다.
    /// (8비트 마크는 9번째 비트가 1이므로 정지 비트 2개와 같다)
    struct Framing: Equatable, Sendable {
        var dataBits: Int
        var parity: SerialParity
        var twoStopBits: Bool
        /// 보낼 때 더할 비트
        var sendOr: UInt8 = 0
        /// 보내고 받을 때 남길 비트
        var mask: UInt8 = 0xFF
    }

    var framing: Framing {
        let two = stopBits != .one
        guard parity == .mark || parity == .space else {
            return Framing(dataBits: dataBits, parity: parity, twoStopBits: two)
        }
        if dataBits == 8 {
            return Framing(dataBits: 8, parity: .none, twoStopBits: true)
        }
        let extraBit = UInt8(1) << UInt8(dataBits)
        return Framing(
            dataBits: dataBits + 1, parity: .none, twoStopBits: two,
            sendOr: parity == .mark ? extraBit : 0, mask: extraBit - 1
        )
    }

    // MARK: - 저장

    var encoded: Data? { try? JSONEncoder().encode(self) }

    static func decode(_ data: Data?) -> SerialSettings {
        data.flatMap { try? JSONDecoder().decode(SerialSettings.self, from: $0) } ?? SerialSettings()
    }

    /// 나중에 항목이 늘어도 예전 데이터를 읽을 수 있게, 없는 항목은 기본값을 쓴다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let decoded = try? c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        read(.baudRate, &baudRate)
        read(.dataBits, &dataBits)
        read(.parity, &parity)
        read(.stopBits, &stopBits)
        read(.flowControl, &flowControl)
        read(.assertDTROnOpen, &assertDTROnOpen)
        read(.assertRTSOnOpen, &assertRTSOnOpen)
        read(.dropDTROnClose, &dropDTROnClose)
        read(.breakMilliseconds, &breakMilliseconds)
        read(.sendNewline, &sendNewline)
        read(.receiveNewline, &receiveNewline)
        read(.backspace, &backspace)
        read(.localEcho, &localEcho)
        read(.hexDisplay, &hexDisplay)
        read(.characterDelayMilliseconds, &characterDelayMilliseconds)
        read(.lineDelayMilliseconds, &lineDelayMilliseconds)
        read(.exclusiveAccess, &exclusiveAccess)
        read(.autoReconnect, &autoReconnect)
        read(.discardParityErrors, &discardParityErrors)
        read(.lowLatency, &lowLatency)
    }
}
