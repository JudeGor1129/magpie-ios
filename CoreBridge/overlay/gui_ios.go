//go:build nogui

package gui

import (
  "errors"
  "strings"
  "time"
)

func IOSImportView(link string) (string, error) {
  if len(link) == 0 || len(link) > 262144 || !strings.HasPrefix(strings.ToLower(strings.TrimSpace(link)), "magpie:") {
    return "", errors.New("Not a supported Magpie import link")
  }
  var view string
  var ok bool
  view, ok = groupView(link, time.Now())
  if !ok {
    view, ok = libView(link, time.Now())
  }
  if !ok {
    view, ok = pluginView(link, time.Now())
  }
  if ok {
    if view == "" {
      return "", errors.New("Wait before opening another import link")
    }
    return "/?view=" + view, nil
  }
  var id string = stashImport(link)
  return "/?view=providers&import=" + id, nil
}
