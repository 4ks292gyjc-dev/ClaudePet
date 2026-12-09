package main

// Claude Code 가 없거나 로그인이 안 됐을 때 AI 없이 답할 수 있는 것만: 계산, 날씨(wttr.in, 키 없음), 날짜, 시각.
// 맥판 Offline.swift 와 같은 동작. 못 하는 질문이면 ok=false (부른 쪽이 Claude Code 설치 안내를 보여 줌).

import (
	"io"
	"math"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

func offlineAnswer(q string) (string, bool) {
	s := strings.ToLower(q)
	has := func(words ...string) bool {
		for _, w := range words {
			if strings.Contains(s, w) {
				return true
			}
		}
		return false
	}
	if v, ok := calcAnswer(q); ok {
		return v, true
	}
	if has("날씨", "기온", "weather", "天気", "気温") {
		return weatherNow(), true
	}
	now := time.Now()
	if has("날짜", "며칠", "몇 일", "몇일", "요일", "date", "what day", "日付", "何日", "曜日") {
		return strings.ReplaceAll(ui("offDate"), "%@", localDate(now)), true
	}
	if has("몇 시", "몇시", "시간", "time", "何時", "時間") {
		return strings.ReplaceAll(ui("offTime"), "%@", localTime(now)), true
	}
	return "", false
}

func localDate(t time.Time) string {
	switch settings.Language {
	case "ko":
		return t.Format("2006년 1월 2일 ") + []string{"일", "월", "화", "수", "목", "금", "토"}[t.Weekday()] + "요일"
	case "ja":
		return t.Format("2006年1月2日") + "(" + []string{"日", "月", "火", "水", "木", "金", "土"}[t.Weekday()] + ")"
	}
	return t.Format("Monday, January 2, 2006")
}

func localTime(t time.Time) string {
	switch settings.Language {
	case "ko":
		if t.Hour() < 12 {
			return "오전 " + t.Format("3:04")
		}
		return "오후 " + t.Format("3:04")
	case "ja":
		return t.Format("15:04")
	}
	return t.Format("3:04 PM")
}

// 키 없이 쓰는 날씨 (IP 로 위치를 찾음). 한 줄: "Seoul: ⛅️ +5°C"
func weatherNow() string {
	u := "https://wttr.in/?format=" + url.QueryEscape("%l: %c %t (%f), %w") + "&lang=" + settings.Language
	req, _ := http.NewRequest("GET", u, nil)
	req.Header.Set("User-Agent", "curl/8") // 브라우저로 보이면 HTML 을 줌
	resp, err := (&http.Client{Timeout: 8 * time.Second}).Do(req)
	if err != nil {
		return ui("offWeatherFail")
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	t := strings.TrimSpace(string(b))
	if resp.StatusCode != 200 || t == "" || strings.Contains(t, "<") {
		return ui("offWeatherFail")
	}
	return t
}

var (
	calcTimes = regexp.MustCompile(`(\d)\s*[xX]\s*(\d)`)
	calcExpr  = regexp.MustCompile(`[\d.,()+\-*/^ ]*\d[\d.,()+\-*/^ ]*[+\-*/^][\d.,()+\-*/^ ]*\d[\d.,()+\-*/^ ]*`)
)

// 글 속의 계산식 (예: "1,200*3+5는?", "(2+3)×4") 을 풀어 "1,200*3+5 = 3,605"
func calcAnswer(q string) (string, bool) {
	norm := strings.NewReplacer("×", "*", "÷", "/").Replace(q)
	norm = calcTimes.ReplaceAllString(norm, "$1*$2")
	expr := strings.TrimSpace(calcExpr.FindString(norm))
	if expr == "" {
		return "", false
	}
	p := calcParser{s: strings.NewReplacer(",", "", " ", "").Replace(expr)}
	v, ok := p.expr()
	if !ok || p.i != len(p.s) || math.IsInf(v, 0) || math.IsNaN(v) {
		return "", false
	}
	return expr + " = " + groupNumber(v), true
}

// 세 자리마다 쉼표, 소수는 8자리까지
func groupNumber(v float64) string {
	s := strconv.FormatFloat(v, 'f', -1, 64)
	if i := strings.IndexByte(s, '.'); i >= 0 && len(s)-i-1 > 8 {
		s = strings.TrimRight(strconv.FormatFloat(v, 'f', 8, 64), "0")
	}
	neg := strings.HasPrefix(s, "-")
	s = strings.TrimPrefix(s, "-")
	whole, frac, _ := strings.Cut(s, ".")
	var b strings.Builder
	for i, r := range whole {
		if i > 0 && (len(whole)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(r)
	}
	out := b.String()
	if frac != "" {
		out += "." + frac
	}
	if neg {
		out = "-" + out
	}
	return out
}

// + - * / ^ 괄호, 단항 마이너스
type calcParser struct {
	s string
	i int
}

func (p *calcParser) peek(c byte) bool { return p.i < len(p.s) && p.s[p.i] == c }

func (p *calcParser) expr() (float64, bool) {
	v, ok := p.term()
	for ok && (p.peek('+') || p.peek('-')) {
		op := p.s[p.i]
		p.i++
		var r float64
		if r, ok = p.term(); op == '+' {
			v += r
		} else {
			v -= r
		}
	}
	return v, ok
}

func (p *calcParser) term() (float64, bool) {
	v, ok := p.power()
	for ok && (p.peek('*') || p.peek('/')) {
		op := p.s[p.i]
		p.i++
		var r float64
		if r, ok = p.power(); op == '*' {
			v *= r
		} else {
			v /= r
		}
	}
	return v, ok
}

func (p *calcParser) power() (float64, bool) {
	b, ok := p.unary()
	if ok && p.peek('^') {
		p.i++
		e, ok2 := p.power()
		return math.Pow(b, e), ok2
	}
	return b, ok
}

func (p *calcParser) unary() (float64, bool) {
	if p.peek('-') {
		p.i++
		v, ok := p.unary()
		return -v, ok
	}
	if p.peek('(') {
		p.i++
		v, ok := p.expr()
		if !ok || !p.peek(')') {
			return 0, false
		}
		p.i++
		return v, true
	}
	st := p.i
	for p.i < len(p.s) && (p.s[p.i] >= '0' && p.s[p.i] <= '9' || p.s[p.i] == '.') {
		p.i++
	}
	v, err := strconv.ParseFloat(p.s[st:p.i], 64)
	return v, err == nil
}
