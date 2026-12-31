import Darwin
import Foundation
import SwiftData
import Testing
@testable import WithShell

struct SerialSettingsTests {
    @Test func summaryAndFraming() {
        var settings = SerialSettings()
        #expect(settings.summary == "115200 8N1")
        #expect(settings.framing == .init(dataBits: 8, parity: .none, twoStopBits: false))

        // 7비트 마크·스페이스는 8비트로 보내고 최상위 비트를 고정한다
        settings.dataBits = 7
        settings.parity = .mark
        #expect(settings.framing == .init(dataBits: 8, parity: .none, twoStopBits: false, sendOr: 0x80, mask: 0x7F))
        settings.parity = .space
        #expect(settings.framing == .init(dataBits: 8, parity: .none, twoStopBits: false, sendOr: 0, mask: 0x7F))
        settings.dataBits = 8
        settings.parity = .mark
        #expect(settings.framing == .init(dataBits: 8, parity: .none, twoStopBits: true))
    }

    @Test func everyCombinationNormalizesToValidSettings() {
        for bits in 5...8 {
            for parity in SerialParity.allCases {
                for stop in SerialStopBits.allCases {
                    var settings = SerialSettings()
                    settings.dataBits = bits
                    settings.parity = parity
                    settings.stopBits = stop
                    #expect(settings.normalized().validationMessage == nil, "\(settings.summary)")
                }
            }
        }
    }

    @Test func rejectsOutOfRangeValues() {
        var settings = SerialSettings()
        settings.baudRate = 0
        #expect(settings.validationMessage != nil)
        settings = SerialSettings()
        settings.lineDelayMilliseconds = -1
        #expect(settings.validationMessage != nil)
    }

    @Test func decodingKeepsKnownValuesAndDefaultsTheRest() {
        var settings = SerialSettings()
        settings.baudRate = 9600
        settings.flowControl = .rtsCts
        settings.localEcho = true
        #expect(SerialSettings.decode(settings.encoded) == settings)
        #expect(SerialSettings.decode(nil) == SerialSettings())

        let partial = SerialSettings.decode(Data(#"{"baudRate":19200,"parity":"unknown"}"#.utf8))
        #expect(partial.baudRate == 19200)
        #expect(partial.parity == .none)
        #expect(partial.exclusiveAccess)
    }
}

struct SerialTextTests {
    @Test func outgoingNewlinesAndBackspace() {
        var settings = SerialSettings()
        settings.sendNewline = .crlf
        settings.backspace = .backspace
        #expect(SerialOutput.encode([0x0D], settings: settings) == [0x0D, 0x0A])
        #expect(SerialOutput.encode([0x7F], settings: settings) == [0x08])
        #expect(SerialOutput.encode([0x0A], settings: settings) == [0x0A], "^J는 그대로")
        #expect(SerialOutput.encode(Array("a\nb\r\nc\rd".utf8), settings: settings) == Array("a\r\nb\r\nc\r\nd".utf8))
    }

    @Test func localEchoSkipsEscapeSequences() {
        #expect(SerialOutput.echo(Array("\u{1B}[A".utf8)).isEmpty)
        #expect(SerialOutput.echo([0x0D]) == [0x0D, 0x0A])
        #expect(SerialOutput.echo(Array("한".utf8)) == Array("한".utf8))
    }

    @Test func incomingNewlinesAcrossChunks() {
        var converter = SerialNewlineConverter()
        #expect(converter.process(Array("a\r".utf8), mode: .lfToCRLF) == Array("a\r".utf8))
        #expect(converter.process(Array("\nb\n".utf8), mode: .lfToCRLF) == Array("\nb\r\n".utf8))

        converter = SerialNewlineConverter()
        #expect(converter.process(Array("a\r".utf8), mode: .crToCRLF) == Array("a\r\n".utf8))
        #expect(converter.process(Array("\nb\r".utf8), mode: .crToCRLF) == Array("b\r\n".utf8))
    }

    @Test func hexDump() {
        var formatter = SerialHexFormatter()
        let first = formatter.format(Array("Hello, serial 123".utf8))
        #expect(first == "00000000  48 65 6C 6C 6F 2C 20 73 65 72 69 61 6C 20 31 32  |Hello, serial 12|\r\n"
            + "00000010  33" + String(repeating: " ", count: 45) + "  |3|\r\n")
        #expect(formatter.format([0x00]).hasPrefix("00000011  00"))
    }
}

/// 가상 터미널(pty)을 시리얼 장치처럼 열어 실제 송수신을 확인한다.
@MainActor
@Suite(.serialized)
struct SerialPortTests {
    /// 앱 샌드박스에서는 pty를 열 수 없어 scripts/test-serial.sh로 실행할 때만 켠다
    nonisolated static let ptyEnabled = ProcessInfo.processInfo.environment["WITHSHELL_TEST_SERIAL_PTY"] == "1"

    /// 장치 쪽 끝
    @MainActor
    final class Device {
        private(set) nonisolated(unsafe) var master: Int32 = -1
        let path: String

        init() throws {
            master = posix_openpt(O_RDWR | O_NOCTTY)
            try #require(master >= 0 && grantpt(master) == 0 && unlockpt(master) == 0, "pty를 만들 수 없음: errno \(errno)")
            path = String(cString: ptsname(master))
            _ = fcntl(master, F_SETFL, O_NONBLOCK)
        }

        deinit { unplug() }

        nonisolated func unplug() {
            if master >= 0 { Darwin.close(master) }
            master = -1
        }

        func write(_ text: String) {
            let bytes = Array(text.utf8)
            #expect(Darwin.write(master, bytes, bytes.count) == bytes.count)
        }

        func read(count: Int, timeout: Double = 3) async -> [UInt8] {
            var received: [UInt8] = []
            _ = await CredentialRememberTests.waitUntil(timeout: timeout) {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let size = Darwin.read(master, &buffer, buffer.count)
                if size > 0 { received += buffer[..<size] }
                return received.count >= count
            }
            return received
        }
    }

    static func makeSession(_ path: String, _ settings: SerialSettings) throws -> SerialTerminalSession {
        let profile = SessionProfile(name: "serial", kind: .serial, host: path)
        profile.serial = settings
        let services = try CredentialRememberTests.makeServices()
        return SerialTerminalSession(snapshot: SessionSnapshot(profile, keyName: nil), services: services)
    }

    static func screenText(_ session: SerialTerminalSession) -> String {
        session.screen.view.selectAll()
        defer { session.screen.view.selectNone() }
        return session.screen.view.getSelection() ?? ""
    }

    static func connected(_ session: SerialTerminalSession) async -> Bool {
        session.connect()
        return await CredentialRememberTests.waitUntil(timeout: 3) { session.state == .connected }
    }

    @Test(.enabled(if: ptyEnabled)) func sendsAndReceives() async throws {
        let device = try Device()
        var settings = SerialSettings()
        settings.sendNewline = .crlf
        let session = try Self.makeSession(device.path, settings)
        try #require(await Self.connected(session), "\(session.state)")

        device.write("login: ")
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) { Self.screenText(session).contains("login:") })

        session.screen.onSend?(Array("show version".utf8)[...])
        session.screen.onSend?([0x0D])
        #expect(await device.read(count: 14) == Array("show version\r\n".utf8))

        session.disconnect()
        #expect(session.state == .disconnected)
    }

    @Test(.enabled(if: ptyEnabled)) func markParitySetsHighBitOnTheWire() async throws {
        let device = try Device()
        var settings = SerialSettings()
        settings.dataBits = 7
        settings.parity = .mark
        let session = try Self.makeSession(device.path, settings)
        try #require(await Self.connected(session), "\(session.state)")
        session.screen.onSend?(Array("AB".utf8)[...])
        #expect(await device.read(count: 2) == [0xC1, 0xC2])
        session.disconnect()
    }

    @Test(.enabled(if: ptyEnabled)) func largePasteArrivesCompleteAndInOrder() async throws {
        let device = try Device()
        let session = try Self.makeSession(device.path, SerialSettings())
        try #require(await Self.connected(session), "\(session.state)")
        let payload = (0..<50_000).map { UInt8(0x21 + $0 % 90) }
        session.screen.onSend?(payload[...])
        #expect(await device.read(count: payload.count, timeout: 15) == payload)
        session.disconnect()
    }

    @Test(.enabled(if: ptyEnabled)) func pacingDelaysEachCharacter() async throws {
        let device = try Device()
        var settings = SerialSettings()
        settings.characterDelayMilliseconds = 30
        let session = try Self.makeSession(device.path, settings)
        try #require(await Self.connected(session), "\(session.state)")
        let start = Date()
        session.screen.onSend?(Array("0123456789".utf8)[...])
        #expect(await device.read(count: 10) == Array("0123456789".utf8))
        #expect(Date().timeIntervalSince(start) >= 0.27)
        session.disconnect()
    }

    @Test(.enabled(if: ptyEnabled)) func changesSettingsWithoutDisconnecting() async throws {
        let device = try Device()
        let session = try Self.makeSession(device.path, SerialSettings())
        try #require(await Self.connected(session), "\(session.state)")

        var changed = session.settings
        changed.hexDisplay = true
        changed.baudRate = 9600
        session.update(changed)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.settings == changed)
        #expect(session.state == .connected)
        device.write("AZ")
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) { Self.screenText(session).contains("41 5A") })

        // pty는 비표준 속도를 지원하지 않으므로 거부하고 이전 값으로 되돌려야 한다
        var unsupported = changed
        unsupported.baudRate = 250_000
        session.update(unsupported)
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) { session.notice != nil })
        #expect(session.settings == changed)
        #expect(session.state == .connected)
        session.disconnect()
    }

    @Test(.enabled(if: ptyEnabled)) func unplugFailsWithoutAutoReconnect() async throws {
        let device = try Device()
        var settings = SerialSettings()
        settings.autoReconnect = false
        let session = try Self.makeSession(device.path, settings)
        try #require(await Self.connected(session), "\(session.state)")
        device.unplug()
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) {
            if case .failed = session.state { true } else { false }
        })
    }

    @Test(.enabled(if: ptyEnabled)) func unplugWaitsForDeviceAndCanBeStopped() async throws {
        let device = try Device()
        let session = try Self.makeSession(device.path, SerialSettings())
        try #require(await Self.connected(session), "\(session.state)")
        device.unplug()
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) { session.isWaitingForDevice })
        #expect(session.state == .connecting)
        session.disconnect()
        #expect(session.state == .disconnected)
        #expect(!session.isWaitingForDevice)
    }

    @Test func missingDeviceIsReported() async throws {
        let missing = try Self.makeSession("/dev/cu.withshell-missing", SerialSettings())
        missing.connect()
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) {
            missing.state == .failed(SerialPortError.notFound.localizedDescription)
        }, "\(missing.state)")
    }

    /// 실제 macOS 시리얼 드라이버로 여는 경로 (샌드박스 권한·신호 읽기·비표준 속도·독점 열기)
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/dev/cu.debug-console")))
    func opensRealSerialDriver() async throws {
        #expect(SerialDevice.available().contains { $0.path == "/dev/cu.debug-console" })
        var settings = SerialSettings()
        settings.baudRate = 250_000
        settings.dataBits = 7
        settings.parity = .even
        let session = try Self.makeSession("/dev/cu.debug-console", settings)
        try #require(await Self.connected(session), "\(session.state)")
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) { session.signals != nil })

        let second = try Self.makeSession("/dev/cu.debug-console", settings)
        second.connect()
        #expect(await CredentialRememberTests.waitUntil(timeout: 3) {
            second.state == .failed(SerialPortError.busy.localizedDescription)
        }, "\(second.state)")
        session.disconnect()
    }
}
