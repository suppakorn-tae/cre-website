package auth

import (
	_ "embed"
	"strings"
	"sync"
	"unicode"
)

// CodePasswordTooCommon is the field error code for a password on the
// common-password list (ASVS V6.2.4).
const CodePasswordTooCommon = "password_too_common"

// commonPasswordsRaw is the embedded list, one lower-case password per line.
// Source: the 100k most used passwords list of the UK NCSC, as published in
// SecLists (MIT licence, Copyright (c) 2018 Daniel Miessler). Only entries of
// 8 to 128 ASCII characters are kept, in frequency order, the first 5,000.
//
//go:embed common_passwords.txt
var commonPasswordsRaw string

var (
	commonOnce sync.Once
	commonSet  map[string]struct{}
)

func loadCommon() {
	commonOnce.Do(func() {
		lines := strings.Split(commonPasswordsRaw, "\n")
		commonSet = make(map[string]struct{}, len(lines))
		for _, l := range lines {
			if l = strings.TrimSpace(l); l != "" {
				commonSet[l] = struct{}{}
			}
		}
	})
}

// ContextWords are the names of this product and its domain (ASVS V6.1.2 and
// V6.2.11). A password that contains one of them is refused like a common
// one, because they are the first words an attacker tries against this site.
// The list is documented in docs/security/policies.md (Context-specific
// words); keep the two in step. Entries are lower case, letters only.
var ContextWords = []string{
	"conriskexpert",
	"constructionriskexpert",
	"constructionrisk",
	"riskexpert",
	"creexpert",
	"crewebsite",
	"ความเสี่ยงงานก่อสร้าง",
	"ประเมินความเสี่ยง",
}

// contextFold lowers the case and drops everything that is not a letter, so
// "Con-Risk_Expert" and "conriskexpert" compare equal. Digits go too: a
// context word with a number appended is still easy to guess.
func contextFold(s string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(s) {
		if unicode.IsLetter(r) || unicode.Is(unicode.Mn, r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// hasContextWord reports whether the password contains a context word.
func hasContextWord(password string) bool {
	f := contextFold(password)
	for _, w := range ContextWords {
		if strings.Contains(f, w) {
			return true
		}
	}
	return false
}

// IsCommonPassword reports whether the password is on the embedded list or
// contains a context word. The comparison ignores case.
func IsCommonPassword(password string) bool {
	loadCommon()
	_, ok := commonSet[strings.ToLower(password)]
	return ok || hasContextWord(password)
}

// commonPasswordCount is used by tests.
func commonPasswordCount() int {
	loadCommon()
	return len(commonSet)
}
