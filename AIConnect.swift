import AppKit
import Security

// Claude Code 가 없는 사람을 위한 다른 AI (Gemini·Groq 무료 키) 연결.
// 키는 사용자 자신의 것이라 키체인에만 두고, 대화는 펫이 바로 API 로 보냄 (도구·웹 검색 없음).
// 작은 안내 창(SetupPanel)이 화면 오른쪽 위에 떠서, 브라우저에서 키를 만드는 동안에도 옆에 따라 있음.

struct AIProvider: Equatable {
    let id, name, keyPage: String
    let models: [String]      // 앞에서부터 시도 (없어졌거나 한도가 찬 모델은 다음으로)
    let keyPattern: String
    static let all = [
        AIProvider(id: "gemini", name: "Gemini", keyPage: "https://aistudio.google.com/apikey",
                   models: ["gemini-3.8-flash", "gemini-3.5-flash-lite"], keyPattern: #"^AIza[0-9A-Za-z_\-]{30,}$"#),
        AIProvider(id: "groq", name: "Groq", keyPage: "https://console.groq.com/keys",
                   models: ["openai/gpt-oss-120b", "llama-3.3-70b-versatile"], keyPattern: #"^gsk_[0-9A-Za-z]{20,}$"#),
    ]
    static func byId(_ id: String) -> AIProvider? { all.first { $0.id == id } }
    // 복사한 글이 어느 서비스의 키 모양인지
    static func match(_ s: String) -> AIProvider? { all.first { s.range(of: $0.keyPattern, options: .regularExpression) != nil } }
}

enum AIError: Error, Equatable {
    case badKey, limit, offline, other(String)
    var message: String {
        switch self {
        case .badKey: return ui("aiBadKey")
        case .limit: return ui("aiLimit")
        case .offline: return ui("aiOffline")
        case .other(let m): return m
        }
    }
}

enum AI {
    static func systemPrompt() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd EEEE HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        return (langData["assistantPromptAPI"] as? String ?? "") + " The user's local date and time now: " + f.string(from: Date()) + " (" + TimeZone.current.identifier + ")."
    }
    struct Image { let mime: String; let data: Data }
    struct Turn { var role: String; var text: String; var images: [Image] = [] }   // role: user / assistant

    // 키체인 (서비스 이름은 펫 것만, 계정은 gemini / groq)
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ClaudePet AI key", kSecAttrAccount as String: id]
    }
    static func key(_ id: String) -> String? {
        var q = query(id); q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func saveKey(_ key: String, for id: String) {
        SecItemDelete(query(id) as CFDictionary)
        var q = query(id); q[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    // 설정에서 고른 AI 와 그 키 (없으면 Claude Code 를 씀)
    static func current() -> (AIProvider, String)? {
        guard let p = AIProvider.byId(settings.ai), let k = key(p.id) else { return nil }
        return (p, k)
    }

    // shortcut: 답을 다 받은 뒤 한 번에 보여 줌 (스트리밍 아님), 느리다는 말이 나오면 SSE 로
    static func send(_ p: AIProvider, key: String, system: String, turns: [Turn], models: [String]? = nil,
                     done: @escaping (Result<String, AIError>) -> Void) {
        let models = models ?? p.models
        guard let model = models.first else { return DispatchQueue.main.async { done(.failure(.limit)) } }
        var req: URLRequest
        let body: [String: Any]
        if p.id == "gemini" {
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            body = ["systemInstruction": ["parts": [["text": system]]],
                    "contents": turns.map { t in
                        ["role": t.role == "user" ? "user" : "model",
                         "parts": [["text": t.text]] + t.images.map { ["inline_data": ["mime_type": $0.mime, "data": $0.data.base64EncodedString()]] }]
                    }]
        } else {
            req = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
            req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            body = ["model": model, "messages": [["role": "system", "content": system]] + turns.map { ["role": $0.role, "content": $0.text] }]
        }
        req.httpMethod = "POST"; req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? ""
            if err != nil { return DispatchQueue.main.async { done(.failure(.offline)) } }
            // 모델이 없어졌거나 그 모델 한도가 찼으면 다음 모델로
            if code == 404 || code == 429 || (code == 400 && msg.lowercased().contains("model") && !msg.contains("API key")) {
                return send(p, key: key, system: system, turns: turns, models: Array(models.dropFirst()), done: done)
            }
            if code == 401 || code == 403 || msg.contains("API key") { return DispatchQueue.main.async { done(.failure(.badKey)) } }
            var text = ""
            if p.id == "gemini" {
                let parts = (((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
                text = parts.compactMap { $0["text"] as? String }.joined()
            } else {
                text = (((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
            }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { done(t.isEmpty ? .failure(.other(msg.isEmpty ? "\(p.name) error \(code)" : msg)) : .success(t)) }
        }.resume()
    }
}

// 작은 안내 창: Claude Code 설치 또는 무료 AI 키 연결을 한 단계씩. 화면을 가리지 않게 오른쪽 위에 작게 뜨고 항상 위에 있음.
final class SetupPanel: NSPanel {
    enum Page { case choose, claude, key }
    var onConnected: ((String) -> Void)?
    private let stack = NSStackView()
    private var provider = AIProvider.all[0]
    private let keyField = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var watch: Timer?
    private var lastChange = 0
    private var placed = false
    private var checking = false
    static let width: CGFloat = 320

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                   styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow], backing: .buffered, defer: false)
        titleVisibility = .hidden; titlebarAppearsTransparent = true
        isMovableByWindowBackground = true; level = .floating
        isReleasedWhenClosed = false; hidesOnDeactivate = false   // 브라우저로 가도 옆에 남아 있게
        backgroundColor = Theme.bg
        standardWindowButton(.miniaturizeButton)?.isHidden = true; standardWindowButton(.zoomButton)?.isHidden = true
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = contentView!
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        keyField.placeholderString = ""; keyField.font = .systemFont(ofSize: 12.5)
        keyField.lineBreakMode = .byTruncatingMiddle; keyField.target = self; keyField.action = #selector(connect)
        status.font = .systemFont(ofSize: 12); status.textColor = Theme.sub
    }

    func present(_ page: Page = .choose) {
        if page == .key, let p = AIProvider.byId(settings.ai) { provider = p }
        show(page)
        if !placed, let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x: v.maxX - frame.width - 20, y: v.maxY - 20)); placed = true
        }
        makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    override func close() { watch?.invalidate(); watch = nil; super.close() }

    // MARK: 화면
    private func show(_ page: Page) {
        watch?.invalidate(); watch = nil
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        status.stringValue = ""; status.textColor = Theme.sub; status.isHidden = true
        switch page {
        case .choose:
            add(title(ui("setupTitle")))
            add(text(ui("setupChoose"), Theme.sub))
            add(card("⌘", ui("setupClaude"), ui("setupClaudeSub")) { [weak self] in self?.show(.claude) })
            add(card("✦", ui("setupFree"), ui("setupFreeSub")) { [weak self] in self?.show(.key) })
        case .claude:
            add(title(ui("setupClaude")))
            add(step(1, ui("setupClaudeStep1")))
            add(button(ui("setupCopyCmd"), #selector(copyCmd), primary: false), indent: true)
            add(step(2, ui("setupClaudeStep2")))
            add(step(3, ui("setupClaudeStep3")))
            add(button(ui("setupDone"), #selector(checkClaude), primary: true), indent: true)
            add(status); add(back())
        case .key:
            add(title(ui("setupFree")))
            let seg = NSSegmentedControl(labels: AIProvider.all.map(\.name), trackingMode: .selectOne, target: self, action: #selector(pick(_:)))
            seg.selectedSegment = AIProvider.all.firstIndex(of: provider) ?? 0
            seg.selectedSegmentBezelColor = Theme.accent
            add(seg)
            add(step(1, ui("setupKeyStep1")))
            add(button(ui("setupOpenPage").replacingOccurrences(of: "%@", with: provider.name), #selector(openPage), primary: false), indent: true)
            add(step(2, ui("setupKeyStep2" + provider.name)))
            add(step(3, ui("setupKeyStep3")))
            keyField.placeholderString = ui("setupKeyPlaceholder")
            let connectB = button(ui("setupConnect"), #selector(connect), primary: true)
            let row = NSStackView(views: [keyField, connectB]); row.spacing = 6
            keyField.widthAnchor.constraint(equalToConstant: Self.width - 40 - 30 - 6 - connectB.intrinsicContentSize.width).isActive = true
            add(row, indent: true)
            add(status)
            let note = text(ui("setupPrivacy"), Theme.sub); note.font = .systemFont(ofSize: 11)
            add(note); add(back())
            // 복사만 하면 알아서 붙여 넣고 확인 (키 모양인 글만)
            lastChange = NSPasteboard.general.changeCount
            if let s = NSPasteboard.general.string(forType: .string), take(s) { break }
            watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self, NSPasteboard.general.changeCount != self.lastChange else { return }
                self.lastChange = NSPasteboard.general.changeCount
                if let s = NSPasteboard.general.string(forType: .string) { _ = self.take(s) }
            }
        }
        fit()
        makeFirstResponder(nil)   // 첫 버튼에 파란 포커스 테두리가 생기지 않게
    }

    // 창 높이를 내용에 맞춤 (위 모서리는 그대로)
    private func fit() {
        stack.layoutSubtreeIfNeeded()
        let h = stack.fittingSize.height, top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - h, width: Self.width, height: h), display: true)
    }

    private func add(_ v: NSView, indent: Bool = false) {
        stack.addArrangedSubview(v)
        if indent { stack.setCustomSpacing(12, after: v); v.translatesAutoresizingMaskIntoConstraints = false
            v.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 50).isActive = true }
    }
    private func title(_ s: String) -> NSView {
        let l = NSTextField(labelWithString: s); l.font = Theme.serif(17); l.textColor = Theme.text; return l
    }
    private func text(_ s: String, _ c: NSColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s); l.font = .systemFont(ofSize: 12.5); l.textColor = c
        l.preferredMaxLayoutWidth = Self.width - 40; return l
    }
    private func step(_ n: Int, _ s: String) -> NSView {
        let dot = Fill(Theme.accent, radius: 10); dot.translatesAutoresizingMaskIntoConstraints = false
        let num = NSTextField(labelWithString: "\(n)"); num.font = .systemFont(ofSize: 11, weight: .bold); num.textColor = .white
        num.translatesAutoresizingMaskIntoConstraints = false; dot.addSubview(num)
        let l = text(s, Theme.text); l.preferredMaxLayoutWidth = Self.width - 40 - 30
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 20), dot.heightAnchor.constraint(equalToConstant: 20),
                                     num.centerXAnchor.constraint(equalTo: dot.centerXAnchor), num.centerYAnchor.constraint(equalTo: dot.centerYAnchor)])
        let row = NSStackView(views: [dot, l]); row.alignment = .top; row.spacing = 10; return row
    }
    private func button(_ s: String, _ a: Selector, primary: Bool) -> NSButton {
        let b = NSButton(title: s, target: self, action: a); b.bezelStyle = .rounded; b.controlSize = .regular
        if primary { b.bezelColor = Theme.accent; b.keyEquivalent = "\r" }
        return b
    }
    private func back() -> NSView {
        let b = NSButton(title: "‹ " + ui("setupBack"), target: self, action: #selector(goBack))
        b.isBordered = false; b.contentTintColor = Theme.sub; b.font = .systemFont(ofSize: 12); return b
    }
    // 고르는 카드: 아이콘 + 제목 + 설명, 누르면 그 단계로
    private func card(_ icon: String, _ head: String, _ sub: String, _ tap: @escaping () -> Void) -> NSView {
        let box = Fill(Theme.userBubble, radius: 12); box.translatesAutoresizingMaskIntoConstraints = false
        let i = NSTextField(labelWithString: icon); i.font = .systemFont(ofSize: 18); i.textColor = Theme.accent
        let h = NSTextField(labelWithString: head); h.font = .systemFont(ofSize: 13.5, weight: .semibold); h.textColor = Theme.text
        let s = text(sub, Theme.sub); s.font = .systemFont(ofSize: 11.5); s.preferredMaxLayoutWidth = Self.width - 40 - 60
        let col = NSStackView(views: [h, s]); col.orientation = .vertical; col.alignment = .leading; col.spacing = 2
        let row = NSStackView(views: [i, col]); row.spacing = 12; row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(row)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: Self.width - 40),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14), row.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 11), row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -11),
        ])
        box.addGestureRecognizer(ClickRecognizer(tap))
        return box
    }

    // MARK: 동작
    @objc private func goBack() { show(.choose) }
    @objc private func pick(_ s: NSSegmentedControl) { provider = AIProvider.all[s.selectedSegment]; show(.key) }
    @objc private func openPage() { NSWorkspace.shared.open(URL(string: provider.keyPage)!) }

    @objc private func copyCmd() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("curl -fsSL https://claude.ai/install.sh | bash", forType: .string)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        say(ui("setupCopied"), Theme.accent)
    }

    @objc private func checkClaude() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-lc", "command -v claude"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                guard proc.terminationStatus == 0 else { return self.say(ui("setupNoClaude"), Theme.accent) }
                settings.ai = ""; settings.save()
                self.success("Claude Code")
            }
        }
        try? p.run()
    }

    // 키 모양의 글이면 받아서 바로 확인
    private func take(_ s: String) -> Bool {
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let p = AIProvider.match(k) else { return false }
        if p != provider { provider = p; show(.key); return true }   // 다른 서비스 키면 그쪽 화면으로 (그 화면이 클립보드 키를 받아 확인함)
        keyField.stringValue = k; connect(); return true
    }

    @objc private func connect() {
        let k = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { makeFirstResponder(keyField); return }
        let p = AIProvider.match(k) ?? provider
        guard !checking else { return }
        checking = true
        say(ui("setupChecking"), Theme.sub)
        AI.send(p, key: k, system: "Reply with the single word OK.", turns: [.init(role: "user", text: "OK?")]) { [weak self] r in
            guard let self else { return }
            self.checking = false
            switch r {
            case .success, .failure(.limit):   // 한도가 찼어도 키는 맞음
                AI.saveKey(k, for: p.id); settings.ai = p.id; settings.save()
                self.success(p.name)
            case .failure(let e):
                self.say(e == .badKey ? ui("setupBadKey") : e.message, Theme.accent)
            }
        }
    }

    private func say(_ s: String, _ c: NSColor) { status.stringValue = s; status.textColor = c; status.isHidden = false; status.preferredMaxLayoutWidth = Self.width - 40; fit() }

    private func success(_ name: String) {
        watch?.invalidate(); watch = nil
        say("✓ " + ui("setupConnected").replacingOccurrences(of: "%@", with: name), Theme.accent)
        onConnected?(name)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in self?.close() }
    }
}

final class ClickRecognizer: NSClickGestureRecognizer {
    private let tap: () -> Void
    init(_ tap: @escaping () -> Void) { self.tap = tap; super.init(target: nil, action: nil); target = self; action = #selector(fire) }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { tap() }
}
