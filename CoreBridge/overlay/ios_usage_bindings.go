package provider

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"strings"
	"sync"
)

type IOSUsageBinding struct {
	Provider  string `json:"provider"`
	ID        string `json:"id"`
	Label     string `json:"label"`
	LocalName string `json:"localName"`
}

var iosUsageNonce = sync.OnceValue(func() []byte {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return b
})
var iosUsageEpoch sync.Map

func iosUsageChanged(agent, user string) {
	if agent == "codex" || agent == ChatGPTAPIID {
		iosUsageEpoch.Store(agent+"\x00"+strings.ToLower(user), rand.Text())
	}
}

func iosUsageID(pid, agent, user, login string) string {
	key := agent + "\x00" + strings.ToLower(user)
	epoch, _ := iosUsageEpoch.Load(key)
	h := hmac.New(sha256.New, iosUsageNonce())
	fmt.Fprintf(h, "%s\x00%s\x00%s\x00%v", pid, key, login, epoch)
	return hex.EncodeToString(h.Sum(nil)[:20])
}

func IOSUsageBindings() []IOSUsageBinding {
	return iosUsageBindings(sharedAll(), Logins, LoginID)
}

func iosUsageBindings(ps []Provider, list func(string) []Login, identify func(string, string) string) []IOSUsageBinding {
	out := []IOSUsageBinding{}
	seen := map[string]bool{}
	for i, p := range ps {
		if p.Account == nil || p.ID == "" || p.IsPlugin() || p.Off || p.KeptToAgent() || p.SelfLeftOut() {
			continue
		}
		a := p.Account.Agent
		if a != "codex" && a != ChatGPTAPIID {
			continue
		}
		ls := list(a)
		n := 0
		for _, first := range []bool{true, false} {
			for _, l := range ls {
				if l.Agent != a || l.User == "" || l.Active != first || (!l.On && !l.Active) || l.Paused || l.AccessOnly || l.Lapsed != "" || l.OffUntil != nil {
					continue
				}
				if p.ID != a && !strings.EqualFold(p.Account.User, l.User) {
					continue
				}
				id := iosUsageID(p.ID, a, l.User, identify(a, l.User))
				if seen[id] {
					continue
				}
				seen[id] = true
				n++
				label := fmt.Sprintf("供应商 %d · 账号 %d", i+1, n)
				if l.Active {
					label += "（默认）"
				}
				out = append(out, IOSUsageBinding{a, id, label, l.User})
				if len(out) == 200 {
					return out
				}
			}
		}
	}
	return out
}
