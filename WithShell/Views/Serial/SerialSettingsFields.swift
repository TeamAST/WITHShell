import SwiftUI

/// 세션 편집 창과 연결 중 설정 창이 함께 쓰는 시리얼 설정 항목

/// 속도·데이터 비트·패리티·정지 비트·흐름 제어
struct SerialLineFields: View {
    @Binding var settings: SerialSettings

    var body: some View {
        LabeledContent("속도 (bps)") {
            HStack(spacing: 4) {
                TextField("속도", value: $settings.baudRate, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                Menu("자주 쓰는 속도") {
                    ForEach(SerialSettings.commonBaudRates, id: \.self) { rate in
                        Button(String(rate)) { settings.baudRate = rate }
                    }
                }
                .fixedSize()
            }
        }
        Picker("데이터 비트", selection: normalized(\.dataBits)) {
            ForEach(5...8, id: \.self) { Text(String($0)).tag($0) }
        }
        Picker("패리티", selection: normalized(\.parity)) {
            ForEach(settings.availableParities) { Text($0.displayName).tag($0) }
        }
        Picker("정지 비트", selection: normalized(\.stopBits)) {
            ForEach(settings.availableStopBits) { Text($0.rawValue).tag($0) }
        }
        Picker("흐름 제어", selection: $settings.flowControl) {
            ForEach(SerialFlowControl.allCases) { Text($0.displayName).tag($0) }
        }
    }

    /// 한 값을 바꿨을 때 함께 쓸 수 없는 다른 값도 맞춰 바꾼다.
    private func normalized<Value>(_ keyPath: WritableKeyPath<SerialSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                var copy = settings
                copy[keyPath: keyPath] = newValue
                settings = copy.normalized()
            }
        )
    }
}

/// 줄바꿈·에코·전송 지연·표시 방식
struct SerialIOFields: View {
    @Binding var settings: SerialSettings

    var body: some View {
        Picker("Return 키가 보낼 값", selection: $settings.sendNewline) {
            ForEach(SerialNewline.allCases) { Text($0.displayName).tag($0) }
        }
        Picker("받은 줄바꿈", selection: $settings.receiveNewline) {
            ForEach(SerialReceiveNewline.allCases) { Text($0.displayName).tag($0) }
        }
        Picker("Delete 키가 보낼 값", selection: $settings.backspace) {
            ForEach(SerialBackspace.allCases) { Text($0.displayName).tag($0) }
        }
        Toggle("로컬 에코", isOn: $settings.localEcho)
            .help("입력한 글자를 장치가 되돌려 보내지 않을 때 켭니다.")
        Toggle("받은 데이터를 16진수로 표시", isOn: $settings.hexDisplay)
        SerialMillisecondsField("글자 사이 지연", value: $settings.characterDelayMilliseconds)
        SerialMillisecondsField("줄 사이 지연", value: $settings.lineDelayMilliseconds)
            .help("설정을 길게 붙여 넣을 때 글자가 빠지면 늘리세요.")
    }
}

struct SerialMillisecondsField: View {
    let title: String
    @Binding var value: Int

    init(_ title: String, value: Binding<Int>) {
        self.title = title
        _value = value
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: $value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                Text("ms").foregroundStyle(.secondary)
            }
        }
    }
}

/// 세션 편집 창의 시리얼 섹션 전체
struct SerialEditorSections: View {
    @Binding var path: String
    @Binding var settings: SerialSettings

    @State private var devices: [SerialDevice] = []

    var body: some View {
        Section("시리얼 포트") {
            Picker("장치", selection: $path) {
                if path.isEmpty {
                    Text(devices.isEmpty ? "연결된 장치 없음" : "선택하세요").tag("")
                }
                if !path.isEmpty && !devices.contains(where: { $0.path == path }) {
                    Text("\(SerialDevice.shortName(path)) (연결 안 됨)").tag(path)
                }
                ForEach(devices) { device in
                    Text(device.displayName).tag(device.path)
                }
            }
            TextField("경로", text: $path, prompt: Text("/dev/cu.usbserial-1410"))
                .autocorrectionDisabled()
            SerialLineFields(settings: $settings)
        }
        .task {
            // 창이 열려 있는 동안 새로 꽂은 장치를 목록에 반영한다.
            while !Task.isCancelled {
                let current = SerialDevice.available()
                if current != devices { devices = current }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }

        Section("신호") {
            Toggle("연결할 때 DTR 켜기", isOn: $settings.assertDTROnOpen)
            Toggle("연결할 때 RTS 켜기", isOn: $settings.assertRTSOnOpen)
                .disabled(settings.flowControl == .rtsCts)
            Toggle("연결을 끊을 때 DTR 끄기", isOn: $settings.dropDTROnClose)
            SerialMillisecondsField("Break 길이", value: $settings.breakMilliseconds)
            Text("포트를 여는 순간 macOS가 DTR·RTS를 잠깐 켤 수 있어, 이 신호로 재시작하는 보드(Arduino·ESP32 등)는 꺼 두어도 재시작될 수 있습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("입출력") {
            SerialIOFields(settings: $settings)
        }

        Section("고급") {
            Toggle("장치를 다시 꽂으면 자동으로 다시 연결", isOn: $settings.autoReconnect)
            Toggle("다른 앱이 함께 열지 못하게 하기", isOn: $settings.exclusiveAccess)
            Toggle("패리티 오류가 난 글자 버리기", isOn: $settings.discardParityErrors)
                .disabled(settings.framing.parity == .none)
            Toggle("수신 지연 줄이기", isOn: $settings.lowLatency)
                .help("드라이버가 데이터를 모으지 않고 바로 넘기게 합니다. 지원하지 않는 드라이버는 무시합니다.")
        }
    }
}
