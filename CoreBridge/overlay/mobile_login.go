package provider

import (
	"net/http"
	"net/url"
)

func IOSBeginLogin(address string, enabled bool) bool {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Fragment != "" {
		return false
	}
	switch u.Host + u.EscapedPath() {
	case "auth.openai.com/oauth/authorize", "auth.openai.com/api/accounts/authorize", "accounts.google.com/o/oauth2/v2/auth":
	default:
		return false
	}
	signIns.Lock()
	defer signIns.Unlock()
	for _, flow := range signIns.m {
		flow.mu.Lock()
		match := flow.st.URL == address && flow.st.State == "waiting" && flow.srv != nil && flow.st.CallbackBlocked == "" && !flow.finished && !flow.claimed
		if match {
			flow.iosLogin = enabled
		}
		flow.mu.Unlock()
		if match {
			return true
		}
	}
	return false
}

func (s *signInFlow) iosReturn(w http.ResponseWriter) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.iosLogin || s.st.State != "done" {
		return false
	}
	s.iosLogin = false
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Location", "magpie-ios-login://complete")
	w.WriteHeader(http.StatusSeeOther)
	return true
}
