import AppKit
import PDFKit

// 펫 대화창: Claude 앱처럼 차분한 아이보리·테라코타 톤에 픽셀 펫 아바타. 라이트·다크 모드 따라감.
// 메시지는 claude -p 로 보냄 (안내문은 lines.json 의 assistantPrompt). 일에 따라 도구를 나눠서,
// 남이 쓴 글(복사한 글·놓은 파일)에 숨은 지시가 있어도 그 내용을 웹으로 내보낼 길이 없게 함:
//   일반 대화 — 웹 검색·가져오기만
//   클립보드 정리 — 도구 없이 한 번만 (대화 기록에도 안 남김). 결과를 다시 클립보드에 넣음
//   파일 읽기 — 새 대화를 열고 펫 폴더 안 파일 읽기(Read)만. 그 대화가 이어지는 동안 웹은 꺼짐
// 설정에서 Gemini·Groq 를 골랐으면 claude 대신 그 API 로 바로 보냄 (AIConnect.swift, 도구 없음).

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
    enum Mode { case chat, clip, file }
    private var session: String?   // 이어 가는 대화의 id (없으면 다음 말에 새로 엶)
    private var fileChat = false    // 파일을 읽은 대화라 웹 도구를 끔
    private let newButton = NSButton()
    private var turns: [AI.Turn] = []   // Gemini·Groq 로 이어 가는 대화
    var onNeedSetup: ((SetupPanel.Page) -> Void)?   // Claude Code 가 없거나 키가 틀려서 안내 창을 띄워야 할 때
    var busy = false { didSet { updateState() } }
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let sendButton = NSButton()
    private let sendDot = Fill(Theme.accent, radius: 13)
    private let status = NSTextField(labelWithString: "")
    private let avatar = PixelPet()
    private var thinkingRow: NSView?
    private var reply: NSTextField?   // 지금 써지고 있는 답 (스트리밍으로 조금씩 채워짐)
    private var streamed = ""
    private var empty: NSView?
    private var timer: Timer?
    private let clipRow = NSStackView()
    private var clipButtons: [NSButton] = []
    private var copyResult = false   // 지금 받는 답을 다 받으면 클립보드에 넣을지 (클립보드 정리)
    static let clipKinds = ["Summary", "Translate", "Polish", "Fix"]

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 500),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow], backing: .buffered, defer: false)
        title = ui("chatTitle")
        titleVisibility = .hidden; titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false   // 다른 앱을 눌러도 사라졌다 나타나지 않게
        minSize = NSSize(width: 360, height: 380)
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
        // 새 대화: 지난 대화를 지우고 처음부터 (파일 대화였으면 웹 검색도 다시 켜짐)
        newButton.isBordered = false; newButton.target = self; newButton.action = #selector(newChat)
        newButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: ui("newChat"))?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        newButton.contentTintColor = Theme.sub; newButton.toolTip = ui("newChat")
        newButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(newButton)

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

        // 클립보드 칩 줄: 아이콘 + 네 가지 정리 (누르면 복사해 둔 글을 정리해서 다시 클립보드로)
        let clipIcon = NSImageView(image: NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: ui("clip")) ?? NSImage())
        clipIcon.contentTintColor = Theme.sub
        clipIcon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        clipRow.addArrangedSubview(clipIcon)
        for (i, k) in Self.clipKinds.enumerated() {
            let (c, b) = chip(ui("clip" + k), #selector(clipChip(_:)), tag: i)
            clipButtons.append(b); clipRow.addArrangedSubview(c)
        }
        clipRow.spacing = 6; clipRow.setCustomSpacing(8, after: clipIcon)

        for v in [header, sep, scroll, clipRow, box, input, sendButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        for v in [header, sep, scroll, clipRow, box] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 30), avatar.heightAnchor.constraint(equalToConstant: 22),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            newButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            newButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            sep.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor), sep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: sep.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: clipRow.topAnchor, constant: -10),
            clipRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            clipRow.bottomAnchor.constraint(equalTo: box.topAnchor, constant: -8),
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
        for key in ["chatSuggest1", "chatSuggest2", "chatSuggest3"] { views.append(chip(ui(key), #selector(suggest(_:))).0) }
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

    // 칩: 흰 바탕에 연한 테두리의 알약 버튼 (예시 질문, 클립보드 정리)
    private func chip(_ title: String, _ action: Selector, tag: Int = 0) -> (NSView, NSButton) {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false; b.tag = tag
        b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: Theme.text, .font: NSFont.systemFont(ofSize: 12)])
        b.translatesAutoresizingMaskIntoConstraints = false
        let c = Fill(Theme.field, border: Theme.line, radius: 13)
        c.addSubview(b)
        NSLayoutConstraint.activate([
            c.heightAnchor.constraint(equalToConstant: 26),
            b.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 12), b.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -12),
            b.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return (c, b)
    }

    // 언어를 바꾸면 칩 글자도 바꿈
    @objc func newChat() {
        guard !busy else { return }
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        session = nil; fileChat = false; turns = []
        showEmpty(); updateState()
    }

    func relabel() {
        newButton.toolTip = ui("newChat")
        for (b, k) in zip(clipButtons, Self.clipKinds) {
            b.title = ui("clip" + k)
            b.attributedTitle = NSAttributedString(string: b.title, attributes: [.foregroundColor: Theme.text, .font: NSFont.systemFont(ofSize: 12)])
        }
    }

    @objc private func suggest(_ b: NSButton) { input.stringValue = b.title; send() }
    @objc private func clipChip(_ b: NSButton) { if !clip(Self.clipKinds[b.tag]) { status.stringValue = ui("clipEmpty") } }

    // 클립보드 글 정리. 글이 없으면 false (부른 쪽이 알려 줌)
    func clip(_ kind: String) -> Bool {
        guard var text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return false }
        if busy { return true }
        text = String(text.prefix(30_000))   // shortcut: 아주 긴 글은 앞 3만 자만, 필요하면 나눠 보내기로
        let preview = text.count > 60 ? text.prefix(60) + "…" : Substring(text)
        ask(shown: ui("clip" + kind) + "\n“" + preview.replacingOccurrences(of: "\n", with: " ") + "”",
            prompt: ui("clipPrompt" + kind) + " " + ui("clipGuard") + "\n\n---\n" + text + "\n---", mode: .clip)
        return true
    }

    // 펫에 놓은 파일 읽기: 펫 폴더 inbox 로 옮겨 두고 (Claude 는 그 폴더 안만 읽을 수 있음) 요약을 부탁
    func read(_ urls: [URL]) {
        guard !busy else { return }
        DispatchQueue.global().async {
            let names = Reader.stage(urls)
            var prompt = ui("readPrompt").replacingOccurrences(of: "%@", with: names.joined(separator: ", ")), images: [AI.Image] = []
            if let (p, _) = AI.current() { (prompt, images) = Self.inline(names, gemini: p.id == "gemini") }
            DispatchQueue.main.async {
                guard !names.isEmpty else { return }
                let shown = urls.prefix(Reader.maxFiles).map(\.lastPathComponent).joined(separator: ", ")
                self.ask(shown: ui("readShown").replacingOccurrences(of: "%@", with: shown) + (urls.count > Reader.maxFiles ? "\n" + ui("readTooMany") : ""),
                         prompt: prompt, mode: .file, images: images)
            }
        }
    }

    // API 로 보낼 때는 파일 내용을 글에 담아 보냄 (그림은 Gemini 만 볼 수 있음)
    static func inline(_ names: [String], gemini: Bool) -> (String, [AI.Image]) {
        var body = "", images: [AI.Image] = [], left = 30_000   // shortcut: 모두 합쳐 3만 자까지만
        let mimes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]
        for n in names {
            let u = petDir.appendingPathComponent(n), ext = u.pathExtension.lowercased()
            if let m = mimes[ext] {
                if gemini, let d = try? Data(contentsOf: u), d.count < 7_000_000 { images.append(.init(mime: m, data: d)) }
                else { body += "\n[" + ui("aiImageSkip") + ": " + u.lastPathComponent + "]" }
                continue
            }
            let t = ext == "pdf" ? (PDFDocument(url: u)?.string ?? "") : ((try? String(contentsOf: u, encoding: .utf8)) ?? "")
            let part = String(t.prefix(max(0, left))); left -= part.count
            body += "\n\n--- " + u.lastPathComponent + " ---\n" + part + "\n---"
        }
        return (ui("readPromptAPI") + " " + ui("clipGuard") + body, images)
    }

    func noteConnected(_ name: String) { addNote("✓ " + ui("setupConnected").replacingOccurrences(of: "%@", with: name)); updateState() }

    func controlTextDidChange(_ n: Notification) { updateState() }

    private func updateState() {
        let can = !busy && !input.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        sendDot.fill = can ? Theme.accent : Theme.accent.withAlphaComponent(0.3)
        sendButton.isEnabled = can
        input.isEnabled = !busy
        status.stringValue = busy ? ui("chatThinking")
            : AI.current().map { ui("chatReadyAI").replacingOccurrences(of: "%@", with: $0.0.name) } ?? ui(fileChat ? "chatReadyFile" : "chatReady")
        newButton.isEnabled = !busy
        input.placeholderString = ui(AI.current() == nil ? "chatPlaceholder" : "chatPlaceholderAI")
        avatar.bob = busy
        timer?.invalidate(); timer = nil
        if busy {
            timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.avatar.phase += 1; self.avatar.needsDisplay = true
                (self.thinkingRow?.subviews.first as? PixelPet).map { $0.phase += 1; $0.needsDisplay = true }
                if self.streamed.isEmpty, let r = self.reply { r.stringValue = String(repeating: "·", count: self.avatar.phase % 3 + 1) }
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
            if text.isEmpty { thinkingRow = row; reply = label; label.textColor = Theme.sub; label.font = .systemFont(ofSize: 18, weight: .bold) }
        }
        list.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -36).isActive = true
        label.preferredMaxLayoutWidth = max(160, frame.width - (mine ? 110 : 80))
        DispatchQueue.main.async { self.scroll.documentView?.scroll(NSPoint(x: 0, y: self.scroll.documentView?.bounds.height ?? 0)) }
    }

    // 답 밑의 작은 테라코타 안내 (예: 클립보드에 넣었음)
    private func addNote(_ text: String) {
        let l = NSTextField(labelWithString: text); l.font = .systemFont(ofSize: 11.5); l.textColor = Theme.accent
        l.translatesAutoresizingMaskIntoConstraints = false
        let row = NSView(); row.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 30), l.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
            l.topAnchor.constraint(equalTo: row.topAnchor), l.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        list.addArrangedSubview(row)
        list.setCustomSpacing(6, after: list.arrangedSubviews[list.arrangedSubviews.count - 2])
        row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -36).isActive = true
        DispatchQueue.main.async { self.scroll.documentView?.scroll(NSPoint(x: 0, y: self.scroll.documentView?.bounds.height ?? 0)) }
    }

    @objc func send() {
        let msg = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard !msg.isEmpty, !busy else { return }
        input.stringValue = ""
        ask(shown: msg, prompt: msg, mode: .chat)
    }

    // shown: 내 말풍선에 보일 글, prompt: Claude 에게 실제로 보낼 글
    func ask(shown: String, prompt: String, mode: Mode, images: [AI.Image] = []) {
        guard !busy else { return }
        if mode == .file { newChat(); fileChat = true }   // 파일은 새 대화에서 (앞의 대화 내용과 섞이지 않게)
        copyResult = mode == .clip
        if let (p, key) = AI.current() {
            addMessage(shown, mine: true); addMessage("", mine: false); busy = true
            let history = (mode == .clip ? [] : turns) + [AI.Turn(role: "user", text: prompt, images: images)]
            AI.send(p, key: key, system: AI.systemPrompt(), turns: history) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let t):
                    if mode != .clip { self.turns = history + [AI.Turn(role: "assistant", text: t)] }
                    self.finish(t)
                case .failure(let e):
                    self.finish(e.message, problem: true)
                    if e == .badKey { self.onNeedSetup?(.key) }
                }
            }
            return
        }
        // 대화 이어 가기: 처음엔 새 id 로 열고 그 뒤엔 그 id 로. 클립보드 정리는 기록 없이 한 번만.
        let sessionArgs: String
        if mode == .clip { sessionArgs = "--no-session-persistence" }
        else if let s = session { sessionArgs = "--resume " + s }
        else { let s = UUID().uuidString.lowercased(); session = s; sessionArgs = "--session-id " + s }
        let tools = mode == .clip ? "--tools ''" : fileChat ? "--tools Read" : "--tools WebSearch,WebFetch --allowedTools WebSearch WebFetch"
        addMessage(shown, mine: true)
        addMessage("", mine: false)   // 생각 중 표시 (펫이 통통 + 점)
        busy = true
        let p = Process()
        // GUI 앱은 PATH 가 비어 있어 로그인 셸로 claude 를 찾음. 메시지는 표준 입력으로 넘김 (셸 해석 없고 긴 글도 됨).
        // 도구는 위 Mode 대로. Read 는 작업 폴더(펫 폴더) 안만 묻지 않고 읽고, 밖은 권한이 없어 막힘.
        // 다른 도구가 있으면 Bash curl 을 시도하다 막히거나, 하위 에이전트를 띄워 7초쯤 더 걸렸음.
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // 빠르게: 가벼운 haiku 모델, MCP 서버·설정·플러그인 안 불러옴 (시작만 3초 넘게 걸렸음).
        // 답은 stream-json 으로 받아 써지는 대로 보여 줌.
        p.arguments = ["-lc", "claude -p \(sessionArgs) --model haiku --strict-mcp-config --setting-sources '' \(tools) --output-format stream-json --include-partial-messages --verbose --append-system-prompt \"$1\"",
                       "zsh", langData["assistantPrompt"] as? String ?? ""]
        p.currentDirectoryURL = petDir
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        var buf = Data(), result: String?, authFailed = false
        streamed = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }   // 끝 (EOF 면 계속 불려서 끊음)
            buf.append(chunk)
            while let nl = buf.firstIndex(of: 10) {
                let line = buf[buf.startIndex..<nl]; buf.removeSubrange(buf.startIndex...nl)
                guard let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if d["error"] as? String == "authentication_failed" { authFailed = true }   // 로그인 안 됨
                if d["type"] as? String == "result" { result = d["result"] as? String; continue }
                guard let ev = d["event"] as? [String: Any] else { continue }
                let block = ev["content_block"] as? [String: Any], delta = ev["delta"] as? [String: Any]
                DispatchQueue.main.async {
                    if block?["type"] as? String == "tool_use" { self?.streamed = ""; self?.status.stringValue = ui("chatSearching") }
                    if let t = delta?["text"] as? String { self?.grow(t) }
                }
            }
        }
        let fresh = sessionArgs.hasPrefix("--session-id")
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let missing = proc.terminationStatus == 127   // 셸이 claude 명령을 못 찾음 (Claude Code 가 없음)
            DispatchQueue.main.async {
                guard let self else { return }
                // 첫 말이 실패하면 그 id 의 대화가 안 생겼으니 다음 말에 새로 엶
                if fresh && (proc.terminationStatus != 0 || authFailed) { self.session = nil }
                // Claude Code 가 없거나 로그인이 안 됐으면 오류 문구 대신 어떻게 하면 되는지 안내
                if missing || authFailed {
                    self.finish(ui(missing ? "needClaude" : "needLogin"), problem: true)
                    if missing { self.onNeedSetup?(.choose) }
                    return
                }
                let text = (result ?? self.streamed).trimmingCharacters(in: .whitespacesAndNewlines)
                self.finish(text.isEmpty ? e.trimmingCharacters(in: .whitespacesAndNewlines) : text)
            }
        }
        do { try p.run() } catch { finish("Couldn't run claude: \(error)"); return }
        // 긴 글은 파이프가 찰 때까지 막힐 수 있어 메인 스레드 밖에서 씀
        DispatchQueue.global().async { inp.fileHandleForWriting.write(Data(prompt.utf8)); try? inp.fileHandleForWriting.close() }
    }

    private func grow(_ t: String) {
        guard let r = reply else { return }
        if streamed.isEmpty { r.font = .systemFont(ofSize: 13.5); r.textColor = Theme.text; status.stringValue = ui("chatWriting") }
        streamed += t
        r.stringValue = streamed
        scroll.documentView?.scroll(NSPoint(x: 0, y: scroll.documentView?.bounds.height ?? 0))
    }

    // 다 받으면 마크다운 링크·굵게를 살려서 다시 씀 (링크는 눌러서 열림)
    private func finish(_ text: String, problem: Bool = false) {
        if let r = reply {
            let md = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { NSMutableAttributedString($0) }
                ?? NSMutableAttributedString(string: text)
            let all = NSRange(location: 0, length: md.length)
            md.addAttribute(.foregroundColor, value: Theme.text, range: all)
            md.enumerateAttribute(.inlinePresentationIntent, in: all) { v, range, _ in
                let bold = (v as? UInt).map { InlinePresentationIntent(rawValue: $0).contains(.stronglyEmphasized) } ?? false
                md.addAttribute(.font, value: NSFont.systemFont(ofSize: 13.5, weight: bold ? .semibold : .regular), range: range)
            }
            r.allowsEditingTextAttributes = true
            r.attributedStringValue = md
        }
        thinkingRow = nil; reply = nil
        let copied = copyResult && !problem && !text.isEmpty && !text.hasPrefix("Couldn't run claude")
        if copied {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            addNote("✓ " + ui("clipCopied"))
        }
        copyResult = false
        busy = false
        if copied { status.stringValue = ui("clipCopied") }
        makeFirstResponder(input)
    }
}
