// Package mailer sends e-mail over SMTP (Mailpit in dev, Brevo relay in
// production). Every call is bounded by a short time-out so a slow or dead
// SMTP server can never hang the calling request.
package mailer

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net"
	"net/mail"
	"net/smtp"
	"net/textproto"
	"net/url"
	"strconv"
	"strings"
	"time"

	tmail "github.com/suppakorn-tae/cre-website/backend/templates/mail"
)

// DefaultTimeout bounds one Send call, dial included.
const DefaultTimeout = 10 * time.Second

// ErrSend is wrapped by every Send failure.
var ErrSend = errors.New("mailer: send failed")

// Message is one e-mail. Subject, Body and HTML are UTF-8. Body is always
// the plain-text part. When HTML is set the mail is multipart/alternative
// (text first, then HTML), and Inline images are sent with the HTML as
// multipart/related so it can refer to them as cid:<ContentID>.
type Message struct {
	To      string
	Subject string
	Body    string
	HTML    string
	Inline  []Inline
}

// Inline is an image the HTML part embeds by Content-ID.
type Inline struct {
	// ContentID is the id without angle brackets.
	ContentID   string
	ContentType string
	Filename    string
	Data        []byte
}

// BaseURLer is implemented by a Mailer that knows the public base URL of the
// site (PUBLIC_BASE_URL), so mails can link to it.
type BaseURLer interface {
	PublicBaseURL() string
}

// Mailer sends e-mail.
type Mailer interface {
	Send(ctx context.Context, msg Message) error
}

// SendOTP renders the Thai OTP e-mail from the template and sends it.
func SendOTP(ctx context.Context, m Mailer, to, code string, validMinutes int) error {
	subject, body, err := tmail.RenderOTP(tmail.OTPData{Code: code, ValidMinutes: validMinutes})
	if err != nil {
		return err
	}
	html, err := tmail.RenderOTPHTML(tmail.OTPData{Code: code, ValidMinutes: validMinutes})
	if err != nil {
		return err
	}
	return m.Send(ctx, withHTML(Message{To: to, Subject: subject, Body: body}, html))
}

// SendContinueWithGoogle sends the Thai "continue with Google" e-mail. Its
// button links to the sign-in page when m knows the public base URL
// (BaseURLer); otherwise the mail has no button.
func SendContinueWithGoogle(ctx context.Context, m Mailer, to string) error {
	subject, body, err := tmail.RenderContinueWithGoogle()
	if err != nil {
		return err
	}
	html, err := tmail.RenderContinueWithGoogleHTML(tmail.GoogleData{SignInURL: signInURL(m)})
	if err != nil {
		return err
	}
	return m.Send(ctx, withHTML(Message{To: to, Subject: subject, Body: body}, html))
}

// withHTML adds the HTML part and the logos it embeds.
func withHTML(msg Message, html string) Message {
	msg.HTML = html
	msg.Inline = []Inline{
		{ContentID: tmail.LogoContentID, ContentType: "image/png", Filename: "cre-logo.png", Data: tmail.Logo()},
		{ContentID: tmail.LogoDarkContentID, ContentType: "image/png", Filename: "cre-logo-dark.png", Data: tmail.LogoDark()},
	}
	return msg
}

// signInURL returns the absolute sign-in page URL, or "" when the mailer has
// no usable public base URL (not an absolute http(s) URL).
func signInURL(m Mailer) string {
	p, ok := m.(BaseURLer)
	if !ok {
		return ""
	}
	base := strings.TrimRight(strings.TrimSpace(p.PublicBaseURL()), "/")
	u, err := url.Parse(base)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || u.RawQuery != "" || u.Fragment != "" {
		return ""
	}
	return base + "/login"
}

// Config configures the SMTP mailer. It mirrors the SMTP_* environment
// variables: Host=SMTP_HOST, Port=SMTP_PORT, User=SMTP_USER,
// Password=SMTP_PASSWORD, From=SMTP_FROM.
type Config struct {
	Host     string
	Port     int
	User     string
	Password string
	From     string
	// Timeout bounds one Send call. Zero means DefaultTimeout.
	Timeout time.Duration
	// RequireTLS fails the send when the server does not offer STARTTLS.
	// Production (port 587) sets it; Mailpit in dev does not offer it.
	RequireTLS bool
	// PublicBaseURL (PUBLIC_BASE_URL) is the site address the mails link to.
	// Empty means the mails carry no link.
	PublicBaseURL string
	// TLSConfig overrides the STARTTLS client config (tests only).
	TLSConfig *tls.Config
}

// SMTP is a Mailer that talks to one SMTP server, upgrading with STARTTLS
// whenever the server offers it.
type SMTP struct {
	cfg  Config
	from *mail.Address
}

// NewSMTP validates cfg and returns the mailer. It does not connect.
func NewSMTP(cfg Config) (*SMTP, error) {
	if cfg.Host == "" || cfg.Port <= 0 {
		return nil, errors.New("mailer: host and port are required")
	}
	from, err := mail.ParseAddress(cfg.From)
	if err != nil {
		return nil, fmt.Errorf("mailer: invalid from address: %w", err)
	}
	if cfg.Timeout <= 0 {
		cfg.Timeout = DefaultTimeout
	}
	return &SMTP{cfg: cfg, from: from}, nil
}

// PublicBaseURL returns the configured site address (see BaseURLer).
func (s *SMTP) PublicBaseURL() string { return s.cfg.PublicBaseURL }

// Send delivers msg. It returns within the configured time-out (or the
// context deadline if that is sooner).
func (s *SMTP) Send(ctx context.Context, msg Message) error {
	to, err := mail.ParseAddress(msg.To)
	if err != nil {
		return fmt.Errorf("%w: invalid recipient: %v", ErrSend, err)
	}
	if strings.ContainsAny(msg.Subject, "\r\n") {
		return fmt.Errorf("%w: subject contains a line break", ErrSend)
	}

	ctx, cancel := context.WithTimeout(ctx, s.cfg.Timeout)
	defer cancel()
	deadline, _ := ctx.Deadline()

	addr := net.JoinHostPort(s.cfg.Host, strconv.Itoa(s.cfg.Port))
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", addr)
	if err != nil {
		return fmt.Errorf("%w: dial: %v", ErrSend, err)
	}
	// One deadline covers every read and write on the connection, so a server
	// that accepts and then goes silent cannot block us.
	_ = conn.SetDeadline(deadline)
	// Closing the connection on cancellation unblocks any pending I/O.
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()

	if err := s.deliver(conn, to, build(s.from, to, msg)); err != nil {
		if ctx.Err() != nil {
			return fmt.Errorf("%w: %v: %v", ErrSend, ctx.Err(), err)
		}
		return fmt.Errorf("%w: %v", ErrSend, err)
	}
	return nil
}

func (s *SMTP) deliver(conn net.Conn, to *mail.Address, data []byte) error {
	c, err := smtp.NewClient(conn, s.cfg.Host)
	if err != nil {
		_ = conn.Close()
		return fmt.Errorf("greeting: %w", err)
	}
	defer func() { _ = c.Close() }()

	if ok, _ := c.Extension("STARTTLS"); ok {
		tc := s.cfg.TLSConfig
		if tc == nil {
			tc = &tls.Config{MinVersion: tls.VersionTLS12}
		} else {
			tc = tc.Clone()
		}
		if tc.ServerName == "" {
			tc.ServerName = s.cfg.Host
		}
		if err := c.StartTLS(tc); err != nil {
			return fmt.Errorf("starttls: %w", err)
		}
	} else if s.cfg.RequireTLS {
		return errors.New("server does not offer STARTTLS")
	}
	if s.cfg.User != "" {
		if ok, _ := c.Extension("AUTH"); !ok {
			return errors.New("server does not offer AUTH")
		}
		if err := c.Auth(smtp.PlainAuth("", s.cfg.User, s.cfg.Password, s.cfg.Host)); err != nil {
			return fmt.Errorf("auth: %w", err)
		}
	}
	if err := c.Mail(s.from.Address); err != nil {
		return fmt.Errorf("mail from: %w", err)
	}
	if err := c.Rcpt(to.Address); err != nil {
		return fmt.Errorf("rcpt to: %w", err)
	}
	w, err := c.Data()
	if err != nil {
		return fmt.Errorf("data: %w", err)
	}
	if _, err := w.Write(data); err != nil {
		return fmt.Errorf("write body: %w", err)
	}
	if err := w.Close(); err != nil {
		return fmt.Errorf("end data: %w", err)
	}
	_ = c.Quit()
	return nil
}

// build renders the RFC 5322 message. The subject is an encoded word and
// every body part is base64 UTF-8, so Thai text survives any relay. A message
// without HTML is a single text/plain part; with HTML it is
//
//	multipart/alternative
//	  text/plain
//	  multipart/related
//	    text/html
//	    image/png (inline, Content-ID) ...
func build(from, to *mail.Address, msg Message) []byte {
	var b strings.Builder
	h := func(k, v string) { b.WriteString(k + ": " + v + "\r\n") }
	h("From", from.String())
	h("To", to.String())
	h("Subject", mime.BEncoding.Encode("utf-8", msg.Subject))
	h("Date", time.Now().Format(time.RFC1123Z))
	h("MIME-Version", "1.0")

	if msg.HTML == "" {
		h("Content-Type", "text/plain; charset=utf-8")
		h("Content-Transfer-Encoding", "base64")
		b.WriteString("\r\n")
		writeBase64(&b, []byte(crlf(msg.Body)))
		return []byte(b.String())
	}

	alt := multipart.NewWriter(&b)
	h("Content-Type", "multipart/alternative; boundary="+alt.Boundary())
	b.WriteString("\r\n")
	// strings.Builder never fails to write, so the multipart errors below
	// cannot happen; they are ignored.
	text, _ := alt.CreatePart(textproto.MIMEHeader{
		"Content-Type":              {"text/plain; charset=utf-8"},
		"Content-Transfer-Encoding": {"base64"},
	})
	writeBase64(text, []byte(crlf(msg.Body)))

	if len(msg.Inline) == 0 {
		html, _ := alt.CreatePart(htmlHeader())
		writeBase64(html, []byte(crlf(msg.HTML)))
		_ = alt.Close()
		return []byte(b.String())
	}

	var rel bytes.Buffer
	rw := multipart.NewWriter(&rel)
	html, _ := rw.CreatePart(htmlHeader())
	writeBase64(html, []byte(crlf(msg.HTML)))
	for _, in := range msg.Inline {
		p, _ := rw.CreatePart(textproto.MIMEHeader{
			"Content-Type":              {fmt.Sprintf("%s; name=%q", in.ContentType, in.Filename)},
			"Content-Transfer-Encoding": {"base64"},
			"Content-Id":                {"<" + in.ContentID + ">"},
			"Content-Disposition":       {fmt.Sprintf("inline; filename=%q", in.Filename)},
		})
		writeBase64(p, in.Data)
	}
	_ = rw.Close()
	rp, _ := alt.CreatePart(textproto.MIMEHeader{
		"Content-Type": {`multipart/related; type="text/html"; boundary=` + rw.Boundary()},
	})
	_, _ = rp.Write(rel.Bytes())
	_ = alt.Close()
	return []byte(b.String())
}

func htmlHeader() textproto.MIMEHeader {
	return textproto.MIMEHeader{
		"Content-Type":              {"text/html; charset=utf-8"},
		"Content-Transfer-Encoding": {"base64"},
	}
}

// crlf converts line breaks to CRLF, the canonical form in a MIME text part.
func crlf(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(s, "\r\n", "\n"), "\n", "\r\n")
}

// writeBase64 writes data as base64 in lines of 76 characters.
func writeBase64(w io.Writer, data []byte) {
	enc := base64.StdEncoding.EncodeToString(data)
	for len(enc) > 76 {
		_, _ = io.WriteString(w, enc[:76]+"\r\n")
		enc = enc[76:]
	}
	_, _ = io.WriteString(w, enc+"\r\n")
}
