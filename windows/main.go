//go:build windows

// ClaudePet for Windows: 픽셀 Claude 캐릭터가 창들 위를 돌아다니는 데스크톱 펫.
// Mac 판(main.swift)과 같은 동작·설정 파일·대사(lines.json)를 씀.
//
//	ClaudePet.exe                    펫 실행
//	ClaudePet.exe --state working    Claude Code 훅이 상태를 기록할 때 씀
//	ClaudePet.exe --install-hooks    Claude Code 훅 추가
//	ClaudePet.exe --uninstall-hooks  Claude Code 훅 제거
package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
)

//go:embed lines.json
var linesJSON []byte

var (
	home, _      = os.UserHomeDir()
	petDir       = filepath.Join(home, ".claude-pet")
	stateFile    = filepath.Join(petDir, "state")
	settingsFile = filepath.Join(petDir, "settings.json")
)

// MARK: 설정 (Mac 판과 같은 JSON)
type Settings struct {
	Language         string  `json:"language"`
	Size             float64 `json:"size"`
	Activity         int     `json:"activity"`
	Gravity          float64 `json:"gravity"`
	Talk             int     `json:"talk"`
	Color            string  `json:"color"`
	FollowCursor     bool    `json:"followCursor"`
	ReactTyping      bool    `json:"reactTyping"`
	ReactApps        bool    `json:"reactApps"`
	ClaudeReactions  bool    `json:"claudeReactions"`
	LaunchAtLogin    bool    `json:"launchAtLogin"`
	ShowInFullScreen bool    `json:"showInFullScreen"`
	LastVersion      string  `json:"lastVersion"` // 마지막으로 실행한 버전 (업데이트 뒤 새 기능 소개를 한 번 보여 주려고)
	AI               string  `json:"ai"`          // 대화에 쓸 AI: "" Claude Code, "groq" (키는 자격 증명 관리자에)
}

var firstRun = func() bool { _, err := os.Stat(settingsFile); return os.IsNotExist(err) }()
var settings = loadSettings()

func loadSettings() Settings {
	s := Settings{Language: "en", Size: 1, Activity: 1, Gravity: 1, Talk: 2, Color: "orange",
		FollowCursor: true, ReactTyping: true, ReactApps: true, ClaudeReactions: true, ShowInFullScreen: true}
	if b, err := os.ReadFile(settingsFile); err == nil {
		_ = json.Unmarshal(b, &s) // 없는 항목은 기본값 유지
	}
	s.Activity = min(max(s.Activity, 0), 2)
	s.Talk = min(max(s.Talk, 0), 3)
	return s
}

func (s Settings) save() {
	_ = os.MkdirAll(petDir, 0o755)
	b, _ := json.MarshalIndent(s, "", "  ")
	_ = os.WriteFile(settingsFile, b, 0o644)
}

var colorOrder = []string{"orange", "blue", "green", "pink", "purple", "gray"}
var colorRGB = map[string]uint32{
	"orange": 0xD97857, "blue": 0x5C8FE6, "green": 0x66B86B,
	"pink": 0xED85AD, "purple": 0x9E78DB, "gray": 0x9E9EA3,
}

func bodyColor() uint32 {
	c, ok := colorRGB[settings.Color]
	if !ok {
		c = colorRGB["orange"]
	}
	return 0xFF000000 | c
}

// MARK: 대사·문구
type guideSection struct {
	Title string `json:"title"`
	Items []struct {
		Text string `json:"text"`
		OS   string `json:"os"`
	} `json:"items"`
}

// 새 기능 소개 한 장 (whatsnew.go)
type slide struct {
	Icon  string `json:"icon"`
	Title string `json:"title"`
	Body  string `json:"body"`
}

type langPack struct {
	Lines map[string][]string `json:"lines"`
	UI    map[string]string   `json:"ui"`
	Guide []guideSection      `json:"guide"`
	WhatsNew struct {
		Version string `json:"version"`
		Slides  []slide `json:"slides"`
	} `json:"whatsNew"`
	Welcome struct {
		Slides []slide `json:"slides"`
	} `json:"welcome"`
}

var languages [][2]string
var assistantPrompt, assistantPromptAPI, assistantPromptWeb, assistantPromptNoWeb string
var packs = map[string]langPack{}

func loadLines() {
	var raw map[string]json.RawMessage
	if json.Unmarshal(linesJSON, &raw) != nil {
		return
	}
	_ = json.Unmarshal(raw["languages"], &languages)
	_ = json.Unmarshal(raw["assistantPrompt"], &assistantPrompt)
	_ = json.Unmarshal(raw["assistantPromptAPI"], &assistantPromptAPI)
	_ = json.Unmarshal(raw["assistantPromptWeb"], &assistantPromptWeb)
	_ = json.Unmarshal(raw["assistantPromptNoWeb"], &assistantPromptNoWeb)
	for _, l := range languages {
		var p langPack
		if json.Unmarshal(raw[l[0]], &p) == nil {
			packs[l[0]] = p
		}
	}
}

func line(key string, arg string) string {
	pick := func(lang string) (string, bool) {
		l := packs[lang].Lines[key]
		if len(l) == 0 {
			return "", false
		}
		return l[rand.Intn(len(l))], true
	}
	s, ok := pick(settings.Language)
	if !ok {
		if s, ok = pick("en"); !ok {
			s = key
		}
	}
	return strings.ReplaceAll(s, "%@", arg)
}

// 가이드 본문 (Mac 전용 항목은 뺌). EDIT 컨트롤용으로 \r\n 줄바꿈.
func guideText() string {
	g := packs[settings.Language].Guide
	if len(g) == 0 {
		g = packs["en"].Guide
	}
	var b strings.Builder
	for i, sec := range g {
		if i > 0 {
			b.WriteString("\r\n")
		}
		b.WriteString(sec.Title + "\r\n")
		for _, it := range sec.Items {
			if it.OS == "" || it.OS == "win" {
				b.WriteString("   •  " + it.Text + "\r\n")
			}
		}
	}
	return b.String()
}

func ui(key string) string {
	if s, ok := packs[settings.Language].UI[key]; ok {
		return s
	}
	if s, ok := packs["en"].UI[key]; ok {
		return s
	}
	return key
}

// MARK: Claude Code 훅
func hookCommand(state string) string {
	exe, _ := os.Executable()
	return fmt.Sprintf(`"%s" --state %s`, filepath.ToSlash(exe), state)
}

func editHooks(install bool) error {
	path := filepath.Join(home, ".claude", "settings.json")
	s := map[string]any{}
	if b, err := os.ReadFile(path); err == nil {
		if err := json.Unmarshal(b, &s); err != nil {
			return fmt.Errorf("can't read %s: %w", path, err) // 망가뜨리지 않도록 중단
		}
		bak := path + ".bak-claudepet"
		if _, err := os.Stat(bak); os.IsNotExist(err) {
			_ = os.WriteFile(bak, b, 0o644)
		}
	}
	hooks, _ := s["hooks"].(map[string]any)
	if hooks == nil {
		hooks = map[string]any{}
	}
	isOurs := func(entry any) bool {
		m, _ := entry.(map[string]any)
		inner, _ := m["hooks"].([]any)
		for _, h := range inner {
			hm, _ := h.(map[string]any)
			if c, _ := hm["command"].(string); strings.Contains(c, "ClaudePet") && strings.Contains(c, "--state") {
				return true
			}
		}
		return false
	}
	events := map[string]string{"UserPromptSubmit": "working", "PreToolUse": "working", "Notification": "waiting", "Stop": "done"}
	for ev, state := range events {
		list, _ := hooks[ev].([]any)
		kept := []any{}
		for _, e := range list {
			if !isOurs(e) {
				kept = append(kept, e)
			}
		}
		if install {
			kept = append(kept, map[string]any{"hooks": []any{map[string]any{"type": "command", "command": hookCommand(state)}}})
		}
		if len(kept) == 0 {
			delete(hooks, ev)
		} else {
			hooks[ev] = kept
		}
	}
	s["hooks"] = hooks
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	b, _ := json.MarshalIndent(s, "", "  ")
	return os.WriteFile(path, b, 0o644)
}

func writeState(state string) {
	_ = os.MkdirAll(petDir, 0o755)
	_ = os.WriteFile(stateFile, []byte(state+"\n"), 0o644)
}

// MARK: 로그인 시 실행 (HKCU\...\Run)
var (
	advapi32          = syscall.NewLazyDLL("advapi32.dll")
	pRegCreateKeyExW  = advapi32.NewProc("RegCreateKeyExW")
	pRegSetValueExW   = advapi32.NewProc("RegSetValueExW")
	pRegDeleteValueW  = advapi32.NewProc("RegDeleteValueW")
	pRegQueryValueExW = advapi32.NewProc("RegQueryValueExW")
	pRegCloseKey      = advapi32.NewProc("RegCloseKey")
)

const hkcu = 0x80000001

func runKey() uintptr {
	var key uintptr
	pRegCreateKeyExW.Call(hkcu, ptr(u16(`Software\Microsoft\Windows\CurrentVersion\Run`)), 0, 0, 0, 0xF003F, 0, ptr(&key), 0)
	return key
}

func setLaunchAtLogin(on bool) {
	key := runKey()
	if key == 0 {
		return
	}
	defer pRegCloseKey.Call(key)
	if on {
		exe, _ := os.Executable()
		v, _ := syscall.UTF16FromString(`"` + exe + `"`)
		pRegSetValueExW.Call(key, ptr(u16("ClaudePet")), 0, 1, ptr(&v[0]), uintptr(len(v)*2))
	} else {
		pRegDeleteValueW.Call(key, ptr(u16("ClaudePet")))
	}
}

func launchAtLoginEnabled() bool {
	key := runKey()
	if key == 0 {
		return false
	}
	defer pRegCloseKey.Call(key)
	r, _, _ := pRegQueryValueExW.Call(key, ptr(u16("ClaudePet")), 0, 0, 0, 0)
	return r == 0
}

func main() {
	args := os.Args[1:]
	if len(args) >= 2 && args[0] == "--state" {
		writeState(args[1])
		return
	}
	if len(args) >= 1 && (args[0] == "--install-hooks" || args[0] == "--uninstall-hooks") {
		if err := editHooks(args[0] == "--install-hooks"); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	runtime.LockOSThread() // Win32 창·훅은 만든 스레드에서만 동작
	// 이미 실행 중이면 종료
	if _, _, err := pCreateMutexW.Call(0, 0, ptr(u16("ClaudePet.SingleInstance"))); err == syscall.Errno(183) {
		return
	}
	if r, _, _ := pSetProcessDpiAwarenessContext.Call(^uintptr(3)); r == 0 { // -4: PER_MONITOR_AWARE_V2
		pSetProcessDPIAware.Call()
	}
	loadLines()
	settings.LaunchAtLogin = launchAtLoginEnabled()
	_ = os.MkdirAll(petDir, 0o755)
	run(len(args) > 0 && args[0] == "--settings")
}
