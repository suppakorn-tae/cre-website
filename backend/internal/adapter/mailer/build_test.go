package mailer

import (
	"bytes"
	"context"
	"encoding/base64"
	"io"
	"mime"
	"mime/multipart"
	"net/mail"
	"strings"
	"testing"

	tmail "github.com/suppakorn-tae/cre-website/backend/templates/mail"
)

type part struct {
	header mail.Header
	body   []byte // transfer-decoded
}

func mustAddr(t *testing.T, s string) *mail.Address {
	t.Helper()
	a, err := mail.ParseAddress(s)
	if err != nil {
		t.Fatal(err)
	}
	return a
}

func decodePart(t *testing.T, h map[string][]string, r io.Reader) []byte {
	t.Helper()
	raw, err := io.ReadAll(r)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.ToLower(first(h["Content-Transfer-Encoding"])); got != "base64" {
		t.Fatalf("Content-Transfer-Encoding = %q, want base64", got)
	}
	for _, line := range strings.Split(string(raw), "\r\n") {
		if len(line) > 76 {
			t.Errorf("base64 line has %d chars, want at most 76", len(line))
		}
	}
	out, err := base64.StdEncoding.DecodeString(strings.ReplaceAll(string(raw), "\r\n", ""))
	if err != nil {
		t.Fatalf("base64: %v", err)
	}
	return out
}

func first(v []string) string {
	if len(v) == 0 {
		return ""
	}
	return v[0]
}

// parse reads a built message and returns the top-level media type, the
// plain text, the HTML and the inline images keyed by Content-ID.
func parse(t *testing.T, raw []byte) (msg *mail.Message, text, html string, inline map[string]part) {
	t.Helper()
	for _, line := range bytes.Split(raw, []byte("\r\n")) {
		if len(line) > 998 {
			t.Fatalf("line of %d bytes exceeds 998", len(line))
		}
	}
	if bytes.Contains(bytes.ReplaceAll(raw, []byte("\r\n"), nil), []byte("\n")) {
		t.Error("message has a bare LF")
	}
	msg, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	if msg.Header.Get("MIME-Version") != "1.0" {
		t.Errorf("MIME-Version = %q", msg.Header.Get("MIME-Version"))
	}
	mt, params, err := mime.ParseMediaType(msg.Header.Get("Content-Type"))
	if err != nil {
		t.Fatal(err)
	}
	if mt != "multipart/alternative" {
		t.Fatalf("top-level type = %q, want multipart/alternative", mt)
	}
	inline = map[string]part{}
	alt := multipart.NewReader(msg.Body, params["boundary"])
	var types []string
	for {
		p, err := alt.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		pt, pp, err := mime.ParseMediaType(p.Header.Get("Content-Type"))
		if err != nil {
			t.Fatal(err)
		}
		types = append(types, pt)
		switch pt {
		case "text/plain":
			if pp["charset"] != "utf-8" {
				t.Errorf("text charset = %q", pp["charset"])
			}
			text = string(decodePart(t, p.Header, p))
		case "multipart/related":
			rel := multipart.NewReader(p, pp["boundary"])
			for {
				rp, err := rel.NextPart()
				if err == io.EOF {
					break
				}
				if err != nil {
					t.Fatal(err)
				}
				rt, rpp, _ := mime.ParseMediaType(rp.Header.Get("Content-Type"))
				body := decodePart(t, rp.Header, rp)
				if rt == "text/html" {
					if rpp["charset"] != "utf-8" {
						t.Errorf("html charset = %q", rpp["charset"])
					}
					html = string(body)
					continue
				}
				cid := strings.Trim(rp.Header.Get("Content-Id"), "<>")
				if !strings.HasPrefix(rp.Header.Get("Content-Disposition"), "inline") {
					t.Errorf("inline image %q is not Content-Disposition: inline", cid)
				}
				inline[cid] = part{header: mail.Header(rp.Header), body: body}
			}
		default:
			t.Errorf("unexpected part type %q", pt)
		}
	}
	if len(types) != 2 || types[0] != "text/plain" || types[1] != "multipart/related" {
		t.Errorf("part order = %v, want text/plain then multipart/related", types)
	}
	return msg, text, html, inline
}

func TestBuildMultipartAlternative(t *testing.T) {
	m := &Fake{}
	if err := SendOTP(context.Background(), m, "somchai@example.com", "482915", 10); err != nil {
		t.Fatal(err)
	}
	sent := m.Sent()[0]
	raw := build(mustAddr(t, "CRE <no-reply@example.com>"), mustAddr(t, sent.To), sent)

	msg, text, html, inline := parse(t, raw)

	if got, want := msg.Header.Get("From"), `"CRE" <no-reply@example.com>`; got != want {
		t.Errorf("From = %q, want %q", got, want)
	}
	if msg.Header.Get("To") == "" || msg.Header.Get("Date") == "" {
		t.Error("To or Date header missing")
	}
	subject, err := new(mime.WordDecoder).DecodeHeader(msg.Header.Get("Subject"))
	if err != nil {
		t.Fatal(err)
	}
	if want := "รหัสยืนยันตัวตน (OTP) ของคุณคือ 482915"; subject != want {
		t.Errorf("subject = %q, want %q", subject, want)
	}
	if !strings.Contains(msg.Header.Get("Subject"), "=?utf-8?b?") {
		t.Errorf("subject is not an encoded word: %q", msg.Header.Get("Subject"))
	}

	// The text part is the unchanged Thai plain-text body.
	if want := strings.ReplaceAll(sent.Body, "\n", "\r\n"); text != want {
		t.Errorf("text part = %q, want %q", text, want)
	}
	if !strings.Contains(html, "482915") || !strings.Contains(html, "<html lang=\"th\"") {
		t.Errorf("html part looks wrong:\n%s", html)
	}

	// Every cid the HTML uses is attached, as a PNG, under the same id.
	for _, id := range []string{tmail.LogoContentID, tmail.LogoDarkContentID} {
		if !strings.Contains(html, "cid:"+id) {
			t.Errorf("html does not refer to cid:%s", id)
		}
		p, ok := inline[id]
		if !ok {
			t.Fatalf("no inline part with Content-ID <%s>", id)
		}
		if ct := p.header.Get("Content-Type"); !strings.HasPrefix(ct, "image/png") {
			t.Errorf("inline %s Content-Type = %q", id, ct)
		}
		if !bytes.HasPrefix(p.body, []byte("\x89PNG")) {
			t.Errorf("inline %s is not a PNG", id)
		}
	}
	if !bytes.Equal(inline[tmail.LogoContentID].body, tmail.Logo()) {
		t.Error("light logo bytes differ")
	}
}

func TestBuildPlainTextOnly(t *testing.T) {
	raw := build(mustAddr(t, "no-reply@example.com"), mustAddr(t, "u@example.com"),
		Message{To: "u@example.com", Subject: "หัวข้อ", Body: "สวัสดี\nโลก"})
	msg, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	if ct := msg.Header.Get("Content-Type"); ct != "text/plain; charset=utf-8" {
		t.Errorf("Content-Type = %q", ct)
	}
	b, _ := io.ReadAll(msg.Body)
	dec, err := base64.StdEncoding.DecodeString(strings.ReplaceAll(string(b), "\r\n", ""))
	if err != nil || string(dec) != "สวัสดี\r\nโลก" {
		t.Errorf("body = %q, err = %v", dec, err)
	}
}

func TestBuildHTMLWithoutInline(t *testing.T) {
	raw := build(mustAddr(t, "no-reply@example.com"), mustAddr(t, "u@example.com"),
		Message{To: "u@example.com", Subject: "s", Body: "t", HTML: "<p>สวัสดี</p>"})
	msg, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	_, params, _ := mime.ParseMediaType(msg.Header.Get("Content-Type"))
	r := multipart.NewReader(msg.Body, params["boundary"])
	var types []string
	for {
		p, err := r.NextPart()
		if err != nil {
			break
		}
		pt, _, _ := mime.ParseMediaType(p.Header.Get("Content-Type"))
		types = append(types, pt)
	}
	if strings.Join(types, ",") != "text/plain,text/html" {
		t.Errorf("parts = %v", types)
	}
}

func TestBoundariesAreUnique(t *testing.T) {
	msg := Message{To: "u@example.com", Subject: "s", Body: "t", HTML: "<p>x</p>"}
	a := build(mustAddr(t, "a@example.com"), mustAddr(t, msg.To), msg)
	b := build(mustAddr(t, "a@example.com"), mustAddr(t, msg.To), msg)
	ma, _ := mail.ReadMessage(bytes.NewReader(a))
	mb, _ := mail.ReadMessage(bytes.NewReader(b))
	if ma.Header.Get("Content-Type") == mb.Header.Get("Content-Type") {
		t.Error("two messages share a boundary")
	}
}

func TestSendContinueWithGoogleButton(t *testing.T) {
	for _, tc := range []struct {
		name, base, wantHref string
	}{
		{"https", "https://cre.example", `href="https://cre.example/login"`},
		{"trailing slash", "https://cre.example/", `href="https://cre.example/login"`},
		{"unset", "", ""},
		{"relative", "/app", ""},
		{"not http", "javascript:alert(1)", ""},
		{"garbage", "ht!tp://", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := &Fake{BaseURL: tc.base}
			if err := SendContinueWithGoogle(context.Background(), f, "u@example.com"); err != nil {
				t.Fatal(err)
			}
			html := f.Sent()[0].HTML
			if tc.wantHref == "" {
				if strings.Contains(html, "href") {
					t.Errorf("want no link for base %q", tc.base)
				}
				return
			}
			if !strings.Contains(html, tc.wantHref) {
				t.Errorf("html missing %s", tc.wantHref)
			}
		})
	}
}

// A mailer that does not implement BaseURLer yields a mail without a button.
type bareMailer struct{ got Message }

func (b *bareMailer) Send(_ context.Context, m Message) error { b.got = m; return nil }

func TestSendContinueWithGoogleWithoutBaseURLer(t *testing.T) {
	b := &bareMailer{}
	if err := SendContinueWithGoogle(context.Background(), b, "u@example.com"); err != nil {
		t.Fatal(err)
	}
	if b.got.HTML == "" || strings.Contains(b.got.HTML, "href") {
		t.Error("want an HTML mail without a link")
	}
	if !strings.Contains(b.got.Body, "เรียนผู้ใช้งาน") {
		t.Error("text body changed")
	}
}
