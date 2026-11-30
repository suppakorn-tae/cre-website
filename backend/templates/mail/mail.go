// Package mail holds the e-mail templates. All user-facing text is Thai and
// lives in the embedded template files, never in Go code.
package mail

import (
	"bytes"
	"embed"
	"errors"
	"fmt"
	htmltemplate "html/template"
	"strings"
	"text/template"
)

//go:embed otp.subject.txt.tmpl otp.body.txt.tmpl google.subject.txt.tmpl google.body.txt.tmpl
var files embed.FS

//go:embed base.html.tmpl otp.html.tmpl google.html.tmpl logo.png logo-dark.png
var htmlFiles embed.FS

var tmpl = template.Must(template.ParseFS(files, "*.tmpl"))

// Each HTML e-mail is the shared frame plus its own blocks, parsed into a
// set of its own because both define "content". html/template escapes every
// value by context.
var (
	otpHTML    = htmltemplate.Must(htmltemplate.ParseFS(htmlFiles, "base.html.tmpl", "otp.html.tmpl"))
	googleHTML = htmltemplate.Must(htmltemplate.ParseFS(htmlFiles, "base.html.tmpl", "google.html.tmpl"))
)

// Content-IDs of the inline logos, without the angle brackets. The HTML
// refers to them as cid:<ID>; the mailer attaches the images under them.
const (
	LogoContentID     = "cre-logo@mail.cre"
	LogoDarkContentID = "cre-logo-dark@mail.cre"
)

// Logo returns the inline logo for light backgrounds (PNG, 400x195).
func Logo() []byte { return readFile("logo.png") }

// LogoDark returns the inline logo for dark backgrounds (PNG, 400x195).
func LogoDark() []byte { return readFile("logo-dark.png") }

func readFile(name string) []byte {
	b, err := htmlFiles.ReadFile(name)
	if err != nil {
		panic(err) // embedded at build time
	}
	return b
}

// htmlData is the input every HTML template receives.
type htmlData struct {
	Subject      string
	Code         string
	ValidMinutes int
	// SignInURL is the absolute link of the sign-in page; empty means no
	// button. It stays a plain string so html/template still refuses a
	// javascript: scheme.
	SignInURL string
	// Content-IDs of the inline logos. The templates write the "cid:" scheme
	// themselves, so html/template does not need to approve it.
	LogoCID     string
	LogoDarkCID string
}

func newHTMLData(subject string) htmlData {
	return htmlData{
		Subject:     subject,
		LogoCID:     LogoContentID,
		LogoDarkCID: LogoDarkContentID,
	}
}

// OTPData is the input of the OTP e-mail.
type OTPData struct {
	// Code is the one-time password.
	Code string
	// ValidMinutes is how long the code stays valid.
	ValidMinutes int
}

// RenderOTP returns the Thai subject and plain-text body of the OTP e-mail.
func RenderOTP(d OTPData) (subject, body string, err error) {
	if d.Code == "" {
		return "", "", errors.New("mail: otp code is empty")
	}
	var s, b bytes.Buffer
	if err := tmpl.ExecuteTemplate(&s, "otp.subject.txt.tmpl", d); err != nil {
		return "", "", fmt.Errorf("mail: render otp subject: %w", err)
	}
	if err := tmpl.ExecuteTemplate(&b, "otp.body.txt.tmpl", d); err != nil {
		return "", "", fmt.Errorf("mail: render otp body: %w", err)
	}
	return strings.TrimSpace(s.String()), b.String(), nil
}

// RenderContinueWithGoogle returns the Thai subject and plain-text body of
// the e-mail sent when a Google-only account asks for a password reset.
func RenderContinueWithGoogle() (subject, body string, err error) {
	var s, b bytes.Buffer
	if err := tmpl.ExecuteTemplate(&s, "google.subject.txt.tmpl", nil); err != nil {
		return "", "", fmt.Errorf("mail: render google subject: %w", err)
	}
	if err := tmpl.ExecuteTemplate(&b, "google.body.txt.tmpl", nil); err != nil {
		return "", "", fmt.Errorf("mail: render google body: %w", err)
	}
	return strings.TrimSpace(s.String()), b.String(), nil
}

// RenderOTPHTML returns the HTML version of the OTP e-mail. Its text is the
// same Thai as RenderOTP's body.
func RenderOTPHTML(d OTPData) (string, error) {
	subject, _, err := RenderOTP(d)
	if err != nil {
		return "", err
	}
	data := newHTMLData(subject)
	data.Code = d.Code
	data.ValidMinutes = d.ValidMinutes
	var b bytes.Buffer
	if err := otpHTML.ExecuteTemplate(&b, "base", data); err != nil {
		return "", fmt.Errorf("mail: render otp html: %w", err)
	}
	return b.String(), nil
}

// GoogleData is the input of the continue-with-Google e-mail.
type GoogleData struct {
	// SignInURL is the absolute http(s) URL of the sign-in page. When empty
	// the e-mail has no button.
	SignInURL string
}

// RenderContinueWithGoogleHTML returns the HTML version of the e-mail sent
// when a Google-only account asks for a password reset.
func RenderContinueWithGoogleHTML(d GoogleData) (string, error) {
	subject, _, err := RenderContinueWithGoogle()
	if err != nil {
		return "", err
	}
	data := newHTMLData(subject)
	data.SignInURL = d.SignInURL
	var b bytes.Buffer
	if err := googleHTML.ExecuteTemplate(&b, "base", data); err != nil {
		return "", fmt.Errorf("mail: render google html: %w", err)
	}
	return b.String(), nil
}
