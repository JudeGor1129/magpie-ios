package gui

import "net/http"

func (w *Web) IOSWebShareHandler(port string, key string) http.Handler {
	if w == nil || w.iosPage == nil || CheckWebKey(key) != nil {
		return nil
	}
	return webHandler(port, key, "the web key in Magpie's iOS LAN sharing settings", nil, w.iosPage)
}
