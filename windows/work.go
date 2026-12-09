//go:build windows

package main

// 업무 도우미 (Mac 판 ChatPanel.clip / Reader 와 같은 동작):
//   클립보드 정리 — 복사해 둔 글을 요약·번역·다듬기·맞춤법 해서 결과를 다시 클립보드에 넣음
//   파일 읽기 — 펫에 놓은 파일을 펫 폴더 inbox 로 복사해 Claude 가 읽고 요약 (Claude 는 펫 폴더 안만 읽을 수 있음)

import (
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

var (
	pOpenClipboard    = user32.NewProc("OpenClipboard")
	pCloseClipboard   = user32.NewProc("CloseClipboard")
	pEmptyClipboard   = user32.NewProc("EmptyClipboard")
	pGetClipboardData = user32.NewProc("GetClipboardData")
	pSetClipboardData = user32.NewProc("SetClipboardData")
	pGlobalAlloc      = kernel32.NewProc("GlobalAlloc")
	pGlobalLock       = kernel32.NewProc("GlobalLock")
	pGlobalUnlock     = kernel32.NewProc("GlobalUnlock")
)

const cfUnicodeText = 13

var clipKinds = []string{"Summary", "Translate", "Polish", "Fix"}

func getClipboard() string {
	if r, _, _ := pOpenClipboard.Call(pet.hwnd); r == 0 {
		return ""
	}
	defer pCloseClipboard.Call()
	h, _, _ := pGetClipboardData.Call(cfUnicodeText)
	if h == 0 {
		return ""
	}
	p, _, _ := pGlobalLock.Call(h)
	if p == 0 {
		return ""
	}
	defer pGlobalUnlock.Call(h)
	var u []uint16
	for i := uintptr(0); ; i += 2 {
		c := *(*uint16)(unsafe.Pointer(p + i))
		if c == 0 {
			break
		}
		u = append(u, c)
	}
	return syscall.UTF16ToString(u)
}

func setClipboard(s string) bool {
	u, err := syscall.UTF16FromString(s)
	if err != nil {
		return false
	}
	if r, _, _ := pOpenClipboard.Call(pet.hwnd); r == 0 {
		return false
	}
	defer pCloseClipboard.Call()
	pEmptyClipboard.Call()
	h, _, _ := pGlobalAlloc.Call(0x0002, uintptr(len(u)*2)) // GMEM_MOVEABLE
	if h == 0 {
		return false
	}
	p, _, _ := pGlobalLock.Call(h)
	copy(unsafe.Slice((*uint16)(unsafe.Pointer(p)), len(u)), u)
	pGlobalUnlock.Call(h)
	r, _, _ := pSetClipboardData.Call(cfUnicodeText, h) // 성공하면 메모리는 시스템 것
	return r != 0
}

// 클립보드 정리: 글이 없으면 펫이 알려 줌
func (p *Pet) clip(kind string) {
	text := strings.TrimSpace(getClipboard())
	if text == "" {
		p.say(ui("clipEmpty"), 150)
		return
	}
	if chatBusy {
		p.openChat()
		return
	}
	r := []rune(text)
	if len(r) > 30000 { // shortcut: 아주 긴 글은 앞 3만 자만, 필요하면 나눠 보내기로
		r = r[:30000]
		text = string(r)
	}
	preview := strings.ReplaceAll(text, "\n", " ")
	if pr := []rune(preview); len(pr) > 60 {
		preview = string(pr[:60]) + "…"
	}
	p.openChat()
	ask(ui("clip"+kind)+"\n“"+preview+"”", ui("clipPrompt"+kind)+" "+ui("clipGuard")+"\n\n---\n"+text+"\n---", modeClip)
}

// MARK: 파일 읽기
const readSign = "@read" // 형식 팻말 사이에 끼는 '읽기' 팻말 표시
const maxReadFiles = 5

var readable = []string{"pdf", "png", "jpg", "jpeg", "gif", "webp", "txt", "md", "csv", "tsv", "json", "log", "xml", "html", "htm", "yaml", "yml"}
var inboxDir = filepath.Join(petDir, "inbox")

func isReadable(path string) bool { return slices.Contains(readable, extOf(path)) }

func clearInbox() { _ = os.RemoveAll(inboxDir) }

// inbox 에 넣은 파일들의 펫 폴더 기준 경로 (예: inbox/보고서.pdf)
func stageFiles(files []string) []string {
	clearInbox()
	_ = os.MkdirAll(inboxDir, 0o755)
	var names []string
	for i, f := range files {
		if len(names) == maxReadFiles {
			break
		}
		if !isReadable(f) {
			continue
		}
		name := filepath.Base(f)
		if _, err := os.Stat(filepath.Join(inboxDir, name)); err == nil { // 다른 폴더의 같은 이름
			name = strconv.Itoa(i+1) + "-" + name
		}
		if copyFile(f, filepath.Join(inboxDir, name)) != nil {
			continue
		}
		names = append(names, "inbox/"+name)
	}
	return names
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, err = io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func (p *Pet) readFiles(files []string) {
	if chatBusy {
		p.openChat()
		return
	}
	go func() {
		names := stageFiles(files)
		onUI(func() {
			if len(names) == 0 {
				p.say(ui("convertFailed"), 150)
				return
			}
			var shown []string
			for _, f := range files[:min(len(files), maxReadFiles)] {
				shown = append(shown, filepath.Base(f))
			}
			s := strings.ReplaceAll(ui("readShown"), "%@", strings.Join(shown, ", "))
			if len(files) > maxReadFiles {
				s += "\n" + ui("readTooMany")
			}
			p.openChat()
			if ai, _ := aiCurrent(); ai != nil { // Gemini·Groq 는 파일을 직접 못 읽으니 내용을 담아 보냄
				prompt, images := inlineFiles(names, ai.id == "gemini")
				ask(s, prompt, modeFile, images...)
				return
			}
			ask(s, strings.ReplaceAll(ui("readPrompt"), "%@", strings.Join(names, ", ")), modeFile)
		})
	}()
}
