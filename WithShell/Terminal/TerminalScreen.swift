import AppKit
import Observation
import SwiftTerm

/// SSH와 시리얼이 함께 쓰는 터미널 화면. SwiftTerm 뷰와 색상 프리셋을 관리한다.
@MainActor
@Observable
final class TerminalScreen {
    /// 현재 프리셋의 배경색 (터미널 주변 여백에도 같은 색을 칠하기 위해)
    private(set) var backgroundColor: NSColor = .black

    @ObservationIgnored let view: TerminalView
    @ObservationIgnored var onSend: ((ArraySlice<UInt8>) -> Void)?
    @ObservationIgnored var onResize: ((_ cols: Int, _ rows: Int) -> Void)?
    @ObservationIgnored var onTitle: ((String) -> Void)?

    @ObservationIgnored private let store: TerminalAppearanceStore
    @ObservationIgnored private let themeID: String
    @ObservationIgnored private var bridge: TerminalBridge?
    /// 단색 프리셋일 때 서버 출력의 색 코드를 지운다
    @ObservationIgnored private var colorStripper: SGRColorStripper?

    init(store: TerminalAppearanceStore, themeID: String) {
        self.store = store
        self.themeID = themeID
        view = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.optionAsMetaKey = true

        let bridge = TerminalBridge(screen: self)
        view.terminalDelegate = bridge
        self.bridge = bridge
        applyAppearance()
    }

    /// 세션(없으면 기본) 색상 프리셋과 글꼴 크기를 터미널에 적용한다.
    func applyAppearance() {
        let theme = store.resolvedTheme(id: themeID)

        view.font = NSFont.monospacedSystemFont(ofSize: CGFloat(store.fontSize), weight: .regular)
        view.installColors(theme.ansi.map(HexColor.terminalColor))
        view.nativeBackgroundColor = HexColor.nsColor(theme.background)
        view.nativeForegroundColor = HexColor.nsColor(theme.foreground)
        view.caretColor = HexColor.nsColor(theme.cursor)
        view.selectedTextBackgroundColor = HexColor.nsColor(theme.selection)
        backgroundColor = HexColor.nsColor(theme.background)

        if theme.monochrome {
            if colorStripper == nil {
                colorStripper = SGRColorStripper()
                // 이미 칠해진 색 속성을 지워 이후 출력이 기본색으로 나오게 한다
                view.feed(text: "\u{1B}[39;49m")
            }
        } else {
            colorStripper = nil
        }
        view.needsDisplay = true
    }

    func feed(_ bytes: [UInt8]) {
        if colorStripper != nil {
            let filtered = colorStripper!.process(bytes)
            if !filtered.isEmpty { view.feed(byteArray: filtered[...]) }
            return
        }
        view.feed(byteArray: bytes[...])
    }

    func feedStatus(_ message: String) {
        // 상태 메시지는 기본 글자색(흰색)으로 출력한다.
        view.feed(text: "\r\n\u{1B}[0m[\(message)]\r\n")
    }

    /// 화면과 스크롤백을 지운다.
    func clear() {
        view.feed(text: "\u{1B}[2J\u{1B}[3J\u{1B}[H")
    }

    func focus() {
        view.window?.makeFirstResponder(view)
    }
}

/// SwiftTerm의 delegate(약한 참조)를 화면에 연결한다.
@MainActor
private final class TerminalBridge: TerminalViewDelegate {
    weak var screen: TerminalScreen?

    init(screen: TerminalScreen) {
        self.screen = screen
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        screen?.onResize?(newCols, newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        screen?.onTitle?(title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        screen?.onSend?(data)
    }

    func scrolled(source: TerminalView, position: Double) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        NSWorkspace.shared.open(url)
    }
}
