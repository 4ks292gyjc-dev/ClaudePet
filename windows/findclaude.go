package main

// Claude Code(claude.exe) 를 찾음. 펫이 켜진 뒤에 설치했으면 펫의 PATH 는 옛것이라,
// 흔한 설치 폴더와 레지스트리의 지금 PATH 까지 봄. .cmd(npm 바로 가기)는 쓰지 않음:
// cmd.exe 가 인자(여러 줄 안내문)를 다시 해석해서 깨짐. npm 이 깐 진짜 claude.exe 를 대신 씀.

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"unsafe"
)

func findClaude() string {
	appData, local := os.Getenv("APPDATA"), os.Getenv("LOCALAPPDATA")
	npmExe := func(dir string) string { // npm 전역 폴더 → 그 안의 진짜 exe
		return filepath.Join(dir, "node_modules", "@anthropic-ai", "claude-code", "bin", "claude.exe")
	}
	cands := []string{
		filepath.Join(home, ".local", "bin", "claude.exe"), // 공식 설치 (irm https://claude.ai/install.ps1 | iex)
		npmExe(filepath.Join(appData, "npm")),             // npm install -g
		filepath.Join(local, "Microsoft", "WinGet", "Links", "claude.exe"),
	}
	dirs := filepath.SplitList(os.Getenv("PATH"))
	dirs = append(dirs, filepath.SplitList(regString(syscall.HKEY_CURRENT_USER, `Environment`, "Path"))...)
	dirs = append(dirs, filepath.SplitList(regString(syscall.HKEY_LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Control\Session Manager\Environment`, "Path"))...)
	for _, d := range dirs {
		if d = strings.Trim(expandEnv(d), `"`); d != "" {
			cands = append(cands, filepath.Join(d, "claude.exe"), npmExe(d))
		}
	}
	for _, c := range cands {
		if st, err := os.Stat(c); err == nil && !st.IsDir() {
			return c
		}
	}
	return ""
}

var envRef = regexp.MustCompile(`%([^%]+)%`)

// 레지스트리 PATH 의 %USERPROFILE% 같은 것을 풂
func expandEnv(s string) string {
	return envRef.ReplaceAllStringFunc(s, func(m string) string {
		if v, ok := os.LookupEnv(m[1 : len(m)-1]); ok {
			return v
		}
		return m
	})
}

func regString(root syscall.Handle, path, name string) string {
	var k syscall.Handle
	p, _ := syscall.UTF16PtrFromString(path)
	if syscall.RegOpenKeyEx(root, p, 0, syscall.KEY_READ, &k) != nil {
		return ""
	}
	defer syscall.RegCloseKey(k)
	n, _ := syscall.UTF16PtrFromString(name)
	var typ, size uint32
	if syscall.RegQueryValueEx(k, n, nil, &typ, nil, &size) != nil || size == 0 {
		return ""
	}
	buf := make([]uint16, size/2+1)
	if syscall.RegQueryValueEx(k, n, nil, &typ, (*byte)(unsafe.Pointer(&buf[0])), &size) != nil {
		return ""
	}
	return syscall.UTF16ToString(buf)
}
