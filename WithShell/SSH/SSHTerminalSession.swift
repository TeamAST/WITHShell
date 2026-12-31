import Foundation
import Observation

/// 탭 하나의 SSH 터미널 상태. 터미널 화면도 여기서 소유해서
/// SwiftUI가 화면을 다시 그려도 스크롤백과 화면 내용이 유지된다.
@MainActor
@Observable
final class SSHTerminalSession {
    let snapshot: SessionSnapshot

    private(set) var state: ConnectionState = .idle
    private(set) var hostKeyPrompt: HostKeyPrompt?
    private(set) var remoteTitle: String?
    private(set) var hasSavedPassword: Bool
    private(set) var savedPasswordRejected = false

    let screen: TerminalScreen
    @ObservationIgnored private let services: AppServices
    private var knownHosts: KnownHostStore { services.knownHosts }
    @ObservationIgnored private var connection: SSHConnection?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var size = (cols: 80, rows: 24)
    /// 연결에 성공하면 저장할 비밀번호
    @ObservationIgnored private var passwordToRemember: String?
    /// 이번 시도가 저장된 비밀번호를 쓴 것인지
    @ObservationIgnored private var usingSavedPassword = false

    init(snapshot: SessionSnapshot, services: AppServices) {
        self.snapshot = snapshot
        self.services = services
        hasSavedPassword = snapshot.hasSavedPassword

        screen = TerminalScreen(store: services.terminalAppearance, themeID: snapshot.terminalThemeID)
        screen.onSend = { [weak self] bytes in self?.terminalDidSend(bytes) }
        screen.onResize = { [weak self] cols, rows in self?.terminalDidResize(cols: cols, rows: rows) }
        screen.onTitle = { [weak self] title in self?.terminalDidSetTitle(title) }
    }

    var canConnect: Bool {
        switch state {
        case .idle, .disconnected, .failed: true
        case .connecting, .connected: false
        }
    }

    var username: String { snapshot.username }

    var canAutoConnect: Bool {
        guard canConnect, !snapshot.username.isEmpty, !savedPasswordRejected else { return false }
        switch snapshot.authMethod {
        case .privateKey: return snapshot.keyID != nil
        case .password: return hasSavedPassword
        case .agent: return false
        }
    }

    // MARK: - 연결

    /// 키체인에 저장된 비밀번호나 개인키로 연결한다 (Touch ID로 본인 확인).
    func connectUsingVault() {
        guard canConnect else { return }
        state = .connecting
        let reason = "‘\(snapshot.name)’ 세션에 연결하기 위해"
        Task {
            do {
                let credential: SSHCredential
                switch snapshot.authMethod {
                case .privateKey:
                    guard let keyID = snapshot.keyID else {
                        throw VaultError.notFound
                    }
                    credential = .privateKey(try await services.vault.loadPrivateKey(id: keyID, reason: reason))
                case .password, .agent:
                    credential = .password(try await services.vault.loadPassword(sessionID: snapshot.sessionID, reason: reason))
                }
                state = .idle
                passwordToRemember = nil
                usingSavedPassword = snapshot.authMethod == .password
                connect(credential: credential)
            } catch {
                state = .failed(error.sshFriendlyMessage)
            }
        }
    }

    func connect(password: String, remember: Bool) {
        passwordToRemember = remember ? password : nil
        usingSavedPassword = false
        connect(credential: .password(password))
    }

    private func connect(credential: SSHCredential) {
        guard canConnect else { return }

        let connection = SSHConnection()
        self.connection = connection
        state = .connecting
        screen.feedStatus("\(snapshot.addressDescription)에 연결 중…")

        let target = SSHConnection.Target(
            host: snapshot.host,
            port: snapshot.port,
            username: snapshot.username,
            credential: credential,
            term: services.terminalAppearance.resolvedType(snapshot.terminalType).rawValue
        )
        let validator = HostKeyValidationBridge { [weak self] info in
            await self?.evaluateHostKey(info) ?? false
        }
        let events = SSHConnection.Events(
            opened: { [weak self] in await self?.didOpenShell() },
            output: { [weak self] bytes in await self?.screen.feed(bytes) }
        )
        let initialSize = size

        runTask = Task { [weak self] in
            do {
                try await connection.run(
                    target: target,
                    hostKeyValidator: validator,
                    initialSize: initialSize,
                    events: events
                )
                self?.didClose(error: nil, connection: connection)
            } catch {
                self?.didClose(error: error, connection: connection)
            }
        }
    }

    func disconnect() {
        connection?.finish()
        // 아직 접속·인증 중이면 그 단계를 취소한다.
        if state == .connecting { runTask?.cancel() }
        if let prompt = hostKeyPrompt {
            hostKeyPrompt = nil
            prompt.continuation.resume(returning: false)
        }
    }

    private func didOpenShell() {
        state = .connected
        savedPasswordRejected = false
        if let password = passwordToRemember {
            services.rememberCredentials(sessionID: snapshot.sessionID, password: password)
            hasSavedPassword = true
            passwordToRemember = nil
        }
        // 연결 중에 창 크기가 바뀌었을 수 있으므로 현재 크기를 다시 알린다.
        connection?.resize(cols: size.cols, rows: size.rows)
        screen.focus()
    }

    private func didClose(error: Error?, connection: SSHConnection) {
        guard connection === self.connection else { return }
        self.connection = nil
        runTask = nil
        if let error, !(error is CancellationError) {
            if usingSavedPassword && error.isSSHAuthenticationFailure {
                savedPasswordRejected = true
            }
            state = .failed(error.sshFriendlyMessage)
            screen.feedStatus("연결 실패: \(error.sshFriendlyMessage)")
        } else {
            state = .disconnected
            screen.feedStatus("연결이 종료되었습니다.")
        }
    }

    // MARK: - 호스트 키 확인

    private func evaluateHostKey(_ info: HostKeyInfo) async -> Bool {
        switch knownHosts.check(host: snapshot.host, port: snapshot.port, info: info) {
        case .trusted:
            return true
        case .unknown:
            return await askHostKey(.init(info: info, previousFingerprint: nil))
        case .changed(let previous):
            return await askHostKey(.init(info: info, previousFingerprint: previous.fingerprint))
        }
    }

    private func askHostKey(_ request: HostKeyPrompt.Request) async -> Bool {
        let accepted = await withCheckedContinuation { continuation in
            hostKeyPrompt = HostKeyPrompt(request: request, continuation: continuation)
        }
        return accepted
    }

    func answerHostKey(trust: Bool) {
        guard let prompt = hostKeyPrompt else { return }
        hostKeyPrompt = nil
        if trust {
            knownHosts.trust(host: snapshot.host, port: snapshot.port, info: prompt.request.info)
        }
        prompt.continuation.resume(returning: trust)
    }

    // MARK: - 터미널 이벤트

    private func terminalDidSend(_ bytes: ArraySlice<UInt8>) {
        connection?.send(Array(bytes))
    }

    private func terminalDidResize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        size = (cols, rows)
        if state == .connected { connection?.resize(cols: cols, rows: rows) }
    }

    private func terminalDidSetTitle(_ title: String) {
        remoteTitle = title.isEmpty ? nil : title
    }
}

struct HostKeyPrompt {
    struct Request {
        let info: HostKeyInfo
        /// 이전에 저장된 지문. nil이면 처음 접속하는 서버.
        let previousFingerprint: String?
    }

    let request: Request
    let continuation: CheckedContinuation<Bool, Never>
}
