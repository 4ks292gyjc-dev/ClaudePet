package main

// 펫에 끌어다 놓은 파일 변환 (Mac 판 Converter.swift 와 같은 동작).
// 이미지는 Go 기본 기능, 영상·음성은 ffmpeg, 문서는 LibreOffice. 결과는 원본 옆에 저장.

import (
	"bytes"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	_ "image/gif"
	"image/jpeg"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
)

var (
	convImage = []string{"jpg", "jpeg", "png", "gif"} // shortcut: Go 기본 디코더만 씀, bmp/webp/heic 는 golang.org/x/image 가 필요할 때 추가
	convVideo = []string{"mp4", "mov", "m4v", "mkv", "avi", "webm"}
	convAudio = []string{"mp3", "wav", "m4a", "aac", "flac", "ogg"}
	convDoc   = []string{"doc", "docx", "hwp", "hwpx", "ppt", "pptx", "xls", "xlsx", "odt", "odp", "ods", "rtf", "txt"}
)

func extOf(path string) string { return strings.ToLower(strings.TrimPrefix(filepath.Ext(path), ".")) }

func convTargets(path string) []string {
	e := extOf(path)
	var t []string
	switch {
	case slices.Contains(convImage, e):
		t = []string{"jpg", "png", "pdf"}
	case slices.Contains(convVideo, e):
		t = []string{"mp3", "mp4", "gif", "wav"}
	case slices.Contains(convAudio, e):
		t = []string{"mp3", "wav", "m4a"}
	case slices.Contains(convDoc, e):
		t = []string{"pdf"}
	}
	return slices.DeleteFunc(t, func(x string) bool { return x == e || (e == "jpeg" && x == "jpg") })
}

func convOutPath(src, ext string) string {
	base := strings.TrimSuffix(src, filepath.Ext(src))
	out := base + "." + ext
	for n := 1; ; n++ {
		if _, err := os.Stat(out); err != nil {
			return out
		}
		out = fmt.Sprintf("%s (%d).%s", base, n, ext)
	}
}

func firstFile(paths ...string) string {
	for _, p := range paths {
		if p == "" {
			continue
		}
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	return ""
}

// 결과 파일 경로, 또는 오류 키(needFfmpeg / needOffice / convertFailed)
func convertFile(src, ext string) (string, string) {
	e, out := extOf(src), convOutPath(src, ext)
	var err error
	switch {
	case slices.Contains(convImage, e):
		err = convertImage(src, ext, out)
	case slices.Contains(convVideo, e) || slices.Contains(convAudio, e):
		ff, _ := exec.LookPath("ffmpeg")
		// winget 으로 막 설치하면 펫의 PATH 엔 아직 없음
		ff = firstFile(ff, filepath.Join(os.Getenv("LOCALAPPDATA"), "Microsoft", "WinGet", "Links", "ffmpeg.exe"))
		if ff == "" {
			return "", "needFfmpeg"
		}
		args := []string{"-y", "-i", src}
		if ext == "gif" {
			args = append(args, "-vf", "fps=10,scale=480:-1")
		} else if ext == "mp3" || ext == "wav" || ext == "m4a" {
			args = append(args, "-vn")
		}
		err = runHidden(ff, append(args, out)...)
	case slices.Contains(convDoc, e):
		so := firstFile(filepath.Join(os.Getenv("ProgramFiles"), "LibreOffice", "program", "soffice.exe"),
			filepath.Join(os.Getenv("ProgramFiles(x86)"), "LibreOffice", "program", "soffice.exe"))
		if so == "" {
			return "", "needOffice"
		}
		// soffice 는 출력 이름을 못 정하므로 임시 폴더에 만든 뒤 옮김
		tmp, terr := os.MkdirTemp("", "claudepet")
		if terr != nil {
			return "", "convertFailed"
		}
		defer os.RemoveAll(tmp)
		if err = runHidden(so, "--headless", "--convert-to", ext, "--outdir", tmp, src); err == nil {
			made := filepath.Join(tmp, strings.TrimSuffix(filepath.Base(src), filepath.Ext(src))+"."+ext)
			err = os.Rename(made, out)
		}
	default:
		return "", "convertFailed"
	}
	if err != nil {
		os.Remove(out) // 실패한 반쪽 파일 (out 은 새 이름이라 원래 파일 아님)
		return "", "convertFailed"
	}
	return out, ""
}

func runHidden(exe string, args ...string) error {
	cmd := exec.Command(exe, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
	return cmd.Run()
}

func convertImage(src, ext, out string) error {
	f, err := os.Open(src)
	if err != nil {
		return err
	}
	img, _, err := image.Decode(f)
	f.Close()
	if err != nil {
		return err
	}
	if ext == "png" {
		var b bytes.Buffer
		if err := png.Encode(&b, img); err != nil {
			return err
		}
		return os.WriteFile(out, b.Bytes(), 0o644)
	}
	// JPG·PDF 는 투명도가 없으니 흰 배경에 깔고 RGB 로 (흑백 JPEG 가 되면 PDF 색공간과 안 맞음)
	rgb := image.NewRGBA(img.Bounds())
	draw.Draw(rgb, rgb.Bounds(), &image.Uniform{color.White}, image.Point{}, draw.Src)
	draw.Draw(rgb, rgb.Bounds(), img, img.Bounds().Min, draw.Over)
	var j bytes.Buffer
	if err := jpeg.Encode(&j, rgb, &jpeg.Options{Quality: 92}); err != nil {
		return err
	}
	if ext == "jpg" {
		return os.WriteFile(out, j.Bytes(), 0o644)
	}
	return os.WriteFile(out, jpegPDF(j.Bytes(), rgb.Bounds().Dx(), rgb.Bounds().Dy()), 0o644)
}

// JPEG 하나를 그대로 담은 한 쪽짜리 PDF (쪽 크기 = 이미지 픽셀)
func jpegPDF(jpg []byte, w, h int) []byte {
	content := fmt.Sprintf("q %d 0 0 %d 0 0 cm /Im0 Do Q", w, h)
	objs := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>", w, h),
		fmt.Sprintf("<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length %d >>\nstream\n%s\nendstream", w, h, len(jpg), jpg),
		fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", len(content), content),
	}
	var b bytes.Buffer
	b.WriteString("%PDF-1.4\n")
	offs := make([]int, len(objs))
	for i, o := range objs {
		offs[i] = b.Len()
		fmt.Fprintf(&b, "%d 0 obj\n%s\nendobj\n", i+1, o)
	}
	xref := b.Len()
	fmt.Fprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(objs)+1)
	for _, o := range offs {
		fmt.Fprintf(&b, "%010d 00000 n \n", o)
	}
	fmt.Fprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objs)+1, xref)
	return b.Bytes()
}

// 펫 위에 떨어뜨린 파일들 → 형식 메뉴 → 백그라운드 변환 → 결과를 탐색기에서 보여 줌
func (p *Pet) dropped(files []string) {
	if len(files) == 0 {
		return
	}
	// 읽을 수 있는 파일이면 맨 앞에 '읽기' 팻말, 뒤로 바꿀 형식들
	ts, read := convTargets(files[0]), isReadable(files[0])
	if len(ts) == 0 && !read {
		p.say(ui("convertNone"), 150)
		return
	}
	askKey := "convertAsk"
	if read {
		ts = append([]string{readSign}, ts...)
		askKey = "dropAsk"
		if len(ts) == 1 {
			askKey = "readAsk"
		}
	}
	p.pick = &Pick{files: files, exts: ts, since: p.t, chosen: -1}
	p.act = actPresent
	p.actUntil = p.t + 60*20
	p.walkTarget = nil
	p.vx = 0
	p.climb, p.hangSeg = nil, nil
	p.say(ui(askKey), 60*20)
}

func (p *Pet) choose(i int) {
	pk := p.pick
	if pk == nil || pk.endAt != 0 || i >= len(pk.exts) {
		return
	}
	pk.chosen, pk.endAt = i, p.t
	p.act = actIdle
	p.lookOverride = nil
	p.squashUntil = p.t + 6
	if pk.exts[i] == readSign {
		p.bubbleUntil = 0
		p.readFiles(pk.files)
		return
	}
	p.startConvert(pk.files, pk.exts[i])
}

func (p *Pet) cancelPick() {
	pk := p.pick
	if pk == nil || pk.endAt != 0 {
		return
	}
	pk.endAt = p.t
	p.act = actIdle
	p.lookOverride = nil
	p.say(ui("convertCancel"), 90)
}

func (p *Pet) startConvert(files []string, ext string) {
	p.say(ui("converting"), 60*600)
	go func() {
		var outs []string
		errKey := ""
		for _, f := range files {
			if !slices.Contains(convTargets(f), ext) {
				continue
			}
			if out, e := convertFile(f, ext); out != "" {
				outs = append(outs, out)
			} else if errKey == "" {
				errKey = e
			}
		}
		onUI(func() {
			if len(outs) > 0 {
				// explorer 는 /select,"경로" 형태만 알아들어서 명령줄을 직접 씀
				cmd := exec.Command("explorer")
				cmd.SysProcAttr = &syscall.SysProcAttr{CmdLine: `explorer /select,"` + outs[0] + `"`}
				cmd.Start()
			}
			switch errKey {
			case "":
				p.say(ui("converted"), 150)
				if p.ground != nil {
					p.hop(0, 45)
				}
			case "needFfmpeg":
				p.say(ui(errKey), 240)
				openURL("https://ffmpeg.org/download.html")
			case "needOffice":
				p.say(ui(errKey), 240)
				openURL("https://www.libreoffice.org/download/")
			default:
				p.say(ui(errKey), 240)
			}
		})
	}()
}
