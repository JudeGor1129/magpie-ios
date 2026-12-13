package gui

import (
  "encoding/json"
  "errors"
  "io"
  "mime"
  "net/http"
  "os"
  "path/filepath"
  "github.com/yetone/magpie/internal/lazyre"
  "slices"
  "sync"
  "unicode/utf8"

  "github.com/yetone/magpie/internal/library"
  "github.com/yetone/magpie/internal/settings"
  "github.com/yetone/magpie/internal/steady"
)

var mobilePackageMu sync.Mutex
var mobilePackageID = lazyre.New(`^(npm:)?(@[a-zA-Z0-9_.-]+/)?[a-zA-Z0-9][a-zA-Z0-9_.-]*(?:@[a-zA-Z0-9_.+-]+)?$`)
var mobileFilename = lazyre.New(`^[\p{L}\p{N}_-][\p{L}\p{N}_.-]{0,95}\.(md|json|txt)$`)

func mobileLibraryLocal(w http.ResponseWriter, r *http.Request) bool {
  w.Header().Set("Cache-Control", "no-store")
  if !loopbackPeer(r.RemoteAddr) || !loopbackPeer(r.Host) {
    http.NotFound(w, r)
    return false
  }
  return true
}

func mobileLibraryRoutes(mux *http.ServeMux) {
  mux.HandleFunc("POST /api/library/device/skill", func(w http.ResponseWriter, r *http.Request) {
    if !mobileLibraryLocal(w, r) { return }
    var in struct{ Text string }
    if json.NewDecoder(http.MaxBytesReader(w, r.Body, 7<<20)).Decode(&in) != nil {
      fail(w, errors.New("技能文件格式有误或过大"))
      return
    }
    result, err := library.ImportMobileSkill(in.Text)
    if err != nil {
      fail(w, err)
      return
    }
    v, err := libraryView(result)
    if err != nil {
      fail(w, errors.New("技能已导入，请刷新资源库"))
      return
    }
    writeJSON(w, v)
  })
  mux.HandleFunc("POST /api/library/device/share", func(w http.ResponseWriter, r *http.Request) {
    if !mobileLibraryLocal(w, r) { return }
    r.Body = http.MaxBytesReader(w, r.Body, 9<<20)
    var text string
    if r.ParseForm() != nil || !mobileFilename.MatchString(r.PostForm.Get("filename")) || json.Unmarshal([]byte(r.PostForm.Get("text")), &text) != nil || len(text) > 2<<20 || !utf8.ValidString(text) {
      fail(w, errors.New("无法导出这个文件"))
      return
    }
    w.Header().Set("Content-Type", "application/octet-stream")
    w.Header().Set("X-Content-Type-Options", "nosniff")
    w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": r.PostForm.Get("filename")}))
    io.WriteString(w, text)
  })
  for _, method := range []string{"GET", "POST"} {
    mux.HandleFunc(method+" /api/library/device/packages/{kind}", func(w http.ResponseWriter, r *http.Request) {
      if !mobileLibraryLocal(w, r) { return }
      kind := r.PathValue("kind")
      if kind != "pi" && kind != "omp" { http.NotFound(w, r); return }
      var change *mobilePackageChange
      if r.Method == "POST" {
        change = new(mobilePackageChange)
        if json.NewDecoder(http.MaxBytesReader(w, r.Body, 320<<10)).Decode(change) != nil {
          fail(w, errors.New("清单格式有误"))
          return
        }
      }
      list, err := mobilePackages(settings.Dir(), kind, change)
      if err != nil { fail(w, err); return }
      writeJSON(w, list)
    })
  }
}

type mobilePackageChange struct {
  Previous []string
  Items []string
}

func mobilePackages(dir, kind string, change *mobilePackageChange) ([]string, error) {
  mobilePackageMu.Lock()
  defer mobilePackageMu.Unlock()
  path := filepath.Join(dir, "ios-library-"+kind+".json")
  list := []string{}
  b, err := os.ReadFile(path)
  if err == nil {
    if json.Unmarshal(b, &list) != nil || list == nil {
      return nil, errors.New("清单格式异常，已保留原文件")
    }
  } else if !os.IsNotExist(err) {
    return nil, errors.New("无法读取本机清单")
  }
  if change == nil { return list, nil }
  if change.Previous == nil || !slices.Equal(list, change.Previous) {
    return nil, errors.New("清单已变动，重新打开后再编辑")
  }
  if change.Items == nil || len(change.Items) > 512 {
    return nil, errors.New("一份清单最多 512 项")
  }
  for _, item := range change.Items {
    if len(item) > 240 || !mobilePackageID.MatchString(item) {
      return nil, errors.New("请检查包名、版本或市场名")
    }
  }
  b, err = json.Marshal(change.Items)
  if err != nil || os.MkdirAll(dir, 0o700) != nil || steady.WriteFile(path, b, 0o600) != nil {
    return nil, errors.New("本机清单写入失败，请检查可用空间")
  }
  return change.Items, nil
}
