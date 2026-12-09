// ClaudePet: 픽셀 Claude 캐릭터가 화면 속 창들 위를 돌아다니는 데스크톱 펫 (macOS).
// 물리는 CG 전역 좌표(왼쪽 위 원점, y 아래로 증가), 초 단위 속도로 계산하고
// 화면 높이(pt)에 비례해 크기·중력·속도를 맞춤.
//   ClaudePet                 펫 실행
//   ClaudePet --install-hooks Claude Code 훅을 ~/.claude/settings.json 에 추가
import AppKit
import ApplicationServices

let home = FileManager.default.homeDirectoryForCurrentUser
let petDir = home.appendingPathComponent(".claude-pet")
let stateFile = petDir.appendingPathComponent("state")
let selfPID = ProcessInfo.processInfo.processIdentifier
let settingsFile = petDir.appendingPathComponent("settings.json")

// MARK: - 설정 (~/.claude-pet/settings.json, Windows 판과 같은 형식)
struct Settings: Codable {
    var language = "en"
    var size = 1.0            // 0.75 / 1 / 1.5 / 2
    var activity = 1          // 0 얌전, 1 보통, 2 말썽꾸러기
    var gravity = 1.0         // 0.6 / 1 / 1.6
    var talk = 2              // 0 끄기, 1 조용히, 2 보통, 3 수다쟁이
    var color = "orange"
    var followCursor = true
    var reactTyping = true
    var reactApps = true
    var claudeReactions = true
    var launchAtLogin = false
    var axPrompted = false    // 손쉬운 사용 권한을 이미 한 번 물어봤는지
    var showInFullScreen = true
    var lastVersion = ""      // 마지막으로 실행한 버전 (업데이트 뒤 새 기능 소개를 한 번 보여 주려고)
    var ai = ""               // 대화에 쓸 AI: "" Claude Code, "gemini", "groq" (키는 키체인에)

    static func load() -> Settings {
        // 파일에 없는 항목은 기본값으로 채움
        let defaults = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings()))) as? [String: Any] ?? [:]
        let saved = (try? Data(contentsOf: settingsFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let merged = defaults.merging(saved) { $1 }
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }
    func save() {
        try? FileManager.default.createDirectory(at: petDir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: settingsFile)
    }
}
let firstRun = !FileManager.default.fileExists(atPath: settingsFile.path)
var settings = Settings.load()

let colors: [String: NSColor] = [
    "orange": NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1),
    "blue": NSColor(red: 0.36, green: 0.56, blue: 0.90, alpha: 1),
    "green": NSColor(red: 0.40, green: 0.72, blue: 0.42, alpha: 1),
    "pink": NSColor(red: 0.93, green: 0.52, blue: 0.68, alpha: 1),
    "purple": NSColor(red: 0.62, green: 0.47, blue: 0.86, alpha: 1),
    "gray": NSColor(red: 0.62, green: 0.62, blue: 0.64, alpha: 1),
]
let colorOrder = ["orange", "blue", "green", "pink", "purple", "gray"]
var bodyColor: NSColor { colors[settings.color] ?? colors["orange"]! }

// MARK: - 대사·문구 (lines.json: 언어별 lines / ui)
let langData: [String: Any] = {
    let candidates = [Bundle.main.url(forResource: "lines", withExtension: "json"),
                      URL(fileURLWithPath: "lines.json")].compactMap { $0 }
    for u in candidates { if let d = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return j } }
    return [:]
}()
var languages: [(String, String)] { ((langData["languages"] as? [[String]]) ?? [["en", "English"]]).map { ($0[0], $0[1]) } }
func langTable(_ lang: String) -> [String: Any] { langData[lang] as? [String: Any] ?? [:] }

func line(_ key: String, _ arg: String? = nil) -> String {
    let pick = { (lang: String) in ((langTable(lang)["lines"] as? [String: [String]])?[key])?.randomElement() }
    let s = pick(settings.language) ?? pick("en") ?? key
    return arg.map { s.replacingOccurrences(of: "%@", with: $0) } ?? s
}
func ui(_ key: String) -> String {
    (langTable(settings.language)["ui"] as? [String: String])?[key] ?? (langTable("en")["ui"] as? [String: String])?[key] ?? key
}

// MARK: - 훅 설치
// 설정 파일이 있는데 읽을 수 없으면 (JSON 이 깨졌거나) 건드리지 않고 false. 덮어쓰면 권한 규칙 등이 사라짐.
@discardableResult
func installHooks() -> Bool {
    let url = home.appendingPathComponent(".claude/settings.json")
    var s: [String: Any] = [:]
    if FileManager.default.fileExists(atPath: url.path) {
        guard let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            print("Can't read \(url.path) (is it valid JSON?). Left it unchanged.")
            return false
        }
        s = j
    }
    var hooks = s["hooks"] as? [String: Any] ?? [:]
    let events = ["UserPromptSubmit": "working", "PreToolUse": "working", "Notification": "waiting", "Stop": "done"]
    for (ev, state) in events {
        var list = hooks[ev] as? [[String: Any]] ?? []
        let has = list.contains { entry in
            ((entry["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains(".claude-pet/state") == true }
        }
        if !has {
            list.append(["hooks": [["type": "command", "command": "mkdir -p ~/.claude-pet && echo \(state) > ~/.claude-pet/state"]]])
        }
        hooks[ev] = list
    }
    s["hooks"] = hooks
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bak = url.appendingPathExtension("bak-claudepet")
    if FileManager.default.fileExists(atPath: url.path), !FileManager.default.fileExists(atPath: bak.path) {
        try? FileManager.default.copyItem(at: url, to: bak)
    }
    guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys]),
          (try? data.write(to: url, options: .atomic)) != nil else { return false }
    print("Claude Code hooks installed in \(url.path)")
    return true
}

enum Mood: String { case idle, working, waiting, done }

func readMood() -> Mood {
    guard let s = try? String(contentsOf: stateFile, encoding: .utf8),
          let m = Mood(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .idle }
    if m == .done,
       let date = try? FileManager.default.attributesOfItem(atPath: stateFile.path)[.modificationDate] as? Date,
       Date().timeIntervalSince(date) > 5 { return .idle }
    return m
}

// MARK: - 크기 (화면 높이에 비례)
let screenScale: CGFloat = min(2, max(0.7, (NSScreen.screens.first?.frame.height ?? 1000) / 1000))
// 도트 한 칸 (정수 pt 라 Retina 에서도 선명). 설정의 크기 배율 반영.
var U: CGFloat { max(3, (5 * screenScale * settings.size).rounded()) }
var spriteHalfW: CGFloat { 6 * U }
var spriteH: CGFloat { 7 * U }
let bodyRows = [
    "..########..",
    "..########..",
    "############",
    "############",
    "..########..",
    "..########..",
]
let legCols = [2, 4, 7, 9]

// MARK: - 창 → 발판
struct Seg { var x0, x1, y: CGFloat; var wid: Int; var pid: pid_t }
struct Win { var wid: Int; var pid: pid_t; var r: CGRect }

func listWindows() -> [Win] {
    guard let arr = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
    var out = [Win]()
    for w in arr {
        guard (w[kCGWindowLayer as String] as? Int) == 0,
              let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
              (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.1,
              let bd = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd),
              r.width >= 100, r.height >= 60,
              let wid = w[kCGWindowNumber as String] as? Int else { continue }
        out.append(Win(wid: wid, pid: pid, r: r))
    }
    return out  // 앞에 있는 창부터
}

// 각 창의 윗변 중 더 앞의 창에 가려지지 않은 부분만 발판
func segments(_ wins: [Win], screen: CGRect, topLimit: CGFloat) -> [Seg] {
    var segs = [Seg]()
    for (i, w) in wins.enumerated() {
        let y = w.r.minY
        guard y > topLimit + spriteH + 4, y < screen.maxY - 10 else { continue }
        var spans = [(max(w.r.minX, screen.minX), min(w.r.maxX, screen.maxX))]
        for f in wins[..<i] where f.r.minY < y - 2 && f.r.maxY > y - spriteH {
            spans = spans.flatMap { s -> [(CGFloat, CGFloat)] in
                if f.r.maxX <= s.0 || f.r.minX >= s.1 { return [s] }
                var r = [(CGFloat, CGFloat)]()
                if f.r.minX > s.0 { r.append((s.0, f.r.minX)) }
                if f.r.maxX < s.1 { r.append((f.r.maxX, s.1)) }
                return r
            }
        }
        for s in spans where s.1 - s.0 > spriteHalfW * 1.6 { segs.append(Seg(x0: s.0, x1: s.1, y: y, wid: w.wid, pid: w.pid)) }
    }
    return segs
}

// 접근성 권한이 있으면 지금 입력 중인 텍스트 칸 위치
func focusedTextFrame() -> CGRect? {
    let sys = AXUIElementCreateSystemWide()
    var f: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &f) == .success, let f else { return nil }
    let el = f as! AXUIElement
    var pv: CFTypeRef?, sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success,
          let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero, s = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &p)
    AXValueGetValue(sv as! AXValue, .cgSize, &s)
    return CGRect(origin: p, size: s)
}

// MARK: - 뷰
final class PetView: NSView {
    weak var pet: Pet?
    override func draw(_ r: NSRect) { NSGraphicsContext.current?.shouldAntialias = false; pet?.render(in: self) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { pet?.mouseDown() }
    override func mouseDragged(with e: NSEvent) { pet?.mouseDragged() }
    override func mouseUp(with e: NSEvent) { pet?.mouseUp(e) }
    override func rightMouseDown(with e: NSEvent) { pet?.showMenu(e, in: self) }
    // 파일을 펫 위에 떨어뜨리면 변환 메뉴
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        // 끌기가 끝난 뒤에 메뉴를 띄워야 Finder 가 안 멈춤
        DispatchQueue.main.async { self.pet?.dropped(urls) }
        return !urls.isEmpty
    }
}

final class FoodView: NSView {
    override func draw(_ r: NSRect) {
        NSGraphicsContext.current?.shouldAntialias = false
        let px = U * 0.8
        let dots = [".##.", "#o##", "##o#", ".##."]   // 작은 픽셀 쿠키
        for (r, row) in dots.enumerated() {
            for (c, ch) in row.enumerated() where ch != "." {
                (ch == "o" ? NSColor(red: 0.35, green: 0.2, blue: 0.1, alpha: 1) : NSColor(red: 0.85, green: 0.65, blue: 0.35, alpha: 1)).setFill()
                NSRect(x: CGFloat(c) * px, y: CGFloat(3 - r) * px, width: px, height: px).fill()
            }
        }
    }
}

// MARK: - 펫
final class Pet: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Act { case idle, walk, sit, sleep, dance, nav, hang, look, stretch, peek, dizzy, flip, wave, eat, climb, present, teeter, confused, awaitDrop, work }
    enum Tool { case write, laptop, read }   // 내가 쓰는 앱에 따라 꺼내는 도구
    struct Climb { var wid: Int; var wallX: CGFloat; var side: CGFloat; var up: Bool; var target: Seg; var slide = false }
    // 변환 팻말: 펫이 형식 팻말을 들어 보이고, 고른 건 위로 날아가고 나머진 떨어짐
    struct Pick { var urls: [URL]; var exts: [String]; var since: Int; var chosen: Int?; var endAt: Int? }
    var pick: Pick?, pickHover = -1, signRects: [NSRect] = [], swallowClick = false
    var jumpFrom: (wid: Int, y: CGFloat, x: CGFloat)?, stuck = 0   // 같은 자리로 도로 떨어지는 점프 감지
    var teeterLedge: Seg?
    var tool = Tool.laptop, workStart = 0
    // 다른 앱에서 파일을 끌고 오는 중인지: 시스템 끌기 대지가 바뀌었고 버튼이 눌려 있으면
    var dragCount = NSPasteboard(name: .drag).changeCount, fileDrag = false

    let S = screenScale
    var W: CGFloat { 300 * S * max(1, settings.size) }
    var H: CGFloat { 170 * S * max(1, settings.size) }
    var window: NSWindow!
    let view = PetView()
    lazy var chat: ChatPanel = { let c = ChatPanel(); c.onNeedSetup = { [weak self] in self?.setup.present($0) }; return c }()
    lazy var setup: SetupPanel = { let s = SetupPanel(); s.onConnected = { [weak self] in self?.chat.noteConnected($0) }; return s }()
    var chatPlaced = false   // 한 번 자리 잡으면 사용자가 옮긴 자리 유지
    let updater = Updater()
    var settingsWindow: SettingsWindow?
    var whatsNew: WhatsNewPanel?
    var statusItem: NSStatusItem?

    // 활발함: 쉬는 시간 배율 / 점프·탐험 비중 / 걷는 속도
    var idleMul: Double { [2.0, 1.0, 0.45][settings.activity] }
    var moveMul: Double { [0.5, 1.0, 2.2][settings.activity] }
    var speedMul: CGFloat { [0.8, 1.0, 1.25][settings.activity] }

    // 화면 (shortcut: 메인 모니터만. 멀티 모니터가 필요하면 screens 전체로 확장)
    var mainH: CGFloat { NSScreen.screens[0].frame.height }
    var screenCG: CGRect { CGRect(origin: .zero, size: NSScreen.screens[0].frame.size) }
    var topLimit: CGFloat { mainH - NSScreen.screens[0].visibleFrame.maxY }
    var floorY: CGFloat { mainH - NSScreen.screens[0].visibleFrame.minY }
    var floorSeg: Seg { Seg(x0: screenCG.minX, x1: screenCG.maxX, y: floorY, wid: 0, pid: 0) }

    // 물리 (pt, pt/s). 1000pt 높이 화면에서 바닥까지 약 0.7초에 떨어지는 세기.
    var g: CGFloat { 4200 * S * settings.gravity }
    var maxFall: CGFloat { 2400 * S * max(1, settings.gravity) }
    var x: CGFloat = 0, y: CGFloat = 0, vx: CGFloat = 0, vy: CGFloat = 0
    var ground: Seg?
    var hangSeg: Seg?
    var climb: Climb?
    var lastTime = CACurrentMediaTime(), dt: CGFloat = 1.0 / 60
    var rot: CGFloat = 0

    // 드래그
    var dragging = false, pressPoint = CGPoint.zero, grabOffset = CGPoint.zero
    var mouseHist: [(CGPoint, CFTimeInterval)] = []
    var shakeFlips = 0, lastShakeSign: CGFloat = 0

    // 세계
    var wins: [Win] = [], segs: [Seg] = []
    var textSeg: Seg?, textSegUntil = 0
    var food: (win: NSWindow, x: CGFloat, y: CGFloat, vy: CGFloat, seg: Seg?)?

    // 행동
    var act = Act.idle, actUntil = 0, navUntil = 0
    var dir: CGFloat = 1, speed: CGFloat = 60
    var walkTarget: CGFloat?
    var skipping = false, edgeWalk = false
    var goalX: CGFloat = 0, goalSeg: Seg?, afterNav: Act = .idle
    var t = 0
    var bubble: String?, bubbleUntil = 0
    var squashUntil = 0
    var eyeDX = 0, eyeDY = 0, lookOverride: (Int, Int)?
    var ignoreCursorUntil = 0
    var lastChatter = 0

    // 입력 반응
    var lastMouse = CGPoint.zero, lastMouseMoveTick = 0, lastInputTick = 0
    var hoverTicks = 0, startleCD = 0, chaseCD = 0, appCD = 0, newWinCD = 0, scrollCD = 0, clickCD = 0
    var wiggleFlips = 0, wiggleSign: CGFloat = 0, wiggleUntil = 0
    var scrollAcc: CGFloat = 0
    var clickTimes: [Int] = []
    var lastKeyTick = -10_000, keyCount = 0, backCount = 0
    var pendingClick: DispatchWorkItem?
    var mood = Mood.idle

    var allSegs: [Seg] {
        var s = segs + [floorSeg]
        if let ts = textSeg, t < textSegUntil { s.append(ts) }
        return s
    }

    func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: mainH - p.y) }
    func say(_ s: String, _ ticks: Int = 90) { bubble = s; bubbleUntil = t + ticks }
    func talk(_ key: String, _ ticks: Int = 90, _ arg: String? = nil) {
        // 말 빈도 설정: 끄기 / 조용히(40%) / 보통 / 수다쟁이
        if settings.talk == 0 || (settings.talk == 1 && !chance(0.4)) { return }
        if let p = pick, p.endAt == nil { return }   // 팻말 들고 묻는 중엔 다른 대사로 덮지 않음
        say(line(key, arg), ticks)
    }
    func chance(_ p: Double) -> Bool { Double.random(in: 0..<1) < p }
    func secs(_ a: Double, _ b: Double) -> Int { Int(Double.random(in: a...b) * 60) }
    func idleSecs(_ a: Double, _ b: Double) -> Int { secs(a * idleMul, b * idleMul) }
    func hopV(_ h: CGFloat) -> CGFloat { -sqrt(2 * g * h * S) }   // h pt 만큼 뛰어오르는 속도

    // MARK: 시작
    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: petDir, withIntermediateDirectories: true)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        view.frame = NSRect(x: 0, y: 0, width: W, height: H)
        view.pet = self
        view.registerForDraggedTypes([.fileURL])
        window.contentView = view
        x = CGFloat.random(in: screenCG.width * 0.2...screenCG.width * 0.8); y = topLimit + spriteH + 10
        let hour = Calendar.current.component(.hour, from: Date())
        talk(hour < 5 ? "night" : hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening", 150)
        refreshWorld()
        place()
        window.orderFrontRegardless()
        applySettings()
        if CommandLine.arguments.contains("--settings") { openSettings() }
        if CommandLine.arguments.contains("--guide") { openGuide() }
        Reader.clear()   // 지난번에 읽으려고 복사해 둔 파일
        // 업데이트하고 처음 켰으면 새 기능 소개
        if CommandLine.arguments.contains("--whats-new") || (!firstRun && WhatsNewPanel.due(since: settings.lastVersion)) { showWhatsNew() }
        // 처음 설치하고 켰으면 모든 기능 소개
        if CommandLine.arguments.contains("--welcome") || firstRun { showWelcome() }
        // 처음 실행이면 가이드 위치를 알려 주고 설정 파일을 만들어 둠
        if firstRun { say(line("firstRun"), 400) }
        if firstRun || settings.lastVersion != appVersion { settings.lastVersion = appVersion; settings.save() }

        // 업데이트 확인: 시작 15초 뒤, 그 후 6시간마다
        updater.pet = self
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.updater.check(manual: false) }
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.updater.check(manual: false) }

        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)  // 드래그 중에도 멈추지 않게

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.onAppActivated(app)
        }
        ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, settings.reactApps, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, self.chance(0.6) else { return }
            self.talk("appLaunch", 90, String((app.localizedName ?? "app").prefix(12)))
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, settings.reactApps, self.chance(0.5) else { return }
            self.talk("appQuit", 80)
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.wake(); self?.talk("back", 120)
        }
        // 마우스 이벤트는 권한 없이, 키보드는 접근성 권한이 있어야 들어옴
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.onGlobalClick() }
        NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] e in self?.onScroll(e) }
        // 손쉬운 사용 권한은 처음 한 번만 물어봄 (매번 뜨면 성가심). 이후엔 설정 창에서 상태를 보여줌.
        if settings.reactTyping, !AXIsProcessTrusted(), !settings.axPrompted {
            settings.axPrompted = true; settings.save()
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        startKeyMonitorWhenTrusted()
    }

    // 권한이 생기면 그때 키보드 감시를 시작 → 허용 후 펫을 다시 켤 필요 없음
    var keyMonitor: Any?
    func startKeyMonitorWhenTrusted() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted() else { return }
            timer.invalidate()
            self.keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.onKey(e) }
            self.settingsWindow?.refreshAX()
        }.fire()
    }

    func place() { window.setFrameOrigin(NSPoint(x: x - W / 2, y: mainH - y)) }

    // 설정 변경 반영 (크기·메뉴 언어·로그인 자동 실행)
    func applySettings() {
        window.setContentSize(NSSize(width: W, height: H))
        view.frame = NSRect(x: 0, y: 0, width: W, height: H)
        chat.title = ui("chatTitle")
        chat.input.placeholderString = ui("chatPlaceholder")
        chat.relabel()
        if !settings.claudeReactions { mood = .idle }
        setupStatusItem()
        setLaunchAtLogin(settings.launchAtLogin)
        place()
    }

    // 메뉴 막대 아이콘 (작은 픽셀 캐릭터)
    func setupStatusItem() {
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        let img = NSImage(size: NSSize(width: 18, height: 12), flipped: false) { _ in
            let u: CGFloat = 1.5
            NSColor.black.setFill()
            for (r, row) in bodyRows.enumerated() {
                for (c, ch) in row.enumerated() where ch == "#" && !((r == 1) && (c == 3 || c == 8)) {
                    NSRect(x: CGFloat(c) * u, y: CGFloat(6 - r) * u + 1.5, width: u, height: u).fill()
                }
            }
            for c in legCols { NSRect(x: CGFloat(c) * u, y: 0, width: u, height: 1.5).fill() }
            return true
        }
        img.isTemplate = true
        statusItem?.button?.image = img
        let m = NSMenu(); m.delegate = self
        statusItem?.menu = m
    }

    // 메뉴 막대 메뉴는 열 때마다 새로 채움 (자기/깨우기 문구, 언어 반영)
    func menuNeedsUpdate(_ menu: NSMenu) { menu.removeAllItems(); fill(menu) }

    func buildMenu() -> NSMenu { let m = NSMenu(); fill(m); return m }

    func fill(_ menu: NSMenu) {
        func add(_ title: String, _ sel: Selector) { let i = NSMenuItem(title: title, action: sel, keyEquivalent: ""); i.target = self; menu.addItem(i) }
        if let r = updater.available {
            add("⬆︎ " + ui("updateTo").replacingOccurrences(of: "%@", with: "v" + r.version), #selector(installUpdate))
            menu.addItem(.separator())
        }
        add(ui("chat"), #selector(menuChat))
        // 클립보드 정리: 요약 / 번역 / 다듬기 / 맞춤법
        let clip = NSMenuItem(title: "📋 " + ui("clip"), action: nil, keyEquivalent: ""), sub = NSMenu()
        for (i, k) in ChatPanel.clipKinds.enumerated() {
            let it = NSMenuItem(title: ui("clip" + k), action: #selector(menuClip(_:)), keyEquivalent: ""); it.target = self; it.tag = i
            sub.addItem(it)
        }
        clip.submenu = sub; menu.addItem(clip)
        add(ui("feed"), #selector(feed))
        add(ui("dance"), #selector(menuDance))
        add(ui("explore"), #selector(menuExplore))
        add(act == .sleep ? ui("wake") : ui("sleep"), #selector(menuSleep))
        menu.addItem(.separator())
        add("🤖 " + ui("aiMenu"), #selector(showSetup))
        add("📖 " + ui("guide"), #selector(openGuide))
        add("👋 " + ui("welcome"), #selector(showWelcome))
        if WhatsNewPanel.slides() != nil { add("✨ " + ui("whatsNew"), #selector(showWhatsNew)) }
        add(ui("settings"), #selector(openSettingsMenu))
        add(ui("checkUpdates"), #selector(checkUpdates))
        let ver = NSMenuItem(title: ui("version").replacingOccurrences(of: "%@", with: appVersion), action: nil, keyEquivalent: "")
        ver.isEnabled = false
        menu.addItem(ver)
        add(ui("quit"), #selector(menuQuit))
    }

    @objc func installUpdate() { updater.install() }
    @objc func checkUpdates() { updater.check(manual: true) }

    @objc func openGuide() { openSettings(guide: true) }
    @objc func openSettingsMenu() { openSettings(guide: false) }
    func openSettings() { openSettings(guide: false) }

    func openSettings(guide: Bool) {
        if settingsWindow == nil { settingsWindow = SettingsWindow(pet: self) }
        settingsWindow?.showGuide = guide
        settingsWindow?.rebuild()
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // 로그인 시 자동 실행: ~/Library/LaunchAgents 에 plist 를 두거나 지움
    func setLaunchAtLogin(_ on: Bool) {
        let url = home.appendingPathComponent("Library/LaunchAgents/local.claudepet.plist")
        if on, let exe = Bundle.main.executablePath {
            let plist: [String: Any] = ["Label": "local.claudepet", "ProgramArguments": [exe], "RunAtLoad": true]
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            (plist as NSDictionary).write(to: url, atomically: true)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: 매 프레임
    func tick() {
        let now = CACurrentMediaTime()
        dt = CGFloat(min(max(now - lastTime, 1.0 / 240), 1.0 / 20))
        lastTime = now
        t += 1
        let m = cg(NSEvent.mouseLocation)
        let mv = hypot(m.x - lastMouse.x, m.y - lastMouse.y)
        if mv > 0.5 {
            if t - lastMouseMoveTick > 60 * 20, hypot(m.x - x, m.y - y) < 300, act == .idle || act == .sit, ground != nil {
                act = .wave; actUntil = t + 70; talk("wave", 70)
            }
            lastMouseMoveTick = t; lastInputTick = t
            if act == .sleep { wake() }
        }
        if let p = pick {
            let v = CGPoint(x: m.x - (x - W / 2), y: y - m.y)   // 펫 창 안 좌표
            pickHover = p.endAt == nil ? (signRects.firstIndex { $0.insetBy(dx: -3, dy: -3).contains(v) } ?? -1) : -1
            if let e = p.endAt, t - e > 24 { pick = nil; pickHover = -1 }
            else if p.endAt == nil, t - p.since > 60 * 20 { cancelPick() }
        }
        let held = NSEvent.pressedMouseButtons & 1 != 0
        let dpb = NSPasteboard(name: .drag)
        if dpb.changeCount != dragCount { dragCount = dpb.changeCount; fileDrag = held && (dpb.types?.contains(.fileURL) ?? false) }
        if !held { fileDrag = false }
        let dropDist = hypot(m.x - x, m.y - (y - spriteH / 2))
        // 파일을 들고 가까이 오면 멈춰서 두 팔 벌리고 기다림
        if fileDrag, !dragging, pick == nil, ground != nil, dropDist < 220 * S,
           [.idle, .sit, .walk, .nav, .look, .stretch, .peek, .wave, .dance, .awaitDrop, .work].contains(act) {
            if act != .awaitDrop { act = .awaitDrop; say(line("dropHere"), 120) }
            actUntil = t + 30; walkTarget = nil; lookOverride = nil
        }
        if t % 4 == 0 { refreshWorld() } else { followAttachedWindow() }
        if t % 30 == 0 { updateMood() }
        updateFood()

        if dragging {
            mouseHist.append((m, now)); if mouseHist.count > 6 { mouseHist.removeFirst() }
            let nx = m.x - grabOffset.x
            let sgn: CGFloat = nx - x > 2 ? 1 : (nx - x < -2 ? -1 : 0)
            if sgn != 0, sgn != lastShakeSign { shakeFlips += 1; lastShakeSign = sgn }
            if t % 60 == 0 { shakeFlips = max(0, shakeFlips - 3) }
            x = nx; y = m.y - grabOffset.y
        } else if act == .hang {
            hangTick()
        } else if act == .climb {
            climbTick()
        } else if ground == nil {
            fall()
        } else {
            behave()
        }
        react(m, mv)
        lastMouse = m

        let spriteRect = CGRect(x: x - spriteHalfW - 4, y: y - spriteH - 4, width: spriteHalfW * 2 + 8, height: spriteH + 8)
        window.ignoresMouseEvents = !(dragging || spriteRect.contains(m) || pickHover >= 0 || (fileDrag && dropDist < 70 * S))
        place()
        view.needsDisplay = true
    }

    // MARK: 세계 갱신
    // 올라탄(매달린·타고 있는) 창만 매 프레임 위치를 읽어 같이 움직임. 전체 목록은 4프레임마다라 그것만으론 끊겨 보임.
    func followAttachedWindow() {
        let wid = act == .climb ? climb?.wid : (act == .hang ? hangSeg?.wid : ground?.wid)
        guard let wid, wid > 0, let i = wins.firstIndex(where: { $0.wid == wid }),
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(wid)) as? [[String: Any]])?.first,
              let bd = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bd) else { return }
        let dx = r.minX - wins[i].r.minX, dy = r.minY - wins[i].r.minY
        guard dx != 0 || dy != 0 else { return }
        wins[i].r = r  // 다음 refreshWorld 가 같은 이동을 또 더하지 않게
        func shift(_ s: inout Seg) { if s.wid == wid { s.x0 += dx; s.x1 += dx; s.y += dy } }
        for k in segs.indices { shift(&segs[k]) }
        if ground != nil { shift(&ground!) }
        if hangSeg != nil { shift(&hangSeg!) }
        if climb != nil { shift(&climb!.target); climb!.wallX += dx }
        x += dx; y += dy
    }

    func refreshWorld() {
        let newWins = listWindows()
        let newSegs = segments(newWins, screen: screenCG, topLimit: topLimit)
        let oldIDs = Set(wins.map(\.wid))

        // 붙어 있는 창이 움직인 만큼 같이 이동
        func ride(_ wid: Int) -> Bool {
            guard let o = wins.first(where: { $0.wid == wid }), let nw = newWins.first(where: { $0.wid == wid }) else { return false }
            let dx = nw.r.minX - o.r.minX, dy = nw.r.minY - o.r.minY
            x += dx
            if act == .climb { y += dy; climb?.wallX += dx }
            return true
        }
        if act == .hang, let hs = hangSeg {
            _ = ride(hs.wid)
            if let s = newSegs.first(where: { $0.wid == hs.wid && x >= $0.x0 - 30 && x <= $0.x1 + 30 }) {
                y += s.y - hs.y; hangSeg = s
            } else { act = .idle; hangSeg = nil; startFall(); talk("fallOff", 60) }
        } else if act == .climb, let c = climb {
            if !ride(c.wid) { act = .idle; climb = nil; startFall(); talk("fallOff", 60) }
            else if c.target.wid > 0, let fresh = newSegs.first(where: { $0.wid == c.target.wid }) { climb?.target = fresh }
        } else if let gr = ground {
            if gr.wid > 0 {
                _ = ride(gr.wid)
                if let s = newSegs.first(where: { $0.wid == gr.wid && x >= $0.x0 - 3 && x <= $0.x1 + 3 }) {
                    ground = s; y = s.y
                } else {
                    startFall(); talk("fallOff", 60)
                }
            } else if gr.wid == 0 {
                ground = floorSeg; y = floorY
            } else if t >= textSegUntil {
                startFall()
            }
        }
        if !oldIDs.isEmpty, t > newWinCD, ground != nil, settings.reactApps {
            if let nw = newWins.first(where: { !oldIDs.contains($0.wid) }) {
                newWinCD = t + 60 * 4
                let vis = NSScreen.screens[0].visibleFrame
                if nw.r.width >= vis.width - 20, nw.r.height >= vis.height - 20 {
                    talk("bigWindow", 90)
                } else if chance(0.45) {
                    dir = nw.r.midX > x ? 1 : -1
                    lookOverride = (Int(dir), -1); actUntil = max(actUntil, t + 40)
                    talk("newWindow", 80)
                }
            }
        }
        wins = newWins; segs = newSegs
        // 맨 앞 창이 화면 전체를 덮으면(전체 화면 앱·게임·발표) 설정에 따라 펫을 숨김
        let fullScreen = newWins.first.map { $0.r.contains(screenCG) } ?? false
        let hide = fullScreen && !settings.showInFullScreen
        if hide, window.isVisible { window.orderOut(nil) }
        if !hide, !window.isVisible { window.orderFrontRegardless() }
    }

    // MARK: 공중
    func startFall() { ground = nil; if act == .hang || act == .climb { act = .idle }; climb = nil; rot = 0; vy = max(vy, -60 * S) }

    func fall() {
        let prevY = y
        vy = min(vy + g * dt, maxFall)
        x += vx * dt; y += vy * dt
        if act == .flip { rot += 720 * dt * (vx >= 0 ? -1 : 1) }
        let sc = screenCG
        if x < sc.minX + spriteHalfW { x = sc.minX + spriteHalfW; if abs(vx) > 600 * S { talk("bonk", 40) }; vx = abs(vx) * 0.45 }
        if x > sc.maxX - spriteHalfW { x = sc.maxX - spriteHalfW; if abs(vx) > 600 * S { talk("bonk", 40) }; vx = -abs(vx) * 0.45 }
        if y < topLimit + spriteH { y = topLimit + spriteH; if vy < 0 { vy = 0; talk("head", 50) } }
        guard vy > 0 else { return }
        let landing = allSegs
            .filter { $0.y >= prevY - 0.01 && $0.y <= y && x >= $0.x0 && x <= $0.x1 }
            .min(by: { $0.y < $1.y })
        if let s = landing { land(on: s) } else if y >= floorY { land(on: floorSeg) }
    }

    func land(on s: Seg) {
        let impact = vy
        if let f = jumpFrom {
            stuck = f.wid == s.wid && abs(f.y - s.y) < 1 && abs(x - f.x) < 14 * S ? stuck + 1 : 0
            jumpFrom = nil
        }
        ground = s; y = s.y; rot = 0
        vx = 0; vy = 0
        if stuck >= 2 {
            // 가려진 곳으로 뛰려다 같은 창에 도로 내려앉기를 반복 → 고개 갸웃하고 다른 길로
            stuck = 0; goalSeg = nil; act = .confused; actUntil = t + 75; talk("stuck", 80); return
        }
        if impact > 1700 * S || act == .dizzy {
            squashUntil = t + 14; act = .dizzy; actUntil = t + 120; talk("dizzy", 120); return
        }
        if impact > 1100 * S { squashUntil = t + 12; talk("landHard", 60) }
        else if impact > 450 * S { squashUntil = t + 7 }
        if act == .flip { talk("flipLand", 60); act = .idle; actUntil = t + 60; return }
        if act != .nav && act != .dance && act != .eat && act != .present { act = .idle; actUntil = t + idleSecs(0.2, 0.9) }
    }

    func hop(_ hvx: CGFloat, _ h: CGFloat) {
        guard ground != nil else { return }
        ground = nil; vx = hvx; vy = hopV(h)
    }

    // 목표 지점에 정확히 떨어지는 포물선 점프. lift: 목표보다 더 뛰어오르는 높이(pt)
    func jump(toX tx: CGFloat, y ty: CGFloat, lift: CGFloat = 50) {
        if let gr = ground { jumpFrom = (gr.wid, gr.y, x) }
        let apex = max(y - ty, 0) + lift * S
        let vy0 = -sqrt(2 * g * apex)
        let time = (-vy0 + sqrt(vy0 * vy0 - 2 * g * (y - ty))) / g
        ground = nil
        vy = vy0
        vx = max(-1500 * S, min(1500 * S, (tx - x) / time))
        dir = vx >= 0 ? 1 : -1
        squashUntil = t + 4
    }

    // 아래쪽 목표로 뛰었는데 지금 발판 높이를 다시 지날 때 아직 지금 발판 위라면 도로 내려앉음
    // (목표가 지금 창에 가려진 바로 아래일 때) → 그럴 땐 끝까지 걸어가서 내려가야 함
    func fallsBack(toX tx: CGFloat, y ty: CGFloat, on gr: Seg, lift: CGFloat = 50) -> Bool {
        guard ty > gr.y + 1 else { return false }
        let up = sqrt(2 * g * lift * S)
        let time = (up + sqrt(up * up + 2 * g * (ty - y))) / g
        let xc = x + max(-1500 * S, min(1500 * S, (tx - x) / time)) * (2 * up / g)
        return xc >= gr.x0 - 1 && xc <= gr.x1 + 1
    }

    // 끝 바로 앞에 붙은 살짝 높거나 낮은 발판 (애매하게 겹친 창의 턱)
    func ledgeAhead(_ gr: Seg, dir: CGFloat) -> Seg? {
        let px = (dir > 0 ? gr.x1 : gr.x0) + dir * spriteHalfW
        return allSegs.filter { s in
            let dy = abs(s.y - gr.y)
            return dy > 1 && dy < 45 * S && px >= s.x0 - 2 && px <= s.x1 + 2
        }.min(by: { $0.y < $1.y })
    }

    // 턱 오르내리기: 낮은 톡 점프
    func stepOnto(_ s: Seg, dir: CGFloat, from gr: Seg) {
        let edge = dir > 0 ? gr.x1 : gr.x0
        x = edge - dir * 2
        let tx = min(max(edge + dir * spriteHalfW * 1.5, s.x0 + spriteHalfW * 0.6), s.x1 - spriteHalfW * 0.6)
        if chance(0.5) { talk(s.y < gr.y ? "stepUp" : "stepDown", 40) }
        jump(toX: tx, y: s.y, lift: s.y < gr.y ? 12 : 8)
        act = .idle; actUntil = t + 20
    }

    // MARK: 매달리기
    func startHang(_ gr: Seg, side: CGFloat) {
        act = .hang; hangSeg = gr; ground = nil
        x = side > 0 ? gr.x1 + spriteHalfW * 0.3 : gr.x0 - spriteHalfW * 0.3
        y = gr.y + 6 * U
        actUntil = t + secs(1, 3)
        talk("hang", 70)
    }

    func hangTick() {
        guard let hs = hangSeg else { act = .idle; startFall(); return }
        x += sin(Double(t) / 8) * 0.3
        guard t > actUntil else { return }
        if chance(0.55) {
            x = x > hs.x1 ? hs.x1 - spriteHalfW : hs.x0 + spriteHalfW
            ground = hs; y = hs.y; act = .idle; actUntil = t + 40; hangSeg = nil
            squashUntil = t + 6; talk("climbUp", 40)
        } else {
            act = .idle; hangSeg = nil; vx = 0; vy = 0
            talk("drop", 50)
        }
    }

    // MARK: 벽 타기 (창 옆면)
    // side: 벽이 펫의 어느 쪽에 있는지(+1 오른쪽). 발이 벽을 향하게 90도 돌아서 오르내림.
    func startClimb(wid: Int, wallX: CGFloat, side: CGFloat, up: Bool, target: Seg) {
        act = .climb; ground = nil; vx = 0; vy = 0
        climb = Climb(wid: wid, wallX: wallX, side: side, up: up, target: target)
        x = wallX - side * 4 * U
        if !up { y += 4 * U }
        if chance(0.5) { talk(up ? "climb" : "climbDown", 70) }
    }

    func climbTick() {
        guard let c = climb else { act = .idle; startFall(); return }
        x = c.wallX - c.side * 4 * U
        let v = (c.up ? 110 : (c.slide ? 430 : 140)) * S * dt
        if c.up {
            y -= v
            if y <= c.target.y {
                // 꼭대기에 올라서기
                x = min(max(c.wallX + c.side * spriteHalfW, c.target.x0 + spriteHalfW * 0.6), c.target.x1 - spriteHalfW * 0.6)
                y = c.target.y; ground = c.target; climb = nil
                act = .idle; actUntil = t + secs(0.3, 1); squashUntil = t + 6
                if chance(0.4) { talk("climbUp", 50) }
            }
        } else {
            y += v
            if y >= c.target.y {
                x = c.wallX - c.side * spriteHalfW * 1.1
                y = c.target.y; ground = c.target; climb = nil
                act = .idle; actUntil = t + secs(0.3, 1)
            }
        }
        // 가끔 손을 놓침
        if !c.slide, chance(0.0008) { startFall(); talk("drop", 50) }
    }

    // 걸어가다 막힌 곳이 앞쪽 창의 옆면이면 그 창의 윗변 발판
    func wallBlocking(_ gr: Seg, dir: CGFloat) -> (Win, Seg)? {
        let edge = dir > 0 ? gr.x1 : gr.x0
        guard let f = wins.first(where: { w in
            abs((dir > 0 ? w.r.minX : w.r.maxX) - edge) < 4 && w.r.minY < gr.y - 2 && w.r.maxY > gr.y - spriteH
        }) else { return nil }
        let reachX = edge + dir * spriteHalfW
        guard let top = segs.first(where: { $0.wid == f.wid && reachX + spriteHalfW >= $0.x0 && reachX - spriteHalfW <= $0.x1 }),
              gr.y - top.y < 1200 * S else { return nil }
        return (f, top)
    }

    // 창 끝에서 옆면을 타고 내려갈 곳 (그 아래 가장 높은 발판)
    func belowEdge(_ gr: Seg, dir: CGFloat) -> Seg? {
        let px = (dir > 0 ? gr.x1 : gr.x0) + dir * spriteHalfW * 1.1
        return allSegs.filter { $0.y > gr.y + spriteH && px >= $0.x0 && px <= $0.x1 }.min(by: { $0.y < $1.y })
    }

    // MARK: 땅 위 행동
    func behave() {
        guard let gr = ground else { return }
        switch act {
        case .idle, .sit:
            if mood == .waiting, t % 45 == 0 { hop(0, 18) }
            if t > actUntil { decide(gr) }
        case .sleep:
            break
        case .walk:
            walkTick(gr)
        case .dance:
            if t % 20 == 0 { hop(CGFloat.random(in: -40...40) * S, 14); dir = -dir }
            if t > actUntil { act = .idle; actUntil = t + 60 }
        case .nav:
            navigate(gr)
        case .look:
            lookOverride = (Int(sin(Double(t) / 25) * 1.6), t % 200 < 100 ? 0 : -1)
            if t > actUntil { lookOverride = nil; act = .idle; actUntil = t + 30 }
        case .peek:
            if t > actUntil {
                lookOverride = nil
                if chance(0.35), gr.wid > 0, let below = belowEdge(gr, dir: dir) {
                    startClimb(wid: gr.wid, wallX: dir > 0 ? gr.x1 : gr.x0, side: -dir, up: false, target: below)
                } else { dir = -dir; startWalk(gr, run: false) }
            }
        case .stretch, .wave, .dizzy, .eat:
            if t > actUntil {
                if act == .dizzy { talk("recover", 70) }
                act = .idle; actUntil = t + secs(0.3, 1)
            }
        case .present:
            lookOverride = (0, -1)   // 들고 있는 팻말을 올려다봄
            if pick == nil || pick?.endAt != nil { lookOverride = nil; act = .idle; actUntil = t + 30 }
        case .teeter:
            // 턱 끝에서 휘청휘청 → 톡 내려감
            rot = CGFloat(sin(Double(t) / 3)) * 10 * dir
            if t > actUntil {
                rot = 0
                if let s = teeterLedge { stepOnto(s, dir: dir, from: gr) } else { act = .idle }
                teeterLedge = nil
            }
        case .awaitDrop:
            // 커서 쪽을 보고 통통 (팔은 그리기에서 벌림). 파일이 멀어지면 아쉬워함
            let mx = cg(NSEvent.mouseLocation).x
            dir = mx > x ? 1 : -1
            if t % 36 == 0 { hop(0, 10) }
            if t > actUntil { act = .idle; actUntil = t + 40; if chance(0.5) { talk("dropGone", 60) } }
        case .work:
            switch tool {
            case .write: lookOverride = (-1, 0)                                   // 공책 쪽을 봄
            case .read: lookOverride = ((t - workStart) % 80 < 40 ? -1 : 1, 0)    // 글줄 따라 눈이 왔다갔다
            case .laptop: lookOverride = (0, 0)
            }
            if t > actUntil { lookOverride = nil; act = .idle; actUntil = t + secs(0.5, 1.5) }
        case .confused:
            lookOverride = (Int(sin(Double(t) / 10) * 1.6), -1)
            if t > actUntil { lookOverride = nil; startWalk(gr, run: false, toEdge: true) }
        case .hang, .flip, .climb:
            break
        }
    }

    // 다음에 할 일을 무작위로 고름
    func decide(_ gr: Seg) {
        lookOverride = nil
        // Claude 가 일하는 중엔 바쁘게 뛰어다님 (달리기 + 창 사이 점프)
        let work = toolFor(NSWorkspace.shared.frontmostApplication)
        if mood == .working {
            if let w = work, chance(0.3) { startWork(w); return }   // 같이 일하기
            if chance(0.45), jumpSomewhere(gr) { return }
            startWalk(gr, run: chance(0.6), toEdge: chance(0.5)); return
        }
        let night = Calendar.current.component(.hour, from: Date()) < 6
        let mm = moveMul
        let chatterGap = settings.talk == 3 ? 60 * 12 : 60 * 40
        let options: [(Double, () -> Void)] = [
            (work != nil ? 4 : 0, { self.startWork(work!) }),   // 내가 하는 작업을 따라 함
            (night ? 4 : 1.6, { self.act = .idle; self.actUntil = self.t + self.idleSecs(0.5, 2.5) }),
            (3, { self.startWalk(gr, run: false) }),
            (1.5 * mm, { self.startWalk(gr, run: true) }),
            (2.5 * mm, { self.startWalk(gr, run: self.chance(0.4), toEdge: true) }),   // 끝까지 가서 건너뛰기/매달리기/내려가기
            (3.5 * mm, { if !self.jumpSomewhere(gr) { self.startWalk(gr, run: false, toEdge: true) } }),
            (3 * mm, { self.explore(gr) }),
            (1, { self.act = .look; self.actUntil = self.t + self.secs(1.5, 3) }),
            (night ? 3 : 0.8, { self.act = .sit; self.actUntil = self.t + self.idleSecs(3, 9) }),
            (0.6, { self.act = .stretch; self.actUntil = self.t + 70; self.talk("stretch", 60) }),
            (0.8, { self.walkToEdgeAndPeek(gr) }),
            (0.4, { self.act = .flip; self.rot = 0; self.hop(self.dir * 30 * self.S, 70); self.talk("flip", 50) }),
            (0.3, { self.act = .dance; self.actUntil = self.t + self.secs(2, 4); self.talk("dance", 90) }),
            (night ? 1.5 : 0.3, { self.act = .sit; self.actUntil = self.t + 120; self.talk("yawn", 70) }),
            (t - lastChatter > chatterGap ? (settings.talk == 3 ? 2 : 0.8) : 0, { self.lastChatter = self.t; self.talk("chatter", 100); self.act = .idle; self.actUntil = self.t + 90 }),
        ]
        let total = options.reduce(0) { $0 + $1.0 }
        var r = Double.random(in: 0..<total)
        for (w, f) in options { if r < w { f(); return }; r -= w }
    }

    func startWork(_ tl: Tool) {
        act = .work; tool = tl; workStart = t; actUntil = t + secs(8, 16); walkTarget = nil
        talk(tl == .write ? "workWrite" : tl == .laptop ? "workLaptop" : "workRead", 80)
    }

    // 다른 창으로 원정 (점프·벽타기·떨어지기로 길 찾기)
    func explore(_ gr: Seg) {
        var others = allSegs.filter { $0.wid != gr.wid || abs($0.y - gr.y) > 1 }
        // 바닥보다는 다른 창 위로 가는 걸 선호
        let windowsOnly = others.filter { $0.wid > 0 }
        if !windowsOnly.isEmpty, chance(0.85) { others = windowsOnly }
        guard let s = others.randomElement() else { startWalk(gr, run: false, toEdge: true); return }
        let lo = s.x0 + spriteHalfW, hi = max(lo + 1, s.x1 - spriteHalfW)
        go(to: CGFloat.random(in: lo...hi), seg: s)
        speed = CGFloat.random(in: 90...160) * S
        if chance(0.5) { talk("explore", 70) }
    }

    // 발판 위 아무 지점을 골라 걸어감 (끝까지 가지 않음)
    func startWalk(_ gr: Seg, run: Bool, toEdge: Bool = false) {
        act = .walk
        speed = (run ? CGFloat.random(in: 170...250) : CGFloat.random(in: 45...110)) * S * speedMul
        skipping = !run && chance(0.15)
        edgeWalk = toEdge
        actUntil = t + secs(4, 12)
        if run, chance(0.4) { talk("run", 50) }
        if toEdge {
            // 끝 너머를 목표로 → 끝에 닿으면 step() 이 건너뛰기/벽타기/매달리기/내려가기를 고름
            let side: CGFloat = chance(0.5) ? 1 : -1
            walkTarget = side > 0 ? gr.x1 + 200 : gr.x0 - 200
            return
        }
        let lo = gr.x0 + spriteHalfW, hi = gr.x1 - spriteHalfW
        guard hi > lo else { startWalk(gr, run: run, toEdge: true); return }
        let dist = CGFloat.random(in: 40...(run ? 600 : 300)) * S * (chance(0.5) ? 1 : -1)
        walkTarget = min(hi, max(lo, x + dist))
    }

    func walkTick(_ gr: Seg) {
        guard let target = walkTarget, t < actUntil else { act = .idle; actUntil = t + idleSecs(0.3, 1.5); return }
        dir = target > x ? 1 : -1
        if chance(0.003) { act = .look; actUntil = t + secs(0.8, 1.6); return }
        if chance(0.002) { walkTarget = x - dir * CGFloat.random(in: 40...160) * S; return }
        if skipping, t % 18 == 0 { hop(dir * speed, 8); return }
        if abs(target - x) < speed * dt + 1 {
            x = target; walkTarget = nil
            act = .idle; actUntil = t + idleSecs(0.3, 2)
            return
        }
        step(gr, allowDrop: edgeWalk || (gr.wid != 0 && chance(0.0015)), edgeWalk: edgeWalk)
    }

    func walkToEdgeAndPeek(_ gr: Seg) {
        guard gr.wid != 0 else { startWalk(gr, run: false); return }
        let side: CGFloat = chance(0.5) ? 1 : -1
        goalX = side > 0 ? gr.x1 - spriteHalfW * 0.6 : gr.x0 + spriteHalfW * 0.6
        goalSeg = gr; afterNav = .peek
        act = .nav; navUntil = t + 60 * 10; speed = 70 * S
        dir = side
    }

    // 근처 다른 발판으로 폴짝
    func jumpSomewhere(_ gr: Seg) -> Bool {
        let cands = allSegs.filter { s in
            guard s.wid != gr.wid || s.y != gr.y else { return false }
            let dy = gr.y - s.y
            // 바닥에서는 높은 창까지 큰 점프 허용
            guard dy > -600 * S, dy < (gr.wid == 0 ? 820 : 450) * S else { return false }
            let tx = min(max(x, s.x0 + 20), s.x1 - 20)
            return abs(tx - x) < 520 * S && abs(tx - x) + abs(dy) > 30 && !fallsBack(toX: tx, y: s.y, on: gr)
        }
        // 다른 창 위를 우선
        let pool = cands.filter { $0.wid > 0 }.isEmpty || chance(0.2) ? cands : cands.filter { $0.wid > 0 }
        guard let s = pool.randomElement() else { return false }
        var tx = min(max(x + CGFloat.random(in: -120...120) * S, s.x0 + 20), s.x1 - 20)
        if fallsBack(toX: tx, y: s.y, on: gr) { tx = min(max(x, s.x0 + 20), s.x1 - 20) }
        talk(abs(tx - x) > 200 * S ? "leap" : "jump", 40)
        jump(toX: tx, y: s.y)
        act = .idle; actUntil = t + 60
        return true
    }

    // 발판 끝에서 건너뛸 수 있는 다른 창 (진행 방향으로 틈이 520pt 이내)
    func leapTarget(_ gr: Seg, dir: CGFloat) -> (Seg, CGFloat)? {
        let edge = dir > 0 ? gr.x1 : gr.x0
        let cands = allSegs.filter { s in
            guard s.wid != gr.wid || abs(s.y - gr.y) > 1, s.wid != 0, s.x1 - s.x0 > spriteHalfW * 2 else { return false }
            let near = dir > 0 ? s.x0 : s.x1
            let gap = (near - edge) * dir
            let dy = gr.y - s.y
            return gap > -spriteHalfW && gap < 520 * S && dy > -650 * S && dy < 360 * S
        }.map { s -> (Seg, CGFloat) in
            let near = dir > 0 ? s.x0 : s.x1
            let into = CGFloat.random(in: spriteHalfW...max(spriteHalfW + 1, min(220 * S, s.x1 - s.x0 - spriteHalfW)))
            return (s, near + dir * into)
        }.filter { !fallsBack(toX: $0.1, y: $0.0.y, on: gr) }
        return cands.randomElement()
    }

    // 한 걸음. 발판 끝에서: 앞쪽 창 옆면이면 타고 오르고, 아니면 돌아서기/떨어지기/매달리기/타고 내려가기
    func step(_ gr: Seg, allowDrop: Bool, mustClimb: Bool = false, edgeWalk: Bool = false) {
        let nx = x + dir * speed * dt
        guard nx < gr.x0 + 10 || nx > gr.x1 - 10 else { x = nx; return }
        // 바로 앞이 살짝 높거나 낮은 턱이면 (겹친 창) 벽타기·큰 점프 대신 톡 오르내리기, 가끔 휘청
        if let s = ledgeAhead(gr, dir: dir), mustClimb || allowDrop || s.y < gr.y || chance(0.6) {
            if s.y > gr.y, chance(0.35) {
                x = dir > 0 ? gr.x1 - 2 : gr.x0 + 2
                act = .teeter; actUntil = t + 50; teeterLedge = s; talk("teeter", 50)
            } else { stepOnto(s, dir: dir, from: gr) }
            return
        }
        if let (f, top) = wallBlocking(gr, dir: dir), mustClimb || chance(0.6) {
            x = dir > 0 ? gr.x1 - 2 : gr.x0 + 2
            startClimb(wid: f.wid, wallX: dir > 0 ? f.r.minX : f.r.maxX, side: dir, up: true, target: top)
            return
        }
        // 건너편에 다른 창이 있으면 도약 (돌아다닐 때)
        if !mustClimb, let (s, tx) = leapTarget(gr, dir: dir), chance(edgeWalk ? 0.8 : 0.5 * moveMul) {
            x = dir > 0 ? gr.x1 - 6 : gr.x0 + 6
            talk("leap", 50)
            jump(toX: tx, y: s.y)
            act = .idle; actUntil = t + 30
            return
        }
        if allowDrop && gr.wid != 0 {
            let r = Double.random(in: 0..<1)
            if gr.wid > 0, r < 0.22 { startHang(gr, side: dir); return }
            if gr.wid > 0, r < 0.62, let below = belowEdge(gr, dir: dir) {
                // 옆면 타고 내려가기, 또는 엉덩이로 슝 미끄럼
                startClimb(wid: gr.wid, wallX: dir > 0 ? gr.x1 : gr.x0, side: -dir, up: false, target: below)
                if r >= 0.42 { climb?.slide = true; talk("slide", 50) }
                return
            }
            x = dir > 0 ? gr.x1 + 4 : gr.x0 - 4
            ground = nil; vx = dir * max(speed, 80 * S); vy = -60 * S
        } else {
            dir = -dir; walkTarget = nil
        }
    }

    func go(to tx: CGFloat, seg: Seg, then after: Act = .idle) {
        goalX = tx; goalSeg = seg; afterNav = after
        act = .nav; navUntil = t + 60 * 20; speed = 130 * S
    }

    func navigate(_ gr: Seg) {
        guard t < navUntil, var gs = goalSeg else { act = .idle; actUntil = t + 60; return }
        if gs.wid > 0 {
            guard let fresh = segs.filter({ $0.wid == gs.wid }).min(by: { abs(($0.x0 + $0.x1) / 2 - goalX) < abs(($1.x0 + $1.x1) / 2 - goalX) }) else {
                act = .idle; return
            }
            gs = fresh; goalSeg = fresh
        } else if gs.wid == -1, let ts = textSeg { gs = ts }
        if let f = food, afterNav == .eat { goalX = f.x; if let fs = f.seg { gs = fs } }
        let tx = min(max(goalX, gs.x0 + 15), gs.x1 - 15)

        if gs.wid == gr.wid && abs(gs.y - gr.y) < 1 {
            if abs(tx - x) < max(4, speed * dt + 1) {
                act = afterNav; actUntil = t + secs(2, 5)
                if afterNav == .peek {
                    lookOverride = (Int(dir), 1); actUntil = t + secs(1, 2)
                    if floorY - gr.y > 250 * S { talk("peek", 70) }
                }
                if afterNav == .eat { eatFood() }
                return
            }
            dir = tx > x ? 1 : -1
            step(gr, allowDrop: false, mustClimb: true)
        } else if gs.y < gr.y - 8 {
            // 위쪽: 점프 가능하면 점프, 아니면 그 창 옆면까지 가서 타고 오르기
            let jx = min(max(x, gs.x0 + 20), gs.x1 - 20)
            if abs(jx - x) < 450 * S && gr.y - gs.y < 820 * S {
                jump(toX: min(max(tx, jx - 220 * S), jx + 220 * S), y: gs.y)
            } else if let f = wins.first(where: { $0.wid == gs.wid }), f.r.maxY >= gr.y - 4 {
                let leftSide = abs(x - f.r.minX) < abs(x - f.r.maxX)
                let wallX = leftSide ? f.r.minX : f.r.maxX
                let side: CGFloat = leftSide ? 1 : -1
                let standX = wallX - side * spriteHalfW
                if abs(standX - x) < max(4, speed * dt + 2) || (x > f.r.minX && x < f.r.maxX) {
                    startClimb(wid: f.wid, wallX: wallX, side: side, up: true, target: gs)
                } else {
                    dir = standX > x ? 1 : -1
                    step(gr, allowDrop: true, mustClimb: true)
                }
            } else {
                dir = jx > x ? 1 : -1
                step(gr, allowDrop: true, mustClimb: true)
            }
        } else {
            // 같은 높이거나 아래쪽 다른 창: 닿으면 바로 뛰어감
            let jx = min(max(x, gs.x0 + spriteHalfW), gs.x1 - spriteHalfW)
            let jt = min(max(tx, jx - 200 * S), jx + 200 * S)
            if abs(jx - x) < 520 * S, gs.y - gr.y < 700 * S, !fallsBack(toX: jt, y: gs.y, on: gr) {
                jump(toX: jt, y: gs.y)
                if chance(0.5) { talk("leap", 40) }
                return
            }
            // 목표가 지금 창 밑에 가려져 있으면 목표 쪽 가까운 끝으로 걸어가서 내려감
            if tx > gr.x0, tx < gr.x1 { dir = tx - gr.x0 < gr.x1 - tx ? -1 : 1 } else { dir = tx > x ? 1 : -1 }
            step(gr, allowDrop: true, mustClimb: true)
        }
    }

    func wake() {
        guard act == .sleep else { return }
        act = .idle; actUntil = t + 60; talk("wake", 50); hop(0, 12)
    }

    // MARK: 커서
    func react(_ m: CGPoint, _ mv: CGFloat) {
        let center = CGPoint(x: x, y: y - spriteH / 2)
        let d = hypot(m.x - center.x, m.y - center.y)

        // 눈: 가까이 있을 때만, 그것도 가끔은 무시
        if t % 300 == 0, chance(0.35) { ignoreCursorUntil = t + secs(2, 5) }
        if let lo = lookOverride {
            eyeDX = lo.0; eyeDY = lo.1
        } else if act == .dizzy {
            eyeDX = Int(sin(Double(t) / 4) * 1.5); eyeDY = Int(cos(Double(t) / 4) * 1.5)
        } else if act == .climb {
            eyeDX = 0; eyeDY = -1
        } else if settings.followCursor, d < 220 * S, t > ignoreCursorUntil {
            eyeDX = m.x - x > 25 ? 1 : (m.x - x < -25 ? -1 : 0)
            eyeDY = m.y < center.y - 50 ? -1 : (m.y > center.y + 50 ? 1 : 0)
        } else {
            let moving = act == .walk || act == .nav || ground == nil
            eyeDX = moving ? Int(dir) : 0; eyeDY = 0
        }
        guard !dragging, act != .sleep, act != .hang, act != .climb else { return }

        // 쓰다듬기
        if abs(m.x - x) < spriteHalfW && m.y > y - spriteH && m.y < y {
            hoverTicks += 1
            if hoverTicks == 25 { talk("pet", 100); hop(0, 10) }
            if hoverTicks == 200 { talk("purr", 120); act = .sit; actUntil = t + 200 }
            if hoverTicks > 25, hoverTicks % 120 == 0, hoverTicks != 200 { talk("pet", 80) }
        } else { hoverTicks = 0 }

        // 커서가 휙 지나가면 깜짝
        if ground != nil, mv > 45 * S, d < 110 * S, t > startleCD {
            startleCD = t + 60 * 4
            talk("startle", 50)
            hop((x > m.x ? 180 : -180) * S, 30)
            return
        }

        // 근처에서 커서를 좌우로 흔들면 덮치기
        if d < 200 * S, mv > 4 {
            let sgn: CGFloat = m.x > lastMouse.x ? 1 : -1
            if sgn != wiggleSign { wiggleFlips += 1; wiggleSign = sgn; wiggleUntil = t + 30 }
        }
        if t > wiggleUntil { wiggleFlips = 0 }
        if wiggleFlips >= 6, ground != nil, settings.followCursor {
            wiggleFlips = 0
            talk("pounce", 50)
            jump(toX: m.x, y: min(y, m.y + spriteH / 2))
            return
        }

        // 머리 위에 커서가 가만히 있으면 가끔 잡으려고 점프
        if settings.followCursor, ground != nil, act == .idle, abs(m.x - x) < 40, m.y < y - spriteH - 15, m.y > y - spriteH - 140 * S,
           t - lastMouseMoveTick > 60, chance(1.0 / 240) {
            ground = nil; vx = 0; vy = -sqrt(2 * g * (y - m.y - spriteH / 3))
            talk("gotcha", 50)
        }

        // 커서가 오래 멈춰 있으면 아주 가끔 구경 가기
        if settings.followCursor, ground != nil, act == .idle || act == .sit, t > chaseCD, t - lastMouseMoveTick > 60 * 6, d > 200 * S, chance(1.0 / 1500) {
            chaseCD = t + 60 * 90
            if let s = allSegs.filter({ $0.y >= m.y && m.x >= $0.x0 && m.x <= $0.x1 }).min(by: { $0.y < $1.y }) {
                talk("curious", 80)
                go(to: m.x + CGFloat.random(in: -80...80) * S, seg: s)
            }
        }

        // 한참 입력이 없으면 잠 (밤에는 더 빨리)
        let night = Calendar.current.component(.hour, from: Date()) < 6
        if ground != nil, act != .nav, act != .eat, t - lastInputTick > 60 * (night ? 40 : 100) {
            act = .sleep; talk("sleep", 60)
        }
    }

    // MARK: Claude Code 상태
    func updateMood() {
        let new = settings.claudeReactions ? readMood() : .idle
        guard new != mood else { return }
        let old = mood
        mood = new
        if new != .idle { wake() }
        switch new {
        case .done where old != .done: talk("done", 150); hop(0, 45)
        case .waiting: talk("waiting", 150); if act != .nav { act = .idle }
        case .working: if let gr = ground { startWalk(gr, run: true) }
        default: break
        }
    }

    // MARK: 앱·클릭·스크롤·키보드
    func onAppActivated(_ app: NSRunningApplication) {
        guard settings.reactApps, app.processIdentifier != selfPID, t > appCD else { return }
        appCD = t + 120
        lastInputTick = t
        wake()
        let id = (app.bundleIdentifier ?? "").lowercased()
        let name = String((app.localizedName ?? "app").prefix(12))
        var key = "app", dance = false
        if id.contains("music") || id.contains("spotify") || id.contains("melon") { key = "music"; dance = true }
        else if id.contains("safari") || id.contains("chrome") || id.contains("firefox") || id.contains("thebrowser") { key = "browser" }
        else if id.contains("terminal") || id.contains("iterm") || id.contains("vscode") || id.contains("todesktop") || id.contains("xcode") { key = "code" }
        else if id.contains("discord") || id.contains("kakao") || id.contains("mobilesms") || id.contains("slack") { key = "chatApp" }
        else if id.contains("steam") || id.contains("riot") || id.contains("league") || id.contains("roblox") { key = "game" }
        else if id.contains("anthropic") { key = "self" }
        else if id.contains("finder") { key = "files" }
        else if id.contains("notes") || id.contains("pages") || id.contains("word") || id.contains("hwp") { key = "writing" }
        else if id.contains("facetime") || id.contains("zoom") { key = "call" }
        talk(key, 100, name)
        // 그 앱의 맨 앞 창 위로 가끔 이동
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.dragging, self.ground != nil, self.chance(dance ? 0.9 : 0.4) else { return }
            self.refreshWorld()
            guard let s = self.segs.first(where: { $0.pid == app.processIdentifier }) else { return }
            self.go(to: CGFloat.random(in: (s.x0 + 30)...max(s.x0 + 31, s.x1 - 30)), seg: s, then: dance ? .dance : .idle)
        }
    }

    func onGlobalClick() {
        lastInputTick = t
        wake()
        clickTimes.append(t); clickTimes.removeAll { t - $0 > 60 }
        if clickTimes.count >= 6, t > clickCD { clickCD = t + 60 * 8; talk("click", 70); return }
        // 클릭한 곳을 잠깐 쳐다봄
        if ground != nil, act == .idle || act == .sit, chance(0.25) {
            let m = cg(NSEvent.mouseLocation)
            lookOverride = (m.x > x ? 1 : -1, m.y < y - 80 ? -1 : 0)
            actUntil = max(actUntil, t + 40)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.lookOverride = nil }
        }
    }

    func onScroll(_ e: NSEvent) {
        lastInputTick = t
        scrollAcc += abs(e.scrollingDeltaY)
        if scrollAcc > 4000, t > scrollCD {
            scrollAcc = 0; scrollCD = t + 60 * 10
            if ground != nil, act == .idle || act == .sit { talk("scroll", 80) }
        }
        if t % 120 == 0 { scrollAcc = 0 }
    }

    func onKey(_ e: NSEvent) {
        guard settings.reactTyping else { return }
        lastInputTick = t
        wake()
        let gap = t - lastKeyTick
        lastKeyTick = t
        let cmd = e.modifierFlags.contains(.command)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if cmd {
            switch ch {
            case "c": if chance(0.5) { talk("copy", 50) }
            case "v": if chance(0.5) { talk("paste", 50) }
            case "z": if chance(0.6) { talk("undo", 50) }
            case "s": talk("save", 60); if ground != nil { hop(0, 16) }
            case "3", "4", "5": if e.modifierFlags.contains(.shift) { talk("screenshot", 90); act = .wave; actUntil = t + 90 }
            default: break
            }
            return
        }
        keyCount += 1
        textSegUntil = max(textSegUntil, t + 60 * 6)
        if gap > 180 {
            keyCount = 0; backCount = 0
            // 입력 중인 텍스트 칸 위로 올라가 구경 (가끔)
            if chance(0.6), let r = focusedTextFrame(), r.width > 60, r.height >= 14, r.minY > topLimit + spriteH + 4, r.minY < floorY - 10,
               !dragging, ground != nil {
                let ts = Seg(x0: r.minX, x1: r.maxX, y: r.minY, wid: -1, pid: 0)
                textSeg = ts; textSegUntil = t + 60 * 6
                go(to: min(r.maxX - 30, max(r.minX + 30, x)), seg: ts)
            }
        }
        if e.keyCode == 51 { backCount += 1; if backCount % 12 == 0 { talk("backspace", 50) } }
        else if e.keyCode == 36, chance(0.4) { talk("enter", 60) }
        else if keyCount == 60 { talk("typeFast", 70) }
        else if keyCount % 40 == 39 { talk("typing", 60) }
    }

    // MARK: 먹이
    @objc func feed() {
        food?.win.close()
        let size = 4 * U * 0.8
        let fw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: .borderless, backing: .buffered, defer: false)
        fw.isOpaque = false; fw.backgroundColor = .clear; fw.hasShadow = false; fw.level = .floating
        fw.ignoresMouseEvents = true
        fw.isReleasedWhenClosed = false  // close() 가 해제까지 하면 food 변수가 놓을 때 이중 해제로 앱이 죽음
        fw.contentView = FoodView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        let fx = min(max(x + CGFloat.random(in: -300...300) * S, 40), screenCG.maxX - 40)
        food = (fw, fx, topLimit + 10, 0, nil)
        fw.orderFrontRegardless()
        talk("food", 60)
    }

    func updateFood() {
        guard var f = food else { return }
        let size = 4 * U * 0.8
        if f.seg == nil {
            let prev = f.y
            f.vy = min(f.vy + g * dt, maxFall); f.y += f.vy * dt
            if let s = allSegs.filter({ $0.y >= prev && $0.y <= f.y && f.x >= $0.x0 && f.x <= $0.x1 }).min(by: { $0.y < $1.y }) ?? (f.y >= floorY ? floorSeg : nil) {
                f.y = s.y; f.vy = 0; f.seg = s
                if ground != nil, act != .eat { go(to: f.x, seg: s, then: .eat); speed = 200 * S; talk("foodLand", 50) }
            }
        } else if let s = f.seg, s.wid > 0 {
            if let fresh = segs.first(where: { $0.wid == s.wid && f.x >= $0.x0 && f.x <= $0.x1 }) { f.y = fresh.y; f.seg = fresh } else { f.seg = nil }
        }
        f.win.setFrameOrigin(NSPoint(x: f.x - size / 2, y: mainH - f.y))
        food = f
        if let s = f.seg, ground != nil, act != .nav, act != .eat, act != .sleep, t % 120 == 0 {
            go(to: f.x, seg: s, then: .eat); speed = 200 * S
        }
    }

    func eatFood() {
        guard let f = food, abs(f.x - x) < spriteHalfW * 1.5 else { return }
        f.win.close(); food = nil
        act = .eat; actUntil = t + 90
        talk("eat", 100)
    }

    // MARK: 마우스 (잡기/던지기/클릭/메뉴)
    func mouseDown() {
        pressPoint = cg(NSEvent.mouseLocation)
        // 팻말을 들고 있을 때: 팻말을 누르면 그 형식으로, 몸을 누르면 그만두기
        if let p = pick, p.endAt == nil {
            swallowClick = true
            if pickHover >= 0 { choose(pickHover) } else { cancelPick() }
        }
    }

    func mouseDragged() {
        let m = cg(NSEvent.mouseLocation)
        if swallowClick { return }
        if !dragging, hypot(m.x - pressPoint.x, m.y - pressPoint.y) > 3 {
            dragging = true; ground = nil; act = .idle; hangSeg = nil; climb = nil; rot = 0
            grabOffset = CGPoint(x: m.x - x, y: m.y - y)
            mouseHist = [(m, CACurrentMediaTime())]
            shakeFlips = 0
            talk("grab", 100_000)
        }
    }

    func mouseUp(_ e: NSEvent) {
        if swallowClick { swallowClick = false; return }
        if dragging {
            dragging = false
            bubbleUntil = 0  // 잡혀 있을 때 대사 지우기
            if let a = mouseHist.first, let b = mouseHist.last, b.1 > a.1 {
                let dtm = CGFloat(b.1 - a.1)
                vx = max(-2500 * S, min(2500 * S, (b.0.x - a.0.x) / dtm))
                vy = max(-2500 * S, min(2500 * S, (b.0.y - a.0.y) / dtm))
            } else { vx = 0; vy = 0 }
            let spd = hypot(vx, vy)
            if shakeFlips >= 6 { act = .dizzy; actUntil = t + 150; talk("dizzy", 120) }
            else if spd > 1400 * S { act = .flip; talk("throwHard", 70) }
            else if spd > 500 * S { talk("throw", 60) }
            else { talk("putDown", 60) }
            return
        }
        if e.clickCount >= 2 {
            pendingClick?.cancel()
            if ground != nil { act = .flip; rot = 0; hop(0, 80); talk("flip", 60) }
            return
        }
        // 한 번 클릭은 더블클릭이 아닐 때만 대화창
        let work = DispatchWorkItem { [weak self] in self?.openChat() }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    func showMenu(_ e: NSEvent, in v: NSView) {
        NSMenu.popUpContextMenu(buildMenu(), with: e, for: v)
    }
    @objc func menuChat() { openChat() }
    @objc func menuClip(_ i: NSMenuItem) {
        if chat.clip(ChatPanel.clipKinds[i.tag]) { openChat() } else { say(ui("clipEmpty"), 150) }
    }

    @objc func showWhatsNew() { showIntro(welcome: false) }
    @objc func showSetup() { if !setup.isVisible { setup.present() } else { setup.orderFrontRegardless() } }
    @objc func showWelcome() { showIntro(welcome: true) }
    func showIntro(welcome: Bool) {
        if whatsNew == nil { whatsNew = WhatsNewPanel() }
        whatsNew?.present(welcome: welcome)
    }

    // MARK: 파일 변환 (Converter.swift)
    func dropped(_ urls: [URL]) {
        guard let first = urls.first else { return }
        // 읽을 수 있는 파일이면 맨 앞에 '읽기' 팻말 (Reader.readSign), 뒤로 바꿀 형식들
        let ts = Converter.targets(first.pathExtension), read = Reader.readable(first.pathExtension)
        if ts.isEmpty && !read { say(ui("convertNone"), 150); return }
        pick = Pick(urls: urls, exts: (read ? [Reader.readSign] : []) + ts, since: t, chosen: nil, endAt: nil)
        act = .present; actUntil = t + 60 * 20; walkTarget = nil; vx = 0; climb = nil; hangSeg = nil
        say(ui(!read ? "convertAsk" : ts.isEmpty ? "readAsk" : "dropAsk"), 60 * 20)
    }

    func choose(_ i: Int) {
        guard var p = pick, p.endAt == nil, i < p.exts.count else { return }
        p.chosen = i; p.endAt = t; pick = p
        act = .idle; lookOverride = nil; squashUntil = t + 6
        if p.exts[i] == Reader.readSign { bubbleUntil = 0; chat.read(p.urls); openChat() } else { startConvert(p.urls, p.exts[i]) }
    }

    func cancelPick() {
        guard var p = pick, p.endAt == nil else { return }
        p.endAt = t; pick = p
        act = .idle; lookOverride = nil
        say(ui("convertCancel"), 90)
    }

    func startConvert(_ urls: [URL], _ ext: String) {
        let files = urls.filter { Converter.targets($0.pathExtension).contains(ext) }
        var left = files.count, outs: [URL] = [], err: String?
        say(ui("converting"), 60 * 600)
        for u in files {
            Converter.convert(u, to: ext) { [weak self] out, e in
                guard let self else { return }
                if let out { outs.append(out) } else { err = err ?? e }
                left -= 1
                guard left == 0 else { return }
                if !outs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(outs) }
                if let err {
                    self.say(ui(err), 240)
                    let page = ["needFfmpeg": "https://ffmpeg.org/download.html", "needOffice": "https://www.libreoffice.org/download/"][err]
                    if let page, let url = URL(string: page) { NSWorkspace.shared.open(url) }
                } else {
                    self.say(ui("converted"), 150)
                    if self.ground != nil { self.hop(0, 45) }
                }
            }
        }
    }
    @objc func menuDance() { if ground != nil { act = .dance; actUntil = t + secs(3, 5); talk("dance", 120) } }
    @objc func menuExplore() { if let gr = ground { explore(gr); talk("explore", 70) } }
    @objc func menuSleep() { if act == .sleep { lastInputTick = t; wake() } else if ground != nil { act = .sleep; talk("sleep", 60) } }
    @objc func menuQuit() { NSApp.terminate(nil) }

    func openChat() {
        // 이미 열려 있으면 옮기지 않음 (펫을 누를 때마다 창이 펫 따라 순간이동하던 문제). 처음 열 때만 펫 근처
        if !chat.isVisible && !chatPlaced {
            let vis = NSScreen.screens[0].visibleFrame
            var px = x - 180, py = mainH - y + 320
            px = min(max(px, vis.minX), vis.maxX - chat.frame.width); py = min(max(py, vis.minY + chat.frame.height), vis.maxY)
            chat.setFrameTopLeftPoint(NSPoint(x: px, y: py))
            chatPlaced = true
        }
        chat.title = ui("chatTitle")
        chat.makeKeyAndOrderFront(nil)
        chat.makeFirstResponder(chat.input)
        NSApp.activate(ignoringOtherApps: true)
        talk("chat", 60)
    }

    // MARK: 그리기
    func render(in v: NSView) {
        let cx = v.bounds.width / 2
        let left = cx - 6 * U
        let sliding = act == .climb && climb?.slide == true
        let sitting = act == .sit || act == .sleep || act == .eat || act == .work || sliding
        var legH: CGFloat = sitting ? 0 : ((dragging || act == .hang) ? 2 * U : U)
        var rowH = U
        var widen: CGFloat = 0
        if t < squashUntil { rowH = U * 0.7; legH = min(legH, U * 0.5); widen = U * 0.5 }
        if act == .stretch { rowH = U * (1 + 0.25 * CGFloat(sin(Double(t) / 10)).magnitude) }
        if act == .eat { rowH = U * (t % 16 < 8 ? 1 : 0.85) }   // 냠냠 씹기
        let bodyBottom = legH
        let top = bodyBottom + 6 * rowH
        let angle = act == .climb && !sliding ? (climb?.side ?? 1) * 90 : rot

        NSGraphicsContext.saveGraphicsState()
        if angle != 0 {
            let tr = NSAffineTransform()
            tr.translateX(by: cx, yBy: bodyBottom + 3 * rowH)
            tr.rotate(byDegrees: angle)
            tr.translateX(by: -cx, yBy: -(bodyBottom + 3 * rowH))
            tr.concat()
        }
        bodyColor.setFill()
        for (r, row) in bodyRows.enumerated() {
            for (c, ch) in row.enumerated() where ch == "#" {
                var ry = CGFloat(5 - r)
                let isArm = c == 0 || c == 1 || c == 10 || c == 11
                if isArm, act == .hang || act == .present { ry += 2.5 }
                if isArm, act == .awaitDrop { ry += 2.2 + CGFloat(sin(Double(t) / 5)) * 0.5 }   // 두 팔 벌려 받을 준비
                if isArm, act == .teeter { ry += (t / 4) % 2 == 0 ? 2.2 : 0.8 }   // 팔 허우적
                if isArm, sliding { ry += 1.5 }
                if isArm, act == .work, tool == .laptop { ry -= (c >= 10) == ((t / 5) % 2 == 0) ? 1.1 : 1.4 }   // 자판 두드리기
                if isArm, act == .wave, (c >= 10) == (eyeDX >= 0) { ry += t % 20 < 10 ? 2 : 1.5 }
                if isArm, act == .climb, (c >= 10) == ((t / 10) % 2 == 0) { ry += 0.6 }   // 번갈아 짚으며 오르기
                let ox = (CGFloat(c) - 5.5) * widen / 6
                NSRect(x: left + CGFloat(c) * U + ox, y: bodyBottom + ry * rowH, width: U + widen / 6, height: rowH).fill()
            }
        }
        if legH > 0 {
            let moving = dragging || act == .hang || act == .climb || ground == nil || act == .walk || act == .nav || act == .dance
            let frame = (dragging || act == .hang) ? (t / 5) % 2 : (t / Int(max(3, 9 - speed / (40 * S)))) % 2
            for (i, c) in legCols.enumerated() {
                let lifted = moving && i % 2 == frame
                let h = lifted ? legH * 0.5 : legH
                NSRect(x: left + CGFloat(c) * U, y: bodyBottom - h, width: U, height: h).fill()
            }
        }
        let blink = t % 230 < 6 || (t % 517 < 6)
        NSColor.black.setFill()
        for c in [3, 8] {
            let ex = left + CGFloat(c + max(-1, min(1, eyeDX))) * U
            let ey = bodyBottom + CGFloat(5 - (1 + max(-1, min(1, eyeDY)))) * rowH
            if act == .sleep || blink || act == .eat {
                NSRect(x: ex, y: ey + rowH * 0.35, width: U, height: rowH * 0.3).fill()
            } else {
                NSRect(x: ex, y: ey, width: U, height: rowH).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        if act == .sleep {
            let rise = CGFloat(t % 120) / 6
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 12 * S), .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
            "z".draw(at: NSPoint(x: cx + 6 * U, y: top - 6 + rise), withAttributes: attrs)
            "Z".draw(at: NSPoint(x: cx + 6 * U + 9, y: top + 6 + rise), withAttributes: attrs)
        }
        if sliding {
            // 미끄럼 속도선
            NSColor.white.withAlphaComponent(0.7).setFill()
            for k in 0..<3 { NSRect(x: left + CGFloat(2 + k * 3) * U, y: top + U * CGFloat(1 + (t + k * 3) % 6), width: U * 0.4, height: U * 1.6).fill() }
        }
        if act == .confused {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 15 * S), .foregroundColor: NSColor.white]
            "?".draw(at: NSPoint(x: cx + 5 * U, y: top + 2 + CGFloat(sin(Double(t) / 6)) * 2), withAttributes: attrs)
        }
        if act == .work { drawTool(left: left) }
        drawSigns(cx: cx, top: top)
        var text: String? = t < bubbleUntil ? bubble : nil
        if text == nil { text = mood == .working ? line("thinkingIdle") : (mood == .waiting ? line("waitingIdle") : nil) }
        if let text {
            NSGraphicsContext.current?.shouldAntialias = true
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12 * S, weight: .semibold), .foregroundColor: NSColor.black]
            let size = text.size(withAttributes: attrs)
            let lift: CGFloat = pick != nil ? 44 * S : 0   // 팻말 위로
            let r = NSRect(x: cx - size.width / 2 - 8, y: top + 8 + lift, width: size.width + 16, height: size.height + 6)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: cx - 4, y: r.minY)); tail.line(to: NSPoint(x: cx + 4, y: r.minY)); tail.line(to: NSPoint(x: cx, y: r.minY - 5)); tail.close(); tail.fill()
            text.draw(at: NSPoint(x: r.minX + 8, y: r.minY + 3), withAttributes: attrs)
        }
    }
}

// 앱 → 도구. 글쓰기 앱은 공책+연필, 코딩·업무 앱은 노트북, PDF·책은 책
func toolFor(_ app: NSRunningApplication?) -> Pet.Tool? {
    guard let id = app?.bundleIdentifier?.lowercased(), id != Bundle.main.bundleIdentifier?.lowercased() else { return nil }
    let write = ["com.apple.notes", "com.apple.textedit", "com.apple.iwork.pages", "com.microsoft.word", "com.hancom", "md.obsidian", "notion.id", "net.shinyfrog.bear", "com.microsoft.onenote", "com.apple.stickies"]
    let laptop = ["com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92", "com.apple.terminal", "com.googlecode.iterm2", "dev.warp", "com.jetbrains", "com.anthropic.claude", "com.microsoft.excel", "com.apple.iwork.numbers", "com.microsoft.powerpoint", "com.apple.iwork.keynote", "com.figma", "com.sublimetext", "dev.zed"]
    let read = ["com.apple.preview", "com.adobe.reader", "com.adobe.acrobat", "com.apple.ibooksx", "com.amazon.kindle", "net.sourceforge.skim"]
    if write.contains(where: id.hasPrefix) { return .write }
    if laptop.contains(where: id.hasPrefix) { return .laptop }
    if read.contains(where: id.hasPrefix) { return .read }
    return nil
}

extension Pet {
    // 작업 도구 (몸 앞에 그림, 앉은 자세라 몸 바닥이 y=0)
    func drawTool(left: CGFloat) {
        func box(_ c0: CGFloat, _ y0: CGFloat, _ w: CGFloat, _ h: CGFloat, _ col: NSColor) {
            col.setFill(); NSRect(x: left + c0 * U, y: y0 * U, width: w * U, height: h * U).fill()
        }
        let el = t - workStart
        switch tool {
        case .laptop:
            // 꺼내서 뚜껑을 펼치고, 끝날 때 다시 접음
            let open = max(0, min(1, CGFloat(el) / 24, CGFloat(actUntil - t) / 24))
            box(1, 0, 10, 0.7, NSColor(white: 0.32, alpha: 1))                     // 자판 바닥
            box(2, 0.7, 8, 3.1 * open, NSColor(white: 0.8, alpha: 1))              // 뚜껑 뒷면
            if open > 0.7 {
                box(5.5, 0.7 + 3.1 * open / 2 - 0.5, 1, 1, NSColor(white: 0.95, alpha: 1))   // 뚜껑 가운데 불빛
                box(2, 0.7 + 3.1 * open, 8, 0.35, NSColor(red: 0.6, green: 0.85, blue: 1, alpha: 0.45))   // 화면 빛이 얼굴에
            }
            if open >= 1, (t / 5) % 2 == 0 {   // 딸깍딸깍
                box((t / 10) % 2 == 0 ? 0.2 : 10.8, 1.9, 0.4, 0.4, NSColor.white.withAlphaComponent(0.8))
            }
        case .write:
            // 공책에 한 줄씩 써 내려가고, 세 줄 다 쓰면 새 쪽
            box(0.8, 0.2, 6.6, 2.6, NSColor(red: 0.99, green: 0.97, blue: 0.9, alpha: 1))
            box(0.8, 0.2, 6.6, 0.2, NSColor(red: 0.8, green: 0.76, blue: 0.68, alpha: 1))
            for k in 0..<5 { box(1.3 + CGFloat(k) * 1.3, 2.6, 0.4, 0.4, NSColor(white: 0.55, alpha: 1)) }   // 스프링
            box(1.6, 0.4, 0.12, 2.2, NSColor(red: 0.95, green: 0.55, blue: 0.55, alpha: 0.8))         // 여백 줄
            let per = 70, page = el % (per * 3 + 30)
            var tip = NSPoint(x: 2, y: 2.0)
            for k in 0..<3 {
                let ly = 2.0 - CGFloat(k) * 0.6
                box(1.8, ly - 0.1, 5.4, 0.06, NSColor(red: 0.6, green: 0.75, blue: 0.95, alpha: 0.7))   // 줄
                let len = max(0, min(1, CGFloat(page - k * per) / CGFloat(per))) * 4.8
                var cx: CGFloat = 2
                var i = 0
                while cx < 2 + len {   // 삐뚤빼뚤 손글씨
                    box(cx, ly, 0.35, i % 3 == 0 ? 0.4 : 0.25, NSColor(white: 0.25, alpha: 1))
                    cx += 0.45; i += 1
                }
                if page >= k * per { tip = NSPoint(x: 2 + len, y: ly) }
            }
            // 연필: 끝은 쓰는 자리, 몸통은 오른쪽 위로 비스듬히
            let bob = CGFloat(sin(Double(t) / 2)) * 0.12
            let yellow = NSColor(red: 0.98, green: 0.78, blue: 0.2, alpha: 1)
            let parts: [NSColor] = [NSColor(white: 0.2, alpha: 1), NSColor(red: 0.93, green: 0.8, blue: 0.6, alpha: 1),
                                    yellow, yellow, NSColor(red: 0.95, green: 0.6, blue: 0.65, alpha: 1)]
            for (i, col) in parts.enumerated() { box(tip.x + CGFloat(i) * 0.55, tip.y + 0.15 + bob + CGFloat(i) * 0.35, 0.55, 0.55, col) }
            box(tip.x + 1.0, tip.y + 0.35 + bob, 0.9, 0.9, bodyColor)   // 연필 쥔 손 (눈은 안 가리게 낮게)
        case .read:
            // 펼친 책을 들고 읽다가 가끔 책장을 넘김
            box(0.4, 0.5, 11.2, 3.2, NSColor(red: 0.52, green: 0.22, blue: 0.2, alpha: 1))
            box(0.8, 0.8, 5, 2.7, NSColor(red: 0.99, green: 0.97, blue: 0.92, alpha: 1))
            box(6.2, 0.8, 5, 2.7, NSColor(red: 0.99, green: 0.97, blue: 0.92, alpha: 1))
            for k in 0..<3 {
                let ly = 2.8 - CGFloat(k) * 0.65
                box(1.3, ly, k == 2 ? 2.6 : 4, 0.18, NSColor(white: 0.6, alpha: 1))
                box(6.7, ly, k == 1 ? 3 : 4, 0.18, NSColor(white: 0.6, alpha: 1))
            }
            let f = CGFloat(el % 160) / 24   // 160틱마다 24틱 동안 한 장 넘김
            if f < 1 {
                let w = abs(cos(f * .pi)) * 5
                box(f < 0.5 ? 6 : 6 - w, 0.8, w, 2.7, NSColor(white: 0.9, alpha: 1))
            }
            box(-0.2, 1.6, 1.2, 1.2, bodyColor); box(11, 1.6, 1.2, 1.2, bodyColor)   // 책을 쥔 두 손
        }
    }

    // 형식 팻말: 하나씩 통통 튀어나와 흔들리고, 마우스를 올리면 들썩, 고르면 위로 날아감
    func drawSigns(cx: CGFloat, top: CGFloat) {
        signRects = []
        guard let p = pick else { return }
        NSGraphicsContext.current?.shouldAntialias = true
        let n = CGFloat(p.exts.count), gap = 46 * S, w = 40 * S, h = 22 * S
        for (i, e) in p.exts.enumerated() {
            let fi = CGFloat(i)
            let a = min(1, max(0, CGFloat(t - p.since - i * 5) / 12)), b = a - 1
            let k = a <= 0 ? 0 : 1 + 2.70158 * b * b * b + 1.70158 * b * b   // easeOutBack
            var sx = cx + (fi - (n - 1) / 2) * gap * k
            var sy = top + 4 * S + 12 * S * k + CGFloat(sin(Double(t + i * 13) / 11)) * 1.5 * S
            var alpha: CGFloat = 1
            if let end = p.endAt {
                let f = min(1, CGFloat(t - end) / 24)
                if p.chosen == i { sy += 46 * S * f; sx += (cx - sx) * f } else { sy -= 60 * S * f * f }
                alpha = 1 - f
            }
            let hover = pickHover == i
            if hover { sy += 4 * S }
            guard k > 0.05 else { continue }
            let r = NSRect(x: sx - w * k / 2, y: sy, width: w * k, height: h * k)
            // 막대: 팻말 밑에서 펫 손으로
            let stick = NSBezierPath()
            stick.move(to: NSPoint(x: sx, y: sy)); stick.line(to: NSPoint(x: cx + (fi - (n - 1) / 2) * 3 * U, y: top - 3 * U))
            stick.lineWidth = 2 * S
            NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.2, alpha: alpha).setStroke(); stick.stroke()
            let board = NSBezierPath(roundedRect: r, xRadius: 3 * S, yRadius: 3 * S)
            // '읽기' 팻말은 연한 테라코타라 형식 팻말과 구별됨
            let readSign = e == Reader.readSign
            (hover ? NSColor(calibratedRed: 1, green: 0.85, blue: 0.6, alpha: alpha)
                   : readSign ? NSColor(srgbRed: 0.98, green: 0.88, blue: 0.82, alpha: alpha) : NSColor.white.withAlphaComponent(alpha)).setFill(); board.fill()
            board.lineWidth = 1.5 * S
            NSColor(calibratedRed: 0.35, green: 0.22, blue: 0.12, alpha: alpha).setStroke(); board.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 * S * max(k, 0.3), weight: .heavy), .foregroundColor: NSColor.black.withAlphaComponent(alpha)]
            let label = readSign ? ui("signRead") : e.uppercased(), ls = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: r.midX - ls.width / 2, y: r.midY - ls.height / 2), withAttributes: attrs)
            if p.endAt == nil { signRects.append(r) }
        }
    }
}

// MARK: - 설정 창
final class SettingsWindow: NSWindow {
    weak var pet: Pet?
    let sizes: [Double] = [0.75, 1, 1.5, 2]
    let gravities: [Double] = [0.6, 1, 1.6]
    var hookStatus = NSTextField(labelWithString: "")

    init(pet: Pet) {
        self.pet = pet
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 440), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
    }

    func rebuild() {
        title = ui("settingsTitle")
        func popup(_ titles: [String], _ selected: Int, tag: Int) -> NSPopUpButton {
            let p = NSPopUpButton()
            p.addItems(withTitles: titles)
            p.selectItem(at: max(0, selected))
            p.tag = tag; p.target = self; p.action = #selector(popupChanged(_:))
            return p
        }
        func check(_ title: String, _ on: Bool, tag: Int) -> NSButton {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(checkChanged(_:)))
            b.state = on ? .on : .off; b.tag = tag
            return b
        }
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }

        let rows: [[NSView]] = [
            [label(ui("language")), popup(languages.map(\.1), languages.firstIndex { $0.0 == settings.language } ?? 0, tag: 0)],
            [label(ui("size")), popup(["small", "medium", "large", "huge"].map(ui), sizes.firstIndex(of: settings.size) ?? 1, tag: 1)],
            [label(ui("activity")), popup(["calm", "normal", "hyper"].map(ui), settings.activity, tag: 2)],
            [label(ui("gravity")), popup(["low", "normal", "high"].map(ui), gravities.firstIndex(of: settings.gravity) ?? 1, tag: 3)],
            [label(ui("talk")), popup(["off", "quiet", "normal", "chatty"].map(ui), settings.talk, tag: 4)],
            [label(ui("color")), popup(colorOrder.map(ui), colorOrder.firstIndex(of: settings.color) ?? 0, tag: 5)],
        ]
        let grid = NSGridView(views: rows)
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10; grid.columnSpacing = 12
        grid.setContentHuggingPriority(.required, for: .horizontal)  // 탭 안에서 오른쪽으로 늘어나지 않게

        let checks = NSStackView(views: [
            check(ui("followCursor"), settings.followCursor, tag: 0),
            check(ui("reactTyping"), settings.reactTyping, tag: 1),
            check(ui("reactApps"), settings.reactApps, tag: 2),
            check(ui("claudeReactions"), settings.claudeReactions, tag: 3),
            check(ui("showFullScreen"), settings.showInFullScreen, tag: 5),
            check(ui("launchAtLogin"), settings.launchAtLogin, tag: 4),
        ])
        checks.orientation = .vertical; checks.alignment = .leading; checks.spacing = 8

        let hooksBtn = NSButton(title: ui("installHooks"), target: self, action: #selector(installHooksClicked))
        hookStatus = NSTextField(labelWithString: "")
        let hooksRow = NSStackView(views: [hooksBtn, hookStatus])

        // 타이핑 반응 권한 상태 + 설정 열기 버튼
        axLabel = NSTextField(labelWithString: "")
        axButton = NSButton(title: ui("axOpen"), target: self, action: #selector(openAXSettings))
        refreshAX()
        let axRow = NSStackView(views: [axLabel, axButton])

        let stack = NSStackView(views: [grid, checks, axRow, hooksRow])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)

        // [설정 | 가이드] 탭
        let size = NSSize(width: max(480, stack.fittingSize.width), height: max(470, stack.fittingSize.height + 40))
        let tabs = NSTabView(frame: NSRect(origin: .zero, size: size))
        let settingsTab = NSTabViewItem(identifier: "settings")
        settingsTab.label = ui("tabSettings")
        settingsTab.view = stack
        let guideTab = NSTabViewItem(identifier: "guide")
        guideTab.label = ui("tabGuide")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: NSRect(origin: .zero, size: size))
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 16, height: 14)
        text.autoresizingMask = [.width]
        text.textStorage?.setAttributedString(guideText())
        scroll.documentView = text
        scroll.drawsBackground = false
        text.scrollToBeginningOfDocument(nil)
        guideTab.view = scroll
        tabs.addTabViewItem(settingsTab)
        tabs.addTabViewItem(guideTab)
        if showGuide { tabs.selectTabViewItem(guideTab) }
        contentView = tabs
        setContentSize(size)
    }

    var showGuide = false

    // lines.json 의 guide 를 제목 + 들여쓴 글머리표로. 다른 OS 전용 항목은 뺌.
    func guideText() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSMutableParagraphStyle()
        body.headIndent = 16; body.firstLineHeadIndent = 0; body.paragraphSpacing = 5
        body.tabStops = [NSTextTab(textAlignment: .left, location: 16)]
        body.lineBreakStrategy = .hangulWordPriority  // 한글을 단어 중간에서 자르지 않음
        let head = NSMutableParagraphStyle()
        head.paragraphSpacingBefore = 12; head.paragraphSpacing = 6
        let sections = (langTable(settings.language)["guide"] ?? langTable("en")["guide"]) as? [[String: Any]] ?? []
        for sec in sections {
            out.append(NSAttributedString(string: "\(sec["title"] as? String ?? "")\n", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: head]))
            for item in sec["items"] as? [[String: String]] ?? [] where item["os"] == nil || item["os"] == "mac" {
                out.append(NSAttributedString(string: "•\t\(item["text"] ?? "")\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: body]))
            }
        }
        return out
    }

    func changed() { settings.save(); pet?.applySettings() }

    @objc func popupChanged(_ p: NSPopUpButton) {
        let i = p.indexOfSelectedItem
        switch p.tag {
        case 0: settings.language = languages[i].0; changed(); rebuild(); return
        case 1: settings.size = sizes[i]
        case 2: settings.activity = i
        case 3: settings.gravity = gravities[i]
        case 4: settings.talk = i
        case 5: settings.color = colorOrder[i]
        default: break
        }
        changed()
    }

    @objc func checkChanged(_ b: NSButton) {
        let on = b.state == .on
        switch b.tag {
        case 0: settings.followCursor = on
        case 1: settings.reactTyping = on
        case 2: settings.reactApps = on
        case 3: settings.claudeReactions = on
        case 4: settings.launchAtLogin = on
        case 5: settings.showInFullScreen = on
        default: break
        }
        changed()
    }

    var axLabel = NSTextField(labelWithString: "")
    var axButton = NSButton()

    func refreshAX() {
        let ok = AXIsProcessTrusted()
        axLabel.stringValue = ok ? "✅ " + ui("axOk") : "⚠️ " + ui("axNeeded")
        axButton.isHidden = ok
    }

    @objc func openAXSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func installHooksClicked() {
        hookStatus.stringValue = ui(installHooks() ? "hooksDone" : "hooksFailed")
    }
}

if CommandLine.arguments.contains("--install-hooks") { exit(installHooks() ? 0 : 1) }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // Dock 아이콘 없이
let pet = Pet()
app.delegate = pet
app.run()
