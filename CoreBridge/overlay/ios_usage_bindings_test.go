package provider

import "testing"

func TestIOSWebsiteUsageRoster(t *testing.T) {
	providers := []Provider{
		{ID: "codex", Account: &Account{Agent: "codex"}},
		{ID: ChatGPTAPIID, Account: &Account{Agent: ChatGPTAPIID}},
		{ID: "manual"},
		{ID: "disabled", Off: true, Account: &Account{Agent: "codex"}},
	}
	list := func(a string) []Login {
		return []Login{
			{Agent: a, User: "first", On: true},
			{Agent: a, User: "active", Active: true, On: true},
			{Agent: a, User: "inactive"},
			{Agent: a, User: "blocked", Active: true, Paused: true},
			{Agent: a, User: "expired", On: true, Lapsed: "expired"},
		}
	}
	id := func(a, user string) string { return user }
	before := iosUsageBindings(providers, list, id)
	if len(before) != 4 || before[0].LocalName != "active" || before[0].ID == before[2].ID || before[2].Provider != ChatGPTAPIID {
		t.Fatal("missing account isolation or filtering")
	}
	iosUsageChanged("codex", "active")
	after := iosUsageBindings(providers, list, id)
	if before[0].ID == after[0].ID || before[2].ID != after[2].ID {
		t.Fatal("login identity not rotated by binding")
	}
}
