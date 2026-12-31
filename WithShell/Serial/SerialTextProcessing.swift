import Foundation

/// 터미널 입력을 시리얼로 보낼 바이트로 바꾼다.
enum SerialOutput {
    /// 키 입력 하나(1바이트)는 Return·Delete만 바꾸고 ^J 같은 제어 문자는 그대로 둔다.
    /// 붙여넣기(여러 바이트)는 줄바꿈을 모두 설정한 줄바꿈으로 통일한다.
    static func encode(_ bytes: [UInt8], settings: SerialSettings) -> [UInt8] {
        if bytes.count == 1 {
            switch bytes[0] {
            case 0x0D: return settings.sendNewline.bytes
            case 0x7F: return settings.backspace == .backspace ? [0x08] : bytes
            default: return bytes
            }
        }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var previous: UInt8?
        for byte in bytes {
            switch byte {
            case 0x0A where previous == 0x0D: break
            case 0x0D, 0x0A: result += settings.sendNewline.bytes
            default: result.append(byte)
            }
            previous = byte
        }
        return result
    }

    /// 로컬 에코로 화면에 보여 줄 바이트. 화살표 키나 터미널 응답 같은 이스케이프 시퀀스는 보여 주지 않는다.
    static func echo(_ bytes: [UInt8]) -> [UInt8] {
        if bytes.first == 0x1B { return [] }
        var result: [UInt8] = []
        var previous: UInt8?
        for byte in bytes {
            switch byte {
            case 0x0A where previous == 0x0D: break
            case 0x0D, 0x0A: result += [0x0D, 0x0A]
            case 0x7F, 0x08: result += [0x08, 0x20, 0x08]
            case 0x09, 0x20...: result.append(byte)
            default: break
            }
            previous = byte
        }
        return result
    }
}

/// 받은 줄바꿈 변환. 데이터가 CR과 LF 사이에서 나뉘어 와도 맞게 처리한다.
struct SerialNewlineConverter {
    private var lastWasCR = false

    mutating func process(_ bytes: [UInt8], mode: SerialReceiveNewline) -> [UInt8] {
        guard mode != .asIs else {
            lastWasCR = bytes.last.map { $0 == 0x0D } ?? lastWasCR
            return bytes
        }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + 16)
        for byte in bytes {
            switch (mode, byte) {
            case (.lfToCRLF, 0x0A) where !lastWasCR: result += [0x0D, 0x0A]
            case (.crToCRLF, 0x0D): result += [0x0D, 0x0A]
            case (.crToCRLF, 0x0A) where lastWasCR: break
            default: result.append(byte)
            }
            lastWasCR = byte == 0x0D
        }
        return result
    }
}

/// 받은 바이트를 `00000010  48 65 6C 6C 6F  |Hello|` 형태로 바꾼다.
struct SerialHexFormatter {
    private(set) var offset = 0

    mutating func format(_ bytes: [UInt8]) -> String {
        var output = ""
        var index = 0
        while index < bytes.count {
            let row = bytes[index..<min(index + 16, bytes.count)]
            let hex = row.map { String(format: "%02X", $0) }.joined(separator: " ")
            let text = String(row.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "." })
            output += String(format: "%08X  ", offset) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  |\(text)|\r\n"
            offset += row.count
            index += row.count
        }
        return output
    }
}
