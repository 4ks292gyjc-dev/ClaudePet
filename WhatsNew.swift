import AppKit

// 넘겨 보는 몇 장짜리 소개 슬라이드. 대화창과 같은 아이보리·테라코타 톤.
//   welcome  — 처음 설치하고 켰을 때 모든 기능 소개 (lines.json 의 언어별 welcome)
//   whatsNew — 업데이트 뒤 처음 켤 때 새 기능 소개 (whatsNew: version, slides)
// 메뉴의 '펫 소개 보기'·'새 기능'으로 다시 볼 수 있음.
final class WhatsNewPanel: NSPanel {
    // 새 기능 슬라이드는 이 앱 버전에 해당할 때만 (앱보다 새 버전용이면 아직 안 나온 기능)
    static func slides(welcome: Bool = false) -> (version: String, items: [[String: String]])? {
        let key = welcome ? "welcome" : "whatsNew"
        let w = (langTable(settings.language)[key] ?? langTable("en")[key]) as? [String: Any]
        guard let s = w?["slides"] as? [[String: String]], !s.isEmpty else { return nil }
        if welcome { return (appVersion, s) }
        guard let v = w?["version"] as? String, !versionNewer(v, than: appVersion) else { return nil }
        return (v, s)
    }
    static func due(since last: String) -> Bool { slides().map { versionNewer($0.version, than: last) } ?? false }

    private var items: [[String: String]] = []
    private var page = 0
    private let tag = NSTextField(labelWithString: "")
    private let icon = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let pet = PixelPet()
    private let dots = NSStackView()
    private let back = NSButton()
    private let next = NSButton()
    private let nextPill = Fill(Theme.accent, radius: 16)
    private var nextWidth: NSLayoutConstraint!
    private var timer: Timer?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 470),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden; titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating; isReleasedWhenClosed = false; hidesOnDeactivate = false
        backgroundColor = Theme.bg
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        build()
    }

    private func build() {
        let root = contentView!
        tag.font = .systemFont(ofSize: 11, weight: .semibold); tag.textColor = Theme.accent

        // 그림 자리: 연한 판 위에 통통 뛰는 펫이 아이콘을 들어 보임
        let hero = Fill(Theme.userBubble, radius: 16)
        pet.bob = true
        icon.font = .systemFont(ofSize: 42)
        let art = NSStackView(views: [pet, icon]); art.spacing = 18
        hero.addSubview(art)

        heading.font = Theme.serif(21); heading.textColor = Theme.text
        heading.lineBreakMode = .byWordWrapping; heading.maximumNumberOfLines = 2
        body.font = .systemFont(ofSize: 13.5); body.textColor = Theme.sub

        dots.spacing = 6
        back.isBordered = false; back.target = self; back.action = #selector(goBack)
        next.isBordered = false; next.target = self; next.action = #selector(goNext); next.keyEquivalent = "\r"; next.focusRingType = .none; back.focusRingType = .none
        nextPill.addSubview(next)

        for v in [tag, hero, art, pet, heading, body, dots, back, nextPill, next] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        for v in [tag, hero, heading, body, dots, back, nextPill] as [NSView] { root.addSubview(v) }
        nextWidth = nextPill.widthAnchor.constraint(equalToConstant: 96)
        let m: CGFloat = 28
        NSLayoutConstraint.activate([
            tag.topAnchor.constraint(equalTo: root.topAnchor, constant: 38),
            tag.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
            hero.topAnchor.constraint(equalTo: tag.bottomAnchor, constant: 12),
            hero.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
            hero.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m),
            hero.heightAnchor.constraint(equalToConstant: 116),
            art.centerXAnchor.constraint(equalTo: hero.centerXAnchor), art.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            pet.widthAnchor.constraint(equalToConstant: 84), pet.heightAnchor.constraint(equalToConstant: 60),
            heading.topAnchor.constraint(equalTo: hero.bottomAnchor, constant: 22),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -m),
            body.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m),
            dots.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
            dots.centerYAnchor.constraint(equalTo: nextPill.centerYAnchor),
            nextPill.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m + 4),
            nextPill.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            nextPill.heightAnchor.constraint(equalToConstant: 32), nextWidth,
            next.leadingAnchor.constraint(equalTo: nextPill.leadingAnchor), next.trailingAnchor.constraint(equalTo: nextPill.trailingAnchor),
            next.topAnchor.constraint(equalTo: nextPill.topAnchor), next.bottomAnchor.constraint(equalTo: nextPill.bottomAnchor),
            back.trailingAnchor.constraint(equalTo: nextPill.leadingAnchor, constant: -14),
            back.centerYAnchor.constraint(equalTo: nextPill.centerYAnchor),
        ])
        body.preferredMaxLayoutWidth = 440 - 2 * m
    }

    func present(welcome: Bool = false) {
        guard let s = Self.slides(welcome: welcome) else { return }
        items = s.items; page = 0
        tag.attributedStringValue = NSAttributedString(string: welcome ? ui("welcomeTag") : ui("whatsNewTag").replacingOccurrences(of: "%@", with: s.version),
                                                       attributes: [.kern: 1.2, .font: tag.font!, .foregroundColor: Theme.accent])
        show(animated: false)
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in self?.pet.phase += 1; self?.pet.needsDisplay = true }
    }

    override func close() { timer?.invalidate(); timer = nil; super.close() }

    private func show(animated: Bool) {
        let it = items[page], last = page == items.count - 1
        let apply = {
            self.icon.stringValue = it["icon"] ?? ""
            self.heading.stringValue = it["title"] ?? ""
            let para = NSMutableParagraphStyle(); para.lineHeightMultiple = 1.3
            self.body.attributedStringValue = NSAttributedString(string: it["body"] ?? "",
                attributes: [.font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: Theme.sub, .paragraphStyle: para])
        }
        if animated {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.12
                for v in [icon, heading, body] { v.animator().alphaValue = 0 }
            }, completionHandler: {
                apply()
                NSAnimationContext.runAnimationGroup { c in
                    c.duration = 0.18
                    for v in [self.icon, self.heading, self.body] { v.animator().alphaValue = 1 }
                }
            })
        } else { apply() }

        // 점: 지금 장은 길쭉한 테라코타, 나머진 작은 베이지
        dots.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for i in items.indices {
            let d = Fill(i == page ? Theme.accent : Theme.line, radius: 3)
            NSLayoutConstraint.activate([d.widthAnchor.constraint(equalToConstant: i == page ? 18 : 6), d.heightAnchor.constraint(equalToConstant: 6)])
            dots.addArrangedSubview(d)
        }
        back.isHidden = page == 0
        back.attributedTitle = NSAttributedString(string: ui("back"), attributes: [.foregroundColor: Theme.sub, .font: NSFont.systemFont(ofSize: 13)])
        let title = ui(last ? "gotIt" : "next")
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        next.attributedTitle = NSAttributedString(string: title, attributes: attrs)
        nextWidth.constant = max(88, title.size(withAttributes: attrs).width + 40)
    }

    @objc private func goNext() { if page < items.count - 1 { page += 1; show(animated: true) } else { close() } }
    @objc private func goBack() { if page > 0 { page -= 1; show(animated: true) } }

    // ← → 로 넘기기, Esc 로 닫기
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 124: goNext()
        case 123: goBack()
        case 53: close()
        default: super.keyDown(with: e)
        }
    }
}
