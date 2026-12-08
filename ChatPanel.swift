import AppKit

// 펫 대화창: Claude 앱처럼 차분한 아이보리·테라코타 톤에 픽셀 펫 아바타. 라이트·다크 모드 따라감.
// 메시지는 claude -p 로 보냄 (웹 검색·가져오기만 허용, 안내문은 lines.json 의 assistantPrompt).

func dyn(_ light: UInt32, _ dark: UInt32) -> NSColor {
    func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark) : c(light) }
}
enum Theme {
    static let bg = dyn(0xFAF9F5, 0x262624)
    static let userBubble = dyn(0xEFEBE1, 0x3A3934)
    static let text = dyn(0x2B2A27, 0xEEEDE8)
    static let sub = dyn(0x8A877F, 0x9C9A92)
    static let line = dyn(0xE5E1D6, 0x3D3C37)
    static let field = dyn(0xFFFFFF, 0x30302D)
    static let accent = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)   // 테라코타
    static func serif(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .medium)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

// 펫 도트를 그대로 축소해 그린 아바타. bob 이 켜지면 생각 중처럼 통통
final class PixelPet: NSView {
    var bob = false { didSet { needsDisplay = true } }
    var phase = 0
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        let u = floor(min(bounds.width / 12, bounds.height / 8))
        let ox = (bounds.width - 12 * u) / 2, oy = (bounds.height - 7 * u) / 2 - (bob && phase % 2 == 0 ? u * 0.6 : 0)
        bodyColor.setFill()
        for (row, s) in bodyRows.enumerated() { for (c, ch) in s.enumerated() where ch == "#" { NSRect(x: ox + CGFloat(c) * u, y: oy + CGFloat(row) * u, width: u, height: u).fill() } }
        for c in legCols { NSRect(x: ox + CGFloat(c) * u, y: oy + 6 * u, width: u, height: u).fill() }
        NSColor.black.setFill()
        for c in [3, 8] { NSRect(x: ox + CGFloat(c) * u, y: oy + 1 * u, width: u, height: u).fill() }
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

// 둥근 배경 판. 동적 색은 그릴 때마다 현재 모드(라이트·다크)로 다시 풀어야 해서 updateLayer 에서 칠함
final class Fill: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var border: NSColor?
    init(_ fill: NSColor, border: NSColor? = nil, radius: CGFloat) {
        self.fill = fill; self.border = border
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = radius; layer?.borderWidth = border == nil ? 0 : 1
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor; layer?.borderColor = border?.cgColor
        }
    }
}

final class ChatPanel: NSPanel, NSTextFieldDelegate {
    let input = NSTextField()
    var started = false
    var busy = false { didSet { updateState() } }
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let sendButton = NSButton()
    private let sendDot = Fill(Theme.accent, radius: 13)
    private let status = NSTextField(labelWithString: "")
    private let avatar = PixelPet()
    private var thinkingRow: NSView?
    private var empty: NSView?
    private var timer: Timer?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 500),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow], backing: .buffered, defer: false)
        title = ui("chatTitle")
        titleVisibility = .hidden; titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false   // 다른 앱을 눌러도 사라졌다 나타나지 않게
        minSize = NSSize(width: 320, height: 360)
        backgroundColor = Theme.bg
        build()
    }

    private func build() {
        let root = contentView!
        // 머리: 아바타 + 세리프 이름 + 상태
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: "ClaudePet")
        name.font = Theme.serif(17); name.textColor = Theme.text
        status.font = .systemFont(ofSize: 11); status.textColor = Theme.sub
        let titles = NSStackView(views: [name, status]); titles.orientation = .vertical; titles.alignment = .leading; titles.spacing = 0
        let header = NSStackView(views: [avatar, titles]); header.spacing = 10
        let sep = Fill(Theme.line, radius: 0)

        // 메시지 목록
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 14
        list.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        list.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView(); doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false; scroll.borderType = .noBorder

        // 입력: 둥근 캡슐 + 테라코타 보내기 버튼
        let box = Fill(Theme.field, border: Theme.line, radius: 18)
        input.isBordered = false; input.drawsBackground = false; input.focusRingType = .none
        input.font = .systemFont(ofSize: 13.5); input.textColor = Theme.text
        input.placeholderString = ui("chatPlaceholder"); input.delegate = self
        input.target = self; input.action = #selector(send)
        input.cell?.usesSingleLineMode = true; input.lineBreakMode = .byTruncatingTail
        sendButton.isBordered = false
        sendButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: ui("send"))?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        sendButton.contentTintColor = .white; sendButton.target = self; sendButton.action = #selector(send)
        box.addSubview(input); box.addSubview(sendDot); box.addSubview(sendButton)

        for v in [header, sep, scroll, box, input, sendButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        for v in [header, sep, scroll, box] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 30), avatar.heightAnchor.constraint(equalToConstant: 22),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            sep.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor), sep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: sep.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.topAnchor, constant: -10),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor), list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor), list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            box.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            box.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            box.heightAnchor.constraint(equalToConstant: 40),
            input.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            input.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            input.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),
            sendButton.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -7),
            sendButton.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 26), sendButton.heightAnchor.constraint(equalToConstant: 26),
            sendDot.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor), sendDot.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            sendDot.widthAnchor.constraint(equalToConstant: 26), sendDot.heightAnchor.constraint(equalToConstant: 26),
        ])
        showEmpty()
        updateState()
    }

    // 첫 화면: 큰 펫 + 세리프 인사 + 눌러 보낼 수 있는 예시 질문
    private func showEmpty() {
        let pet = PixelPet(); pet.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([pet.widthAnchor.constraint(equalToConstant: 72), pet.heightAnchor.constraint(equalToConstant: 48)])
        let hello = NSTextField(labelWithString: ui("chatHello")); hello.font = Theme.serif(20); hello.textColor = Theme.text
        let hint = NSTextField(wrappingLabelWithString: ui("chatHint")); hint.font = .systemFont(ofSize: 12); hint.textColor = Theme.sub
        hint.alignment = .center
        var views: [NSView] = [pet, hello, hint]
        for key in ["chatSuggest1", "chatSuggest2", "chatSuggest3"] {
            let b = NSButton(title: ui(key), target: self, action: #selector(suggest(_:)))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: ui(key), attributes: [.foregroundColor: Theme.text, .font: NSFont.systemFont(ofSize: 12)])
            b.translatesAutoresizingMaskIntoConstraints = false
            let chip = Fill(Theme.field, border: Theme.line, radius: 13)
            chip.addSubview(b)
            NSLayoutConstraint.activate([
                chip.heightAnchor.constraint(equalToConstant: 26),
                b.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 12), b.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -12),
                b.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            ])
            views.append(chip)
        }
        let v = NSStackView(views: views); v.orientation = .vertical; v.spacing = 10; v.alignment = .centerX
        v.setCustomSpacing(16, after: hint)
        v.translatesAutoresizingMaskIntoConstraints = false
        list.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -36).isActive = true
        hint.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        list.setCustomSpacing(0, after: v)
        empty = v
        list.edgeInsets.top = 40
    }

    @objc private func suggest(_ b: NSButton) { input.stringValue = b.title; send() }

    func controlTextDidChange(_ n: Notification) { updateState() }

    private func updateState() {
        let can = !busy && !input.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        sendDot.fill = can ? Theme.accent : Theme.accent.withAlphaComponent(0.3)
        sendButton.isEnabled = can
        input.isEnabled = !busy
        status.stringValue = busy ? ui("chatThinking") : ui("chatReady")
        avatar.bob = busy
        timer?.invalidate(); timer = nil
        if busy {
            timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.avatar.phase += 1; self.avatar.needsDisplay = true
                (self.thinkingRow?.subviews.first as? PixelPet).map { $0.phase += 1; $0.needsDisplay = true }
                let dots = String(repeating: "·", count: self.avatar.phase % 3 + 1)
                (self.thinkingRow?.subviews.last as? NSTextField)?.stringValue = dots
            }
        }
    }

    // 내 말: 오른쪽 둥근 말풍선. Claude: 왼쪽에 펫 아바타 + 본문 (선택·복사 가능)
    private func addMessage(_ text: String, mine: Bool) {
        if let e = empty { e.removeFromSuperview(); empty = nil; list.edgeInsets.top = 16 }
        let label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = true; label.font = .systemFont(ofSize: 13.5); label.textColor = Theme.text
        label.translatesAutoresizingMaskIntoConstraints = false
        let row = NSView(); row.translatesAutoresizingMaskIntoConstraints = false
        if mine {
            let bubble = Fill(Theme.userBubble, radius: 14)
            bubble.addSubview(label); row.addSubview(bubble)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8), label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8),
                label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 12), label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -12),
                bubble.topAnchor.constraint(equalTo: row.topAnchor), bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                bubble.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 48),
            ])
        } else {
            let pet = PixelPet(); pet.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(pet); row.addSubview(label)
            NSLayoutConstraint.activate([
                pet.widthAnchor.constraint(equalToConstant: 20), pet.heightAnchor.constraint(equalToConstant: 15),
                pet.leadingAnchor.constraint(equalTo: row.leadingAnchor), pet.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),
                label.leadingAnchor.constraint(equalTo: pet.trailingAnchor, constant: 10), label.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                label.topAnchor.constraint(equalTo: row.topAnchor), label.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            ])
            if text.isEmpty { thinkingRow = row; label.textColor = Theme.sub; label.font = .systemFont(ofSize: 18, weight: .bold) }
        }
        list.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -36).isActive = true
        label.preferredMaxLayoutWidth = max(160, frame.width - (mine ? 110 : 80))
        DispatchQueue.main.async { self.scroll.documentView?.scroll(NSPoint(x: 0, y: self.scroll.documentView?.bounds.height ?? 0)) }
    }

    @objc func send() {
        let msg = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard !msg.isEmpty, !busy else { return }
        input.stringValue = ""
        addMessage(msg, mine: true)
        addMessage("", mine: false)   // 생각 중 표시 (펫이 통통 + 점)
        busy = true
        let p = Process()
        // GUI 앱은 PATH 가 비어 있어 로그인 셸로 claude 를 찾음. 메시지는 $1 로 넘겨 셸 해석을 피함.
        // 날씨·뉴스 같은 일반 질문도 답하도록 웹 도구만 허용 (안내문은 lines.json 의 assistantPrompt).
        // Bash 는 여기서 승인받을 길이 없는데, 있으면 curl 부터 시도하다 포기해서 아예 뺌.
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "claude -p \(started ? "--continue " : "")\"$1\" --allowedTools WebSearch WebFetch --disallowedTools Bash --append-system-prompt \"$2\"",
                       "zsh", msg, langData["assistantPrompt"] as? String ?? ""]
        p.currentDirectoryURL = petDir
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.terminationHandler = { [weak self] _ in
            let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let text = o.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { self?.finish(text.isEmpty ? e.trimmingCharacters(in: .whitespacesAndNewlines) : text) }
        }
        do { try p.run() } catch { finish("Couldn't run claude: \(error)") }
    }

    private func finish(_ text: String) {
        thinkingRow?.removeFromSuperview(); thinkingRow = nil
        addMessage(text, mine: false)
        started = true; busy = false
        makeFirstResponder(input)
    }
}
