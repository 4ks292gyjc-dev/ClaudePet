//go:build windows

package main

// 펫 행동·물리 (Mac 판 main.swift 의 Pet 과 같은 로직).
// 좌표: 화면 픽셀, 왼쪽 위 원점, y 아래로 증가. 속도는 px/s.

import (
	"math"
	"math/rand"
	"os"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

type Seg struct {
	X0, X1, Y float64
	Wid       int64 // >0 창, 0 바닥, -1 입력 중인 줄
	Pid       uint32
}
type Win struct {
	Wid                    int64
	Pid                    uint32
	MinX, MinY, MaxX, MaxY float64
}

type Act int

const (
	actIdle Act = iota
	actWalk
	actSit
	actSleep
	actDance
	actNav
	actHang
	actLook
	actStretch
	actPeek
	actDizzy
	actFlip
	actWave
	actEat
	actClimb
	actPresent   // 변환 팻말 들어 보이기
	actTeeter    // 턱 끝에서 휘청
	actConfused  // 길이 막혀 갸웃
	actAwaitDrop // 파일을 들고 오면 두 팔 벌려 기다림
	actWork      // 내가 쓰는 앱에 맞춰 도구를 꺼내 같이 일함
)

// 작업 도구
const (
	toolWrite  = iota // 공책 + 연필
	toolLaptop        // 노트북
	toolRead          // 책
)

// 맨 앞 창의 앱 → 도구 (-1 은 해당 없음)
func foregroundTool() int {
	h, _, _ := pGetForegroundWindow.Call()
	if h == 0 {
		return -1
	}
	pid, _ := windowPID(h)
	switch exeName(pid) {
	case "notepad", "winword", "hwp", "hword", "obsidian", "notion", "onenote", "wordpad", "stikynot":
		return toolWrite
	case "code", "cursor", "devenv", "windowsterminal", "cmd", "powershell", "pwsh", "idea64", "pycharm64", "claude",
		"excel", "powerpnt", "figma", "sublime_text", "zed", "rider64", "webstorm64":
		return toolLaptop
	case "acrord32", "acrobat", "sumatrapdf", "foxitpdfreader", "kindle":
		return toolRead
	}
	return -1
}

type Mood int

const (
	moodIdle Mood = iota
	moodWorking
	moodWaiting
	moodDone
)

type Climb struct {
	Wid         int64
	WallX, Side float64
	Up          bool
	Target      Seg
	Slide       bool // 엉덩이로 슝 미끄럼 (빠르게 내려감)
}

// 변환 팻말: 펫이 형식 팻말을 들어 보이고, 고른 건 위로 날아가고 나머진 떨어짐
type Pick struct {
	files  []string
	exts   []string
	since  int
	chosen int // -1: 아직 / 취소
	endAt  int // 0: 고르는 중
}

type jumpRec struct {
	wid  int64
	y, x float64
}

type Food struct {
	surf     *Surface
	x, y, vy float64
	seg      *Seg
}

type Pet struct {
	S, U     float64
	W, H     int
	surf     *Surface
	hwnd     uintptr
	font     uintptr
	fontLang string
	fontPx   int

	screenW, screenH, topLimit, floorY float64

	x, y, vx, vy float64
	ground       *Seg
	hangSeg      *Seg
	climb        *Climb
	lastTime     time.Time
	dt           float64
	rot          float64

	dragging, pressed bool
	pressX, pressY    float64
	grabX, grabY      float64
	mouseHist         []histPt
	shakeFlips        int
	lastShakeSign     float64

	wins         []Win
	segs         []Seg
	textSeg      *Seg
	textSegUntil int
	food         *Food

	act                Act
	actUntil, navUntil int
	dir, speed         float64
	walkTarget         *float64
	skipping, edgeWalk bool
	goalX              float64
	goalSeg            *Seg
	afterNav           Act
	t                  int
	bubble             string
	bubbleUntil        int
	pick               *Pick
	pickHover          int
	signRects          [][4]float64 // 펫 창 안 x, y, w, h
	swallowClick       bool
	jumpFrom           *jumpRec // 같은 자리로 도로 떨어지는 점프 감지
	stuck              int
	teeterLedge        *Seg
	tool, workStart    int
	pressFromFiles     bool // 탐색기·바탕화면에서 누르기 시작함 (파일을 끄는 중일 수 있음)
	pressAtX, pressAtY float64
	squashUntil        int
	eyeDX, eyeDY       int
	lookOverride       *[2]int
	lookOverrideUntil  int
	ignoreCursorUntil  int
	lastChatter        int

	lastMX, lastMY                     float64
	lastMouseMoveTick, lastInputTick   int
	hoverTicks, startleCD, chaseCD     int
	appCD, newWinCD, scrollCD, clickCD int
	wiggleFlips, wiggleUntil           int
	wiggleSign                         float64
	scrollAcc                          float64
	clickTimes                         []int
	lastKeyTick, keyCount, backCount   int
	pendingChatAt                      int
	hidden                             bool
	mood                               Mood
	dblTicks                           int
}

type histPt struct {
	x, y float64
	at   time.Time
}

func (p *Pet) spriteHalfW() float64 { return 6 * p.U }
func (p *Pet) spriteH() float64     { return 7 * p.U }
func (p *Pet) g() float64           { return 4200 * p.S * settings.Gravity }
func (p *Pet) maxFall() float64     { return 2400 * p.S * math.Max(1, settings.Gravity) }
func (p *Pet) idleMul() float64     { return []float64{2.0, 1.0, 0.45}[settings.Activity] }
func (p *Pet) moveMul() float64     { return []float64{0.5, 1.0, 2.2}[settings.Activity] }
func (p *Pet) speedMul() float64    { return []float64{0.8, 1.0, 1.25}[settings.Activity] }

func chance(x float64) bool              { return rand.Float64() < x }
func rnd(a, b float64) float64           { return a + rand.Float64()*(b-a) }
func secs(a, b float64) int              { return int(rnd(a, b) * 60) }
func (p *Pet) idleSecs(a, b float64) int { return secs(a*p.idleMul(), b*p.idleMul()) }
func clamp(v, lo, hi float64) float64    { return math.Min(math.Max(v, lo), hi) }
func sgn(v float64) float64 {
	if v >= 0 {
		return 1
	}
	return -1
}
func night() bool { return time.Now().Hour() < 6 }

func (p *Pet) say(s string, ticks int) { p.bubble = s; p.bubbleUntil = p.t + ticks }
func (p *Pet) talk(key string, ticks int, arg ...string) {
	if settings.Talk == 0 || (settings.Talk == 1 && !chance(0.4)) {
		return
	}
	if p.pick != nil && p.pick.endAt == 0 {
		return // 팻말 들고 묻는 중엔 다른 대사로 덮지 않음
	}
	a := ""
	if len(arg) > 0 {
		a = arg[0]
	}
	p.say(line(key, a), ticks)
}
func (p *Pet) hopV(h float64) float64 { return -math.Sqrt(2 * p.g() * h * p.S) }

func (p *Pet) floorSeg() Seg { return Seg{X0: 0, X1: p.screenW, Y: p.floorY, Wid: 0} }
func (p *Pet) allSegs() []Seg {
	s := append(append([]Seg{}, p.segs...), p.floorSeg())
	if p.textSeg != nil && p.t < p.textSegUntil {
		s = append(s, *p.textSeg)
	}
	return s
}

// MARK: 화면·창 목록
func (p *Pet) updateScreen() {
	var wa RECT
	pSystemParametersInfoW.Call(SPI_GETWORKAREA, 0, ptr(&wa), 0)
	sw, _, _ := pGetSystemMetrics.Call(0)
	sh, _, _ := pGetSystemMetrics.Call(1)
	p.screenW, p.screenH = float64(sw), float64(sh)
	p.topLimit, p.floorY = float64(wa.Top), float64(wa.Bottom)
}

var enumWins []Win
var enumCB = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
	if v, _, _ := pIsWindowVisible.Call(hwnd); v == 0 {
		return 1
	}
	if v, _, _ := pIsIconic.Call(hwnd); v != 0 {
		return 1
	}
	gwlExStyle := -20
	ex, _, _ := pGetWindowLongPtrW.Call(hwnd, uintptr(gwlExStyle))
	if ex&WS_EX_TOOLWINDOW != 0 {
		return 1
	}
	if n, _, _ := pGetWindowTextLengthW.Call(hwnd); n == 0 {
		return 1
	}
	cls := make([]uint16, 64)
	pGetClassNameW.Call(hwnd, ptr(&cls[0]), 64)
	switch syscall.UTF16ToString(cls) {
	case "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd":
		return 1
	}
	var cloaked uint32
	pDwmGetWindowAttribute.Call(hwnd, DWMWA_CLOAKED, ptr(&cloaked), 4)
	if cloaked != 0 {
		return 1
	}
	pid, _ := windowPID(hwnd)
	if int(pid) == os.Getpid() {
		return 1
	}
	var r RECT
	if res, _, _ := pDwmGetWindowAttribute.Call(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, ptr(&r), unsafe.Sizeof(r)); res != 0 {
		pGetWindowRect.Call(hwnd, ptr(&r))
	}
	if r.Right-r.Left < 100 || r.Bottom-r.Top < 60 {
		return 1
	}
	enumWins = append(enumWins, Win{int64(hwnd), pid, float64(r.Left), float64(r.Top), float64(r.Right), float64(r.Bottom)})
	return 1
})

func listWindows() []Win {
	enumWins = nil
	pEnumWindows.Call(enumCB, 0)
	return enumWins // 앞에 있는 창부터 (Z 순서)
}

// 각 창의 윗변 중 더 앞의 창에 가려지지 않은 부분만 발판
func (p *Pet) segments(wins []Win) []Seg {
	var segs []Seg
	sh := p.spriteH()
	for i, w := range wins {
		y := w.MinY
		if y <= p.topLimit+sh+4 || y >= p.screenH-10 {
			continue
		}
		spans := [][2]float64{{math.Max(w.MinX, 0), math.Min(w.MaxX, p.screenW)}}
		for _, f := range wins[:i] {
			if !(f.MinY < y-2 && f.MaxY > y-sh) {
				continue
			}
			var next [][2]float64
			for _, s := range spans {
				if f.MaxX <= s[0] || f.MinX >= s[1] {
					next = append(next, s)
					continue
				}
				if f.MinX > s[0] {
					next = append(next, [2]float64{s[0], f.MinX})
				}
				if f.MaxX < s[1] {
					next = append(next, [2]float64{f.MaxX, s[1]})
				}
			}
			spans = next
		}
		for _, s := range spans {
			if s[1]-s[0] > p.spriteHalfW()*1.6 {
				segs = append(segs, Seg{s[0], s[1], y, w.Wid, w.Pid})
			}
		}
	}
	return segs
}

func findWin(ws []Win, wid int64) *Win {
	for i := range ws {
		if ws[i].Wid == wid {
			return &ws[i]
		}
	}
	return nil
}

func (p *Pet) refreshWorld() {
	p.updateScreen()
	newWins := listWindows()
	newSegs := p.segments(newWins)
	oldIDs := map[int64]bool{}
	for _, w := range p.wins {
		oldIDs[w.Wid] = true
	}
	ride := func(wid int64) bool {
		o, n := findWin(p.wins, wid), findWin(newWins, wid)
		if o == nil || n == nil {
			return false
		}
		dx, dy := n.MinX-o.MinX, n.MinY-o.MinY
		p.x += dx
		if p.act == actClimb && p.climb != nil {
			p.y += dy
			p.climb.WallX += dx
		}
		return true
	}
	segOf := func(wid int64, pad float64) *Seg {
		for i := range newSegs {
			s := newSegs[i]
			if s.Wid == wid && p.x >= s.X0-pad && p.x <= s.X1+pad {
				return &s
			}
		}
		return nil
	}
	switch {
	case p.act == actHang && p.hangSeg != nil:
		ride(p.hangSeg.Wid)
		if s := segOf(p.hangSeg.Wid, 30); s != nil {
			p.y += s.Y - p.hangSeg.Y
			p.hangSeg = s
		} else {
			p.act = actIdle
			p.hangSeg = nil
			p.startFall()
			p.talk("fallOff", 60)
		}
	case p.act == actClimb && p.climb != nil:
		if !ride(p.climb.Wid) {
			p.startFall()
			p.talk("fallOff", 60)
		} else if p.climb.Target.Wid > 0 {
			for _, s := range newSegs {
				if s.Wid == p.climb.Target.Wid {
					p.climb.Target = s
					break
				}
			}
		}
	case p.ground != nil:
		gr := *p.ground
		if gr.Wid > 0 {
			ride(gr.Wid)
			if s := segOf(gr.Wid, 3); s != nil {
				p.ground = s
				p.y = s.Y
			} else {
				p.startFall()
				p.talk("fallOff", 60)
			}
		} else if gr.Wid == 0 {
			f := p.floorSeg()
			p.ground = &f
			p.y = p.floorY
		} else if p.t >= p.textSegUntil {
			p.startFall()
		}
	}
	if len(oldIDs) > 0 && p.t > p.newWinCD && p.ground != nil && settings.ReactApps {
		for _, nw := range newWins {
			if oldIDs[nw.Wid] {
				continue
			}
			p.newWinCD = p.t + 60*4
			if nw.MaxX-nw.MinX >= p.screenW-20 && nw.MaxY-nw.MinY >= p.floorY-p.topLimit-20 {
				p.talk("bigWindow", 90)
			} else if chance(0.45) {
				p.dir = sgn((nw.MinX+nw.MaxX)/2 - p.x)
				p.setLook(int(p.dir), -1, 40)
				p.talk("newWindow", 80)
			}
			break
		}
		// 창이 닫혔으면 가끔 한마디
		newIDs := map[int64]bool{}
		for _, w := range newWins {
			newIDs[w.Wid] = true
		}
		for id := range oldIDs {
			if !newIDs[id] && chance(0.3) {
				p.newWinCD = p.t + 60*4
				p.talk("appQuit", 80)
				break
			}
		}
	}
	p.wins, p.segs = newWins, newSegs
	// 맨 앞 창이 화면 전체를 덮으면(전체 화면 게임·영상·발표) 설정에 따라 펫을 숨김
	full := false
	if len(newWins) > 0 {
		f := newWins[0]
		full = f.MinX <= 0 && f.MinY <= 0 && f.MaxX >= p.screenW && f.MaxY >= p.screenH
	}
	if hide := full && !settings.ShowInFullScreen; hide != p.hidden {
		p.hidden = hide
		if hide {
			pShowWindow.Call(p.hwnd, SW_HIDE)
		} else {
			pShowWindow.Call(p.hwnd, 4) // SW_SHOWNOACTIVATE
		}
	}
}

// 올라탄(매달린·타고 있는) 창만 매 프레임 위치를 읽어 같이 움직임. 전체 목록은 4프레임마다라 그것만으론 끊겨 보임.
func (p *Pet) followAttachedWindow() {
	var wid int64
	switch {
	case p.act == actClimb && p.climb != nil:
		wid = p.climb.Wid
	case p.act == actHang && p.hangSeg != nil:
		wid = p.hangSeg.Wid
	case p.ground != nil:
		wid = p.ground.Wid
	}
	w := findWin(p.wins, wid)
	if wid <= 0 || w == nil {
		return
	}
	var r RECT
	if res, _, _ := pDwmGetWindowAttribute.Call(uintptr(wid), DWMWA_EXTENDED_FRAME_BOUNDS, ptr(&r), unsafe.Sizeof(r)); res != 0 {
		pGetWindowRect.Call(uintptr(wid), ptr(&r))
	}
	dx, dy := float64(r.Left)-w.MinX, float64(r.Top)-w.MinY
	if dx == 0 && dy == 0 {
		return
	}
	// 다음 refreshWorld 가 같은 이동을 또 더하지 않게 기억해 둠
	w.MinX, w.MinY, w.MaxX, w.MaxY = float64(r.Left), float64(r.Top), float64(r.Right), float64(r.Bottom)
	shift := func(s *Seg) {
		if s != nil && s.Wid == wid {
			s.X0 += dx
			s.X1 += dx
			s.Y += dy
		}
	}
	for i := range p.segs {
		shift(&p.segs[i])
	}
	shift(p.ground)
	shift(p.hangSeg)
	if p.climb != nil {
		shift(&p.climb.Target)
		p.climb.WallX += dx
	}
	p.x += dx
	p.y += dy
}

func (p *Pet) setLook(dx, dy, ticks int) {
	p.lookOverride = &[2]int{dx, dy}
	p.lookOverrideUntil = p.t + ticks
}

// MARK: 매 프레임
func (p *Pet) tick() {
	now := time.Now()
	p.dt = clamp(now.Sub(p.lastTime).Seconds(), 1.0/240, 1.0/20)
	p.lastTime = now
	p.t++
	mx, my := cursorPos()
	mv := math.Hypot(mx-p.lastMX, my-p.lastMY)
	if mv > 0.5 {
		if p.t-p.lastMouseMoveTick > 60*20 && math.Hypot(mx-p.x, my-p.y) < 300 && (p.act == actIdle || p.act == actSit) && p.ground != nil {
			p.act = actWave
			p.actUntil = p.t + 70
			p.talk("wave", 70)
		}
		p.lastMouseMoveTick, p.lastInputTick = p.t, p.t
		if p.act == actSleep {
			p.wake()
		}
	}
	if p.lookOverride != nil && p.lookOverrideUntil > 0 && p.t > p.lookOverrideUntil {
		p.lookOverride = nil
		p.lookOverrideUntil = 0
	}
	fileDrag := p.pressFromFiles && keyDown(0x01) && math.Hypot(mx-p.pressAtX, my-p.pressAtY) > 12
	if fileDrag && !p.dragging && p.pick == nil && p.ground != nil && math.Hypot(mx-p.x, my-(p.y-p.spriteH()/2)) < 220*p.S {
		switch p.act {
		case actIdle, actSit, actWalk, actNav, actLook, actStretch, actPeek, actWave, actDance, actAwaitDrop, actWork:
			// 파일을 들고 가까이 오면 멈춰서 두 팔 벌리고 기다림
			if p.act != actAwaitDrop {
				p.act = actAwaitDrop
				p.say(line("dropHere", ""), 120)
			}
			p.actUntil = p.t + 30
			p.walkTarget = nil
			p.lookOverride = nil
		}
	}
	if pk := p.pick; pk != nil {
		wx, wy := mx-(p.x-float64(p.W)/2), my-(p.y-float64(p.H))
		p.pickHover = -1
		if pk.endAt == 0 {
			for i, r := range p.signRects {
				if wx >= r[0]-3 && wx <= r[0]+r[2]+3 && wy >= r[1]-3 && wy <= r[1]+r[3]+3 {
					p.pickHover = i
				}
			}
			if p.t-pk.since > 60*20 {
				p.cancelPick()
			}
		} else if p.t-pk.endAt > 24 {
			p.pick = nil
		}
	}
	if p.t%4 == 0 {
		p.refreshWorld()
	} else {
		p.followAttachedWindow()
	}
	if p.t%30 == 0 {
		p.updateMood()
	}
	if p.pendingChatAt > 0 && p.t >= p.pendingChatAt {
		p.pendingChatAt = 0
		p.openChat()
	}
	p.updateFood()

	switch {
	case p.dragging:
		p.mouseHist = append(p.mouseHist, histPt{mx, my, now})
		if len(p.mouseHist) > 6 {
			p.mouseHist = p.mouseHist[1:]
		}
		nx := mx - p.grabX
		s := 0.0
		if nx-p.x > 2 {
			s = 1
		} else if nx-p.x < -2 {
			s = -1
		}
		if s != 0 && s != p.lastShakeSign {
			p.shakeFlips++
			p.lastShakeSign = s
		}
		if p.t%60 == 0 {
			p.shakeFlips = max(0, p.shakeFlips-3)
		}
		p.x, p.y = nx, my-p.grabY
	case p.act == actHang:
		p.hangTick()
	case p.act == actClimb:
		p.climbTick()
	case p.ground == nil:
		p.fall()
	default:
		p.behave()
	}
	p.react(mx, my, mv)
	p.lastMX, p.lastMY = mx, my
	p.render()
	p.surf.present(int(p.x)-p.W/2, int(p.y)-p.H)
}

// MARK: 공중
func (p *Pet) startFall() {
	p.ground = nil
	if p.act == actHang || p.act == actClimb {
		p.act = actIdle
	}
	p.climb = nil
	p.rot = 0
	p.vy = math.Max(p.vy, -60*p.S)
}

func (p *Pet) fall() {
	prevY := p.y
	p.vy = math.Min(p.vy+p.g()*p.dt, p.maxFall())
	p.x += p.vx * p.dt
	p.y += p.vy * p.dt
	if p.act == actFlip {
		p.rot += 720 * p.dt * sgn(p.vx)
	}
	hw := p.spriteHalfW()
	if p.x < hw {
		p.x = hw
		if math.Abs(p.vx) > 600*p.S {
			p.talk("bonk", 40)
		}
		p.vx = math.Abs(p.vx) * 0.45
	}
	if p.x > p.screenW-hw {
		p.x = p.screenW - hw
		if math.Abs(p.vx) > 600*p.S {
			p.talk("bonk", 40)
		}
		p.vx = -math.Abs(p.vx) * 0.45
	}
	if p.y < p.topLimit+p.spriteH() {
		p.y = p.topLimit + p.spriteH()
		if p.vy < 0 {
			p.vy = 0
			p.talk("head", 50)
		}
	}
	if p.vy <= 0 {
		return
	}
	var best *Seg
	for _, s := range p.allSegs() {
		if s.Y >= prevY-0.01 && s.Y <= p.y && p.x >= s.X0 && p.x <= s.X1 && (best == nil || s.Y < best.Y) {
			s := s
			best = &s
		}
	}
	if best != nil {
		p.land(*best)
	} else if p.y >= p.floorY {
		p.land(p.floorSeg())
	}
}

func (p *Pet) land(s Seg) {
	impact := p.vy
	if f := p.jumpFrom; f != nil {
		if f.wid == s.Wid && math.Abs(f.y-s.Y) < 1 && math.Abs(p.x-f.x) < 14*p.S {
			p.stuck++
		} else {
			p.stuck = 0
		}
		p.jumpFrom = nil
	}
	p.ground = &s
	p.y = s.Y
	p.rot, p.vx, p.vy = 0, 0, 0
	if p.stuck >= 2 {
		// 가려진 곳으로 뛰려다 같은 창에 도로 내려앉기를 반복 → 고개 갸웃하고 다른 길로
		p.stuck = 0
		p.goalSeg = nil
		p.act = actConfused
		p.actUntil = p.t + 75
		p.talk("stuck", 80)
		return
	}
	if impact > 1700*p.S || p.act == actDizzy {
		p.squashUntil = p.t + 14
		p.act = actDizzy
		p.actUntil = p.t + 120
		p.talk("dizzy", 120)
		return
	}
	if impact > 1100*p.S {
		p.squashUntil = p.t + 12
		p.talk("landHard", 60)
	} else if impact > 450*p.S {
		p.squashUntil = p.t + 7
	}
	if p.act == actFlip {
		p.talk("flipLand", 60)
		p.act = actIdle
		p.actUntil = p.t + 60
		return
	}
	if p.act != actNav && p.act != actDance && p.act != actEat && p.act != actPresent {
		p.act = actIdle
		p.actUntil = p.t + p.idleSecs(0.2, 0.9)
	}
}

func (p *Pet) hop(hvx, h float64) {
	if p.ground == nil {
		return
	}
	p.ground = nil
	p.vx = hvx
	p.vy = p.hopV(h)
}

// 목표 지점에 정확히 떨어지는 포물선 점프
func (p *Pet) jump(tx, ty float64) { p.jumpLift(tx, ty, 50) }

// lift: 목표보다 더 뛰어오르는 높이(pt)
func (p *Pet) jumpLift(tx, ty, lift float64) {
	if p.ground != nil {
		p.jumpFrom = &jumpRec{p.ground.Wid, p.ground.Y, p.x}
	}
	apex := math.Max(p.y-ty, 0) + lift*p.S
	vy0 := -math.Sqrt(2 * p.g() * apex)
	tm := (-vy0 + math.Sqrt(vy0*vy0-2*p.g()*(p.y-ty))) / p.g()
	p.ground = nil
	p.vy = vy0
	p.vx = clamp((tx-p.x)/tm, -1500*p.S, 1500*p.S)
	p.dir = sgn(p.vx)
	p.squashUntil = p.t + 4
}

// 아래쪽 목표로 뛰었는데 지금 발판 높이를 다시 지날 때 아직 지금 발판 위라면 도로 내려앉음
// (목표가 지금 창에 가려진 바로 아래일 때) → 그럴 땐 끝까지 걸어가서 내려가야 함
func (p *Pet) fallsBack(tx, ty float64, gr Seg) bool {
	if ty <= gr.Y+1 {
		return false
	}
	up := math.Sqrt(2 * p.g() * 50 * p.S)
	tm := (up + math.Sqrt(up*up+2*p.g()*(ty-p.y))) / p.g()
	xc := p.x + clamp((tx-p.x)/tm, -1500*p.S, 1500*p.S)*(2*up/p.g())
	return xc >= gr.X0-1 && xc <= gr.X1+1
}

// 끝 바로 앞에 붙은 살짝 높거나 낮은 발판 (애매하게 겹친 창의 턱)
func (p *Pet) ledgeAhead(gr Seg, dir float64) *Seg {
	edge := gr.X0
	if dir > 0 {
		edge = gr.X1
	}
	px := edge + dir*p.spriteHalfW()
	var best *Seg
	for _, s := range p.allSegs() {
		dy := math.Abs(s.Y - gr.Y)
		if dy > 1 && dy < 45*p.S && px >= s.X0-2 && px <= s.X1+2 && (best == nil || s.Y < best.Y) {
			c := s
			best = &c
		}
	}
	return best
}

// 턱 오르내리기: 낮은 톡 점프
func (p *Pet) stepOnto(s Seg, dir float64, gr Seg) {
	edge := gr.X0
	if dir > 0 {
		edge = gr.X1
	}
	hw := p.spriteHalfW()
	p.x = edge - dir*2
	tx := clamp(edge+dir*hw*1.5, s.X0+hw*0.6, s.X1-hw*0.6)
	lift, key := 8.0, "stepDown"
	if s.Y < gr.Y {
		lift, key = 12, "stepUp"
	}
	if chance(0.5) {
		p.talk(key, 40)
	}
	p.jumpLift(tx, s.Y, lift)
	p.act = actIdle
	p.actUntil = p.t + 20
}

// MARK: 매달리기
func (p *Pet) startHang(gr Seg, side float64) {
	p.act = actHang
	p.hangSeg = &gr
	p.ground = nil
	if side > 0 {
		p.x = gr.X1 + p.spriteHalfW()*0.3
	} else {
		p.x = gr.X0 - p.spriteHalfW()*0.3
	}
	p.y = gr.Y + 6*p.U
	p.actUntil = p.t + secs(1, 3)
	p.talk("hang", 70)
}

func (p *Pet) hangTick() {
	hs := p.hangSeg
	if hs == nil {
		p.act = actIdle
		p.startFall()
		return
	}
	p.x += math.Sin(float64(p.t)/8) * 0.3
	if p.t <= p.actUntil {
		return
	}
	p.hangSeg = nil
	if chance(0.55) {
		if p.x > hs.X1 {
			p.x = hs.X1 - p.spriteHalfW()
		} else {
			p.x = hs.X0 + p.spriteHalfW()
		}
		s := *hs
		p.ground = &s
		p.y = hs.Y
		p.act = actIdle
		p.actUntil = p.t + 40
		p.squashUntil = p.t + 6
		p.talk("climbUp", 40)
	} else {
		p.act = actIdle
		p.vx, p.vy = 0, 0
		p.talk("drop", 50)
	}
}

// MARK: 벽 타기
func (p *Pet) startClimb(wid int64, wallX, side float64, up bool, target Seg) {
	p.act = actClimb
	p.ground = nil
	p.vx, p.vy = 0, 0
	p.climb = &Climb{Wid: wid, WallX: wallX, Side: side, Up: up, Target: target}
	p.x = wallX - side*4*p.U
	if !up {
		p.y += 4 * p.U
	}
	if chance(0.5) {
		if up {
			p.talk("climb", 70)
		} else {
			p.talk("climbDown", 70)
		}
	}
}

func (p *Pet) climbTick() {
	c := p.climb
	if c == nil {
		p.act = actIdle
		p.startFall()
		return
	}
	p.x = c.WallX - c.Side*4*p.U
	if c.Up {
		p.y -= 110 * p.S * p.dt
		if p.y <= c.Target.Y {
			hw := p.spriteHalfW()
			p.x = clamp(c.WallX+c.Side*hw, c.Target.X0+hw*0.6, c.Target.X1-hw*0.6)
			p.y = c.Target.Y
			t := c.Target
			p.ground = &t
			p.climb = nil
			p.act = actIdle
			p.actUntil = p.t + p.idleSecs(0.3, 1)
			p.squashUntil = p.t + 6
			if chance(0.4) {
				p.talk("climbUp", 50)
			}
		}
	} else {
		v := 140.0
		if c.Slide {
			v = 430
		}
		p.y += v * p.S * p.dt
		if p.y >= c.Target.Y {
			p.x = c.WallX - c.Side*p.spriteHalfW()*1.1
			p.y = c.Target.Y
			t := c.Target
			p.ground = &t
			p.climb = nil
			p.act = actIdle
			p.actUntil = p.t + p.idleSecs(0.3, 1)
		}
	}
	if !c.Slide && chance(0.0008) {
		p.startFall()
		p.talk("drop", 50)
	}
}

// 걸어가다 막힌 곳이 앞쪽 창의 옆면이면 그 창의 윗변 발판
func (p *Pet) wallBlocking(gr Seg, dir float64) (*Win, *Seg) {
	edge := gr.X0
	if dir > 0 {
		edge = gr.X1
	}
	for i := range p.wins {
		w := p.wins[i]
		side := w.MaxX
		if dir > 0 {
			side = w.MinX
		}
		if math.Abs(side-edge) < 4 && w.MinY < gr.Y-2 && w.MaxY > gr.Y-p.spriteH() {
			reach := edge + dir*p.spriteHalfW()
			for _, s := range p.segs {
				if s.Wid == w.Wid && reach+p.spriteHalfW() >= s.X0 && reach-p.spriteHalfW() <= s.X1 && gr.Y-s.Y < 1200*p.S {
					s := s
					return &w, &s
				}
			}
			return nil, nil
		}
	}
	return nil, nil
}

func (p *Pet) belowEdge(gr Seg, dir float64) *Seg {
	px := gr.X0 - p.spriteHalfW()*1.1
	if dir > 0 {
		px = gr.X1 + p.spriteHalfW()*1.1
	}
	var best *Seg
	for _, s := range p.allSegs() {
		if s.Y > gr.Y+p.spriteH() && px >= s.X0 && px <= s.X1 && (best == nil || s.Y < best.Y) {
			s := s
			best = &s
		}
	}
	return best
}

// MARK: 땅 위 행동
func (p *Pet) behave() {
	gr := *p.ground
	switch p.act {
	case actIdle, actSit:
		if p.mood == moodWaiting && p.t%45 == 0 {
			p.hop(0, 18)
		}
		if p.t > p.actUntil {
			p.decide(gr)
		}
	case actWalk:
		p.walkTick(gr)
	case actDance:
		if p.t%20 == 0 {
			p.hop(rnd(-40, 40)*p.S, 14)
			p.dir = -p.dir
		}
		if p.t > p.actUntil {
			p.act = actIdle
			p.actUntil = p.t + 60
		}
	case actNav:
		p.navigate(gr)
	case actLook:
		dy := 0
		if p.t%200 >= 100 {
			dy = -1
		}
		p.lookOverride = &[2]int{int(math.Sin(float64(p.t)/25) * 1.6), dy}
		if p.t > p.actUntil {
			p.lookOverride = nil
			p.act = actIdle
			p.actUntil = p.t + 30
		}
	case actPeek:
		if p.t > p.actUntil {
			p.lookOverride = nil
			if below := p.belowEdge(gr, p.dir); chance(0.35) && gr.Wid > 0 && below != nil {
				wall := gr.X0
				if p.dir > 0 {
					wall = gr.X1
				}
				p.startClimb(gr.Wid, wall, -p.dir, false, *below)
			} else {
				p.dir = -p.dir
				p.startWalk(gr, false, false)
			}
		}
	case actStretch, actWave, actDizzy, actEat:
		if p.t > p.actUntil {
			if p.act == actDizzy {
				p.talk("recover", 70)
			}
			p.act = actIdle
			p.actUntil = p.t + secs(0.3, 1)
		}
	case actPresent:
		p.lookOverride = &[2]int{0, -1} // 들고 있는 팻말을 올려다봄
		if p.pick == nil || p.pick.endAt != 0 {
			p.lookOverride = nil
			p.act = actIdle
			p.actUntil = p.t + 30
		}
	case actTeeter:
		// 턱 끝에서 휘청휘청 → 톡 내려감
		p.rot = math.Sin(float64(p.t)/3) * 10 * p.dir
		if p.t > p.actUntil {
			p.rot = 0
			if s := p.teeterLedge; s != nil {
				p.stepOnto(*s, p.dir, gr)
			} else {
				p.act = actIdle
			}
			p.teeterLedge = nil
		}
	case actAwaitDrop:
		// 커서 쪽을 보고 통통 (팔은 그리기에서 벌림). 파일이 멀어지면 아쉬워함
		mx, _ := cursorPos()
		p.dir = sgn(mx - p.x)
		if p.t%36 == 0 {
			p.hop(0, 10)
		}
		if p.t > p.actUntil {
			p.act = actIdle
			p.actUntil = p.t + 40
			if chance(0.5) {
				p.talk("dropGone", 60)
			}
		}
	case actWork:
		switch p.tool {
		case toolWrite:
			p.lookOverride = &[2]int{-1, 0} // 공책 쪽을 봄
		case toolRead:
			lx := 1 // 글줄 따라 눈이 왔다갔다
			if (p.t-p.workStart)%80 < 40 {
				lx = -1
			}
			p.lookOverride = &[2]int{lx, 0}
		default:
			p.lookOverride = &[2]int{0, 0}
		}
		if p.t > p.actUntil {
			p.lookOverride = nil
			p.act = actIdle
			p.actUntil = p.t + secs(0.5, 1.5)
		}
	case actConfused:
		p.lookOverride = &[2]int{int(math.Sin(float64(p.t)/10) * 1.6), -1}
		if p.t > p.actUntil {
			p.lookOverride = nil
			p.startWalk(gr, false, true)
		}
	}
}

func (p *Pet) decide(gr Seg) {
	p.lookOverride = nil
	work := foregroundTool()
	if p.mood == moodWorking {
		if work >= 0 && chance(0.3) { // 같이 일하기
			p.startWork(work)
			return
		}
		if chance(0.45) && p.jumpSomewhere(gr) {
			return
		}
		p.startWalk(gr, chance(0.6), chance(0.5))
		return
	}
	mm := p.moveMul()
	nightW := func(n, d float64) float64 {
		if night() {
			return n
		}
		return d
	}
	chatterGap := 60 * 40
	chatterW := 0.8
	if settings.Talk == 3 {
		chatterGap, chatterW = 60*12, 2
	}
	if p.t-p.lastChatter <= chatterGap {
		chatterW = 0
	}
	workW := 0.0
	if work >= 0 {
		workW = 4 // 내가 하는 작업을 따라 함
	}
	type opt struct {
		w float64
		f func()
	}
	options := []opt{
		{workW, func() { p.startWork(work) }},
		{nightW(4, 1.6), func() { p.act = actIdle; p.actUntil = p.t + p.idleSecs(0.5, 2.5) }},
		{3, func() { p.startWalk(gr, false, false) }},
		{1.5 * mm, func() { p.startWalk(gr, true, false) }},
		{2.5 * mm, func() { p.startWalk(gr, chance(0.4), true) }},
		{3.5 * mm, func() {
			if !p.jumpSomewhere(gr) {
				p.startWalk(gr, false, true)
			}
		}},
		{3 * mm, func() { p.explore(gr) }},
		{1, func() { p.act = actLook; p.actUntil = p.t + secs(1.5, 3) }},
		{nightW(3, 0.8), func() { p.act = actSit; p.actUntil = p.t + p.idleSecs(3, 9) }},
		{0.6, func() { p.act = actStretch; p.actUntil = p.t + 70; p.talk("stretch", 60) }},
		{0.8, func() { p.walkToEdgeAndPeek(gr) }},
		{0.4, func() { p.act = actFlip; p.rot = 0; p.hop(p.dir*30*p.S, 70); p.talk("flip", 50) }},
		{0.3, func() { p.act = actDance; p.actUntil = p.t + secs(2, 4); p.talk("dance", 90) }},
		{nightW(1.5, 0.3), func() { p.act = actSit; p.actUntil = p.t + 120; p.talk("yawn", 70) }},
		{chatterW, func() { p.lastChatter = p.t; p.talk("chatter", 100); p.act = actIdle; p.actUntil = p.t + 90 }},
	}
	total := 0.0
	for _, o := range options {
		total += o.w
	}
	r := rand.Float64() * total
	for _, o := range options {
		if r < o.w {
			o.f()
			return
		}
		r -= o.w
	}
}

func (p *Pet) explore(gr Seg) {
	var others, windows []Seg
	for _, s := range p.allSegs() {
		if s.Wid != gr.Wid || math.Abs(s.Y-gr.Y) > 1 {
			others = append(others, s)
			if s.Wid > 0 {
				windows = append(windows, s)
			}
		}
	}
	if len(windows) > 0 && chance(0.85) {
		others = windows
	}
	if len(others) == 0 {
		p.startWalk(gr, false, true)
		return
	}
	s := others[rand.Intn(len(others))]
	lo := s.X0 + p.spriteHalfW()
	hi := math.Max(lo+1, s.X1-p.spriteHalfW())
	p.goTo(rnd(lo, hi), s, actIdle)
	p.speed = rnd(90, 160) * p.S
	if chance(0.5) {
		p.talk("explore", 70)
	}
}

func (p *Pet) startWork(tl int) {
	p.act, p.tool, p.workStart = actWork, tl, p.t
	p.actUntil = p.t + secs(8, 16)
	p.walkTarget = nil
	p.talk([]string{"workWrite", "workLaptop", "workRead"}[tl], 80)
}

func (p *Pet) startWalk(gr Seg, run, toEdge bool) {
	p.act = actWalk
	if run {
		p.speed = rnd(170, 250) * p.S * p.speedMul()
	} else {
		p.speed = rnd(45, 110) * p.S * p.speedMul()
	}
	p.skipping = !run && chance(0.15)
	p.edgeWalk = toEdge
	p.actUntil = p.t + secs(4, 12)
	if run && chance(0.4) {
		p.talk("run", 50)
	}
	if toEdge {
		target := gr.X0 - 200
		if chance(0.5) {
			target = gr.X1 + 200
		}
		p.walkTarget = &target
		return
	}
	lo, hi := gr.X0+p.spriteHalfW(), gr.X1-p.spriteHalfW()
	if hi <= lo {
		p.startWalk(gr, run, true)
		return
	}
	dist := rnd(40, 300) * p.S
	if run {
		dist = rnd(40, 600) * p.S
	}
	if chance(0.5) {
		dist = -dist
	}
	target := clamp(p.x+dist, lo, hi)
	p.walkTarget = &target
}

func (p *Pet) walkTick(gr Seg) {
	if p.walkTarget == nil || p.t >= p.actUntil {
		p.act = actIdle
		p.actUntil = p.t + p.idleSecs(0.3, 1.5)
		return
	}
	target := *p.walkTarget
	p.dir = sgn(target - p.x)
	if chance(0.003) {
		p.act = actLook
		p.actUntil = p.t + secs(0.8, 1.6)
		return
	}
	if chance(0.002) {
		nt := p.x - p.dir*rnd(40, 160)*p.S
		p.walkTarget = &nt
		return
	}
	if p.skipping && p.t%18 == 0 {
		p.hop(p.dir*p.speed, 8)
		return
	}
	if math.Abs(target-p.x) < p.speed*p.dt+1 {
		p.x = target
		p.walkTarget = nil
		p.act = actIdle
		p.actUntil = p.t + p.idleSecs(0.3, 2)
		return
	}
	p.step(gr, p.edgeWalk || (gr.Wid != 0 && chance(0.0015)), false, p.edgeWalk)
}

func (p *Pet) walkToEdgeAndPeek(gr Seg) {
	if gr.Wid == 0 {
		p.startWalk(gr, false, false)
		return
	}
	side := 1.0
	if chance(0.5) {
		side = -1
	}
	if side > 0 {
		p.goalX = gr.X1 - p.spriteHalfW()*0.6
	} else {
		p.goalX = gr.X0 + p.spriteHalfW()*0.6
	}
	g := gr
	p.goalSeg = &g
	p.afterNav = actPeek
	p.act = actNav
	p.navUntil = p.t + 60*10
	p.speed = 70 * p.S
	p.dir = side
}

func (p *Pet) jumpSomewhere(gr Seg) bool {
	var cands, windows []Seg
	up := 450.0
	if gr.Wid == 0 {
		up = 820 // 바닥에서는 높은 창까지 큰 점프
	}
	for _, s := range p.allSegs() {
		if s.Wid == gr.Wid && s.Y == gr.Y {
			continue
		}
		dy := gr.Y - s.Y
		if dy <= -600*p.S || dy >= up*p.S {
			continue
		}
		tx := clamp(p.x, s.X0+20, s.X1-20)
		if math.Abs(tx-p.x) < 520*p.S && math.Abs(tx-p.x)+math.Abs(dy) > 30 && !p.fallsBack(tx, s.Y, gr) {
			cands = append(cands, s)
			if s.Wid > 0 {
				windows = append(windows, s)
			}
		}
	}
	pool := cands
	if len(windows) > 0 && !chance(0.2) {
		pool = windows
	}
	if len(pool) == 0 {
		return false
	}
	s := pool[rand.Intn(len(pool))]
	tx := clamp(p.x+rnd(-120, 120)*p.S, s.X0+20, s.X1-20)
	if p.fallsBack(tx, s.Y, gr) {
		tx = clamp(p.x, s.X0+20, s.X1-20)
	}
	if math.Abs(tx-p.x) > 200*p.S {
		p.talk("leap", 40)
	} else {
		p.talk("jump", 40)
	}
	p.jump(tx, s.Y)
	p.act = actIdle
	p.actUntil = p.t + 60
	return true
}

// 발판 끝에서 건너뛸 수 있는 다른 창
func (p *Pet) leapTarget(gr Seg, dir float64) (*Seg, float64) {
	edge := gr.X0
	if dir > 0 {
		edge = gr.X1
	}
	var cands []Seg
	var txs []float64
	hw := p.spriteHalfW()
	for _, s := range p.allSegs() {
		if (s.Wid == gr.Wid && math.Abs(s.Y-gr.Y) <= 1) || s.Wid == 0 || s.X1-s.X0 <= hw*2 {
			continue
		}
		near := s.X1
		if dir > 0 {
			near = s.X0
		}
		gap := (near - edge) * dir
		dy := gr.Y - s.Y
		if gap > -hw && gap < 520*p.S && dy > -650*p.S && dy < 360*p.S {
			into := rnd(hw, math.Max(hw+1, math.Min(220*p.S, s.X1-s.X0-hw)))
			if tx := near + dir*into; !p.fallsBack(tx, s.Y, gr) {
				cands = append(cands, s)
				txs = append(txs, tx)
			}
		}
	}
	if len(cands) == 0 {
		return nil, 0
	}
	i := rand.Intn(len(cands))
	return &cands[i], txs[i]
}

// 한 걸음. 발판 끝에서: 벽 타기 / 건너뛰기 / 매달리기 / 타고 내려가기 / 떨어지기 / 돌아서기
func (p *Pet) step(gr Seg, allowDrop, mustClimb, edgeWalk bool) {
	nx := p.x + p.dir*p.speed*p.dt
	if !(nx < gr.X0+10 || nx > gr.X1-10) {
		p.x = nx
		return
	}
	// 바로 앞이 살짝 높거나 낮은 턱이면 (겹친 창) 벽타기·큰 점프 대신 톡 오르내리기, 가끔 휘청
	if s := p.ledgeAhead(gr, p.dir); s != nil && (mustClimb || allowDrop || s.Y < gr.Y || chance(0.6)) {
		if s.Y > gr.Y && chance(0.35) {
			if p.dir > 0 {
				p.x = gr.X1 - 2
			} else {
				p.x = gr.X0 + 2
			}
			p.act = actTeeter
			p.actUntil = p.t + 50
			p.teeterLedge = s
			p.talk("teeter", 50)
		} else {
			p.stepOnto(*s, p.dir, gr)
		}
		return
	}
	if w, top := p.wallBlocking(gr, p.dir); w != nil && (mustClimb || chance(0.6)) {
		if p.dir > 0 {
			p.x = gr.X1 - 2
			p.startClimb(w.Wid, w.MinX, p.dir, true, *top)
		} else {
			p.x = gr.X0 + 2
			p.startClimb(w.Wid, w.MaxX, p.dir, true, *top)
		}
		return
	}
	leapP := 0.5 * p.moveMul()
	if edgeWalk {
		leapP = 0.8
	}
	if !mustClimb {
		if s, tx := p.leapTarget(gr, p.dir); s != nil && chance(leapP) {
			if p.dir > 0 {
				p.x = gr.X1 - 6
			} else {
				p.x = gr.X0 + 6
			}
			p.talk("leap", 50)
			p.jump(tx, s.Y)
			p.act = actIdle
			p.actUntil = p.t + 30
			return
		}
	}
	if allowDrop && gr.Wid != 0 {
		r := rand.Float64()
		if gr.Wid > 0 && r < 0.22 {
			p.startHang(gr, p.dir)
			return
		}
		if below := p.belowEdge(gr, p.dir); gr.Wid > 0 && r < 0.62 && below != nil {
			wall := gr.X0
			if p.dir > 0 {
				wall = gr.X1
			}
			// 옆면 타고 내려가기, 또는 엉덩이로 슝 미끄럼
			p.startClimb(gr.Wid, wall, -p.dir, false, *below)
			if r >= 0.42 && p.climb != nil {
				p.climb.Slide = true
				p.talk("slide", 50)
			}
			return
		}
		if p.dir > 0 {
			p.x = gr.X1 + 4
		} else {
			p.x = gr.X0 - 4
		}
		p.ground = nil
		p.vx = p.dir * math.Max(p.speed, 80*p.S)
		p.vy = -60 * p.S
	} else {
		p.dir = -p.dir
		p.walkTarget = nil
	}
}

func (p *Pet) goTo(tx float64, seg Seg, after Act) {
	p.goalX = tx
	p.goalSeg = &seg
	p.afterNav = after
	p.act = actNav
	p.navUntil = p.t + 60*20
	p.speed = 130 * p.S
}

func (p *Pet) navigate(gr Seg) {
	if p.t >= p.navUntil || p.goalSeg == nil {
		p.act = actIdle
		p.actUntil = p.t + 60
		return
	}
	gs := *p.goalSeg
	if gs.Wid > 0 {
		var best *Seg
		for _, s := range p.segs {
			if s.Wid == gs.Wid && (best == nil || math.Abs((s.X0+s.X1)/2-p.goalX) < math.Abs((best.X0+best.X1)/2-p.goalX)) {
				s := s
				best = &s
			}
		}
		if best == nil {
			p.act = actIdle
			return
		}
		gs = *best
		p.goalSeg = best
	} else if gs.Wid == -1 && p.textSeg != nil {
		gs = *p.textSeg
	}
	if p.food != nil && p.afterNav == actEat {
		p.goalX = p.food.x
		if p.food.seg != nil {
			gs = *p.food.seg
		}
	}
	tx := clamp(p.goalX, gs.X0+15, gs.X1-15)
	hw := p.spriteHalfW()

	switch {
	case gs.Wid == gr.Wid && math.Abs(gs.Y-gr.Y) < 1:
		if math.Abs(tx-p.x) < math.Max(4, p.speed*p.dt+1) {
			p.act = p.afterNav
			p.actUntil = p.t + secs(2, 5)
			if p.afterNav == actPeek {
				p.lookOverride = &[2]int{int(p.dir), 1}
				p.actUntil = p.t + secs(1, 2)
				if p.floorY-gr.Y > 250*p.S {
					p.talk("peek", 70)
				}
			}
			if p.afterNav == actEat {
				p.eatFood()
			}
			return
		}
		p.dir = sgn(tx - p.x)
		p.step(gr, false, true, false)
	case gs.Y < gr.Y-8:
		jx := clamp(p.x, gs.X0+20, gs.X1-20)
		if math.Abs(jx-p.x) < 450*p.S && gr.Y-gs.Y < 820*p.S {
			p.jump(clamp(tx, jx-220*p.S, jx+220*p.S), gs.Y)
		} else if w := findWin(p.wins, gs.Wid); w != nil && w.MaxY >= gr.Y-4 {
			leftSide := math.Abs(p.x-w.MinX) < math.Abs(p.x-w.MaxX)
			wallX, side := w.MaxX, -1.0
			if leftSide {
				wallX, side = w.MinX, 1
			}
			standX := wallX - side*hw
			if math.Abs(standX-p.x) < math.Max(4, p.speed*p.dt+2) || (p.x > w.MinX && p.x < w.MaxX) {
				p.startClimb(w.Wid, wallX, side, true, gs)
			} else {
				p.dir = sgn(standX - p.x)
				p.step(gr, true, true, false)
			}
		} else {
			p.dir = sgn(jx - p.x)
			p.step(gr, true, true, false)
		}
	default:
		jx := clamp(p.x, gs.X0+hw, gs.X1-hw)
		jt := clamp(tx, jx-200*p.S, jx+200*p.S)
		if math.Abs(jx-p.x) < 520*p.S && gs.Y-gr.Y < 700*p.S && !p.fallsBack(jt, gs.Y, gr) {
			p.jump(jt, gs.Y)
			if chance(0.5) {
				p.talk("leap", 40)
			}
			return
		}
		// 목표가 지금 창 밑에 가려져 있으면 목표 쪽 가까운 끝으로 걸어가서 내려감
		if tx > gr.X0 && tx < gr.X1 {
			p.dir = 1
			if tx-gr.X0 < gr.X1-tx {
				p.dir = -1
			}
		} else {
			p.dir = sgn(tx - p.x)
		}
		p.step(gr, true, true, false)
	}
}

func (p *Pet) wake() {
	if p.act != actSleep {
		return
	}
	p.act = actIdle
	p.actUntil = p.t + 60
	p.talk("wake", 50)
	p.hop(0, 12)
}

// MARK: 커서
func (p *Pet) react(mx, my, mv float64) {
	cy := p.y - p.spriteH()/2
	d := math.Hypot(mx-p.x, my-cy)
	if p.t%300 == 0 && chance(0.35) {
		p.ignoreCursorUntil = p.t + secs(2, 5)
	}
	moving := p.act == actWalk || p.act == actNav || p.ground == nil
	switch {
	case p.lookOverride != nil:
		p.eyeDX, p.eyeDY = p.lookOverride[0], p.lookOverride[1]
	case p.act == actDizzy:
		p.eyeDX = int(math.Sin(float64(p.t)/4) * 1.5)
		p.eyeDY = int(math.Cos(float64(p.t)/4) * 1.5)
	case p.act == actClimb:
		p.eyeDX, p.eyeDY = 0, -1
	case settings.FollowCursor && d < 220*p.S && p.t > p.ignoreCursorUntil:
		p.eyeDX, p.eyeDY = 0, 0
		if mx-p.x > 25 {
			p.eyeDX = 1
		} else if mx-p.x < -25 {
			p.eyeDX = -1
		}
		if my < cy-50 {
			p.eyeDY = -1
		} else if my > cy+50 {
			p.eyeDY = 1
		}
	default:
		p.eyeDX, p.eyeDY = 0, 0
		if moving {
			p.eyeDX = int(p.dir)
		}
	}
	if p.dragging || p.act == actSleep || p.act == actHang || p.act == actClimb {
		return
	}
	hw, sh := p.spriteHalfW(), p.spriteH()

	if math.Abs(mx-p.x) < hw && my > p.y-sh && my < p.y {
		p.hoverTicks++
		switch {
		case p.hoverTicks == 25:
			p.talk("pet", 100)
			p.hop(0, 10)
		case p.hoverTicks == 200:
			p.talk("purr", 120)
			p.act = actSit
			p.actUntil = p.t + 200
		case p.hoverTicks > 25 && p.hoverTicks%120 == 0:
			p.talk("pet", 80)
		}
	} else {
		p.hoverTicks = 0
	}

	if p.ground != nil && mv > 45*p.S && d < 110*p.S && p.t > p.startleCD {
		p.startleCD = p.t + 60*4
		p.talk("startle", 50)
		p.hop(sgn(p.x-mx)*180*p.S, 30)
		return
	}

	if d < 200*p.S && mv > 4 {
		s := sgn(mx - p.lastMX)
		if s != p.wiggleSign {
			p.wiggleFlips++
			p.wiggleSign = s
			p.wiggleUntil = p.t + 30
		}
	}
	if p.t > p.wiggleUntil {
		p.wiggleFlips = 0
	}
	if p.wiggleFlips >= 6 && p.ground != nil && settings.FollowCursor {
		p.wiggleFlips = 0
		p.talk("pounce", 50)
		p.jump(mx, math.Min(p.y, my+sh/2))
		return
	}

	if settings.FollowCursor && p.ground != nil && p.act == actIdle && math.Abs(mx-p.x) < 40 && my < p.y-sh-15 && my > p.y-sh-140*p.S &&
		p.t-p.lastMouseMoveTick > 60 && chance(1.0/240) {
		p.ground = nil
		p.vx = 0
		p.vy = -math.Sqrt(2 * p.g() * (p.y - my - sh/3))
		p.talk("gotcha", 50)
	}

	if settings.FollowCursor && p.ground != nil && (p.act == actIdle || p.act == actSit) && p.t > p.chaseCD &&
		p.t-p.lastMouseMoveTick > 60*6 && d > 200*p.S && chance(1.0/1500) {
		p.chaseCD = p.t + 60*90
		var best *Seg
		for _, s := range p.allSegs() {
			if s.Y >= my && mx >= s.X0 && mx <= s.X1 && (best == nil || s.Y < best.Y) {
				s := s
				best = &s
			}
		}
		if best != nil {
			p.talk("curious", 80)
			p.goTo(mx+rnd(-80, 80)*p.S, *best, actIdle)
		}
	}

	limit := 100
	if night() {
		limit = 40
	}
	if p.ground != nil && p.act != actNav && p.act != actEat && p.t-p.lastInputTick > 60*limit {
		p.act = actSleep
		p.talk("sleep", 60)
	}
}

// MARK: Claude Code 상태
func readMood() Mood {
	b, err := os.ReadFile(stateFile)
	if err != nil {
		return moodIdle
	}
	switch strings.TrimSpace(string(b)) {
	case "working":
		return moodWorking
	case "waiting":
		return moodWaiting
	case "done":
		if fi, err := os.Stat(stateFile); err == nil && time.Since(fi.ModTime()) > 5*time.Second {
			return moodIdle
		}
		return moodDone
	}
	return moodIdle
}

func (p *Pet) updateMood() {
	nm := moodIdle
	if settings.ClaudeReactions {
		nm = readMood()
	}
	if nm == p.mood {
		return
	}
	old := p.mood
	p.mood = nm
	if nm != moodIdle {
		p.wake()
	}
	switch nm {
	case moodDone:
		if old != moodDone {
			p.talk("done", 150)
			p.hop(0, 45)
		}
	case moodWaiting:
		p.talk("waiting", 150)
		if p.act != actNav {
			p.act = actIdle
		}
	case moodWorking:
		if p.ground != nil {
			p.startWalk(*p.ground, true, false)
		}
	}
}

// MARK: 앱·클릭·스크롤·키보드
func (p *Pet) onAppActivated(hwnd uintptr) {
	pid, _ := windowPID(hwnd)
	if !settings.ReactApps || int(pid) == os.Getpid() || p.t <= p.appCD {
		return
	}
	p.appCD = p.t + 120
	p.lastInputTick = p.t
	p.wake()
	exe := exeName(pid)
	name := exe
	if len(name) > 0 {
		name = strings.ToUpper(name[:1]) + name[1:]
	}
	if len(name) > 12 {
		name = name[:12]
	}
	has := func(keys ...string) bool {
		for _, k := range keys {
			if strings.Contains(exe, k) {
				return true
			}
		}
		return false
	}
	key, dance := "app", false
	switch {
	case has("spotify", "music", "melon", "itunes"):
		key, dance = "music", true
	case has("chrome", "msedge", "firefox", "brave", "opera", "whale"):
		key = "browser"
	case has("code", "cursor", "devenv", "idea", "windowsterminal", "powershell", "cmd", "wt"):
		key = "code"
	case has("discord", "kakaotalk", "slack", "telegram", "teams"):
		key = "chatApp"
	case has("steam", "league", "riot", "roblox", "valorant"):
		key = "game"
	case has("claude"):
		key = "self"
	case has("explorer"):
		key = "files"
	case has("notepad", "winword", "hwp", "obsidian", "notion"):
		key = "writing"
	case has("zoom"):
		key = "call"
	}
	p.talk(key, 100, name)
	// 그 앱의 창 위로 가끔 이동
	if p.dragging || p.ground == nil || !chance(map[bool]float64{true: 0.9, false: 0.4}[dance]) {
		return
	}
	p.refreshWorld()
	for _, s := range p.segs {
		if s.Pid == pid {
			after := actIdle
			if dance {
				after = actDance
			}
			p.goTo(rnd(s.X0+30, math.Max(s.X0+31, s.X1-30)), s, after)
			return
		}
	}
}

func (p *Pet) onGlobalClick() {
	p.lastInputTick = p.t
	// shortcut: 파일 끌기는 탐색기·바탕화면에서 누르고 움직이는 것으로 짐작함, 정확히 하려면 IDropTarget 으로 바꿀 것
	mx, my := cursorPos()
	p.pressAtX, p.pressAtY = mx, my
	h, _, _ := pWindowFromPoint.Call(uintptr(int32(mx)) | uintptr(int32(my))<<32)
	root, _, _ := pGetAncestor.Call(h, 2) // GA_ROOT
	cls := make([]uint16, 64)
	pGetClassNameW.Call(root, ptr(&cls[0]), 64)
	switch syscall.UTF16ToString(cls) {
	case "CabinetWClass", "Progman", "WorkerW":
		p.pressFromFiles = true
	default:
		p.pressFromFiles = false
	}
	p.wake()
	p.clickTimes = append(p.clickTimes, p.t)
	kept := p.clickTimes[:0]
	for _, c := range p.clickTimes {
		if p.t-c <= 60 {
			kept = append(kept, c)
		}
	}
	p.clickTimes = kept
	if len(p.clickTimes) >= 6 && p.t > p.clickCD {
		p.clickCD = p.t + 60*8
		p.talk("click", 70)
		return
	}
	if p.ground != nil && (p.act == actIdle || p.act == actSit) && chance(0.25) {
		mx, my := cursorPos()
		dy := 0
		if my < p.y-80 {
			dy = -1
		}
		p.setLook(int(sgn(mx-p.x)), dy, 48)
		p.actUntil = max(p.actUntil, p.t+40)
	}
}

func (p *Pet) onScroll(delta float64) {
	p.lastInputTick = p.t
	p.scrollAcc += math.Abs(delta)
	if p.scrollAcc > 4000 && p.t > p.scrollCD {
		p.scrollAcc = 0
		p.scrollCD = p.t + 60*10
		if p.ground != nil && (p.act == actIdle || p.act == actSit) {
			p.talk("scroll", 80)
		}
	}
	if p.t%120 == 0 {
		p.scrollAcc = 0
	}
}

func (p *Pet) onKey(vk uint32) {
	if !settings.ReactTyping {
		return
	}
	p.lastInputTick = p.t
	p.wake()
	gap := p.t - p.lastKeyTick
	p.lastKeyTick = p.t
	if keyDown(0x11) { // Ctrl
		switch vk {
		case 'C':
			if chance(0.5) {
				p.talk("copy", 50)
			}
		case 'V':
			if chance(0.5) {
				p.talk("paste", 50)
			}
		case 'Z':
			if chance(0.6) {
				p.talk("undo", 50)
			}
		case 'S':
			p.talk("save", 60)
			p.hop(0, 16)
		}
		return
	}
	if vk == 0x2C || (vk == 'S' && keyDown(0x5B) && keyDown(0x10)) { // PrintScreen, Win+Shift+S
		p.talk("screenshot", 90)
		p.act = actWave
		p.actUntil = p.t + 90
		return
	}
	p.keyCount++
	p.textSegUntil = max(p.textSegUntil, p.t+60*6)
	if gap > 180 {
		p.keyCount, p.backCount = 0, 0
		// 커서(캐럿)가 있는 줄 위로 올라가 구경 (가끔)
		if r, ok := caretRect(); ok && chance(0.6) && !p.dragging && p.ground != nil &&
			r.MinY > p.topLimit+p.spriteH()+4 && r.MinY < p.floorY-10 {
			ts := Seg{r.MinX - 160*p.S, r.MinX + 160*p.S, r.MinY, -1, 0}
			p.textSeg = &ts
			p.textSegUntil = p.t + 60*6
			p.goTo(clamp(p.x, ts.X0+30, ts.X1-30), ts, actIdle)
		}
	}
	switch {
	case vk == 0x08:
		p.backCount++
		if p.backCount%12 == 0 {
			p.talk("backspace", 50)
		}
	case vk == 0x0D && chance(0.4):
		p.talk("enter", 60)
	case p.keyCount == 60:
		p.talk("typeFast", 70)
	case p.keyCount%40 == 39:
		p.talk("typing", 60)
	}
}

// 지금 입력 중인 앱의 캐럿 위치 (캐럿을 쓰는 앱만)
func caretRect() (Win, bool) {
	var gti GUITHREADINFO
	gti.Size = uint32(unsafe.Sizeof(gti))
	if r, _, _ := pGetGUIThreadInfo.Call(0, ptr(&gti)); r == 0 || gti.HwndCaret == 0 {
		return Win{}, false
	}
	pt := POINT{gti.RcCaret.Left, gti.RcCaret.Top}
	pClientToScreen.Call(gti.HwndCaret, ptr(&pt))
	h := float64(gti.RcCaret.Bottom - gti.RcCaret.Top)
	return Win{MinX: float64(pt.X), MinY: float64(pt.Y), MaxX: float64(pt.X) + 2, MaxY: float64(pt.Y) + h}, true
}

// MARK: 먹이
func (p *Pet) feed() {
	if p.food != nil {
		pDestroyWindow.Call(p.food.surf.hwnd)
		p.food.surf.free()
	}
	size := int(4 * p.U * 0.8)
	hwnd := createLayered(size, size, true)
	f := &Food{surf: newSurface(hwnd, size, size), x: clamp(p.x+rnd(-300, 300)*p.S, 40, p.screenW-40), y: p.topLimit + 10}
	drawCookie(f.surf, p.U*0.8)
	p.food = f
	p.talk("food", 60)
}

func (p *Pet) updateFood() {
	f := p.food
	if f == nil {
		return
	}
	if f.seg == nil {
		prev := f.y
		f.vy = math.Min(f.vy+p.g()*p.dt, p.maxFall())
		f.y += f.vy * p.dt
		var best *Seg
		for _, s := range p.allSegs() {
			if s.Y >= prev && s.Y <= f.y && f.x >= s.X0 && f.x <= s.X1 && (best == nil || s.Y < best.Y) {
				s := s
				best = &s
			}
		}
		if best == nil && f.y >= p.floorY {
			fs := p.floorSeg()
			best = &fs
		}
		if best != nil {
			f.y, f.vy, f.seg = best.Y, 0, best
			if p.ground != nil && p.act != actEat {
				p.goTo(f.x, *best, actEat)
				p.speed = 200 * p.S
				p.talk("foodLand", 50)
			}
		}
	} else if f.seg.Wid > 0 {
		var fresh *Seg
		for _, s := range p.segs {
			if s.Wid == f.seg.Wid && f.x >= s.X0 && f.x <= s.X1 {
				s := s
				fresh = &s
			}
		}
		if fresh != nil {
			f.y, f.seg = fresh.Y, fresh
		} else {
			f.seg = nil
		}
	}
	f.surf.present(int(f.x)-f.surf.w/2, int(f.y)-f.surf.h)
	if f.seg != nil && p.ground != nil && p.act != actNav && p.act != actEat && p.act != actSleep && p.t%120 == 0 {
		p.goTo(f.x, *f.seg, actEat)
		p.speed = 200 * p.S
	}
}

func (p *Pet) eatFood() {
	if p.food == nil || math.Abs(p.food.x-p.x) >= p.spriteHalfW()*1.5 {
		return
	}
	pDestroyWindow.Call(p.food.surf.hwnd)
	p.food.surf.free()
	p.food = nil
	p.act = actEat
	p.actUntil = p.t + 90
	p.talk("eat", 100)
}

// MARK: 마우스 (펫 창에서)
func (p *Pet) mouseDown() {
	// 팻말을 들고 있을 때: 팻말을 누르면 그 형식으로, 몸을 누르면 그만두기
	if pk := p.pick; pk != nil && pk.endAt == 0 {
		p.swallowClick = true
		if p.pickHover >= 0 {
			p.choose(p.pickHover)
		} else {
			p.cancelPick()
		}
		return
	}
	p.pressed = true
	p.pressX, p.pressY = cursorPos()
}

func (p *Pet) mouseMove() {
	if !p.pressed || p.dragging {
		return
	}
	mx, my := cursorPos()
	if math.Hypot(mx-p.pressX, my-p.pressY) > 3 {
		p.dragging = true
		p.ground, p.hangSeg, p.climb = nil, nil, nil
		p.act = actIdle
		p.rot = 0
		p.grabX, p.grabY = mx-p.x, my-p.y
		p.mouseHist = []histPt{{mx, my, time.Now()}}
		p.shakeFlips = 0
		p.talk("grab", 100000)
	}
}

func (p *Pet) mouseUp() {
	p.pressed = false
	if p.swallowClick {
		p.swallowClick = false
		return
	}
	if !p.dragging {
		p.pendingChatAt = p.t + p.dblTicks // 더블클릭이 아니면 대화창
		return
	}
	p.dragging = false
	p.bubbleUntil = 0 // 잡혀 있을 때 대사 지우기
	p.vx, p.vy = 0, 0
	if n := len(p.mouseHist); n >= 2 {
		a, b := p.mouseHist[0], p.mouseHist[n-1]
		if dtm := b.at.Sub(a.at).Seconds(); dtm > 0 {
			p.vx = clamp((b.x-a.x)/dtm, -2500*p.S, 2500*p.S)
			p.vy = clamp((b.y-a.y)/dtm, -2500*p.S, 2500*p.S)
		}
	}
	spd := math.Hypot(p.vx, p.vy)
	switch {
	case p.shakeFlips >= 6:
		p.act = actDizzy
		p.actUntil = p.t + 150
		p.talk("dizzy", 120)
	case spd > 1400*p.S:
		p.act = actFlip
		p.talk("throwHard", 70)
	case spd > 500*p.S:
		p.talk("throw", 60)
	default:
		p.talk("putDown", 60)
	}
}

func (p *Pet) doubleClick() {
	p.pendingChatAt = 0
	if p.ground != nil {
		p.act = actFlip
		p.rot = 0
		p.hop(0, 80)
		p.talk("flip", 60)
	}
}
