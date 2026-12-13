package gui

import (
  "encoding/json"
  "mime"
  "net/http"
  "net/http/httptest"
  "net/url"
  "os"
  "path/filepath"
  "slices"
  "strings"
  "testing"
)

func TestIOSLibraryPackages(t *testing.T) {
  dir := t.TempDir()
  names := []string{"npm:@scope/sample@1.2.0", "my-plugin@market"}
  if _, err := mobilePackages(dir, "pi", &mobilePackageChange{Previous: []string{}, Items: names}); err != nil {
    t.Fatal(err)
  }
  other, err := mobilePackages(dir, "omp", nil)
  if err != nil || other == nil || len(other) != 0 {
    t.Fatalf("unexpected omp list: %v, %v", other, err)
  }
  for i, change := range []mobilePackageChange{
    {Previous: []string{}, Items: []string{}}, {Items: names}, {Previous: names},
    {Previous: names, Items: []string{"../sample"}}, {Previous: names, Items: []string{"a b"}},
    {Previous: names, Items: []string{strings.Repeat("a", 241)}},
    {Previous: names, Items: slices.Repeat([]string{"sample"}, 513)},
  } {
    if _, err := mobilePackages(dir, "pi", &change); err == nil {
      t.Errorf("accepted invalid or stale edit %d", i)
    }
  }
  saved, err := mobilePackages(dir, "pi", nil)
  if err != nil || !slices.Equal(saved, names) {
    t.Fatalf("saved list changed: %v, %v", saved, err)
  }
  path := filepath.Join(dir, "ios-library-pi.json")
  if err := os.WriteFile(path, []byte("broken"), 0o600); err != nil {
    t.Fatal(err)
  }
  if _, err := mobilePackages(dir, "pi", &mobilePackageChange{Previous: []string{}, Items: names}); err == nil {
    t.Fatal("accepted edit over unreadable list")
  }
  if b, err := os.ReadFile(path); err != nil || string(b) != "broken" {
    t.Fatalf("original list was not preserved: %q, %v", b, err)
  }
}

func TestIOSLibraryLoopbackOnly(t *testing.T) {
  mux := http.NewServeMux()
  mobileLibraryRoutes(mux)
  const local = "127.0.0.1:4000"
  const other = "192.0.2.2:4000"
  for _, endpoint := range []string{"POST skill", "POST share", "GET packages/pi", "POST packages/omp"} {
    method, path, _ := strings.Cut(endpoint, " ")
    for _, addr := range [][2]string{{local, other}, {other, local}} {
      r := httptest.NewRequest(method, "/api/library/device/"+path, nil)
      r.RemoteAddr, r.Host = addr[0], addr[1]
      w := httptest.NewRecorder()
      mux.ServeHTTP(w, r)
      if w.Code != http.StatusNotFound || w.Header().Get("Cache-Control") != "no-store" {
        t.Errorf("%s, %v: %d %v", endpoint, addr, w.Code, w.Header())
      }
    }
  }
}

func TestIOSLibraryAttachment(t *testing.T) {
  mux := http.NewServeMux()
  mobileLibraryRoutes(mux)
  share := func(name, text string) *httptest.ResponseRecorder {
    b, err := json.Marshal(text)
    if err != nil {
      t.Fatal(err)
    }
    form := url.Values{"filename": {name}, "text": {string(b)}}
    r := httptest.NewRequest("POST", "/api/library/device/share", strings.NewReader(form.Encode()))
    r.RemoteAddr, r.Host = "127.0.0.1:5555", "127.0.0.1:4000"
    r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
    w := httptest.NewRecorder()
    mux.ServeHTTP(w, r)
    return w
  }
  const text = "# 本机\n\n引号 \"abc\" & + \r\n"
  w := share("指令集.md", text)
  disposition, params, err := mime.ParseMediaType(w.Header().Get("Content-Disposition"))
  if w.Code != http.StatusOK || w.Body.String() != text || err != nil || disposition != "attachment" || params["filename"] != "指令集.md" || w.Header().Get("Content-Type") != "application/octet-stream" || w.Header().Get("X-Content-Type-Options") != "nosniff" || w.Header().Get("Cache-Control") != "no-store" {
    t.Fatalf("unexpected attachment: %d %v %v", w.Code, w.Header(), err)
  }
  for _, bad := range []struct{ name, text string }{
    {"../sample.md", text}, {"sample.html", text}, {"sample\n.txt", text}, {"sample.txt", strings.Repeat("x", (2<<20)+1)},
  } {
    w := share(bad.name, bad.text)
    if w.Code != http.StatusBadRequest || w.Header().Get("Content-Disposition") != "" {
      t.Errorf("accepted invalid attachment %q: %d", bad.name, w.Code)
    }
  }
}
