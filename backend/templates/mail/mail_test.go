package mail_test

import (
	"bytes"
	"strings"
	"testing"

	"github.com/suppakorn-tae/cre-website/backend/templates/mail"
)

func TestRenderOTP(t *testing.T) {
	subject, body, err := mail.RenderOTP(mail.OTPData{Code: "482915", ValidMinutes: 10})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(subject, "482915") || !strings.Contains(subject, "รหัสยืนยันตัวตน") {
		t.Errorf("subject = %q", subject)
	}
	if strings.ContainsAny(subject, "\r\n") {
		t.Errorf("subject has a line break: %q", subject)
	}
	for _, want := range []string{"482915", "10 นาที", "เรียนผู้ใช้งาน"} {
		if !strings.Contains(body, want) {
			t.Errorf("body missing %q:\n%s", want, body)
		}
	}
}

func TestRenderOTPEmptyCode(t *testing.T) {
	if _, _, err := mail.RenderOTP(mail.OTPData{ValidMinutes: 10}); err == nil {
		t.Fatal("want error for empty code")
	}
}

func TestRenderContinueWithGoogle(t *testing.T) {
	subject, body, err := mail.RenderContinueWithGoogle()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(subject, "Google") || strings.ContainsAny(subject, "\r\n") {
		t.Errorf("subject = %q", subject)
	}
	if !strings.Contains(body, "เรียนผู้ใช้งาน") || !strings.Contains(body, "Google") {
		t.Errorf("body = %q", body)
	}
}

func TestRenderOTPHTML(t *testing.T) {
	out, err := mail.RenderOTPHTML(mail.OTPData{Code: "482915", ValidMinutes: 10})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		`<html lang="th"`,
		`<meta name="color-scheme" content="light dark">`,
		"482915", "10 นาที", "เรียนผู้ใช้งาน", "กรุณาอย่าแจ้งรหัสนี้แก่ผู้อื่น", "โปรดละเว้นอีเมลฉบับนี้",
		"cid:" + mail.LogoContentID, "cid:" + mail.LogoDarkContentID,
		"monospace", "letter-spacing", "prefers-color-scheme: dark",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("html missing %q", want)
		}
	}
	// The subject is the page title.
	if !strings.Contains(out, "<title>รหัสยืนยันตัวตน (OTP) ของคุณคือ 482915</title>") {
		t.Error("title is not the subject")
	}
	for _, bad := range []string{"<script", "http://", "https://", "<link", "@import", "{{", "ZgotmplZ"} {
		if strings.Contains(out, bad) {
			t.Errorf("html must not contain %q", bad)
		}
	}
}

func TestRenderOTPHTMLEscapesData(t *testing.T) {
	out, err := mail.RenderOTPHTML(mail.OTPData{Code: `<script>alert("x")</script>`, ValidMinutes: 10})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out, "<script>alert") {
		t.Errorf("code was not escaped:\n%s", out)
	}
	if !strings.Contains(out, "&lt;script&gt;alert(&#34;x&#34;)&lt;/script&gt;") {
		t.Error("escaped code not found")
	}
}

func TestRenderOTPHTMLEmptyCode(t *testing.T) {
	if _, err := mail.RenderOTPHTML(mail.OTPData{ValidMinutes: 10}); err == nil {
		t.Fatal("want error for empty code")
	}
}

func TestRenderContinueWithGoogleHTMLButton(t *testing.T) {
	out, err := mail.RenderContinueWithGoogleHTML(mail.GoogleData{SignInURL: "https://cre.example/login"})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		`<html lang="th"`, "เรียนผู้ใช้งาน", "เข้าสู่ระบบด้วย Google", "ไม่มีรหัสผ่านให้รีเซ็ต",
		`href="https://cre.example/login"`, "ไปที่หน้าเข้าสู่ระบบ", "cid:" + mail.LogoContentID,
	} {
		if !strings.Contains(out, want) {
			t.Errorf("html missing %q", want)
		}
	}
	if n := strings.Count(out, "https://"); n != 1 {
		t.Errorf("want exactly one external link, got %d", n)
	}
}

func TestRenderContinueWithGoogleHTMLNoButton(t *testing.T) {
	out, err := mail.RenderContinueWithGoogleHTML(mail.GoogleData{})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out, "<a ") || strings.Contains(out, "href") || strings.Contains(out, "ไปที่หน้าเข้าสู่ระบบ") {
		t.Errorf("no URL: mail must have no button/link:\n%s", out)
	}
}

func TestRenderContinueWithGoogleHTMLRefusesUnsafeScheme(t *testing.T) {
	out, err := mail.RenderContinueWithGoogleHTML(mail.GoogleData{SignInURL: "javascript:alert(1)"})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out, "javascript:") {
		t.Errorf("unsafe scheme reached the href:\n%s", out)
	}
}

func TestLogos(t *testing.T) {
	for name, b := range map[string][]byte{"light": mail.Logo(), "dark": mail.LogoDark()} {
		if !bytes.HasPrefix(b, []byte("\x89PNG\r\n\x1a\n")) {
			t.Errorf("%s logo is not a PNG", name)
		}
		if len(b) > 20*1024 {
			t.Errorf("%s logo is %d bytes, want at most 20 KB", name, len(b))
		}
	}
}
