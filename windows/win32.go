//go:build windows

package main

// 필요한 Win32 API 만 표준 라이브러리 syscall 로 직접 불러씀 (외부 의존성 없음).

import (
	"syscall"
	"unsafe"
)

var (
	user32   = syscall.NewLazyDLL("user32.dll")
	gdi32    = syscall.NewLazyDLL("gdi32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")
	dwmapi   = syscall.NewLazyDLL("dwmapi.dll")

	pRegisterClassExW              = user32.NewProc("RegisterClassExW")
	pCreateWindowExW               = user32.NewProc("CreateWindowExW")
	pDefWindowProcW                = user32.NewProc("DefWindowProcW")
	pDestroyWindow                 = user32.NewProc("DestroyWindow")
	pGetMessageW                   = user32.NewProc("GetMessageW")
	pTranslateMessage              = user32.NewProc("TranslateMessage")
	pDispatchMessageW              = user32.NewProc("DispatchMessageW")
	pPostQuitMessage               = user32.NewProc("PostQuitMessage")
	pPostMessageW                  = user32.NewProc("PostMessageW")
	pSendMessageW                  = user32.NewProc("SendMessageW")
	pSetTimer                      = user32.NewProc("SetTimer")
	pUpdateLayeredWindow           = user32.NewProc("UpdateLayeredWindow")
	pGetCursorPos                  = user32.NewProc("GetCursorPos")
	pEnumWindows                   = user32.NewProc("EnumWindows")
	pIsWindowVisible               = user32.NewProc("IsWindowVisible")
	pIsIconic                      = user32.NewProc("IsIconic")
	pGetWindowLongPtrW             = user32.NewProc("GetWindowLongPtrW")
	pGetWindowTextLengthW          = user32.NewProc("GetWindowTextLengthW")
	pGetClassNameW                 = user32.NewProc("GetClassNameW")
	pGetWindowThreadProcessId      = user32.NewProc("GetWindowThreadProcessId")
	pGetWindowRect                 = user32.NewProc("GetWindowRect")
	pSystemParametersInfoW         = user32.NewProc("SystemParametersInfoW")
	pGetSystemMetrics              = user32.NewProc("GetSystemMetrics")
	pSetCapture                    = user32.NewProc("SetCapture")
	pReleaseCapture                = user32.NewProc("ReleaseCapture")
	pSetWindowsHookExW             = user32.NewProc("SetWindowsHookExW")
	pCallNextHookEx                = user32.NewProc("CallNextHookEx")
	pSetWinEventHook               = user32.NewProc("SetWinEventHook")
	pGetAsyncKeyState              = user32.NewProc("GetAsyncKeyState")
	pWindowFromPoint               = user32.NewProc("WindowFromPoint")
	pGetForegroundWindow           = user32.NewProc("GetForegroundWindow")
	pGetAncestor                   = user32.NewProc("GetAncestor")
	pCreatePopupMenu               = user32.NewProc("CreatePopupMenu")
	pAppendMenuW                   = user32.NewProc("AppendMenuW")
	pTrackPopupMenu                = user32.NewProc("TrackPopupMenu")
	pDestroyMenu                   = user32.NewProc("DestroyMenu")
	pSetForegroundWindow           = user32.NewProc("SetForegroundWindow")
	pShowWindow                    = user32.NewProc("ShowWindow")
	pSetWindowTextW                = user32.NewProc("SetWindowTextW")
	pGetWindowTextW                = user32.NewProc("GetWindowTextW")
	pIsDialogMessageW              = user32.NewProc("IsDialogMessageW")
	pGetGUIThreadInfo              = user32.NewProc("GetGUIThreadInfo")
	pClientToScreen                = user32.NewProc("ClientToScreen")
	pLoadCursorW                   = user32.NewProc("LoadCursorW")
	pSetProcessDpiAwarenessContext = user32.NewProc("SetProcessDpiAwarenessContext")
	pSetProcessDPIAware            = user32.NewProc("SetProcessDPIAware")
	pGetDpiForSystem               = user32.NewProc("GetDpiForSystem")
	pGetDC                         = user32.NewProc("GetDC")
	pReleaseDC                     = user32.NewProc("ReleaseDC")
	pMoveWindow                    = user32.NewProc("MoveWindow")
	pGetClientRect                 = user32.NewProc("GetClientRect")
	pGetDoubleClickTime            = user32.NewProc("GetDoubleClickTime")
	pSetFocus                      = user32.NewProc("SetFocus")

	pCreateCompatibleDC    = gdi32.NewProc("CreateCompatibleDC")
	pCreateDIBSection      = gdi32.NewProc("CreateDIBSection")
	pSelectObject          = gdi32.NewProc("SelectObject")
	pDeleteObject          = gdi32.NewProc("DeleteObject")
	pCreateFontW           = gdi32.NewProc("CreateFontW")
	pSetBkMode             = gdi32.NewProc("SetBkMode")
	pSetTextColor          = gdi32.NewProc("SetTextColor")
	pTextOutW              = gdi32.NewProc("TextOutW")
	pCreateSolidBrush      = gdi32.NewProc("CreateSolidBrush")
	pCreatePen             = gdi32.NewProc("CreatePen")
	pSetBkColor            = gdi32.NewProc("SetBkColor")
	pRoundRect             = gdi32.NewProc("RoundRect")
	pFillRect              = user32.NewProc("FillRect")
	pDrawTextW             = user32.NewProc("DrawTextW")
	pBeginPaint            = user32.NewProc("BeginPaint")
	pEndPaint              = user32.NewProc("EndPaint")
	pInvalidateRect        = user32.NewProc("InvalidateRect")
	pDwmSetWindowAttribute = dwmapi.NewProc("DwmSetWindowAttribute")
	pGetTextExtentPoint32W = gdi32.NewProc("GetTextExtentPoint32W")
	pGdiFlush              = gdi32.NewProc("GdiFlush")

	pGetModuleHandleW           = kernel32.NewProc("GetModuleHandleW")
	pOpenProcess                = kernel32.NewProc("OpenProcess")
	pQueryFullProcessImageNameW = kernel32.NewProc("QueryFullProcessImageNameW")
	pCloseHandle                = kernel32.NewProc("CloseHandle")
	pCreateMutexW               = kernel32.NewProc("CreateMutexW")

	pDwmGetWindowAttribute = dwmapi.NewProc("DwmGetWindowAttribute")
)

const (
	WS_POPUP            = 0x80000000
	WS_CHILD            = 0x40000000
	WS_VISIBLE          = 0x10000000
	WS_BORDER           = 0x00800000
	WS_VSCROLL          = 0x00200000
	WS_TABSTOP          = 0x00010000
	WS_OVERLAPPEDWINDOW = 0x00CF0000
	WS_MAXIMIZEBOX      = 0x00010000
	WS_EX_LAYERED       = 0x00080000
	WS_EX_TOPMOST       = 0x00000008
	WS_EX_TOOLWINDOW    = 0x00000080
	WS_EX_NOACTIVATE    = 0x08000000
	WS_EX_TRANSPARENT   = 0x00000020
	CS_DBLCLKS          = 0x0008

	ES_MULTILINE     = 0x0004
	ES_AUTOVSCROLL   = 0x0040
	ES_AUTOHSCROLL   = 0x0080
	ES_READONLY      = 0x0800
	BS_DEFPUSHBUTTON = 0x0001

	WM_DESTROY        = 0x0002
	WM_SIZE           = 0x0005
	WM_CLOSE          = 0x0010
	WM_SETFONT        = 0x0030
	WM_COMMAND        = 0x0111
	WM_TIMER          = 0x0113
	WM_MOUSEMOVE      = 0x0200
	WM_LBUTTONDOWN    = 0x0201
	WM_LBUTTONUP      = 0x0202
	WM_LBUTTONDBLCLK  = 0x0203
	WM_RBUTTONUP      = 0x0205
	WM_MOUSEWHEEL     = 0x020A
	WM_KEYDOWN        = 0x0100
	WM_SYSKEYDOWN     = 0x0104
	WM_POWERBROADCAST = 0x0218
	WM_APP            = 0x8000
	EM_SETSEL         = 0x00B1
	EM_REPLACESEL     = 0x00C2

	WH_KEYBOARD_LL                    = 13
	WH_MOUSE_LL                       = 14
	EVENT_SYSTEM_FOREGROUND           = 3
	SPI_GETWORKAREA                   = 0x0030
	ULW_ALPHA                         = 2
	TPM_RETURNCMD                     = 0x0100
	TPM_RIGHTBUTTON                   = 0x0002
	MF_STRING                         = 0
	MF_SEPARATOR                      = 0x800
	SW_HIDE                           = 0
	SW_SHOW                           = 5
	DWMWA_EXTENDED_FRAME_BOUNDS       = 9
	DWMWA_CLOAKED                     = 14
	PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
	PBT_APMRESUMEAUTOMATIC            = 0x12
)

type POINT struct{ X, Y int32 }
type RECT struct{ Left, Top, Right, Bottom int32 }

type PAINTSTRUCT struct {
	Hdc         uintptr
	Erase       int32
	Paint       RECT
	Restore     int32
	IncUpdate   int32
	RGBReserved [32]byte
}

type DRAWITEMSTRUCT struct {
	CtlType, CtlID, ItemID, ItemAction, ItemState uint32
	HwndItem, Hdc                                 uintptr
	Item                                          RECT
	ItemData                                      uintptr
}
type SIZE struct{ CX, CY int32 }
type MSG struct {
	Hwnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      POINT
	Private uint32
}
type WNDCLASSEXW struct {
	Size       uint32
	Style      uint32
	WndProc    uintptr
	ClsExtra   int32
	WndExtra   int32
	Instance   uintptr
	Icon       uintptr
	Cursor     uintptr
	Background uintptr
	MenuName   *uint16
	ClassName  *uint16
	IconSm     uintptr
}
type BITMAPINFOHEADER struct {
	Size          uint32
	Width         int32
	Height        int32
	Planes        uint16
	BitCount      uint16
	Compression   uint32
	SizeImage     uint32
	XPelsPerMeter int32
	YPelsPerMeter int32
	ClrUsed       uint32
	ClrImportant  uint32
}
type BLENDFUNCTION struct{ BlendOp, BlendFlags, SourceConstantAlpha, AlphaFormat byte }
type KBDLLHOOKSTRUCT struct {
	VkCode, ScanCode, Flags, Time uint32
	ExtraInfo                     uintptr
}
type MSLLHOOKSTRUCT struct {
	Pt                     POINT
	MouseData, Flags, Time uint32
	ExtraInfo              uintptr
}
type GUITHREADINFO struct {
	Size, Flags                                                                uint32
	HwndActive, HwndFocus, HwndCapture, HwndMenuOwner, HwndMoveSize, HwndCaret uintptr
	RcCaret                                                                    RECT
}

func u16(s string) *uint16    { p, _ := syscall.UTF16PtrFromString(s); return p }
func ptr[T any](v *T) uintptr { return uintptr(unsafe.Pointer(v)) }

func cursorPos() (float64, float64) {
	var p POINT
	pGetCursorPos.Call(ptr(&p))
	return float64(p.X), float64(p.Y)
}

func keyDown(vk int) bool {
	r, _, _ := pGetAsyncKeyState.Call(uintptr(vk))
	return r&0x8000 != 0
}

func windowPID(hwnd uintptr) (pid uint32, thread uintptr) {
	thread, _, _ = pGetWindowThreadProcessId.Call(hwnd, ptr(&pid))
	return
}

// 창을 띄운 프로세스의 exe 이름 (소문자, 확장자 제외)
func exeName(pid uint32) string {
	h, _, _ := pOpenProcess.Call(PROCESS_QUERY_LIMITED_INFORMATION, 0, uintptr(pid))
	if h == 0 {
		return ""
	}
	defer pCloseHandle.Call(h)
	buf := make([]uint16, 1024)
	n := uint32(len(buf))
	if r, _, _ := pQueryFullProcessImageNameW.Call(h, 0, ptr(&buf[0]), ptr(&n)); r == 0 {
		return ""
	}
	full := syscall.UTF16ToString(buf[:n])
	base := full
	for i := len(full) - 1; i >= 0; i-- {
		if full[i] == '\\' || full[i] == '/' {
			base = full[i+1:]
			break
		}
	}
	if len(base) > 4 && (base[len(base)-4:] == ".exe" || base[len(base)-4:] == ".EXE") {
		base = base[:len(base)-4]
	}
	return toLower(base)
}

func toLower(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c + 32
		}
	}
	return string(b)
}

// 레이어드(투명) 창 + 32비트 DIB. 알파가 0인 픽셀은 클릭이 아래로 통과함.
type Surface struct {
	hwnd uintptr
	dc   uintptr
	bmp  uintptr
	bits []uint32
	w, h int
}

func newSurface(hwnd uintptr, w, h int) *Surface {
	dc, _, _ := pCreateCompatibleDC.Call(0)
	bi := BITMAPINFOHEADER{Size: uint32(unsafe.Sizeof(BITMAPINFOHEADER{})), Width: int32(w), Height: -int32(h), Planes: 1, BitCount: 32}
	var bits uintptr
	bmp, _, _ := pCreateDIBSection.Call(dc, ptr(&bi), 0, ptr(&bits), 0, 0)
	pSelectObject.Call(dc, bmp)
	return &Surface{hwnd: hwnd, dc: dc, bmp: bmp, bits: unsafe.Slice((*uint32)(unsafe.Pointer(bits)), w*h), w: w, h: h}
}

func (s *Surface) clear() { clear(s.bits) }

func (s *Surface) free() {
	pDeleteObject.Call(s.bmp)
	deleteDC.Call(s.dc)
}

var deleteDC = gdi32.NewProc("DeleteDC")

func (s *Surface) fill(x, y, w, h float64, c uint32) {
	x0, y0 := int(x+0.5), int(y+0.5)
	x1, y1 := int(x+w+0.5), int(y+h+0.5)
	x0, y0 = max(x0, 0), max(y0, 0)
	x1, y1 = min(x1, s.w), min(y1, s.h)
	for yy := y0; yy < y1; yy++ {
		row := s.bits[yy*s.w : yy*s.w+s.w]
		for xx := x0; xx < x1; xx++ {
			row[xx] = c
		}
	}
}

func (s *Surface) present(x, y int) {
	screen, _, _ := pGetDC.Call(0)
	dst := POINT{int32(x), int32(y)}
	size := SIZE{int32(s.w), int32(s.h)}
	src := POINT{}
	blend := BLENDFUNCTION{0, 0, 255, 1}
	pUpdateLayeredWindow.Call(s.hwnd, screen, ptr(&dst), ptr(&size), s.dc, ptr(&src), 0, ptr(&blend), ULW_ALPHA)
	pReleaseDC.Call(0, screen)
}

func textSize(dc uintptr, s string) (int, int) {
	u, _ := syscall.UTF16FromString(s)
	var sz SIZE
	pGetTextExtentPoint32W.Call(dc, ptr(&u[0]), uintptr(len(u)-1), ptr(&sz))
	return int(sz.CX), int(sz.CY)
}

func textOut(dc uintptr, x, y int, s string) {
	u, _ := syscall.UTF16FromString(s)
	pTextOutW.Call(dc, uintptr(x), uintptr(y), ptr(&u[0]), uintptr(len(u)-1))
}
