package main

// Claude Code 가 없는 사람을 위한 다른 AI (Gemini·Groq 무료 키) 연결. 맥판 AIConnect.swift 와 같은 동작.
// 키는 사용자 자신의 것이라 윈도우 자격 증명 관리자에만 두고, 대화는 펫이 바로 API 로 보냄 (도구·웹 검색 없음).
// 작은 안내 창이 화면 오른쪽 위에 항상 위로 떠서, 브라우저에서 키를 만드는 동안에도 옆에 있음.

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

type aiProvider struct {
	id, name, keyPage string
	models            []string // 앞에서부터 시도 (없어졌거나 한도가 찬 모델은 다음으로)
	pattern           *regexp.Regexp
}

var aiProviders = []aiProvider{
	{"gemini", "Gemini", "https://aistudio.google.com/apikey", []string{"gemini-3.8-flash", "gemini-3.5-flash-lite"}, regexp.MustCompile(`^AIza[0-9A-Za-z_\-]{30,}$`)},
	{"groq", "Groq", "https://console.groq.com/keys", []string{"openai/gpt-oss-120b", "llama-3.3-70b-versatile"}, regexp.MustCompile(`^gsk_[0-9A-Za-z]{20,}$`)},
}

func providerByID(id string) *aiProvider {
	for i := range aiProviders {
		if aiProviders[i].id == id {
			return &aiProviders[i]
		}
	}
	return nil
}

// 복사한 글이 어느 서비스의 키 모양인지
func providerForKey(k string) *aiProvider {
	for i := range aiProviders {
		if aiProviders[i].pattern.MatchString(k) {
			return &aiProviders[i]
		}
	}
	return nil
}

// MARK: 자격 증명 관리자 (일반 자격 증명 "ClaudePet AI key/gemini")
type credentialW struct {
	Flags, Type        uint32
	TargetName         *uint16
	Comment            *uint16
	LastWritten        [2]uint32
	CredentialBlobSize uint32
	CredentialBlob     *byte
	Persist            uint32
	AttributeCount     uint32
	Attributes         uintptr
	TargetAlias        *uint16
	UserName           *uint16
}

var (
	pCredWriteW = advapi32.NewProc("CredWriteW")
	pCredReadW  = advapi32.NewProc("CredReadW")
	pCredFree   = advapi32.NewProc("CredFree")
)

func credTarget(id string) *uint16 { return u16("ClaudePet AI key/" + id) }

func aiKey(id string) string {
	var c *credentialW
	if r, _, _ := pCredReadW.Call(ptr(credTarget(id)), 1, 0, uintptr(unsafe.Pointer(&c))); r == 0 || c == nil {
		return ""
	}
	defer pCredFree.Call(uintptr(unsafe.Pointer(c)))
	return string(unsafe.Slice(c.CredentialBlob, c.CredentialBlobSize))
}

func saveAIKey(id, key string) bool {
	b := []byte(key)
	c := credentialW{Type: 1, TargetName: credTarget(id), CredentialBlobSize: uint32(len(b)), CredentialBlob: &b[0], Persist: 2, UserName: u16("ClaudePet")}
	r, _, _ := pCredWriteW.Call(uintptr(unsafe.Pointer(&c)), 0)
	return r != 0
}

// 설정에서 고른 AI 와 그 키 (없으면 Claude Code 를 씀)
func aiCurrent() (*aiProvider, string) {
	p := providerByID(settings.AI)
	if p == nil {
		return nil, ""
	}
	k := aiKey(p.id)
	if k == "" {
		return nil, ""
	}
	return p, k
}

// MARK: 보내기
type aiImage struct{ mime, data string } // data 는 base64
type aiTurn struct {
	role, text string // role: user / assistant
	images     []aiImage
}

const (
	aiOK = iota
	aiBadKey
	aiLimit
	aiOffline
	aiOther
)

func aiErrText(code int, msg string) string {
	switch code {
	case aiBadKey:
		return ui("aiBadKey")
	case aiLimit:
		return ui("aiLimit")
	case aiOffline:
		return ui("aiOffline")
	}
	return msg
}

var aiClient = &http.Client{Timeout: 90 * time.Second}

// shortcut: 답을 다 받은 뒤 한 번에 보여 줌 (스트리밍 아님), 느리다는 말이 나오면 SSE 로
func aiSend(p *aiProvider, key, system string, turns []aiTurn) (string, int) {
	for _, model := range p.models {
		var url string
		var body any
		hdr := map[string]string{"Content-Type": "application/json"}
		if p.id == "gemini" {
			url = "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent"
			hdr["x-goog-api-key"] = key
			var contents []map[string]any
			for _, t := range turns {
				role := "model"
				if t.role == "user" {
					role = "user"
				}
				parts := []map[string]any{{"text": t.text}}
				for _, im := range t.images {
					parts = append(parts, map[string]any{"inline_data": map[string]string{"mime_type": im.mime, "data": im.data}})
				}
				contents = append(contents, map[string]any{"role": role, "parts": parts})
			}
			body = map[string]any{"systemInstruction": map[string]any{"parts": []map[string]string{{"text": system}}}, "contents": contents}
		} else {
			url = "https://api.groq.com/openai/v1/chat/completions"
			hdr["Authorization"] = "Bearer " + key
			msgs := []map[string]string{{"role": "system", "content": system}}
			for _, t := range turns {
				msgs = append(msgs, map[string]string{"role": t.role, "content": t.text})
			}
			body = map[string]any{"model": model, "messages": msgs}
		}
		raw, _ := json.Marshal(body)
		req, _ := http.NewRequest("POST", url, bytes.NewReader(raw))
		for k, v := range hdr {
			req.Header.Set(k, v)
		}
		resp, err := aiClient.Do(req)
		if err != nil {
			return "", aiOffline
		}
		var out struct {
			Error struct {
				Message string `json:"message"`
			} `json:"error"`
			Candidates []struct {
				Content struct {
					Parts []struct {
						Text string `json:"text"`
					} `json:"parts"`
				} `json:"content"`
			} `json:"candidates"`
			Choices []struct {
				Message struct {
					Content string `json:"content"`
				} `json:"message"`
			} `json:"choices"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		resp.Body.Close()
		code, msg := resp.StatusCode, out.Error.Message
		// 모델이 없어졌거나 그 모델 한도가 찼으면 다음 모델로
		if code == 404 || code == 429 || (code == 400 && strings.Contains(strings.ToLower(msg), "model") && !strings.Contains(msg, "API key")) {
			continue
		}
		if code == 401 || code == 403 || strings.Contains(msg, "API key") {
			return "", aiBadKey
		}
		var text string
		for _, c := range out.Candidates {
			for _, pt := range c.Content.Parts {
				text += pt.Text
			}
			break
		}
		if len(out.Choices) > 0 {
			text = out.Choices[0].Message.Content
		}
		if text = strings.TrimSpace(text); text == "" {
			if msg == "" {
				msg = fmt.Sprintf("%s error %d", p.name, code)
			}
			return msg, aiOther
		}
		return text, aiOK
	}
	return "", aiLimit
}

// API 로 보낼 때는 파일 내용을 글에 담아 보냄 (그림·PDF 는 Gemini 만 볼 수 있음)
func inlineFiles(names []string, gemini bool) (string, []aiImage) {
	mimes := map[string]string{"png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "pdf": "application/pdf"}
	var body strings.Builder
	var images []aiImage
	left := 30000 // shortcut: 모두 합쳐 3만 자까지만
	for _, n := range names {
		path := filepath.Join(petDir, filepath.FromSlash(n))
		base := filepath.Base(path)
		b, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		if m, ok := mimes[extOf(path)]; ok {
			if gemini && len(b) < 7_000_000 {
				images = append(images, aiImage{m, base64.StdEncoding.EncodeToString(b)})
			} else {
				body.WriteString("\n[" + ui("aiImageSkip") + ": " + base + "]")
			}
			continue
		}
		t := []rune(string(b))
		t = t[:min(len(t), max(0, left))]
		left -= len(t)
		body.WriteString("\n\n--- " + base + " ---\n" + string(t) + "\n---")
	}
	return ui("readPromptAPI") + " " + ui("clipGuard") + body.String(), images
}

// Claude Code 가 깔려 있는지 (설치 직후엔 이 프로세스의 PATH 가 옛것이라 기본 설치 위치도 봄)
func findClaude() (string, bool) {
	if exe, err := exec.LookPath("claude"); err == nil {
		return exe, true
	}
	exe := filepath.Join(home, ".local", "bin", "claude.exe")
	_, err := os.Stat(exe)
	return exe, err == nil
}

// MARK: 안내 창
const (
	setupChoose = iota
	setupClaude
	setupKey
)

var (
	setupHwnd, setupStatus, setupEdit uintptr
	setupPage                         int
	setupProv                         = &aiProviders[0]
	setupLastClip                     string
	setupStatusAccent                 bool
	setupKids                         []uintptr
	setupTitleFont                    uintptr
)

const setupW = 340

func showSetup(page int) {
	if page == setupKey {
		if p := providerByID(settings.AI); p != nil {
			setupProv = p
		}
	}
	if setupHwnd == 0 {
		k := dpiK
		var wa RECT
		pSystemParametersInfoW.Call(0x30, 0, ptr(&wa), 0) // SPI_GETWORKAREA: 작업 표시줄을 뺀 화면
		w := int(setupW * k)
		setupHwnd, _, _ = pCreateWindowExW.Call(WS_EX_TOPMOST|WS_EX_TOOLWINDOW, ptr(u16("ClaudePetSetup")), ptr(u16(ui("aiMenu"))),
			WS_CAPTION|WS_SYSMENU, uintptr(int(wa.Right)-w-int(20*k)), uintptr(int(wa.Top)+int(20*k)), uintptr(w), uintptr(200), 0, 0, hinst, 0)
		for _, a := range [][2]uint32{{35, clrBg}, {36, clrText}, {33, 2}} {
			v := a[1]
			pDwmSetWindowAttribute.Call(setupHwnd, uintptr(a[0]), ptr(&v), 4)
		}
		pSetTimer.Call(setupHwnd, 1, 500, 0) // 클립보드에 키가 들어왔는지 살핌
	}
	buildSetup(page)
	pShowWindow.Call(setupHwnd, SW_SHOW)
	pSetForegroundWindow.Call(setupHwnd)
}

// 글이 몇 줄로 접히는지 재서 높이 (96 DPI 기준 px)
func textHeight(s string, w int, font uintptr) int {
	dc, _, _ := pGetDC.Call(setupHwnd)
	old, _, _ := pSelectObject.Call(dc, font)
	r := RECT{Right: int32(float64(w) * dpiK)}
	pDrawTextW.Call(dc, ptr(u16(s)), ^uintptr(0), ptr(&r), 0x410) // DT_CALCRECT|DT_WORDBREAK
	pSelectObject.Call(dc, old)
	pReleaseDC.Call(setupHwnd, dc)
	return int(float64(r.Bottom)/dpiK) + 2
}

func buildSetup(page int) {
	for _, h := range setupKids {
		pDestroyWindow.Call(h)
	}
	setupKids, setupPage, setupEdit, setupStatusAccent, setupShift = nil, page, 0, false, 0
	if setupTitleFont == 0 {
		setupTitleFont = makeFont(20, 600, uiFace())
	}
	const m, inner = 18, setupW - 36
	y := 14
	kid := func(h uintptr) uintptr { setupKids = append(setupKids, h); return h }
	label := func(s string, x, w int, font uintptr) {
		h := textHeight(s, w, font)
		l := kid(child("STATIC", s, 0, 0, x, y, w, h, setupHwnd, 0))
		pSendMessageW.Call(l, WM_SETFONT, font, 1)
		y += h + 6
	}
	button := func(s string, id, x, w, h int) {
		kid(child("BUTTON", s, WS_TABSTOP|0x2000, 0, x, y, w, h, setupHwnd, id)) // BS_MULTILINE
		y += h + 10
	}
	step := func(n int, s string) { label(fmt.Sprintf("%d.  %s", n, s), m, inner, uiFont) }
	switch page {
	case setupChoose:
		label(ui("setupTitle"), m, inner, setupTitleFont)
		label(ui("setupChoose"), m, inner, uiFont)
		y += 4
		button(ui("setupClaude")+"\n"+ui("setupClaudeSub"), 401, m, inner, 54)
		button(ui("setupFree")+"\n"+ui("setupFreeSub"), 402, m, inner, 54)
	case setupClaude:
		label(ui("setupClaude"), m, inner, setupTitleFont)
		step(1, ui("setupClaudeStep1Win"))
		button(ui("setupCopyCmdWin"), 411, m+20, inner-20, 30)
		step(2, ui("setupClaudeStep2"))
		step(3, ui("setupClaudeStep3"))
		button(ui("setupDone"), 412, m+20, 140, 30)
	case setupKey:
		label(ui("setupFree"), m, inner, setupTitleFont)
		for i, p := range aiProviders { // 고른 서비스에 ● 표시
			mark := "○ "
			if &aiProviders[i] == setupProv {
				mark = "● "
			}
			kid(child("BUTTON", mark+p.name, WS_TABSTOP, 0, m+i*96, y, 90, 28, setupHwnd, 420+i))
		}
		y += 38
		step(1, ui("setupKeyStep1"))
		button(strings.ReplaceAll(ui("setupOpenPage"), "%@", setupProv.name), 425, m+20, inner-20, 30)
		step(2, ui("setupKeyStep2"+setupProv.name))
		step(3, ui("setupKeyStep3"))
		setupEdit = kid(child("EDIT", "", ES_AUTOHSCROLL|WS_TABSTOP|0x800000, 0, m+20, y, inner-20-76, 28, setupHwnd, 431)) // WS_BORDER
		pSendMessageW.Call(setupEdit, EM_SETCUEBANNER, 1, ptr(u16(ui("setupKeyPlaceholder"))))
		kid(child("BUTTON", ui("setupConnect"), WS_TABSTOP|1, 0, setupW-m-70, y, 70, 28, setupHwnd, 432)) // BS_DEFPUSHBUTTON
		y += 38
	}
	setupStatus = kid(child("STATIC", "", 0, 0, m, y, inner, 0, setupHwnd, 440))
	statusY := y
	if page == setupKey {
		y += 4
		label(ui("setupPrivacy"), m, inner, uiFont)
	}
	if page != setupChoose {
		kid(child("BUTTON", "‹ "+ui("setupBack"), WS_TABSTOP, 0, m, y, 110, 26, setupHwnd, 403))
		y += 36
	}
	setupBottom = y
	setupStatusY = statusY
	resizeSetup(y)
	if page == setupKey { // 이미 키를 복사해 뒀으면 바로 받음
		setupLastClip = ""
		checkClipKey()
	}
}

var setupBottom, setupStatusY int

func resizeSetup(h int) {
	var r RECT
	pGetWindowRect.Call(setupHwnd, ptr(&r))
	var a RECT
	pGetClientRect.Call(setupHwnd, ptr(&a))
	chrome := int(r.Bottom-r.Top) - int(a.Bottom)
	pMoveWindow.Call(setupHwnd, uintptr(r.Left), uintptr(r.Top), uintptr(r.Right-r.Left), uintptr(int(float64(h)*dpiK)+chrome), 1)
}

// 상태 글을 보이고 그만큼 아래를 밀어냄
func setupSay(s string, accent bool) {
	if setupHwnd == 0 {
		return
	}
	setupStatusAccent = accent
	h := 0
	if s != "" {
		h = textHeight(s, setupW-36, uiFont) + 6
	}
	k := dpiK
	pMoveWindow.Call(setupStatus, uintptr(int(18*k)), uintptr(int(float64(setupStatusY)*k)), uintptr(int(float64(setupW-36)*k)), uintptr(int(float64(h)*k)), 1)
	pSetWindowTextW.Call(setupStatus, ptr(u16(s)))
	// 상태 줄 밑의 것들을 그 높이만큼 내림
	for _, c := range setupKids {
		var r RECT
		pGetWindowRect.Call(c, ptr(&r))
		pt := POINT{r.Left, r.Top}
		pScreenToClient.Call(setupHwnd, ptr(&pt))
		if c == setupStatus || int(float64(pt.Y)/k) < setupStatusY {
			continue
		}
		base := pt.Y - int32(setupShift*k)
		pMoveWindow.Call(c, uintptr(pt.X), uintptr(base+int32(float64(h)*k)), uintptr(r.Right-r.Left), uintptr(r.Bottom-r.Top), 1)
	}
	setupShift = float64(h)
	resizeSetup(setupBottom + h)
	pInvalidateRect.Call(setupHwnd, 0, 1)
}

var setupShift float64
var setupChecking bool

// 무료 AI 는 시계가 없어서 지금 날짜·시각을 함께 보냄
func aiSystemPrompt() string {
	now := time.Now()
	return assistantPromptAPI + " The user's local date and time now: " + now.Format("2006-01-02 Monday 15:04") + " (UTC" + now.Format("-07:00") + ")."
}
var pScreenToClient = user32.NewProc("ScreenToClient")

// 키 모양의 글이 클립보드에 새로 들어오면 받아서 바로 확인
func checkClipKey() {
	s := strings.TrimSpace(getClipboard())
	if s == setupLastClip {
		return
	}
	setupLastClip = s
	if p := providerForKey(s); p != nil {
		if p != setupProv { // 그쪽 화면으로 (다시 그린 화면이 클립보드 키를 받아 확인함)
			setupProv = p
			buildSetup(setupKey)
			return
		}
		pSetWindowTextW.Call(setupEdit, ptr(u16(s)))
		connectKey()
	}
}

func connectKey() {
	buf := make([]uint16, 512)
	pGetWindowTextW.Call(setupEdit, ptr(&buf[0]), uintptr(len(buf)))
	k := strings.TrimSpace(syscall.UTF16ToString(buf))
	if k == "" {
		pSetFocus.Call(setupEdit)
		return
	}
	p := providerForKey(k)
	if p == nil {
		p = setupProv
	}
	if setupChecking {
		return
	}
	setupChecking = true
	setupSay(ui("setupChecking"), false)
	go func() {
		_, code := aiSend(p, k, "Reply with the single word OK.", []aiTurn{{role: "user", text: "OK?"}})
		onUI(func() {
			setupChecking = false
			if code == aiOK || code == aiLimit { // 한도가 찼어도 키는 맞음
				if !saveAIKey(p.id, k) {
					setupSay("Couldn't save the key.", true)
					return
				}
				settings.AI = p.id
				settings.save()
				setupDone(p.name)
				return
			}
			if code == aiBadKey {
				setupSay(ui("setupBadKey"), true)
			} else {
				setupSay(aiErrText(code, ""), true)
			}
		})
	}()
}

func setupDone(name string) {
	msg := "✓ " + strings.ReplaceAll(ui("setupConnected"), "%@", name)
	setupSay(msg, true)
	if chatOut != 0 {
		appendChat(msg + "\r\n\r\n")
	}
	h := setupHwnd
	time.AfterFunc(1800*time.Millisecond, func() { pPostMessageW.Call(h, WM_CLOSE, 0, 0) })
}

func setupProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch msg {
	case WM_COMMAND:
		if hiword(wp) != 0 { // BN_CLICKED 만
			break
		}
		switch id := int(loword(wp)); {
		case id == 401:
			buildSetup(setupClaude)
		case id == 402:
			buildSetup(setupKey)
		case id == 403:
			buildSetup(setupChoose)
		case id == 411:
			setClipboard("irm https://claude.ai/install.ps1 | iex")
			exec.Command("rundll32", "url.dll,FileProtocolHandler", "powershell.exe").Start()
			setupSay(ui("setupCopiedWin"), true)
		case id == 412:
			if _, ok := findClaude(); ok {
				settings.AI = ""
				settings.save()
				setupDone("Claude Code")
			} else {
				setupSay(ui("setupNoClaude"), true)
			}
		case id >= 420 && id < 420+len(aiProviders):
			setupProv = &aiProviders[id-420]
			buildSetup(setupKey)
		case id == 425:
			openURL(setupProv.keyPage)
		case id == 432:
			connectKey()
		}
		return 0
	case WM_TIMER:
		if setupPage == setupKey {
			checkClipKey()
		}
		return 0
	case WM_CTLCOLORSTATIC, WM_CTLCOLOREDIT:
		pSetTextColor.Call(wp, clrText)
		if lp == setupStatus && setupStatusAccent {
			pSetTextColor.Call(wp, clrAccent)
		}
		if msg == WM_CTLCOLOREDIT {
			pSetBkColor.Call(wp, clrField)
			return chatField
		}
		pSetBkColor.Call(wp, clrBg)
		return chatBg
	case WM_CLOSE:
		pDestroyWindow.Call(hwnd)
		setupHwnd, setupKids, setupShift = 0, nil, 0
		return 0
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}
