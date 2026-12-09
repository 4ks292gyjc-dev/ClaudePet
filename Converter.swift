import AppKit

// 펫에 끌어다 놓은 파일 변환. 이미지는 내장 sips, 영상·음성은 ffmpeg, 문서는 LibreOffice.
// 결과 파일은 원본 옆에 같은 이름으로 (있으면 " (1)" 을 붙여) 저장.
enum Converter {
    static let image = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "tif", "bmp", "webp"]
    static let video = ["mp4", "mov", "m4v", "mkv", "avi", "webm"]
    static let audio = ["mp3", "wav", "m4a", "aac", "flac", "ogg"]
    static let doc = ["doc", "docx", "hwp", "hwpx", "ppt", "pptx", "xls", "xlsx", "odt", "odp", "ods", "rtf", "txt"]

    static func targets(_ ext: String) -> [String] {
        let e = ext.lowercased()
        let t = image.contains(e) ? ["jpg", "png", "heic", "pdf"]
            : video.contains(e) ? ["mp3", "mp4", "gif", "wav"]
            : audio.contains(e) ? ["mp3", "wav", "m4a"]
            : doc.contains(e) ? ["pdf"] : []
        return t.filter { $0 != e && !(e == "jpeg" && $0 == "jpg") }
    }

    static func outURL(_ src: URL, _ ext: String) -> URL {
        let base = src.deletingPathExtension().path
        var u = URL(fileURLWithPath: base + "." + ext), n = 1
        while FileManager.default.fileExists(atPath: u.path) { u = URL(fileURLWithPath: "\(base) (\(n)).\(ext)"); n += 1 }
        return u
    }

    static func firstExisting(_ paths: [String]) -> String? { paths.first { FileManager.default.isExecutableFile(atPath: $0) } }

    // 끝나면 메인 스레드에서 (결과 파일, 오류 키) 로 부름. 오류 키: needFfmpeg / needOffice / convertFailed
    static func convert(_ src: URL, to ext: String, done: @escaping (URL?, String?) -> Void) {
        let e = src.pathExtension.lowercased(), out = outURL(src, ext)
        var exe: String?, args: [String] = [], tmp: URL?
        if image.contains(e) {
            exe = "/usr/bin/sips"
            args = ["-s", "format", ext == "jpg" ? "jpeg" : ext, src.path, "--out", out.path]
        } else if video.contains(e) || audio.contains(e) {
            // GUI 앱은 PATH 가 비어 있어 Homebrew 경로를 직접 찾음
            guard let f = firstExisting(["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]) else { return done(nil, "needFfmpeg") }
            exe = f
            let extra = ext == "gif" ? ["-vf", "fps=10,scale=480:-1"] : (["mp3", "wav", "m4a"].contains(ext) ? ["-vn"] : [])
            args = ["-y", "-i", src.path] + extra + [out.path]
        } else if doc.contains(e) {
            guard let f = firstExisting(["/Applications/LibreOffice.app/Contents/MacOS/soffice"]) else { return done(nil, "needOffice") }
            // soffice 는 출력 이름을 못 정하므로 임시 폴더에 만든 뒤 옮김
            let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            exe = f; tmp = d
            args = ["--headless", "--convert-to", ext, "--outdir", d.path, src.path]
        }
        guard let exe else { return done(nil, "convertFailed") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in
            if let tmp {
                let made = tmp.appendingPathComponent(src.deletingPathExtension().lastPathComponent + "." + ext)
                try? FileManager.default.moveItem(at: made, to: out)
                try? FileManager.default.removeItem(at: tmp)
            }
            let ok = p.terminationStatus == 0 && FileManager.default.fileExists(atPath: out.path)
            if !ok { try? FileManager.default.removeItem(at: out) }   // 실패한 반쪽 파일 (out 은 새 이름이라 원래 파일 아님)
            DispatchQueue.main.async { done(ok ? out : nil, ok ? nil : "convertFailed") }
        }
        do { try p.run() } catch { done(nil, "convertFailed") }
    }
}

// 펫에 놓은 파일을 Claude 가 읽게 준비. Claude 는 작업 폴더(펫 폴더) 안만 읽을 수 있어서 inbox 로 복사함.
// 워드 문서는 Read 가 못 읽어 내장 textutil 로 글만 뽑아 둠. inbox 는 다음에 읽을 때와 펫을 켤 때 비움.
enum Reader {
    static let direct = ["pdf", "png", "jpg", "jpeg", "gif", "webp", "txt", "md", "csv", "tsv", "json", "log", "xml", "html", "htm", "yaml", "yml"]
    static let viaText = ["doc", "docx", "rtf", "odt"]
    static let maxFiles = 5
    static let readSign = "@read"   // 형식 팻말 사이에 끼는 읽기 팻말 표시
    static let inbox = petDir.appendingPathComponent("inbox")

    static func readable(_ ext: String) -> Bool { let e = ext.lowercased(); return direct.contains(e) || viaText.contains(e) }

    static func clear() { try? FileManager.default.removeItem(at: inbox) }

    // inbox 에 넣은 파일들의 펫 폴더 기준 경로 (예: inbox/보고서.pdf)
    static func stage(_ urls: [URL]) -> [String] {
        clear()
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        var names: [String] = []
        // 바로가기(심볼릭 링크)는 원본을 복사 (링크째 두면 Claude 가 펫 폴더 밖이라 못 읽음)
        for (i, u) in urls.map({ $0.resolvingSymlinksInPath() }).filter({ readable($0.pathExtension) }).prefix(maxFiles).enumerated() {
            let text = viaText.contains(u.pathExtension.lowercased())
            var name = u.lastPathComponent + (text ? ".txt" : "")
            if FileManager.default.fileExists(atPath: inbox.appendingPathComponent(name).path) { name = "\(i + 1)-" + name }   // 다른 폴더의 같은 이름
            let dst = inbox.appendingPathComponent(name)
            if text {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
                p.arguments = ["-convert", "txt", "-output", dst.path, u.path]
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { continue }
                p.waitUntilExit()
                if p.terminationStatus != 0 { continue }
            } else if (try? FileManager.default.copyItem(at: u, to: dst)) == nil { continue }
            names.append("inbox/" + name)
        }
        return names
    }
}
