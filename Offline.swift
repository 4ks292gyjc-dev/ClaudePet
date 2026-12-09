import Foundation

// Claude Code 가 없거나 로그인이 안 됐을 때 AI 없이 답할 수 있는 것만: 계산, 날씨(wttr.in, 키 없음), 날짜, 시각.
// 못 하는 질문이면 nil (부른 쪽이 Claude Code 설치 안내를 보여 줌).
enum Offline {
    static func answer(_ q: String, done: @escaping (String?) -> Void) {
        let s = q.lowercased()
        if let v = calc(q) { return done(v) }
        if ["날씨", "기온", "weather", "天気", "気温"].contains(where: s.contains) { return weather(done) }
        let f = DateFormatter(); f.locale = Locale(identifier: settings.language)
        if ["날짜", "며칠", "몇 일", "몇일", "요일", "date", "what day", "日付", "何日", "曜日"].contains(where: s.contains) {
            f.dateStyle = .full; f.timeStyle = .none
            return done(ui("offDate").replacingOccurrences(of: "%@", with: f.string(from: Date())))
        }
        if ["몇 시", "몇시", "시간", "time", "何時", "時間"].contains(where: s.contains) {
            f.dateStyle = .none; f.timeStyle = .short
            return done(ui("offTime").replacingOccurrences(of: "%@", with: f.string(from: Date())))
        }
        done(nil)
    }

    // 키 없이 쓰는 날씨 (IP 로 위치를 찾음). 한 줄: "Seoul: ⛅️ +5°C"
    static func weather(_ done: @escaping (String?) -> Void) {
        var c = URLComponents(string: "https://wttr.in/")!
        c.queryItems = [.init(name: "format", value: "%l: %c %t (%f), %w"), .init(name: "lang", value: settings.language)]
        var req = URLRequest(url: c.url!); req.timeoutInterval = 8
        req.setValue("curl/8", forHTTPHeaderField: "User-Agent")   // 브라우저로 보이면 HTML 을 줌
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let t = data.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200 && !t.isEmpty && !t.contains("<")
            DispatchQueue.main.async { done(ok ? t : ui("offWeatherFail")) }
        }.resume()
    }

    // 글 속의 계산식 (예: "1,200*3+5는?", "(2+3)×4") 을 풀어 "1,200*3+5 = 3,605"
    static func calc(_ q: String) -> String? {
        let norm = q.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: #"(\d)\s*[xX]\s*(\d)"#, with: "$1*$2", options: .regularExpression)   // 3x4
        guard let r = norm.range(of: #"[\d.,()+\-*/^ ]*\d[\d.,()+\-*/^ ]*[+\-*/^][\d.,()+\-*/^ ]*\d[\d.,()+\-*/^ ]*"#, options: .regularExpression) else { return nil }
        let expr = String(norm[r]).trimmingCharacters(in: .whitespaces)
        var p = Parser(Array(expr.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")))
        guard let v = p.expr(), p.i == p.c.count, v.isFinite else { return nil }
        let nf = NumberFormatter(); nf.numberStyle = .decimal; nf.maximumFractionDigits = 8
        return expr + " = " + (nf.string(from: NSNumber(value: v)) ?? "\(v)")
    }

    // + - * / ^ 괄호, 단항 마이너스
    struct Parser {
        let c: [Character]; var i = 0
        init(_ c: [Character]) { self.c = c }
        mutating func expr() -> Double? {
            guard var v = term() else { return nil }
            while i < c.count, c[i] == "+" || c[i] == "-" { let op = c[i]; i += 1; guard let r = term() else { return nil }; v = op == "+" ? v + r : v - r }
            return v
        }
        mutating func term() -> Double? {
            guard var v = power() else { return nil }
            while i < c.count, c[i] == "*" || c[i] == "/" { let op = c[i]; i += 1; guard let r = power() else { return nil }; v = op == "*" ? v * r : v / r }
            return v
        }
        mutating func power() -> Double? {
            guard let b = unary() else { return nil }
            if i < c.count, c[i] == "^" { i += 1; guard let e = power() else { return nil }; return pow(b, e) }
            return b
        }
        mutating func unary() -> Double? {
            if i < c.count, c[i] == "-" { i += 1; return unary().map { -$0 } }
            if i < c.count, c[i] == "(" { i += 1; let v = expr(); guard i < c.count, c[i] == ")" else { return nil }; i += 1; return v }
            let s = i
            while i < c.count, c[i].isNumber || c[i] == "." { i += 1 }
            return Double(String(c[s..<i]))
        }
    }
}
