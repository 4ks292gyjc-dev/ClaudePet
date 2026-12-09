//go:build windows

package main

// 창 만들기, 메시지 루프, 전역 훅(키보드·마우스·앞 창 바뀜), 메뉴, 트레이 아이콘, 대화창, 설정 창.

import (
	"bufio"
	"bytes"
	crand "crypto/rand"
	"fmt"
	"encoding/json"
	"math"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	shell32           = syscall.NewLazyDLL("shell32.dll")
	pShellNotifyIconW = shell32.NewProc("Shell_NotifyIconW")
	pLoadIconW        = user32.NewProc("LoadIconW")
	pKillTimer        = user32.NewProc("KillTimer")
	pDragAcceptFiles  = shell32.NewProc("DragAcceptFiles")
	pDragQueryFileW   = shell32.NewProc("DragQueryFileW")
	pDragFinish       = shell32.NewProc("DragFinish")
)

const (
	WS_CAPTION       = 0x00C00000
	WS_SYSMENU       = 0x00080000
	WS_EX_CLIENTEDGE = 0x00000200
	CBS_DROPDOWNLIST = 0x0003
	BS_AUTOCHECKBOX  = 0x0003
	CB_ADDSTRING     = 0x0143
	CB_GETCURSEL     = 0x0147
	CB_SETCURSEL     = 0x014E
	BM_GETCHECK      = 0x00F0
	BM_SETCHECK      = 0x00F1
	WM_TRAY          = WM_APP + 2
	WM_CHATDONE      = WM_APP + 1
	WM_DROPFILES     = 0x0233
)

type NOTIFYICONDATAW struct {
	CbSize           uint32
	HWnd             uintptr
	UID              uint32
	UFlags           uint32
	UCallbackMessage uint32
	HIcon            uintptr
	SzTip            [128]uint16
	DwState          uint32
	DwStateMask      uint32
	SzInfo           [256]uint16
	UVersion         uint32
	SzInfoTitle      [64]uint16
	DwInfoFlags      uint32
	GuidItem         [16]byte
	HBalloonIcon     uintptr
}

var (
	pet         *Pet
	hinst       uintptr
	ignoreUp    bool
	chatHwnd    uintptr
	chatOut     uintptr
	chatIn      uintptr
	chatBtn     uintptr
	chatSession string // 이어 가는 대화의 id (없으면 다음 말에 새로 엶)
	chatFile    bool   // 파일을 읽은 대화라 웹 도구를 끔. 대화창을 닫으면 새 대화로 돌아감
	chatBusy    bool
	chatPlaced  bool
	chatThink   uintptr // "생각하는 중" 줄이 시작하는 글자 위치 (답이 오면 그 자리를 답으로 바꿈)
	chatBg      uintptr
	chatField   uintptr
	chatResults = make(chan chatResult, 8)
	chatCopy    bool // 지금 받는 답을 다 받으면 클립보드에 넣을지
	chatTurns   []aiTurn // 무료 AI 로 이어 가는 대화
	setHwnd     uintptr
	uiFont      uintptr
	dpiK        = 1.0
)

func loword(v uintptr) uint16 { return uint16(v) }
func hiword(v uintptr) uint16 { return uint16(v >> 16) }

func registerClass(name string, proc uintptr, style uint32, bg uintptr) {
	cur, _, _ := pLoadCursorW.Call(0, 32512)
	wc := WNDCLASSEXW{Style: style, WndProc: proc, Instance: hinst, Cursor: cur, Background: bg, ClassName: u16(name)}
	wc.Size = uint32(unsafe.Sizeof(wc))
	pRegisterClassExW.Call(ptr(&wc))
}

func createLayered(w, h int, clickThrough bool) uintptr {
	ex := uintptr(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)
	if clickThrough {
		ex |= WS_EX_TRANSPARENT
	}
	hwnd, _, _ := pCreateWindowExW.Call(ex, ptr(u16("ClaudePetLayer")), ptr(u16("ClaudePet")), WS_POPUP,
		^uintptr(999), ^uintptr(999), uintptr(w), uintptr(h), 0, 0, hinst, 0)
	pShowWindow.Call(hwnd, 4) // SW_SHOWNOACTIVATE
	return hwnd
}

func makeUIFont() {
	if uiFont != 0 {
		pDeleteObject.Call(uiFont)
	}
	uiFont = makeFont(15, 400, uiFace())
}

func uiFace() string {
	if face := map[string]string{"ko": "Malgun Gothic", "ja": "Yu Gothic UI"}[settings.Language]; face != "" {
		return face
	}
	return "Segoe UI"
}

// px 는 96 DPI 기준 글자 높이
func makeFont(px float64, weight int, face string) uintptr {
	f, _, _ := pCreateFontW.Call(uintptr(-int(px*dpiK)), 0, 0, 0, uintptr(weight), 0, 0, 0, 1, 0, 0, 5, 0, ptr(u16(face)))
	return f
}

func child(class, text string, style uintptr, ex uintptr, x, y, w, h int, parent uintptr, id int) uintptr {
	k := dpiK
	hwnd, _, _ := pCreateWindowExW.Call(ex, ptr(u16(class)), ptr(u16(text)), WS_CHILD|WS_VISIBLE|style,
		uintptr(int(float64(x)*k)), uintptr(int(float64(y)*k)), uintptr(int(float64(w)*k)), uintptr(int(float64(h)*k)),
		parent, uintptr(id), hinst, 0)
	pSendMessageW.Call(hwnd, WM_SETFONT, uiFont, 1)
	return hwnd
}

// MARK: 실행
func run(openSettings bool) {
	hinst, _, _ = pGetModuleHandleW.Call(0)
	if d, _, _ := pGetDpiForSystem.Call(); d != 0 {
		dpiK = float64(d) / 96
	}
	makeUIFont()
	registerClass("ClaudePetLayer", syscall.NewCallback(layerProc), CS_DBLCLKS, 0)
	chatBg, _, _ = pCreateSolidBrush.Call(clrBg)
	chatField, _, _ = pCreateSolidBrush.Call(clrField)
	registerClass("ClaudePetChat", syscall.NewCallback(chatProc), 0, chatBg)
	registerClass("ClaudePetSettings", syscall.NewCallback(settingsProc), 0, 6)
	registerClass("ClaudePetGuide", syscall.NewCallback(guideProc), 0, 6)
	registerClass("ClaudePetWhatsNew", syscall.NewCallback(whatsNewProc), 0, chatBg)
	registerClass("ClaudePetSetup", syscall.NewCallback(setupProc), 0, chatBg)

	p := &Pet{dir: 1, speed: 60, lastTime: time.Now()}
	pet = p
	p.updateScreen()
	p.S = clamp(p.screenH/1000, 0.7, 2)
	p.applySize()
	p.x = rnd(0.2, 0.8) * p.screenW
	p.y = p.topLimit + p.spriteH() + 10
	switch h := time.Now().Hour(); {
	case h < 5:
		p.talk("night", 150)
	case h < 12:
		p.talk("morning", 150)
	case h < 18:
		p.talk("afternoon", 150)
	default:
		p.talk("evening", 150)
	}
	ms, _, _ := pGetDoubleClickTime.Call()
	p.dblTicks = max(10, int(ms)*60/1000)
	p.refreshWorld()

	pSetTimer.Call(p.hwnd, 1, 15, 0)
	pSetTimer.Call(p.hwnd, 2, 15*1000, 0)
	pSetTimer.Call(p.hwnd, 3, 6*3600*1000, 0)
	pSetWindowsHookExW.Call(WH_KEYBOARD_LL, syscall.NewCallback(keyboardHook), hinst, 0)
	pSetWindowsHookExW.Call(WH_MOUSE_LL, syscall.NewCallback(mouseHook), hinst, 0)
	pSetWinEventHook.Call(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, 0, syscall.NewCallback(foregroundHook), 0, 0, 0)
	trayIcon(0) // NIM_ADD
	if openSettings {
		showSettings()
	}
	// 처음 실행이면 가이드 위치를 알려 주고 설정 파일을 만들어 둠
	clearInbox() // 지난번에 읽으려고 복사해 둔 파일
	// 업데이트하고 처음 켰으면 새 기능 소개
	if slices.Contains(os.Args[1:], "--whats-new") || (!firstRun && whatsNewDue(settings.LastVersion)) {
		showWhatsNew()
	}
	// 처음 설치하고 켰으면 모든 기능 소개
	if slices.Contains(os.Args[1:], "--welcome") || firstRun {
		showWelcome()
	}
	if firstRun {
		p.say(line("firstRun", ""), 400)
	}
	if firstRun || settings.LastVersion != version {
		settings.LastVersion = version
		settings.save()
	}

	var m MSG
	for {
		r, _, _ := pGetMessageW.Call(ptr(&m), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		if chatHwnd != 0 {
			if d, _, _ := pIsDialogMessageW.Call(chatHwnd, ptr(&m)); d != 0 {
				continue
			}
		}
		if setHwnd != 0 {
			if d, _, _ := pIsDialogMessageW.Call(setHwnd, ptr(&m)); d != 0 {
				continue
			}
		}
		pTranslateMessage.Call(ptr(&m))
		pDispatchMessageW.Call(ptr(&m))
	}
	trayIcon(2) // NIM_DELETE
}

// 크기 설정 반영: 도트 크기와 그릴 판을 다시 만듦
func (p *Pet) applySize() {
	p.U = math.Max(3, math.Round(5*p.S*settings.Size))
	w := int(300 * p.S * math.Max(1, settings.Size))
	h := int(170 * p.S * math.Max(1, settings.Size))
	if p.hwnd == 0 {
		p.hwnd = createLayered(w, h, false)
		pDragAcceptFiles.Call(p.hwnd, 1) // 파일을 펫 위에 떨어뜨리면 변환 메뉴 (convert.go)
	}
	if p.surf == nil || p.surf.w != w || p.surf.h != h {
		if p.surf != nil {
			p.surf.free()
		}
		p.surf = newSurface(p.hwnd, w, h)
		p.W, p.H = w, h
	}
}

func (p *Pet) applySettings() {
	p.applySize()
	setLaunchAtLogin(settings.LaunchAtLogin)
	if !settings.ClaudeReactions {
		p.mood = moodIdle
	}
	makeUIFont()
	if chatHwnd != 0 {
		pSetWindowTextW.Call(chatHwnd, ptr(u16(ui("chatTitle"))))
		pSetWindowTextW.Call(chatBtn, ptr(u16(ui("send"))))
		for _, h := range []uintptr{chatOut, chatIn, chatBtn} {
			pSendMessageW.Call(h, WM_SETFONT, uiFont, 1)
		}
	}
}

func trayIcon(op uintptr) {
	nid := NOTIFYICONDATAW{HWnd: pet.hwnd, UID: 1, UFlags: 1 | 2 | 4, UCallbackMessage: WM_TRAY}
	nid.CbSize = uint32(unsafe.Sizeof(nid))
	nid.HIcon, _, _ = pLoadIconW.Call(0, 32512)
	copy(nid.SzTip[:], syscall.StringToUTF16("ClaudePet"))
	pShellNotifyIconW.Call(op, ptr(&nid))
}

// MARK: 펫 창 메시지
func layerProc(hwnd, msg, wp, lp uintptr) uintptr {
	if pet == nil || hwnd != pet.hwnd {
		r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
		return r
	}
	switch msg {
	case WM_TIMER:
		switch wp {
		case 1:
			pet.tick()
		case 2: // 시작 15초 뒤 한 번
			pKillTimer.Call(hwnd, 2)
			checkUpdate(false)
		case 3: // 6시간마다
			checkUpdate(false)
		}
		return 0
	case WM_UPDATE:
		runUIEvents()
		return 0
	case WM_LBUTTONDOWN:
		pSetCapture.Call(hwnd)
		pet.mouseDown()
		return 0
	case WM_MOUSEMOVE:
		pet.mouseMove()
		return 0
	case WM_LBUTTONUP:
		pReleaseCapture.Call()
		if ignoreUp {
			ignoreUp = false
			pet.pressed = false
			return 0
		}
		pet.mouseUp()
		return 0
	case WM_DROPFILES:
		n, _, _ := pDragQueryFileW.Call(wp, 0xFFFFFFFF, 0, 0)
		var files []string
		for i := uintptr(0); i < n; i++ {
			buf := make([]uint16, 32768)
			pDragQueryFileW.Call(wp, i, ptr(&buf[0]), uintptr(len(buf)))
			files = append(files, syscall.UTF16ToString(buf))
		}
		pDragFinish.Call(wp)
		pet.dropped(files)
		return 0
	case WM_LBUTTONDBLCLK:
		ignoreUp = true
		pet.doubleClick()
		return 0
	case WM_RBUTTONUP:
		showMenu()
		return 0
	case WM_TRAY:
		if lp == WM_RBUTTONUP || lp == WM_LBUTTONUP {
			showMenu()
		}
		return 0
	case WM_POWERBROADCAST:
		if wp == PBT_APMRESUMEAUTOMATIC {
			pet.lastInputTick = pet.t
			pet.wake()
			pet.talk("back", 120)
		}
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}

func keyboardHook(code, wp, lp uintptr) uintptr {
	if int32(code) >= 0 && (wp == WM_KEYDOWN || wp == WM_SYSKEYDOWN) && pet != nil {
		k := (*KBDLLHOOKSTRUCT)(unsafe.Pointer(lp))
		pet.onKey(k.VkCode)
	}
	r, _, _ := pCallNextHookEx.Call(0, code, wp, lp)
	return r
}

func mouseHook(code, wp, lp uintptr) uintptr {
	if int32(code) >= 0 && pet != nil {
		switch wp {
		case WM_LBUTTONDOWN:
			pet.onGlobalClick()
		case WM_MOUSEWHEEL:
			m := (*MSLLHOOKSTRUCT)(unsafe.Pointer(lp))
			pet.onScroll(float64(int16(m.MouseData >> 16)))
		}
	}
	r, _, _ := pCallNextHookEx.Call(0, code, wp, lp)
	return r
}

func foregroundHook(_, _, hwnd, _, _, _, _ uintptr) uintptr {
	if pet != nil && hwnd != 0 {
		pet.onAppActivated(hwnd)
	}
	return 0
}

// MARK: 메뉴
func showMenu() {
	p := pet
	m, _, _ := pCreatePopupMenu.Call()
	add := func(id int, text string) { pAppendMenuW.Call(m, MF_STRING, uintptr(id), ptr(u16(text))) }
	if availableUpdate != nil {
		add(8, "⬆ "+strings.ReplaceAll(ui("updateTo"), "%@", "v"+availableUpdate.Version))
		pAppendMenuW.Call(m, MF_SEPARATOR, 0, 0)
	}
	add(1, ui("chat"))
	// 클립보드 정리: 요약 / 번역 / 다듬기 / 맞춤법
	sub, _, _ := pCreatePopupMenu.Call()
	for i, k := range clipKinds {
		pAppendMenuW.Call(sub, MF_STRING, uintptr(21+i), ptr(u16(ui("clip"+k))))
	}
	pAppendMenuW.Call(m, 0x10, sub, ptr(u16("📋 "+ui("clip")))) // MF_POPUP (하위 메뉴는 m 과 함께 지워짐)
	add(2, ui("feed"))
	add(3, ui("dance"))
	add(4, ui("explore"))
	if p.act == actSleep {
		add(5, ui("wake"))
	} else {
		add(5, ui("sleep"))
	}
	pAppendMenuW.Call(m, MF_SEPARATOR, 0, 0)
	add(13, "🤖 "+ui("aiMenu"))
	add(10, "📖 "+ui("guide"))
	add(12, "👋 "+ui("welcome"))
	if whatsNewSlides() != nil {
		add(11, "✨ "+ui("whatsNew"))
	}
	add(6, ui("settings"))
	add(9, ui("checkUpdates"))
	pAppendMenuW.Call(m, MF_STRING|1, 0, ptr(u16(strings.ReplaceAll(ui("version"), "%@", version)))) // MF_GRAYED
	add(7, ui("quit"))
	var pt POINT
	pGetCursorPos.Call(ptr(&pt))
	pSetForegroundWindow.Call(p.hwnd)
	id, _, _ := pTrackPopupMenu.Call(m, TPM_RETURNCMD|TPM_RIGHTBUTTON, uintptr(pt.X), uintptr(pt.Y), 0, p.hwnd, 0)
	pDestroyMenu.Call(m)
	switch id {
	case 1:
		p.openChat()
	case 2:
		p.feed()
	case 3:
		if p.ground != nil {
			p.act = actDance
			p.actUntil = p.t + secs(3, 5)
			p.talk("dance", 120)
		}
	case 4:
		if p.ground != nil {
			p.explore(*p.ground)
			p.talk("explore", 70)
		}
	case 5:
		if p.act == actSleep {
			p.lastInputTick = p.t
			p.wake()
		} else if p.ground != nil {
			p.act = actSleep
			p.talk("sleep", 60)
		}
	case 6:
		showSettings()
	case 7:
		pPostQuitMessage.Call(0)
	case 8:
		installUpdate()
	case 9:
		checkUpdate(true)
	case 10:
		showGuide()
	case 11:
		showWhatsNew()
	case 12:
		showWelcome()
	case 13:
		showSetup(setupChoose)
	case 21, 22, 23, 24:
		p.clip(clipKinds[id-21])
	}
}

// MARK: 대화창
func (p *Pet) openChat() {
	k := dpiK
	w, h := int(380*k), int(330*k)
	if chatHwnd == 0 {
		chatHwnd, _, _ = pCreateWindowExW.Call(WS_EX_TOPMOST, ptr(u16("ClaudePetChat")), ptr(u16(ui("chatTitle"))),
			WS_OVERLAPPEDWINDOW&^WS_MAXIMIZEBOX, 0, 0, uintptr(w), uintptr(h), 0, 0, hinst, 0)
		// Win11: 제목줄을 본문과 같은 아이보리로, 모서리 둥글게 (그 전 버전에선 무시됨)
		for _, a := range [][2]uint32{{35, clrBg}, {36, clrText}, {33, 2}} {
			v := a[1]
			pDwmSetWindowAttribute.Call(chatHwnd, uintptr(a[0]), ptr(&v), 4)
		}
		chatOut = child("EDIT", "", WS_VSCROLL|ES_MULTILINE|ES_READONLY|ES_AUTOVSCROLL, 0, 8, 8, 340, 240, chatHwnd, 10)
		chatIn = child("EDIT", "", ES_AUTOHSCROLL|WS_TABSTOP, 0, 8, 256, 270, 26, chatHwnd, 11)
		chatBtn = child("BUTTON", ui("send"), BS_OWNERDRAW|WS_TABSTOP, 0, 284, 256, 64, 26, chatHwnd, 1)
		appendChat(ui("chatHello") + "\n" + ui("chatHint") + "\n\n")
		layoutChat()
	}
	cue := "chatPlaceholder"
	if p, _ := aiCurrent(); p != nil {
		cue = "chatPlaceholderAI"
	}
	pSendMessageW.Call(chatIn, EM_SETCUEBANNER, 1, ptr(u16(ui(cue))))
	// 처음 열 때만 펫 근처에 둠. 그 뒤엔 사용자가 옮긴 자리 유지 (펫을 누를 때마다 순간이동하던 문제)
	if !chatPlaced {
		x := clamp(p.x-float64(w)/2, 0, p.screenW-float64(w))
		y := clamp(p.y-p.spriteH()-float64(h)-20, p.topLimit, p.floorY-float64(h))
		pMoveWindow.Call(chatHwnd, uintptr(int(x)), uintptr(int(y)), uintptr(w), uintptr(h), 1)
		chatPlaced = true
	}
	pShowWindow.Call(chatHwnd, SW_SHOW)
	pSetForegroundWindow.Call(chatHwnd)
	pSetFocus.Call(chatIn)
	p.talk("chat", 60)
}

func layoutChat() {
	var r RECT
	pGetClientRect.Call(chatHwnd, ptr(&r))
	m, bh, bw := int(14*dpiK), int(40*dpiK), int(64*dpiK)
	W, H := int(r.Right), int(r.Bottom)
	pad, eh := int(16*dpiK), int(20*dpiK) // 둥근 입력칸 안쪽 여백, 글줄 높이
	pMoveWindow.Call(chatOut, uintptr(m+4), uintptr(m), uintptr(W-2*m-4), uintptr(H-3*m-bh), 1)
	pMoveWindow.Call(chatIn, uintptr(m+pad), uintptr(H-m-bh+(bh-eh)/2), uintptr(W-2*m-pad-bw-8), uintptr(eh), 1)
	pMoveWindow.Call(chatBtn, uintptr(W-m-bw-6), uintptr(H-m-bh+6), uintptr(bw), uintptr(bh-12), 1)
	pInvalidateRect.Call(chatHwnd, 0, 1)
}

// 입력칸 뒤의 흰 캡슐 (테두리는 연한 베이지)
func paintChat(hwnd uintptr) {
	var ps PAINTSTRUCT
	dc, _, _ := pBeginPaint.Call(hwnd, ptr(&ps))
	var r RECT
	pGetClientRect.Call(hwnd, ptr(&r))
	m, bh := int32(14*dpiK), int32(40*dpiK)
	pen, _, _ := pCreatePen.Call(0, 1, clrLine)
	op, _, _ := pSelectObject.Call(dc, pen)
	ob, _, _ := pSelectObject.Call(dc, chatField)
	pRoundRect.Call(dc, uintptr(m), uintptr(r.Bottom-m-bh), uintptr(r.Right-m), uintptr(r.Bottom-m), uintptr(bh), uintptr(bh))
	pSelectObject.Call(dc, op)
	pSelectObject.Call(dc, ob)
	pDeleteObject.Call(pen)
	pEndPaint.Call(hwnd, ptr(&ps))
}

// 보내기 버튼: 테라코타 알약 + 흰 글씨 (보내는 중엔 옅게)
func drawSend(d *DRAWITEMSTRUCT) {
	c := uint32(clrAccent)
	if chatBusy {
		c = clrAccentDim
	}
	pFillRect.Call(d.Hdc, ptr(&d.Item), chatField)
	br, _, _ := pCreateSolidBrush.Call(uintptr(c))
	pen, _, _ := pCreatePen.Call(0, 1, uintptr(c))
	ob, _, _ := pSelectObject.Call(d.Hdc, br)
	op, _, _ := pSelectObject.Call(d.Hdc, pen)
	h := d.Item.Bottom - d.Item.Top
	pRoundRect.Call(d.Hdc, uintptr(d.Item.Left), uintptr(d.Item.Top), uintptr(d.Item.Right), uintptr(d.Item.Bottom), uintptr(h), uintptr(h))
	pSelectObject.Call(d.Hdc, ob)
	pSelectObject.Call(d.Hdc, op)
	pDeleteObject.Call(br)
	pDeleteObject.Call(pen)
	pSetBkMode.Call(d.Hdc, 1)
	pSetTextColor.Call(d.Hdc, 0xFFFFFF)
	pSelectObject.Call(d.Hdc, uiFont)
	t := u16(ui("send"))
	pDrawTextW.Call(d.Hdc, ptr(t), ^uintptr(0), ptr(&d.Item), 0x25) // DT_CENTER|DT_VCENTER|DT_SINGLELINE
}

func appendChat(s string) {
	s = strings.ReplaceAll(strings.ReplaceAll(s, "\r\n", "\n"), "\n", "\r\n")
	n, _, _ := pGetWindowTextLengthW.Call(chatOut)
	pSendMessageW.Call(chatOut, EM_SETSEL, n, n)
	pSendMessageW.Call(chatOut, EM_REPLACESEL, 0, ptr(u16(s)))
}

func sendChat() {
	buf := make([]uint16, 8192)
	pGetWindowTextW.Call(chatIn, ptr(&buf[0]), uintptr(len(buf)))
	msg := strings.TrimSpace(syscall.UTF16ToString(buf))
	if msg == "" || chatBusy {
		return
	}
	pSetWindowTextW.Call(chatIn, ptr(u16("")))
	ask(msg, msg, modeChat)
}

type chatResult struct {
	text string
	ok   bool // claude 가 잘 끝났는지 (안내·오류 문구는 클립보드에 넣지 않음)
}

// 일에 따라 도구를 나눠서, 남이 쓴 글(복사한 글·놓은 파일)에 숨은 지시가 있어도 그 내용을 웹으로 내보낼 길이 없게 함
const (
	modeChat = iota // 웹 검색·가져오기만
	modeClip        // 도구 없이 한 번만 (대화 기록에도 안 남김), 답을 클립보드에 넣음
	modeFile        // 새 대화를 열고 펫 폴더 안 파일 읽기(Read)만. 그 대화가 이어지는 동안 웹은 꺼짐
)

// shown: 대화 기록에 보일 내 말, prompt: Claude 에게 실제로 보낼 글
func ask(shown, prompt string, mode int) {
	if chatBusy {
		return
	}
	if mode == modeFile { // 파일은 새 대화에서 (앞의 대화 내용과 섞이지 않게)
		resetChat()
		chatFile = true
	}
	chatCopy = mode == modeClip
	if p, key := aiCurrent(); p != nil { // 무료 AI 로 바로 (웹 검색은 일반 대화만, 클립보드·파일 대화는 남의 글이 섞여 있어서 끔)
		appendChat("› " + shown + "\r\n\r\n")
		chatThink, _, _ = pGetWindowTextLengthW.Call(chatOut)
		appendChat("● " + ui("chatThinking"))
		chatBusy = true
		pInvalidateRect.Call(chatBtn, 0, 1)
		var history []aiTurn
		if mode != modeClip {
			history = append(history, chatTurns...)
		}
		history = append(history, aiTurn{role: "user", text: prompt})
		go func() {
			s, code := aiSend(key, "", history, mode == modeChat && !chatFile)
			onUI(func() {
				if code == aiOK && mode != modeClip {
					chatTurns = append(history, aiTurn{role: "assistant", text: s})
				}
				if code == aiBadKey {
					showSetup(setupKey)
				}
			})
			chatResults <- chatResult{stripMarkdown(aiErrText(code, s)), code == aiOK}
			pPostMessageW.Call(chatHwnd, WM_CHATDONE, 0, 0)
		}()
		return
	}
	var sess []string
	fresh := false
	switch {
	case mode == modeClip:
		sess = []string{"--no-session-persistence"}
	case chatSession != "":
		sess = []string{"--resume", chatSession}
	default:
		chatSession, fresh = newUUID(), true
		sess = []string{"--session-id", chatSession}
	}
	tools := []string{"--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch", "WebFetch"}
	if mode == modeClip {
		tools = []string{"--tools", ""}
	} else if chatFile {
		tools = []string{"--tools", "Read"}
	}
	appendChat("› " + shown + "\r\n\r\n")
	chatThink, _, _ = pGetWindowTextLengthW.Call(chatOut)
	appendChat("● " + ui("chatThinking"))
	chatBusy = true
	pInvalidateRect.Call(chatBtn, 0, 1)
	go func() {
		s, ok := runClaude(prompt, append(sess, tools...))
		if _, found := findClaude(); !found { // Claude Code 가 없음 → 고르는 안내 창
			onUI(func() { showSetup(setupChoose) })
		}
		if !ok && fresh { // 첫 말이 실패하면 그 id 의 대화가 안 생겼으니 다음 말에 새로 엶
			onUI(func() { chatSession = "" })
		}
		chatResults <- chatResult{stripMarkdown(s), ok}
		pPostMessageW.Call(chatHwnd, WM_CHATDONE, 0, 0)
	}()
}

// 답 자리(chatThink 부터 끝까지)를 새 글로 바꿈
func setReply(s string) {
	n, _, _ := pGetWindowTextLengthW.Call(chatOut)
	pSendMessageW.Call(chatOut, EM_SETSEL, chatThink, n)
	pSendMessageW.Call(chatOut, EM_REPLACESEL, 0, ptr(u16("")))
	appendChat("● " + s)
}

var mdLink = regexp.MustCompile(`\[([^\]]+)\]\([^)]+\)`)

// 대화 기록은 일반 글상자라 마크다운 링크·굵게를 글자만 남김
func stripMarkdown(s string) string {
	return strings.ReplaceAll(mdLink.ReplaceAllString(s, "$1"), "**", "")
}

// 지난 대화를 지우고 처음부터
func resetChat() {
	chatSession, chatFile, chatTurns = "", false, nil
	if chatOut != 0 {
		pSetWindowTextW.Call(chatOut, ptr(u16("")))
		appendChat(ui("chatHello") + "\n" + ui("chatHint") + "\n\n")
	}
}

func newUUID() string {
	b := make([]byte, 16)
	_, _ = crand.Read(b)
	b[6], b[8] = b[6]&0x0f|0x40, b[8]&0x3f|0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

// extra: 대화 이어 가기·도구 인자. 두 번째 값은 claude 가 잘 끝났는지
func runClaude(msg string, extra []string) (string, bool) {
	exe, found := findClaude()
	if !found { // Claude Code 가 없음 → 오류 문구 대신 안내
		return ui("needClaudeWin"), false
	}
	args := append([]string{"-p"}, extra...)
	// 도구는 ask 의 mode 대로. Read 는 작업 폴더인 펫 폴더 안만 묻지 않고 읽고, 밖은 권한이 없어 막힘.
	// 다른 도구가 있으면 Bash curl 을 시도하다 막히거나 하위 에이전트를 띄워 느려짐.
	// 빠르게: haiku 모델, MCP 서버·설정 안 불러옴. 답은 stream-json 으로 받아 써지는 대로 보여 줌.
	// 메시지는 표준 입력으로 넘김 (명령줄 길이 제한 3만 자를 넘는 긴 글도 됨).
	args = append(args, "--model", "haiku", "--strict-mcp-config", "--setting-sources", "",
		"--output-format", "stream-json", "--include-partial-messages", "--verbose",
		"--append-system-prompt", assistantPrompt)
	cmd := exec.Command(exe, args...)
	cmd.Dir = petDir // 펫 대화는 이 폴더의 세션으로 분리
	cmd.Stdin = strings.NewReader(msg)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
	var errb bytes.Buffer
	cmd.Stderr = &errb
	stdout, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		return "Couldn't run claude: " + err.Error(), false
	}
	var result, streamed string
	authFailed := false
	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 1<<20), 16<<20)
	for sc.Scan() {
		var ev struct {
			Type   string
			Error  string
			Result string
			Event  struct {
				ContentBlock struct{ Type string } `json:"content_block"`
				Delta        struct{ Text string }
			}
		}
		if json.Unmarshal(sc.Bytes(), &ev) != nil {
			continue
		}
		if ev.Error == "authentication_failed" { // 로그인 안 됨
			authFailed = true
		}
		switch {
		case ev.Type == "result":
			result = ev.Result
		case ev.Event.ContentBlock.Type == "tool_use":
			streamed = ""
			onUI(func() { setReply(ui("chatSearching")) })
		case ev.Event.Delta.Text != "":
			streamed += ev.Event.Delta.Text
			s := streamed
			onUI(func() { setReply(s) })
		}
	}
	runErr := cmd.Wait()
	if authFailed {
		return ui("needLogin"), false
	}
	ok := runErr == nil
	if s := strings.TrimSpace(result); s != "" {
		return s, ok
	}
	if s := strings.TrimSpace(streamed); s != "" {
		return s, ok
	}
	if s := strings.TrimSpace(errb.String()); s != "" {
		return s, false
	}
	if runErr != nil {
		return "Couldn't run claude: " + runErr.Error(), false
	}
	return "", ok
}

func chatProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch msg {
	case WM_SIZE:
		if chatBtn != 0 {
			layoutChat()
		}
		return 0
	case WM_COMMAND:
		if loword(wp) == 1 {
			sendChat()
			return 0
		}
	case WM_CHATDONE:
		for {
			select {
			case r := <-chatResults:
				s := r.text
				if chatCopy && r.ok && s != "" && setClipboard(s) {
					s += "\n\n✓ " + ui("clipCopied")
				}
				chatCopy = false
				setReply(s + "\n\n")
				chatBusy = false
				pInvalidateRect.Call(chatBtn, 0, 1)
				continue
			default:
			}
			break
		}
		return 0
	case WM_CLOSE:
		pShowWindow.Call(hwnd, SW_HIDE)
		if chatFile && !chatBusy { // 파일 대화는 닫으면 끝 (다시 열면 웹 검색이 되는 새 대화)
			resetChat()
		}
		return 0
	case WM_PAINT:
		paintChat(hwnd)
		return 0
	case WM_DRAWITEM:
		drawSend((*DRAWITEMSTRUCT)(unsafe.Pointer(lp)))
		return 1
	case WM_CTLCOLOREDIT, WM_CTLCOLORSTATIC: // 입력칸은 흰 캡슐 위, 대화 기록은 아이보리 위
		pSetTextColor.Call(wp, clrText)
		if lp == chatIn {
			pSetBkColor.Call(wp, clrField)
			return chatField
		}
		pSetBkColor.Call(wp, clrBg)
		return chatBg
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}

// 대화창 색 (COLORREF 는 0x00BBGGRR). Claude 앱 같은 아이보리·테라코타.
// shortcut: 라이트 톤만 있음, 윈도우 다크 모드 대응이 필요해지면 여기 두 벌로 나눔
const (
	clrBg             = 0xF5F9FA // #FAF9F5
	clrField          = 0xFFFFFF
	clrText           = 0x272A2B // #2B2A27
	clrLine           = 0xD6E1E5 // #E5E1D6
	clrAccent         = 0x5777D9 // #D97757
	clrAccentDim      = 0xB8C9F0
	WM_PAINT          = 0x000F
	WM_DRAWITEM       = 0x002B
	WM_CTLCOLOREDIT   = 0x0133
	WM_CTLCOLORSTATIC = 0x0138
	BS_OWNERDRAW      = 0x000B
	EM_SETCUEBANNER   = 0x1501
)

// MARK: 설정 창
var sizes = []float64{0.75, 1, 1.5, 2}
var gravities = []float64{0.6, 1, 1.6}

func indexOf[T comparable](list []T, v T, def int) int {
	for i, x := range list {
		if x == v {
			return i
		}
	}
	return def
}

func showSettings() {
	if setHwnd != 0 {
		pDestroyWindow.Call(setHwnd)
		setHwnd = 0
	}
	k := dpiK
	w, h := int(420*k), int(545*k)
	setHwnd, _, _ = pCreateWindowExW.Call(WS_EX_TOPMOST, ptr(u16("ClaudePetSettings")), ptr(u16(ui("settingsTitle"))),
		WS_CAPTION|WS_SYSMENU, uintptr(int(pet.screenW)/2-w/2), uintptr(int(pet.screenH)/2-h/2), uintptr(w), uintptr(h), 0, 0, hinst, 0)

	type combo struct {
		label string
		items []string
		sel   int
	}
	langNames := []string{}
	langSel := 0
	for i, l := range languages {
		langNames = append(langNames, l[1])
		if l[0] == settings.Language {
			langSel = i
		}
	}
	tr := func(keys ...string) []string {
		out := make([]string, len(keys))
		for i, k := range keys {
			out[i] = ui(k)
		}
		return out
	}
	combos := []combo{
		{ui("language"), langNames, langSel},
		{ui("size"), tr("small", "medium", "large", "huge"), indexOf(sizes, settings.Size, 1)},
		{ui("activity"), tr("calm", "normal", "hyper"), settings.Activity},
		{ui("gravity"), tr("low", "normal", "high"), indexOf(gravities, settings.Gravity, 1)},
		{ui("talk"), tr("off", "quiet", "normal", "chatty"), settings.Talk},
		{ui("color"), tr(colorOrder...), indexOf(colorOrder, settings.Color, 0)},
	}
	y := 16
	for i, c := range combos {
		child("STATIC", c.label, 0, 0, 16, y+4, 130, 24, setHwnd, 0)
		cb := child("COMBOBOX", "", CBS_DROPDOWNLIST|WS_VSCROLL|WS_TABSTOP, 0, 160, y, 220, 200, setHwnd, 101+i)
		for _, it := range c.items {
			pSendMessageW.Call(cb, CB_ADDSTRING, 0, ptr(u16(it)))
		}
		pSendMessageW.Call(cb, CB_SETCURSEL, uintptr(c.sel), 0)
		y += 34
	}
	y += 8
	checks := []struct {
		label string
		on    bool
	}{
		{ui("followCursor"), settings.FollowCursor},
		{ui("reactTyping"), settings.ReactTyping},
		{ui("reactApps"), settings.ReactApps},
		{ui("claudeReactions"), settings.ClaudeReactions},
		{ui("launchAtLogin"), settings.LaunchAtLogin},
		{ui("showFullScreen"), settings.ShowInFullScreen},
	}
	for i, c := range checks {
		b := child("BUTTON", c.label, BS_AUTOCHECKBOX|WS_TABSTOP, 0, 16, y, 370, 24, setHwnd, 201+i)
		if c.on {
			pSendMessageW.Call(b, BM_SETCHECK, 1, 0)
		}
		y += 28
	}
	y += 10
	child("BUTTON", ui("installHooks"), WS_TABSTOP, 0, 16, y, 230, 30, setHwnd, 301)
	child("STATIC", "", 0, 0, 256, y+6, 150, 24, setHwnd, 302)
	y += 40
	child("BUTTON", "📖 "+ui("guide"), WS_TABSTOP, 0, 16, y, 230, 30, setHwnd, 303)
	pShowWindow.Call(setHwnd, SW_SHOW)
	pSetForegroundWindow.Call(setHwnd)
}

func settingsProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch msg {
	case WM_COMMAND:
		id, code := int(loword(wp)), hiword(wp)
		switch {
		case id >= 101 && id <= 106 && code == 1: // CBN_SELCHANGE
			i, _, _ := pSendMessageW.Call(lp, CB_GETCURSEL, 0, 0)
			switch id {
			case 101:
				settings.Language = languages[i][0]
			case 102:
				settings.Size = sizes[i]
			case 103:
				settings.Activity = int(i)
			case 104:
				settings.Gravity = gravities[i]
			case 105:
				settings.Talk = int(i)
			case 106:
				settings.Color = colorOrder[i]
			}
			settings.save()
			pet.applySettings()
			if id == 101 { // 언어를 바꾸면 창 글자도 새로
				pPostMessageW.Call(hwnd, WM_APP+3, 0, 0)
			}
			return 0
		case id >= 201 && id <= 206 && code == 0: // BN_CLICKED
			on, _, _ := pSendMessageW.Call(lp, BM_GETCHECK, 0, 0)
			v := on == 1
			switch id {
			case 201:
				settings.FollowCursor = v
			case 202:
				settings.ReactTyping = v
			case 203:
				settings.ReactApps = v
			case 204:
				settings.ClaudeReactions = v
			case 205:
				settings.LaunchAtLogin = v
			case 206:
				settings.ShowInFullScreen = v
			}
			settings.save()
			pet.applySettings()
			return 0
		case id == 303 && code == 0:
			showGuide()
			return 0
		case id == 301 && code == 0:
			msg := ui("hooksDone")
			if err := editHooks(true); err != nil {
				msg = err.Error()
			}
			var st uintptr
			// 302 상태 글자 찾기
			st, _, _ = user32.NewProc("GetDlgItem").Call(hwnd, 302)
			pSetWindowTextW.Call(st, ptr(u16(msg)))
			return 0
		}
	case WM_APP + 3:
		showSettings()
		return 0
	case WM_CLOSE:
		pDestroyWindow.Call(hwnd)
		setHwnd = 0
		return 0
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}

// MARK: 가이드 창
var guideHwnd, guideEdit uintptr

func showGuide() {
	k := dpiK
	w, h := int(520*k), int(600*k)
	if guideHwnd != 0 {
		pDestroyWindow.Call(guideHwnd)
	}
	guideHwnd, _, _ = pCreateWindowExW.Call(WS_EX_TOPMOST, ptr(u16("ClaudePetGuide")), ptr(u16(ui("guideTitle"))),
		WS_OVERLAPPEDWINDOW&^WS_MAXIMIZEBOX, uintptr(int(pet.screenW)/2-w/2), uintptr(int(pet.screenH)/2-h/2), uintptr(w), uintptr(h), 0, 0, hinst, 0)
	// 자동 줄바꿈되는 읽기 전용 글 상자
	guideEdit = child("EDIT", "", WS_VSCROLL|ES_MULTILINE|ES_READONLY|ES_AUTOVSCROLL, 0, 0, 0, 100, 100, guideHwnd, 20)
	pSetWindowTextW.Call(guideEdit, ptr(u16(guideText())))
	layoutGuide()
	pShowWindow.Call(guideHwnd, SW_SHOW)
	pSetForegroundWindow.Call(guideHwnd)
}

func layoutGuide() {
	var r RECT
	pGetClientRect.Call(guideHwnd, ptr(&r))
	m := int(12 * dpiK)
	pMoveWindow.Call(guideEdit, uintptr(m), uintptr(m), uintptr(int(r.Right)-2*m), uintptr(int(r.Bottom)-2*m), 1)
}

func guideProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch msg {
	case WM_SIZE:
		if guideEdit != 0 && hwnd == guideHwnd {
			layoutGuide()
		}
		return 0
	case WM_CLOSE:
		pDestroyWindow.Call(hwnd)
		guideHwnd, guideEdit = 0, 0
		return 0
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}
