// 업데이트: GitHub 최신 릴리스 확인 → 알림 → (사용자가 누르면) 받아서 검증 후 앱을 바꾸고 다시 실행.
// 버전과 저장소는 빌드할 때 Info.plist 에 들어감 (CFBundleShortVersionString, ClaudePetRepo).
import AppKit
import CryptoKit
import Security

// 새 앱이 지금 앱과 같은 서명자인지: 지금 앱의 지정 요건(ClaudePet 인증서)을 새 앱이 만족해야 함.
// 해시 확인만으론 릴리스 자체가 바꿔치기되면 못 막음. 인증서 개인 키는 Actions 비밀값에만 있음.
// 개발용 ad-hoc 빌드는 요건이 자기 해시라 업데이트가 항상 거절됨 (릴리스 빌드는 CI 가 인증서 서명을 확인).
func signedLikeMe(_ app: URL) -> Bool {
    var me: SecCode?, meStatic: SecStaticCode?, req: SecRequirement?, other: SecStaticCode?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
          SecCodeCopyStaticCode(me, [], &meStatic) == errSecSuccess, let meStatic,
          SecCodeCopyDesignatedRequirement(meStatic, [], &req) == errSecSuccess, let req,
          SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other else { return false }
    return SecStaticCodeCheckValidity(other, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), req) == errSecSuccess
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
let updateRepo = Bundle.main.infoDictionary?["ClaudePetRepo"] as? String ?? ""

// "1.10.0" > "1.9.2" 처럼 숫자 단위로 비교
func versionNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
        if x != y { return x > y }
    }
    return false
}

struct Release { let version: String; let page: URL; let assets: [String: URL] }

final class Updater {
    weak var pet: Pet?
    var available: Release?
    var busy = false
    var announced = Set<String>()

    func check(manual: Bool) {
        // CLAUDEPET_UPDATE_URL: 테스트용으로 다른 릴리스 주소를 쓸 때
        let env = ProcessInfo.processInfo.environment
        let api = env["CLAUDEPET_UPDATE_URL"] ?? (updateRepo.isEmpty ? "" : "https://api.github.com/repos/\(updateRepo)/releases/latest")
        guard !api.isEmpty, let url = URL(string: api) else {
            if manual { pet?.say(line("upToDate"), 90) }
            return
        }
        var req = URLRequest(url: url)
        req.setValue("ClaudePet", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = j["tag_name"] as? String, let page = (j["html_url"] as? String).flatMap(URL.init(string:)) else { return }
            let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            var assets: [String: URL] = [:]
            for a in j["assets"] as? [[String: Any]] ?? [] {
                if let n = a["name"] as? String, let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) { assets[n] = u }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if versionNewer(v, than: appVersion) {
                    self.available = Release(version: v, page: page, assets: assets)
                    // 같은 버전은 한 번만 알림 (메뉴에는 계속 보임). 말 빈도 설정과 상관없이 알림.
                    if manual || !self.announced.contains(v) {
                        self.announced.insert(v)
                        self.pet?.say(line("updateAvailable", "v" + v), 240)
                    }
                    if env["CLAUDEPET_UPDATE_AUTOINSTALL"] == "1" { self.install() }  // 테스트용
                } else {
                    self.available = nil
                    if manual { self.pet?.say(line("upToDate"), 90) }
                }
            }
        }.resume()
    }

    func install() {
        guard let r = available, !busy else { return }
        let bundle = URL(fileURLWithPath: Bundle.main.bundlePath)
        // 앱 폴더에 쓸 수 없거나(예: 다운로드 폴더에서 바로 실행) 파일이 없으면 릴리스 페이지를 열어 줌
        guard let zipURL = r.assets["ClaudePet-mac.zip"], let sumsURL = r.assets["SHA256SUMS.txt"],
              bundle.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(r.page); return
        }
        busy = true
        pet?.say(line("updating"), 100_000)
        Task {
            do {
                let (sums, _) = try await URLSession.shared.data(from: sumsURL)
                let (zipFile, _) = try await URLSession.shared.download(from: zipURL)
                // 받은 파일이 릴리스에 적힌 해시와 같은지 확인
                let hash = SHA256.hash(data: try Data(contentsOf: zipFile)).map { String(format: "%02x", $0) }.joined()
                let expected = String(decoding: sums, as: UTF8.self).split(separator: "\n")
                    .first { $0.hasSuffix("ClaudePet-mac.zip") }?.split(separator: " ").first.map(String.init)
                guard let expected, expected.lowercased() == hash else { throw NSError(domain: "ClaudePet", code: 1) }

                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudePet-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let unzip = Process()
                unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                unzip.arguments = ["-x", "-k", zipFile.path, tmp.path]
                try unzip.run(); unzip.waitUntilExit()
                let newApp = tmp.appendingPathComponent("ClaudePet.app")
                guard unzip.terminationStatus == 0,
                      let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
                      info["CFBundleShortVersionString"] as? String == r.version else { throw NSError(domain: "ClaudePet", code: 2) }
                guard signedLikeMe(newApp) else { throw NSError(domain: "ClaudePet", code: 3) }

                // 이 앱이 종료되길 기다렸다가 바꿔 끼우고 다시 실행하는 작은 스크립트
                let script = tmp.appendingPathComponent("swap.sh")
                try """
                #!/bin/sh
                while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
                rm -rf "$2" && mv "$3" "$2" && open "$2"
                """.write(to: script, atomically: true, encoding: .utf8)
                let swap = Process()
                swap.executableURL = URL(fileURLWithPath: "/bin/sh")
                swap.arguments = [script.path, String(selfPID), bundle.path, newApp.path]
                try swap.run()
                await MainActor.run { NSApp.terminate(nil) }
            } catch {
                await MainActor.run {
                    self.busy = false
                    self.pet?.say(line("updateFailed"), 150)
                }
            }
        }
    }
}
