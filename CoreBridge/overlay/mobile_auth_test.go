package plugin

import (
	"strings"
	"testing"
)

func TestMobileProviderAuthFailureAndScope(t *testing.T) {
	for _, key := range []string{"network", "deadline exceeded", "unsupported", "http 403", "http 429", "invalid response", "aborterror"} {
		message := mobileFailure("providerCallback", key+" should-not-be-in-log").Error()
		if !strings.Contains(message, "登录回调") || strings.Contains(message, "should-not-be-in-log") {
			t.Fatalf("unsafe error for %s", key)
		}
	}
	if mobileSignInAuth(map[string]any{"type": "success"}, "") != nil || mobileSignInAuth(map[string]any{"type": "failed"}, "ignored") != nil {
		t.Fatal("accepted empty or rejected result")
	}
	result := mobileSignInAuth(map[string]any{"type": "success", "access": "fixture", "accountId": "unit"}, "")
	if result["type"] != "oauth" || result["accountId"] != "unit" {
		t.Fatal("access-only response not recognized")
	}
	vm := &mobileVM{}
	vm.bindAuth("providerFetch", map[string]any{"authAccount": "unit", "provider": "unit"})
	if vm.authScope["unit"] != "unit" {
		t.Fatal("own scope missing")
	}
	vm.bindAuth("providerLoad", map[string]any{"authAccount": "other", "provider": "unit"})
	if len(vm.authScope) != 0 {
		t.Fatal("foreign scope retained")
	}
	vm.bindAuth("providerAuthorize", map[string]any{"authAccount": "unit", "provider": "unit"})
	if len(vm.authScope) != 0 {
		t.Fatal("new sign-in inherited prior scope")
	}
}
