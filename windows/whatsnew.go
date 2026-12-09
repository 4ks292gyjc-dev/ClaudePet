//go:build windows

package main

// 넘겨 보는 소개 슬라이드 (Mac 판 WhatsNew.swift 와 같은 모양).
// 대화창과 같은 아이보리·테라코타 톤: 연한 판 위에 통통 뛰는 펫과 아이콘, 제목, 설명, 진행 점, 이전·다음 버튼.
//   welcome  — 처음 설치하고 켰을 때 모든 기능 소개 (lines.json 의 언어별 welcome)
//   whatsNew — 업데이트 뒤 처음 켤 때 새 기능 소개
// 메뉴의 '펫 소개 보기'·'새 기능'으로 다시 볼 수 있음.

import (
	"strings"
	"unsafe"
)

var pAdjustWindowRectEx = user32.NewProc("AdjustWindowRectEx")

var (
	wnHwnd, wnNext, wnBack uintptr
	wnPage, wnPhase        int
	wnSlides               []slide
	wnVersion, wnTag       string
	wnFonts                [4]uintptr // 머리표, 아이콘, 제목, 본문
)

const (
	wnW, wnH  = 440, 450 // 창 안쪽 크기 (96 DPI 기준)
	wnM       = 28
	clrBubble = 0xE1EBEF // #EFEBE1
	clrSub    = 0x7F878A // #8A877F
)

// 이 앱 버전에 해당하는 슬라이드. 앱보다 새 버전용이면 (아직 안 나온 기능) 없음
func whatsNewSlides() []slide {
	w := packs[settings.Language].WhatsNew
	if len(w.Slides) == 0 {
		w = packs["en"].WhatsNew
	}
	if len(w.Slides) == 0 || versionNewer(w.Version, version) {
		return nil
	}
	wnVersion = w.Version
	return w.Slides
}

func whatsNewDue(last string) bool { return whatsNewSlides() != nil && versionNewer(wnVersion, last) }

func showWhatsNew() {
	if s := whatsNewSlides(); s != nil {
		openSlides(s, strings.ReplaceAll(ui("whatsNewTag"), "%@", wnVersion))
	}
}

func showWelcome() {
	s := packs[settings.Language].Welcome.Slides
	if len(s) == 0 {
		s = packs["en"].Welcome.Slides
	}
	if len(s) > 0 {
		openSlides(s, ui("welcomeTag"))
	}
}

func openSlides(s []slide, tag string) {
	wnSlides, wnTag = s, tag
	if wnHwnd != 0 {
		pDestroyWindow.Call(wnHwnd)
	}
	wnPage = 0
	for _, f := range wnFonts {
		if f != 0 {
			pDeleteObject.Call(f)
		}
	}
	face := uiFace()
	wnFonts = [4]uintptr{makeFont(12, 700, face), makeFont(44, 400, "Segoe UI Emoji"), makeFont(23, 600, face), makeFont(14.5, 400, face)}
	// 바깥 크기 = 안쪽 + 제목줄·테두리
	r := RECT{0, 0, int32(wnW * dpiK), int32(wnH * dpiK)}
	pAdjustWindowRectEx.Call(ptr(&r), WS_CAPTION|WS_SYSMENU, 0, WS_EX_TOPMOST)
	w, h := int(r.Right-r.Left), int(r.Bottom-r.Top)
	wnHwnd, _, _ = pCreateWindowExW.Call(WS_EX_TOPMOST, ptr(u16("ClaudePetWhatsNew")), ptr(u16(ui("whatsNew"))),
		WS_CAPTION|WS_SYSMENU, uintptr(int(pet.screenW)/2-w/2), uintptr(int(pet.screenH)/2-h/2), uintptr(w), uintptr(h), 0, 0, hinst, 0)
	for _, a := range [][2]uint32{{35, clrBg}, {36, clrText}, {33, 2}} { // Win11: 제목줄을 본문 색으로, 둥근 모서리
		v := a[1]
		pDwmSetWindowAttribute.Call(wnHwnd, uintptr(a[0]), ptr(&v), 4)
	}
	by := wnH - 24 - 32
	wnNext = child("BUTTON", "", BS_OWNERDRAW|WS_TABSTOP, 0, wnW-wnM-96+4, by, 96, 32, wnHwnd, 1)
	wnBack = child("BUTTON", "", BS_OWNERDRAW|WS_TABSTOP, 0, wnW-wnM-96-14-64, by, 64, 32, wnHwnd, 2)
	wnShowPage()
	pShowWindow.Call(wnHwnd, SW_SHOW)
	pSetForegroundWindow.Call(wnHwnd)
	pSetFocus.Call(wnNext)
	pSetTimer.Call(wnHwnd, 1, 350, 0)
}

func wnShowPage() {
	sw := uintptr(SW_SHOW)
	if wnPage == 0 {
		sw = 0 // SW_HIDE
	}
	pShowWindow.Call(wnBack, sw)
	pInvalidateRect.Call(wnHwnd, 0, 1)
	pInvalidateRect.Call(wnNext, 0, 1)
}

func sc(v int) int32 { return int32(float64(v) * dpiK) }

func wnBrush(dc uintptr, c uint32) func() {
	br, _, _ := pCreateSolidBrush.Call(uintptr(c))
	pen, _, _ := pCreatePen.Call(0, 1, uintptr(c))
	ob, _, _ := pSelectObject.Call(dc, br)
	op, _, _ := pSelectObject.Call(dc, pen)
	return func() { pSelectObject.Call(dc, ob); pSelectObject.Call(dc, op); pDeleteObject.Call(br); pDeleteObject.Call(pen) }
}

func wnText(dc uintptr, font uintptr, color uint32, s string, r *RECT, flags uintptr) {
	pSelectObject.Call(dc, font)
	pSetTextColor.Call(dc, uintptr(color))
	pDrawTextW.Call(dc, ptr(u16(s)), ^uintptr(0), ptr(r), flags)
}

// RGB(0xRRGGBB) → COLORREF(0x00BBGGRR)
func colorref(c uint32) uint32 { return (c&0xFF)<<16 | c&0xFF00 | (c>>16)&0xFF }

func heroRect() RECT { return RECT{sc(wnM), sc(48), sc(wnW - wnM), sc(48 + 116)} }

func paintWhatsNew(hwnd uintptr) {
	var ps PAINTSTRUCT
	dc, _, _ := pBeginPaint.Call(hwnd, ptr(&ps))
	defer pEndPaint.Call(hwnd, ptr(&ps))
	pSetBkMode.Call(dc, 1)
	s := wnSlides[wnPage]
	const wrap = 0x10 | 0x800 // DT_WORDBREAK | DT_NOPREFIX

	r := RECT{sc(wnM), sc(20), sc(wnW - wnM), sc(40)}
	wnText(dc, wnFonts[0], clrAccent, wnTag, &r, 0x20|0x800) // DT_SINGLELINE

	// 그림 판 + 펫 (짝수 박자에 살짝 뜀) + 아이콘
	hr := heroRect()
	done := wnBrush(dc, clrBubble)
	pRoundRect.Call(dc, uintptr(hr.Left), uintptr(hr.Top), uintptr(hr.Right), uintptr(hr.Bottom), uintptr(sc(16)), uintptr(sc(16)))
	done()
	u := 7 * dpiK
	ox := float64(hr.Left+hr.Right)/2 - (12*u+18*dpiK+48*dpiK)/2
	oy := float64(hr.Top+hr.Bottom)/2 - 3.5*u
	if wnPhase%2 == 0 {
		oy -= 0.6 * u
	}
	block := func(c, row float64) {
		b := RECT{int32(ox + c*u), int32(oy + row*u), int32(ox + (c+1)*u), int32(oy + (row+1)*u)}
		pRoundRect.Call(dc, uintptr(b.Left), uintptr(b.Top), uintptr(b.Right+1), uintptr(b.Bottom+1), 0, 0)
	}
	done = wnBrush(dc, colorref(bodyColor()&0xFFFFFF))
	for row, line := range bodyRows {
		for c, ch := range line {
			if ch == '#' {
				block(float64(c), float64(row))
			}
		}
	}
	for _, c := range legCols {
		block(float64(c), 6)
	}
	done()
	done = wnBrush(dc, 0)
	block(3, 1)
	block(8, 1)
	done()
	ir := RECT{int32(ox + 12*u + 18*dpiK), hr.Top, hr.Right, hr.Bottom}
	wnText(dc, wnFonts[1], clrText, s.Icon, &ir, 0x20|0x4) // DT_SINGLELINE | DT_VCENTER

	// 제목 → 본문 (제목 높이를 재서 바로 밑에)
	tr := RECT{sc(wnM), hr.Bottom + sc(22), sc(wnW - wnM), hr.Bottom + sc(100)}
	pSelectObject.Call(dc, wnFonts[2])
	pDrawTextW.Call(dc, ptr(u16(s.Title)), ^uintptr(0), ptr(&tr), wrap|0x400) // DT_CALCRECT
	wnText(dc, wnFonts[2], clrText, s.Title, &tr, wrap)
	br := RECT{sc(wnM), tr.Bottom + sc(10), sc(wnW - wnM), sc(wnH - 70)}
	wnText(dc, wnFonts[3], clrSub, s.Body, &br, wrap)

	// 진행 점: 지금 장은 길쭉한 테라코타, 나머진 작은 베이지
	x, cy := sc(wnM), sc(wnH-24-16)
	for i := range wnSlides {
		w, c := sc(6), uint32(clrLine)
		if i == wnPage {
			w, c = sc(18), clrAccent
		}
		done = wnBrush(dc, c)
		pRoundRect.Call(dc, uintptr(x), uintptr(cy-sc(3)), uintptr(x+w), uintptr(cy+sc(3)), uintptr(sc(6)), uintptr(sc(6)))
		done()
		x += w + sc(6)
	}
}

// 다음: 테라코타 알약 + 흰 글씨 (대화창 보내기 버튼과 같은 모양), 이전: 글자만
func drawWhatsNewButton(d *DRAWITEMSTRUCT) {
	pFillRect.Call(d.Hdc, ptr(&d.Item), chatBg)
	pSetBkMode.Call(d.Hdc, 1)
	text, color := ui("back"), uint32(clrSub)
	if d.HwndItem == wnNext {
		text, color = ui("next"), 0xFFFFFF
		if wnPage == len(wnSlides)-1 {
			text = ui("gotIt")
		}
		done := wnBrush(d.Hdc, clrAccent)
		h := d.Item.Bottom - d.Item.Top
		pRoundRect.Call(d.Hdc, uintptr(d.Item.Left), uintptr(d.Item.Top), uintptr(d.Item.Right), uintptr(d.Item.Bottom), uintptr(h), uintptr(h))
		done()
	}
	f := uiFont
	if d.HwndItem == wnNext {
		f = wnFonts[0]
	}
	wnText(d.Hdc, f, color, text, &d.Item, 0x25) // DT_CENTER|DT_VCENTER|DT_SINGLELINE
}

func whatsNewProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch msg {
	case WM_PAINT:
		paintWhatsNew(hwnd)
		return 0
	case WM_TIMER:
		wnPhase++
		hr := heroRect()
		pInvalidateRect.Call(hwnd, ptr(&hr), 0)
		return 0
	case WM_DRAWITEM:
		drawWhatsNewButton((*DRAWITEMSTRUCT)(unsafe.Pointer(lp)))
		return 1
	case WM_COMMAND:
		switch loword(wp) {
		case 1:
			if wnPage < len(wnSlides)-1 {
				wnPage++
				wnShowPage()
			} else {
				pDestroyWindow.Call(hwnd)
			}
		case 2:
			if wnPage > 0 {
				wnPage--
				wnShowPage()
			}
		}
		return 0
	case WM_DESTROY:
		pKillTimer.Call(hwnd, 1)
		wnHwnd = 0
		return 0
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}
