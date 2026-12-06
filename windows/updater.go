//go:build windows

package main

// 업데이트: GitHub 최신 릴리스 확인 → 알림 → (사용자가 누르면) Setup.exe 를 받아 SHA-256 검증 후
// 조용히 설치(/S /UPDATE)하고 이 앱은 종료. 설치 프로그램이 끝나면 펫을 다시 실행함.
// version, updateRepo 는 빌드할 때 -ldflags "-X main.version=... -X main.updateRepo=..." 로 들어감.

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var (
	version    = "0.0.0"
	updateRepo = ""
)

const WM_UPDATE = WM_APP + 4

type release struct {
	Version string
	Page    string
	Assets  map[string]string
}

var (
	availableUpdate *release
	updateBusy      bool
	announced       = map[string]bool{}
	updateEvents    = make(chan func(), 8) // 백그라운드 → UI 스레드
)

// "1.10.0" > "1.9.2" 처럼 숫자 단위로 비교
func versionNewer(a, b string) bool {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < max(len(pa), len(pb)); i++ {
		x, y := 0, 0
		if i < len(pa) {
			x, _ = strconv.Atoi(pa[i])
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(pb[i])
		}
		if x != y {
			return x > y
		}
	}
	return false
}

func onUI(f func()) {
	updateEvents <- f
	pPostMessageW.Call(pet.hwnd, WM_UPDATE, 0, 0)
}

func runUIEvents() {
	for {
		select {
		case f := <-updateEvents:
			f()
		default:
			return
		}
	}
}

var httpClient = &http.Client{Timeout: 60 * time.Second}

func httpGet(url string) (*http.Response, error) {
	req, _ := http.NewRequest("GET", url, nil)
	req.Header.Set("User-Agent", "ClaudePet")
	req.Header.Set("Accept", "application/vnd.github+json")
	resp, err := httpClient.Do(req)
	if err == nil && resp.StatusCode != 200 {
		resp.Body.Close()
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return resp, err
}

func checkUpdate(manual bool) {
	if updateRepo == "" {
		if manual {
			pet.say(line("upToDate", ""), 90)
		}
		return
	}
	go func() {
		resp, err := httpGet("https://api.github.com/repos/" + updateRepo + "/releases/latest")
		if err != nil {
			return
		}
		defer resp.Body.Close()
		var j struct {
			Tag    string `json:"tag_name"`
			Page   string `json:"html_url"`
			Assets []struct {
				Name string `json:"name"`
				URL  string `json:"browser_download_url"`
			} `json:"assets"`
		}
		if json.NewDecoder(resp.Body).Decode(&j) != nil || j.Tag == "" {
			return
		}
		r := &release{Version: strings.TrimPrefix(j.Tag, "v"), Page: j.Page, Assets: map[string]string{}}
		for _, a := range j.Assets {
			r.Assets[a.Name] = a.URL
		}
		onUI(func() {
			if versionNewer(r.Version, version) {
				availableUpdate = r
				if manual || !announced[r.Version] {
					announced[r.Version] = true
					pet.say(line("updateAvailable", "v"+r.Version), 240)
				}
			} else {
				availableUpdate = nil
				if manual {
					pet.say(line("upToDate", ""), 90)
				}
			}
		})
	}()
}

func openURL(u string) {
	exec.Command("rundll32", "url.dll,FileProtocolHandler", u).Start()
}

func installUpdate() {
	r := availableUpdate
	if r == nil || updateBusy {
		return
	}
	setupURL, sumsURL := r.Assets["ClaudePet-Setup.exe"], r.Assets["SHA256SUMS.txt"]
	if setupURL == "" || sumsURL == "" {
		openURL(r.Page)
		return
	}
	updateBusy = true
	pet.say(line("updating", ""), 100000)
	go func() {
		err := downloadAndRun(setupURL, sumsURL)
		onUI(func() {
			if err != nil {
				updateBusy = false
				pet.say(line("updateFailed", ""), 150)
				return
			}
			pPostQuitMessage.Call(0) // 설치 프로그램이 파일을 바꿀 수 있게 종료
		})
	}()
}

func downloadAndRun(setupURL, sumsURL string) error {
	resp, err := httpGet(sumsURL)
	if err != nil {
		return err
	}
	sums, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	expected := ""
	for _, l := range strings.Split(string(sums), "\n") {
		if f := strings.Fields(l); len(f) == 2 && strings.TrimPrefix(f[1], "*") == "ClaudePet-Setup.exe" {
			expected = strings.ToLower(f[0])
		}
	}
	if expected == "" {
		return errors.New("no checksum")
	}
	resp, err = httpGet(setupURL)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	path := filepath.Join(os.TempDir(), "ClaudePet-Setup-update.exe")
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	h := sha256.New()
	_, err = io.Copy(io.MultiWriter(f, h), resp.Body)
	f.Close()
	if err != nil {
		return err
	}
	// 받은 파일이 릴리스에 적힌 해시와 같은지 확인
	if hex.EncodeToString(h.Sum(nil)) != expected {
		os.Remove(path)
		return errors.New("checksum mismatch")
	}
	exe, _ := os.Executable()
	cmd := exec.Command(path)
	// /D= 는 따옴표 없이 마지막에 와야 해서 명령줄을 직접 씀
	cmd.SysProcAttr = &syscall.SysProcAttr{CmdLine: fmt.Sprintf(`"%s" /S /UPDATE /D=%s`, path, filepath.Dir(exe))}
	return cmd.Start()
}
