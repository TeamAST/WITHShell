import Foundation
import Observation

/// 탭 하나의 시리얼 콘솔 상태
@MainActor
@Observable
final class SerialTerminalSession: RemoteSession {
    let snapshot: SessionSnapshot
    let screen: TerminalScreen

    private(set) var state: ConnectionState = .idle
    /// 이 탭에서 쓰는 설정. 연결 중에 바꿀 수 있으며, 저장된 세션은 바꾸지 않는다.
    private(set) var settings: SerialSettings
    /// nil이면 이 장치에서는 신호를 읽을 수 없다
    private(set) var signals: SerialSignals?
    /// 분리된 장치가 다시 연결되기를 기다리는 중
    private(set) var isWaitingForDevice = false
    /// 연결을 유지한 채 생긴 오류 (지원하지 않는 설정, Break 실패 등)
    private(set) var notice: String?

    @ObservationIgnored private var port: SerialPort?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var newlineConverter = SerialNewlineConverter()
    @ObservationIgnored private var hexFormatter = SerialHexFormatter()

    init(snapshot: SessionSnapshot, services: AppServices) {
        self.snapshot = snapshot
        settings = snapshot.serial
        screen = TerminalScreen(store: services.terminalAppearance, themeID: snapshot.terminalThemeID)
        screen.onSend = { [weak self] bytes in self?.send(Array(bytes)) }
    }

    var path: String { snapshot.host }

    var canConnect: Bool {
        switch state {
        case .idle, .disconnected, .failed: true
        case .connecting, .connected: false
        }
    }

    // MARK: - RemoteSession (시리얼은 로그인 정보가 없다)

    var username: String { "" }
    var hasSavedPassword: Bool { false }
    var savedPasswordRejected: Bool { false }
    var canAutoConnect: Bool { canConnect }
    func connect(password: String, remember: Bool) { connect() }
    func connectUsingVault() { connect() }

    // MARK: - 연결

    func connect() {
        guard canConnect else { return }
        state = .connecting
        notice = nil
        screen.feedStatus("\(SerialDevice.shortName(path)) 여는 중… (\(settings.summary))")
        runTask = Task { [weak self] in await self?.run() }
    }

    func disconnect() {
        guard !canConnect else { return }
        runTask?.cancel()
        runTask = nil
        port?.close()
        port = nil
        finish(.disconnected, message: "연결을 끊었습니다.")
    }

    private func run() async {
        var isReconnecting = false
        while !Task.isCancelled {
            let opened: SerialPort
            do {
                opened = try await SerialPort.open(path: path, settings: settings)
            } catch {
                if Task.isCancelled { return }
                if isReconnecting {
                    // 다시 꽂은 직후에는 장치 파일이 없거나 아직 준비되지 않았을 수 있다.
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                finish(.failed(error.localizedDescription), message: "연결 실패: \(error.localizedDescription)")
                return
            }
            if Task.isCancelled {
                opened.close()
                return
            }

            port = opened
            state = .connected
            isWaitingForDevice = false
            newlineConverter = SerialNewlineConverter()
            screen.feedStatus(isReconnecting ? "다시 연결했습니다." : "연결했습니다.")
            screen.focus()

            var lossError: SerialPortError?
            for await event in opened.events {
                if Task.isCancelled { return }
                switch event {
                case .data(let bytes): receive(bytes)
                case .signals(let value): signals = value
                case .lost(let error): lossError = error
                }
            }
            if Task.isCancelled { return }

            port = nil
            signals = nil
            let message = (lossError ?? .deviceRemoved).localizedDescription
            guard settings.autoReconnect else {
                finish(.failed(message), message: message)
                return
            }
            isReconnecting = true
            isWaitingForDevice = true
            state = .connecting
            screen.feedStatus("\(message) 다시 연결되기를 기다립니다…")
        }
    }

    private func finish(_ newState: ConnectionState, message: String) {
        port = nil
        signals = nil
        isWaitingForDevice = false
        state = newState
        screen.feedStatus(message)
    }

    // MARK: - 입출력

    private func send(_ bytes: [UInt8]) {
        guard state == .connected, let port else { return }
        port.send(SerialOutput.encode(bytes, settings: settings))
        if settings.localEcho { screen.feed(SerialOutput.echo(bytes)) }
    }

    private func receive(_ bytes: [UInt8]) {
        if settings.hexDisplay {
            screen.feed(Array(hexFormatter.format(bytes).utf8))
        } else {
            screen.feed(newlineConverter.process(bytes, mode: settings.receiveNewline))
        }
    }

    // MARK: - 연결 중 제어

    /// 이 탭의 설정을 바꾼다. 연결되어 있으면 끊지 않고 바로 적용한다.
    func update(_ newSettings: SerialSettings) {
        guard newSettings != settings else { return }
        if let message = newSettings.validationMessage {
            notice = message
            return
        }
        let previous = settings
        settings = newSettings
        notice = nil
        if newSettings.hexDisplay && !previous.hexDisplay { hexFormatter = SerialHexFormatter() }

        guard let port else { return }
        Task {
            do {
                try await port.apply(newSettings)
            } catch {
                // 그 사이 다시 바꾸지 않았다면 이전 값으로 되돌린다.
                if settings == newSettings { settings = previous }
                notice = error.localizedDescription
            }
        }
    }

    func setSignal(_ signal: SerialSignals, on: Bool) {
        port?.setSignal(signal, on: on)
    }

    func sendBreak() {
        guard let port else { return }
        let duration = settings.breakMilliseconds
        Task {
            do {
                try await port.sendBreak(milliseconds: duration)
                notice = nil
            } catch {
                notice = "이 장치는 Break 신호를 지원하지 않습니다."
            }
        }
    }

    func cancelPendingOutput() {
        port?.cancelPendingOutput()
    }
}
