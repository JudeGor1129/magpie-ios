package gateway

import (
	"context"
	"net/http"
	"os"
	"path"
	"strings"
)

func (s *Server) IOSAddress() string {
	s.lnMu.Lock()
	defer s.lnMu.Unlock()
	if s.ln == nil || s.offline() {
		return ""
	}
	return s.ln.Addr().String()
}

func IOSClientPath(p string) bool {
	if p == "" || path.Clean(p) != strings.TrimSuffix(p, "/") {
		return false
	}
	p = strings.TrimSuffix(p, "/")
	switch p {
	case "/v1", "/models", "/muse-code/models", "/v1/magpie/quotas", "/api/chat", "/api/generate", "/api/tags", "/api/show", "/api/embed", "/api/embeddings", "/api/version":
		return true
	}
	for _, prefix := range []string{"/models", "/chat/completions", "/responses", "/messages", "/images", "/embeddings", "/rerank", "/decisions", "/audio", "/videos", "/realtime"} {
		if p == prefix || p == "/v1"+prefix || strings.HasPrefix(p, prefix+"/") || strings.HasPrefix(p, "/v1"+prefix+"/") {
			return true
		}
	}
	return strings.HasPrefix(p, "/v1beta/models/")
}

func iosKeyRequired(r *http.Request) bool {
	return iosShared(r) && os.Getenv("MAGPIE_IOS_GATEWAY") == "1" && (IOSClientPath(r.URL.Path) || ClientPath(r.URL.Path))
}

type iosTLSRequest struct{}

func (s *Server) IOSShare() http.Handler {
	next := s.Front()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.TLS == nil || !IOSClientPath(r.URL.Path) {
			http.NotFound(w, r)
			return
		}
		ctx := context.WithValue(r.Context(), iosTLSRequest{}, true)
		next.ServeHTTP(w, FromPagePort(r.WithContext(ctx)))
	})
}

func iosShared(r *http.Request) bool {
	on, _ := r.Context().Value(iosTLSRequest{}).(bool)
	return on && r.TLS != nil
}
