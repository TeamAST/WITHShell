import SwiftUI

/// 시리얼 탭: 터미널, 연결 카드, 아래쪽 신호 제어 막대
struct SerialTabView: View {
    let session: SerialTerminalSession

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                TerminalHostView(terminalView: session.screen.view)
                    .padding(.leading, 4)
                    .background(Color(nsColor: session.screen.backgroundColor))

                if session.canConnect {
                    Color.black.opacity(0.35)
                    SerialConnectCard(session: session)
                }
            }
            Divider()
            SerialControlBar(session: session)
        }
    }
}

private struct SerialConnectCard: View {
    let session: SerialTerminalSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: session.snapshot.kind.systemImage)
                    .font(.title2)
                    .foregroundStyle(session.snapshot.kind.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.snapshot.name).font(.headline)
                    Text("\(SerialDevice.shortName(session.path)) · \(session.settings.summary)")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            if case .failed(let message) = session.state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if session.state == .disconnected {
                Label("연결을 끊었습니다.", systemImage: "bolt.horizontal.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(session.state == .idle ? "연결" : "다시 연결") { session.connect() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 20)
    }
}

private struct SerialControlBar: View {
    let session: SerialTerminalSession

    @State private var showsSettings = false

    private var isConnected: Bool { session.state == .connected }
    private var settings: Binding<SerialSettings> {
        Binding(get: { session.settings }, set: { session.update($0) })
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                showsSettings.toggle()
            } label: {
                Label(session.settings.summary, systemImage: "slider.horizontal.3")
                    .monospacedDigit()
            }
            .help("이 탭의 시리얼 설정 바꾸기 (저장된 세션은 그대로)")
            .popover(isPresented: $showsSettings, arrowEdge: .top) { settingsPopover }

            Divider().frame(height: 16)

            outputSignal("DTR", .dtr, help: "DTR (Data Terminal Ready)")
            outputSignal("RTS", .rts, help: session.settings.flowControl == .rtsCts
                         ? "RTS는 흐름 제어(RTS/CTS)가 자동으로 조절합니다."
                         : "RTS (Request To Send)")
                .disabled(session.settings.flowControl == .rtsCts)
            Button("Break") { session.sendBreak() }
                .disabled(!isConnected)
                .help("Break 신호 보내기 (\(session.settings.breakMilliseconds)ms)")

            Divider().frame(height: 16)

            inputSignal("CTS", .cts, help: "CTS (Clear To Send)")
            inputSignal("DSR", .dsr, help: "DSR (Data Set Ready)")
            inputSignal("DCD", .dcd, help: "DCD (Data Carrier Detect)")
            inputSignal("RI", .ri, help: "RI (Ring Indicator)")

            Spacer(minLength: 8)

            if session.isWaitingForDevice {
                ProgressView().controlSize(.small)
                Text("장치를 기다리는 중").foregroundStyle(.secondary).lineLimit(1)
                Button("중지") { session.disconnect() }
            } else if let notice = session.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(notice)
            }

            Toggle("에코", isOn: settings.localEcho)
                .help("입력한 글자를 화면에도 표시 (로컬 에코)")
            Toggle("HEX", isOn: settings.hexDisplay)
                .help("받은 데이터를 16진수로 표시")
            Menu {
                Button("화면 지우기") { session.screen.clear() }
                Button("보내는 중인 데이터 취소") { session.cancelPendingOutput() }
                    .disabled(!isConnected)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("더 보기")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func outputSignal(_ title: String, _ signal: SerialSignals, help: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { session.signals?.contains(signal) ?? false },
            set: { session.setSignal(signal, on: $0) }
        ))
        .disabled(!isConnected || session.signals == nil)
        .help(help)
    }

    private func inputSignal(_ title: String, _ signal: SerialSignals, help: String) -> some View {
        let isOn = session.signals?.contains(signal) ?? false
        return HStack(spacing: 4) {
            Circle()
                .fill(isOn ? Color.green : Color.secondary.opacity(0.3))
                .frame(width: 7, height: 7)
            Text(title).foregroundStyle(isOn ? .primary : .secondary)
        }
        .help(session.signals == nil && isConnected ? "이 장치는 신호 상태를 알려 주지 않습니다." : help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityValue(session.signals == nil ? "알 수 없음" : isOn ? "켜짐" : "꺼짐")
    }

    private var settingsPopover: some View {
        VStack(spacing: 0) {
            Form {
                Section("회선") { SerialLineFields(settings: settings) }
                Section("입출력") { SerialIOFields(settings: settings) }
                Section("신호") {
                    SerialMillisecondsField("Break 길이", value: settings.breakMilliseconds)
                }
            }
            .formStyle(.grouped)
            Text(session.notice ?? "연결을 끊지 않고 바로 적용합니다. 저장된 세션은 바뀌지 않습니다.")
                .font(.caption)
                .foregroundStyle(session.notice == nil ? Color.secondary : Color.orange)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
        }
        .frame(width: 380, height: 520)
        .toggleStyle(.switch)
        .controlSize(.regular)
    }
}
