//go:build windows

package main

// 펫 그리기: 도트를 직접 DIB 에 칠하고, 말풍선 글자만 GDI 로 씀.
// 화면 좌표처럼 y 는 아래로 증가하고 발바닥이 창 맨 아래(H)에 옴.

import (
	"math"
	"strings"
)

var bodyRows = []string{
	"..########..",
	"..########..",
	"############",
	"############",
	"..########..",
	"..########..",
}
var legCols = []int{2, 4, 7, 9}

const (
	black = 0xFF000000
	white = 0xFFFFFFFF
)

func (p *Pet) render() {
	s := p.surf
	s.clear()
	U := p.U
	cx := float64(p.W) / 2
	base := float64(p.H)
	left := cx - 6*U
	sliding := p.act == actClimb && p.climb != nil && p.climb.Slide
	sitting := p.act == actSit || p.act == actSleep || p.act == actEat || sliding
	legH := U
	if sitting {
		legH = 0
	} else if p.dragging || p.act == actHang {
		legH = 2 * U
	}
	rowH, widen := U, 0.0
	if p.t < p.squashUntil {
		rowH, legH, widen = U*0.7, math.Min(legH, U*0.5), U*0.5
	}
	if p.act == actStretch {
		rowH = U * (1 + 0.25*math.Abs(math.Sin(float64(p.t)/10)))
	}
	if p.act == actEat && p.t%16 >= 8 {
		rowH = U * 0.85 // 냠냠 씹기
	}
	bodyBottom := base - legH
	top := bodyBottom - 6*rowH

	angle := p.rot
	if p.act == actClimb && p.climb != nil && !sliding {
		angle = -p.climb.Side * 90 // 발이 벽을 향하게
	}
	rad := angle * math.Pi / 180
	sin, cos := math.Sin(rad), math.Cos(rad)
	px, py := cx, bodyBottom-3*rowH
	cell := func(x, y, w, h float64, c uint32) {
		if angle == 0 {
			s.fill(x, y, w, h, c)
			return
		}
		mx, my := x+w/2-px, y+h/2-py
		rx, ry := px+mx*cos-my*sin, py+mx*sin+my*cos
		if math.Abs(sin) > 0.7 {
			w, h = h, w
		}
		s.fill(rx-w/2, ry-h/2, w, h, c)
	}

	col := bodyColor()
	for r, row := range bodyRows {
		for c, ch := range row {
			if ch != '#' {
				continue
			}
			y := bodyBottom - float64(6-r)*rowH
			isArm := c <= 1 || c >= 10
			if isArm && (p.act == actHang || p.act == actPresent) {
				y -= 2.5 * rowH
			}
			if isArm && p.act == actAwaitDrop { // 두 팔 벌려 받을 준비
				y -= (2.2 + math.Sin(float64(p.t)/5)*0.5) * rowH
			}
			if isArm && p.act == actTeeter { // 팔 허우적
				if (p.t/4)%2 == 0 {
					y -= 2.2 * rowH
				} else {
					y -= 0.8 * rowH
				}
			}
			if isArm && sliding {
				y -= 1.5 * rowH
			}
			if isArm && p.act == actWave && (c >= 10) == (p.eyeDX >= 0) {
				if p.t%20 < 10 {
					y -= 2 * rowH
				} else {
					y -= 1.5 * rowH
				}
			}
			if isArm && p.act == actClimb && (c >= 10) == ((p.t/10)%2 == 0) {
				y -= 0.6 * rowH
			}
			ox := (float64(c) - 5.5) * widen / 6
			cell(left+float64(c)*U+ox, y, U+widen/6, rowH, col)
		}
	}
	if legH > 0 {
		moving := p.dragging || p.act == actHang || p.act == actClimb || p.ground == nil || p.act == actWalk || p.act == actNav || p.act == actDance
		var frame int
		if p.dragging || p.act == actHang {
			frame = (p.t / 5) % 2
		} else {
			frame = (p.t / int(math.Max(3, 9-p.speed/(40*p.S)))) % 2
		}
		for i, c := range legCols {
			h := legH
			if moving && i%2 == frame {
				h = legH * 0.5
			}
			cell(left+float64(c)*U, bodyBottom, U, h, col)
		}
	}
	blink := p.t%230 < 6 || p.t%517 < 6
	ex, ey := max(-1, min(1, p.eyeDX)), max(-1, min(1, p.eyeDY))
	for _, c := range []int{3, 8} {
		x := left + float64(c+ex)*U
		y := bodyBottom - float64(6-(1+ey))*rowH
		if p.act == actSleep || blink || p.act == actEat {
			cell(x, y+rowH*0.35, U, rowH*0.3, black)
		} else {
			cell(x, y, U, rowH, black)
		}
	}

	if p.act == actSleep {
		rise := float64(p.t%120) / 6 * p.S
		z := math.Max(2, U*0.6)
		drawZ(s, cx+6*U, top-4*z-rise, z)
		drawZ(s, cx+6*U+5*z, top-9*z-rise, z*1.3)
	}

	if sliding { // 미끄럼 속도선
		for k := 0; k < 3; k++ {
			s.fill(left+float64(2+k*3)*U, top-U*float64(1+(p.t+k*3)%6)-U*1.6, U*0.4, U*1.6, 0xB3FFFFFF)
		}
	}
	if p.act == actConfused { // 머리 위 물음표 (픽셀)
		q := []string{"###", "..#", ".##", "...", ".#."}
		z := math.Max(2, U*0.6)
		qy := top - 6*z + math.Sin(float64(p.t)/6)*2
		for r, row := range q {
			for c, ch := range row {
				if ch == '#' {
					s.fill(cx+5*U+float64(c)*z, qy+float64(r)*z, z, z, white)
				}
			}
		}
	}
	p.drawSigns(cx, top)
	text := ""
	if p.t < p.bubbleUntil {
		text = p.bubble
	} else if p.mood == moodWorking {
		text = line("thinkingIdle", "")
	} else if p.mood == moodWaiting {
		text = line("waitingIdle", "")
	}
	if text != "" {
		bt := top
		if p.pick != nil {
			bt -= 44 * p.S // 팻말 위로
		}
		p.drawBubble(text, cx, bt)
	}
}

// 형식 팻말: 하나씩 통통 튀어나와 흔들리고, 마우스를 올리면 들썩, 고르면 위로 날아감
func (p *Pet) drawSigns(cx, top float64) {
	p.signRects = p.signRects[:0]
	pk := p.pick
	if pk == nil {
		return
	}
	s := p.surf
	p.ensureFont()
	pSelectObject.Call(s.dc, p.font)
	n := float64(len(pk.exts))
	gap, w, h := 46*p.S, 40*p.S, 22*p.S
	for i, e := range pk.exts {
		fi := float64(i)
		a := clamp(float64(p.t-pk.since-i*5)/12, 0, 1)
		b := a - 1
		k := 0.0
		if a > 0 {
			k = 1 + 2.70158*b*b*b + 1.70158*b*b // easeOutBack
		}
		sx := cx + (fi-(n-1)/2)*gap*k
		sy := top - 4*p.S - 12*p.S*k - math.Sin(float64(p.t+i*13)/11)*1.5*p.S // 팻말 아래쪽 y
		if pk.endAt != 0 {
			f := math.Min(1, float64(p.t-pk.endAt)/24)
			if pk.chosen == i {
				sy -= 46 * p.S * f
				sx += (cx - sx) * f
			} else {
				sy += 60 * p.S * f * f
			}
			if f >= 1 {
				continue
			}
		}
		hover := p.pickHover == i
		if hover {
			sy -= 4 * p.S
		}
		if k < 0.05 {
			continue
		}
		rw, rh := w*k, h*k
		rx, ry := sx-rw/2, sy-rh
		// 막대: 팻말 밑에서 펫 손으로
		hx, hy := cx+(fi-(n-1)/2)*3*p.U, top+3*p.U
		for st := 0.0; st <= 1; st += 0.04 {
			s.fill(sx+(hx-sx)*st-p.S, sy+(hy-sy)*st, 2*p.S, 2*p.S, 0xFF8C5C33)
		}
		fill := uint32(white)
		if hover {
			fill = 0xFFFFD99A
		}
		bd := math.Max(1, 1.5*p.S)
		s.fill(rx, ry, rw, rh, 0xFF59381F)
		s.fill(rx+bd, ry+bd, rw-2*bd, rh-2*bd, fill)
		label := strings.ToUpper(e)
		tw, th := textSize(s.dc, label)
		pSetBkMode.Call(s.dc, 1)
		pSetTextColor.Call(s.dc, 0)
		textOut(s.dc, int(rx+rw/2)-tw/2, int(ry+rh/2)-th/2, label)
		pGdiFlush.Call()
		// GDI 는 알파를 0 으로 쓰므로 팻말 안쪽을 다시 불투명하게
		for y := int(ry); y < int(ry+rh) && y < s.h; y++ {
			for x := int(rx); x < int(rx+rw) && x < s.w; x++ {
				if x >= 0 && y >= 0 {
					s.bits[y*s.w+x] |= 0xFF000000
				}
			}
		}
		if pk.endAt == 0 {
			p.signRects = append(p.signRects, [4]float64{rx, ry, rw, rh})
		}
	}
}

func drawZ(s *Surface, x, y, z float64) {
	const c = 0xD9D9D9D9 // 흰색 85% (premultiplied)
	for r, row := range []string{"####", "..#.", ".#..", "####"} {
		for i, ch := range row {
			if ch == '#' {
				s.fill(x+float64(i)*z, y+float64(r)*z, z, z, c)
			}
		}
	}
}

func drawCookie(s *Surface, px float64) {
	for r, row := range []string{".##.", "#o##", "##o#", ".##."} {
		for c, ch := range row {
			switch ch {
			case '#':
				s.fill(float64(c)*px, float64(r)*px, px, px, 0xFFD9A659)
			case 'o':
				s.fill(float64(c)*px, float64(r)*px, px, px, 0xFF59331A)
			}
		}
	}
	s.present(-1000, -1000)
}

// 언어별로 글꼴이 있는 서체를 고름
func (p *Pet) ensureFont() {
	px := int(13 * p.S)
	if p.font != 0 && p.fontLang == settings.Language && p.fontPx == px {
		return
	}
	if p.font != 0 {
		pDeleteObject.Call(p.font)
	}
	face := map[string]string{"ko": "Malgun Gothic", "ja": "Yu Gothic UI"}[settings.Language]
	if face == "" {
		face = "Segoe UI"
	}
	negPx := -px
	p.font, _, _ = pCreateFontW.Call(uintptr(negPx), 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 4, 0, ptr(u16(face)))
	p.fontLang, p.fontPx = settings.Language, px
}

func (p *Pet) drawBubble(text string, cx, top float64) {
	s := p.surf
	p.ensureFont()
	pSelectObject.Call(s.dc, p.font)
	tw, th := textSize(s.dc, text)
	pad := int(8 * p.S)
	bw, bh := tw+2*pad, th+int(6*p.S)
	bx := int(cx) - bw/2
	bx = max(0, min(bx, s.w-bw))
	by := int(top) - int(8*p.S) - bh
	by = max(0, by)
	radius := float64(int(7 * p.S))
	inside := func(x, y int) bool {
		fx, fy := float64(x-bx)+0.5, float64(y-by)+0.5
		dx := math.Max(0, math.Max(radius-fx, fx-(float64(bw)-radius)))
		dy := math.Max(0, math.Max(radius-fy, fy-(float64(bh)-radius)))
		return dx*dx+dy*dy <= radius*radius
	}
	for y := by; y < by+bh && y < s.h; y++ {
		for x := bx; x < bx+bw && x < s.w; x++ {
			if inside(x, y) {
				s.bits[y*s.w+x] = white
			}
		}
	}
	// 꼬리
	tail := int(5 * p.S)
	for k := 0; k < tail; k++ {
		s.fill(cx-float64(tail-k), float64(by+bh+k), float64(2*(tail-k)), 1, white)
	}
	pSetBkMode.Call(s.dc, 1)
	pSetTextColor.Call(s.dc, 0)
	textOut(s.dc, bx+pad, by+int(3*p.S), text)
	pGdiFlush.Call()
	// GDI 는 알파를 0 으로 쓰므로 말풍선 안쪽을 다시 불투명하게
	for y := by; y < by+bh && y < s.h; y++ {
		for x := bx; x < bx+bw && x < s.w; x++ {
			if inside(x, y) {
				s.bits[y*s.w+x] |= 0xFF000000
			}
		}
	}
}
