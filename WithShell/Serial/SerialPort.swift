import Foundation

/// 모뎀 신호 상태
struct SerialSignals: OptionSet, Sendable, Hashable {
    let rawValue: UInt32
    static let dtr = SerialSignals(rawValue: UInt32(WS_SERIAL_DTR))
    static let rts = SerialSignals(rawValue: UInt32(WS_SERIAL_RTS))
    static let cts = SerialSignals(rawValue: UInt32(WS_SERIAL_CTS))
    static let dsr = SerialSignals(rawValue: UInt32(WS_SERIAL_DSR))
    static let dcd = SerialSignals(rawValue: UInt32(WS_SERIAL_DCD))
    static let ri = SerialSignals(rawValue: UInt32(WS_SERIAL_RI))
}

enum SerialPortError: LocalizedError, Equatable {
    case notFound
    case busy
    case permissionDenied
    case notSerial
    case unsupportedSpeed(Int)
    case unsupportedSettings
    case deviceRemoved
    case system(Int32)

    var errorDescription: String? {
        switch self {
        case .notFound: "시리얼 포트를 찾을 수 없습니다. 장치가 연결되어 있는지 확인하세요."
        case .busy: "다른 앱이나 탭이 이 시리얼 포트를 쓰고 있습니다."
        case .permissionDenied: "이 시리얼 포트를 열 권한이 없습니다."
        case .notSerial: "시리얼 포트가 아닙니다."
        case .unsupportedSpeed(let rate): "이 장치는 \(rate)bps를 지원하지 않습니다."
        case .unsupportedSettings: "이 장치가 지원하지 않는 설정입니다. 데이터 비트·패리티·정지 비트·흐름 제어를 확인하세요."
        case .deviceRemoved: "시리얼 장치가 분리되었습니다."
        case .system(let code): "시리얼 포트 오류: \(String(cString: strerror(code))) (\(code))"
        }
    }

    static func opening(_ code: Int32) -> SerialPortError {
        switch code {
        case ENOENT, ENXIO, ENODEV: .notFound
        case EBUSY: .busy
        case EACCES, EPERM: .permissionDenied
        case ENOTTY: .notSerial
        default: .system(code)
        }
    }

    static func configuring(_ code: Int32, baudRate: Int) -> SerialPortError {
        switch code {
        case ERANGE: .unsupportedSpeed(baudRate)
        case EINVAL, ENOTSUP: .unsupportedSettings
        case ENXIO, EIO, ENODEV: .deviceRemoved
        default: .system(code)
        }
    }
}

/// 열려 있는 시리얼 포트. 모든 상태는 `queue`에서만 다룬다.
final class SerialPort: @unchecked Sendable {
    enum Event: Sendable {
        case data([UInt8])
        /// nil이면 이 장치는 신호를 지원하지 않는다
        case signals(SerialSignals?)
        /// 장치가 분리되는 등 스스로 닫힌 경우
        case lost(SerialPortError)
    }

    let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "com.teamast.withshell.serial")
    private var fd: Int32 = -1
    private var settings: SerialSettings
    private var framing: SerialSettings.Framing
    private var readSource: DispatchSourceRead?
    private var signalTimer: DispatchSourceTimer?
    private var lastSignals: SerialSignals?
    private var reportedSignals = false

    private var pending: [UInt8] = []
    private var pendingIndex = 0
    private var writeScheduled = false
    private var breaking = false

    private init(settings: SerialSettings) {
        self.settings = settings
        framing = settings.framing
        (events, continuation) = AsyncStream.makeStream()
    }

    static func open(path: String, settings: SerialSettings) async throws -> SerialPort {
        let port = SerialPort(settings: settings)
        try await port.perform { try port.openOnQueue(path: path) }
        return port
    }

    private func perform(_ body: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            queue.async { result.resume(with: Result(catching: body)) }
        }
    }

    // MARK: - 열기·설정·닫기

    private func openOnQueue(path: String) throws {
        var opened: Int32 = -1
        let code = ws_serial_open(path, settings.exclusiveAccess, &opened)
        guard code == 0 else { throw SerialPortError.opening(code) }
        do {
            try configure(opened, settings)
        } catch {
            ws_serial_close(opened)
            throw error
        }
        fd = opened

        // 신호를 지원하지 않는 장치도 있으므로 실패는 무시한다.
        _ = ws_serial_set_signal(fd, SerialSignals.dtr.rawValue, settings.assertDTROnOpen)
        if settings.flowControl != .rtsCts {
            _ = ws_serial_set_signal(fd, SerialSignals.rts.rawValue, settings.assertRTSOnOpen)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { ws_serial_close(opened) }
        readSource = source
        source.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.pollSignals() }
        signalTimer = timer
        timer.resume()
    }

    private func configure(_ fd: Int32, _ settings: SerialSettings) throws {
        let framing = settings.framing
        var config = ws_serial_config()
        config.baud_rate = UInt32(clamping: settings.baudRate)
        config.data_bits = UInt8(framing.dataBits)
        config.parity = switch framing.parity {
        case .odd: WS_SERIAL_PARITY_ODD
        case .even: WS_SERIAL_PARITY_EVEN
        case .none, .mark, .space: WS_SERIAL_PARITY_NONE
        }
        config.two_stop_bits = framing.twoStopBits
        config.flow = switch settings.flowControl {
        case .none: WS_SERIAL_FLOW_NONE
        case .xonXoff: WS_SERIAL_FLOW_XONXOFF
        case .rtsCts: WS_SERIAL_FLOW_RTSCTS
        case .dtrDsr: WS_SERIAL_FLOW_DTRDSR
        }
        config.discard_parity_errors = settings.discardParityErrors
        config.hangup_on_close = settings.dropDTROnClose
        config.low_latency = settings.lowLatency

        let code = ws_serial_configure(fd, &config)
        guard code == 0 else { throw SerialPortError.configuring(code, baudRate: settings.baudRate) }
    }

    /// 연결을 유지한 채 설정을 바꾼다. 실패하면 이전 설정으로 되돌린다.
    func apply(_ newSettings: SerialSettings) async throws {
        try await perform { [self] in
            guard fd >= 0 else { throw SerialPortError.deviceRemoved }
            do {
                try configure(fd, newSettings)
            } catch {
                try? configure(fd, settings)
                throw error
            }
            settings = newSettings
            framing = newSettings.framing
        }
    }

    func close() {
        queue.async { [self] in closeOnQueue() }
    }

    private func closeOnQueue() {
        guard fd >= 0 else { return }
        if breaking { _ = ws_serial_set_break(fd, false) }
        fd = -1
        pending = []
        pendingIndex = 0
        signalTimer?.cancel()
        signalTimer = nil
        readSource?.cancel() // 취소 처리에서 파일을 닫는다
        readSource = nil
        continuation.finish()
    }

    private func lose(_ error: SerialPortError) {
        guard fd >= 0 else { return }
        continuation.yield(.lost(error))
        closeOnQueue()
    }

    // MARK: - 받기

    private func readAvailable() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            var bytes = Array(buffer[..<count])
            if framing.mask != 0xFF {
                for index in bytes.indices { bytes[index] &= framing.mask }
            }
            continuation.yield(.data(bytes))
        } else if count == 0 {
            lose(.deviceRemoved)
        } else if errno != EAGAIN && errno != EINTR {
            lose(.deviceRemoved)
        }
    }

    // MARK: - 보내기

    func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        queue.async { [self] in
            guard fd >= 0 else { return }
            pending += framing.mask == 0xFF && framing.sendOr == 0
                ? bytes
                : bytes.map { ($0 & framing.mask) | framing.sendOr }
            if !writeScheduled { pump() }
        }
    }

    /// 아직 보내지 않은 데이터를 버린다 (긴 붙여넣기 중단).
    func cancelPendingOutput() {
        queue.async { [self] in
            pending = []
            pendingIndex = 0
        }
    }

    private func schedulePump(after milliseconds: Int) {
        writeScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            guard let self else { return }
            writeScheduled = false
            pump()
        }
    }

    private func pump() {
        while fd >= 0, pendingIndex < pending.count {
            if breaking { return schedulePump(after: 5) }

            let paced = settings.characterDelayMilliseconds > 0 || settings.lineDelayMilliseconds > 0
            let end = paced ? pendingIndex + 1 : min(pendingIndex + 4096, pending.count)
            let written = pending[pendingIndex..<end].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if written < 0 {
                // 흐름 제어로 막혔거나 버퍼가 가득 찼으면 잠시 뒤 다시 보낸다.
                if errno == EAGAIN || errno == EINTR { return schedulePump(after: 10) }
                return lose(.deviceRemoved)
            }
            guard written > 0 else { return schedulePump(after: 10) }
            let last = pending[pendingIndex + written - 1] & framing.mask
            pendingIndex += written

            if paced {
                let isLineEnd = last == settings.sendNewline.bytes.last
                let delay = isLineEnd
                    ? max(settings.lineDelayMilliseconds, settings.characterDelayMilliseconds)
                    : settings.characterDelayMilliseconds
                if delay > 0 { return schedulePump(after: delay) }
            }
        }
        pending.removeAll(keepingCapacity: pending.capacity < 65_536)
        pendingIndex = 0
    }

    // MARK: - 신호

    func setSignal(_ signal: SerialSignals, on: Bool) {
        queue.async { [self] in
            guard fd >= 0 else { return }
            _ = ws_serial_set_signal(fd, signal.rawValue, on)
            pollSignals()
        }
    }

    /// 전송선을 일정 시간 0으로 유지한다 (SysRq, 부트 모니터 진입 등). 지원하지 않으면 오류를 던진다.
    func sendBreak(milliseconds: Int) async throws {
        try await perform { [self] in
            guard fd >= 0, !breaking else { return }
            let code = ws_serial_set_break(fd, true)
            guard code == 0 else { throw SerialPortError.system(code) }
            breaking = true
            queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
                guard let self else { return }
                breaking = false
                if fd >= 0 { _ = ws_serial_set_break(fd, false) }
            }
        }
    }

    private func pollSignals() {
        guard fd >= 0 else { return }
        var raw: UInt32 = 0
        let code = ws_serial_get_signals(fd, &raw)
        switch code {
        case 0:
            let signals = SerialSignals(rawValue: raw)
            if !reportedSignals || signals != lastSignals { continuation.yield(.signals(signals)) }
            lastSignals = signals
            reportedSignals = true
        case ENXIO, EIO, ENODEV, EBADF:
            lose(.deviceRemoved)
        default:
            // 가상 포트 등 신호가 없는 장치: 더 확인하지 않는다.
            continuation.yield(.signals(nil))
            signalTimer?.cancel()
            signalTimer = nil
        }
    }
}
