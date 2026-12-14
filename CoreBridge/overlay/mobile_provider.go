package plugin

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/yetone/magpie/internal/lastgood"
	"github.com/yetone/magpie/internal/netproxy"
	"github.com/yetone/magpie/internal/settings"
)

const mobileProviderPackageLimit = 30 << 20

type mobileFetchInput struct {
	Method  string            `json:"method"`
	Headers map[string]string `json:"headers"`
	Body    string            `json:"body"`
	Proxy   string            `json:"proxy"`
}

func mobileProviderExport(raw json.RawMessage) string {
	var target string
	if json.Unmarshal(raw, &target) == nil {
		return strings.TrimSpace(target)
	}
	var conditions map[string]json.RawMessage
	if json.Unmarshal(raw, &conditions) != nil {
		return ""
	}
	for _, name := range []string{"import", "default"} {
		if json.Unmarshal(conditions[name], &target) == nil && strings.TrimSpace(target) != "" {
			return strings.TrimSpace(target)
		}
	}
	return ""
}

func mobileProviderEntry(spec string) (string, bool) {
	if !filepath.IsAbs(spec) || MobileKind(spec) != "" {
		return "", false
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	if !filepath.IsAbs(base) {
		return "", false
	}
	rel, err := filepath.Rel(base, spec)
	if err != nil || rel == "." || filepath.IsAbs(rel) || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", false
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) < 1 || !strings.HasPrefix(parts[0], "bundle-") {
		return "", false
	}
	digest := strings.TrimPrefix(parts[0], "bundle-")
	if len(digest) != 64 {
		return "", false
	}
	for _, c := range digest {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "", false
		}
	}
	rootInfo, err := os.Lstat(base)
	if err != nil || !rootInfo.IsDir() || rootInfo.Mode()&os.ModeSymlink != 0 {
		return "", false
	}
	versionRoot := filepath.Join(base, parts[0])
	versionInfo, err := os.Lstat(versionRoot)
	if err != nil || !versionInfo.IsDir() || versionInfo.Mode()&os.ModeSymlink != 0 {
		return "", false
	}
	for _, part := range parts[1:] {
		if part == "" || part == "." || part == ".." {
			return "", false
		}
	}
	info, err := os.Lstat(spec)
	if err != nil || info.Mode()&os.ModeSymlink != 0 {
		return "", false
	}
	if info.Mode().IsRegular() {
		if info.Size() < 1 || info.Size() > mobileProviderPackageLimit {
			return "", false
		}
		ext := strings.ToLower(filepath.Ext(spec))
		if ext != ".js" && ext != ".cjs" && ext != ".mjs" {
			return "", false
		}
		return spec, true
	}
	if !info.IsDir() {
		return "", false
	}
	pkgPath := filepath.Join(spec, "package.json")
	pkgInfo, err := os.Lstat(pkgPath)
	if err != nil || !pkgInfo.Mode().IsRegular() || pkgInfo.Mode()&os.ModeSymlink != 0 || pkgInfo.Size() > mobileLimit {
		return "", false
	}
	pkgBytes, err := os.ReadFile(pkgPath)
	if err != nil {
		return "", false
	}
	var pkg struct {
		Main    string                     `json:"main"`
		Exports map[string]json.RawMessage `json:"exports"`
	}
	if json.Unmarshal(pkgBytes, &pkg) != nil {
		return "", false
	}
	entry := mobileProviderExport(pkg.Exports["./server"])
	if entry == "" {
		entry = strings.TrimSpace(pkg.Main)
	}
	if entry == "" {
		entry = mobileProviderExport(pkg.Exports["."])
	}
	if entry == "" {
		entry = "bundle.js"
	}
	if filepath.IsAbs(entry) {
		return "", false
	}
	entry = filepath.Clean(entry)
	if entry == "." || entry == ".." || strings.HasPrefix(entry, ".."+string(filepath.Separator)) {
		return "", false
	}
	path := filepath.Join(spec, entry)
	within, err := filepath.Rel(versionRoot, path)
	if err != nil || within == ".." || strings.HasPrefix(within, ".."+string(filepath.Separator)) || filepath.IsAbs(within) {
		return "", false
	}
	for dir := spec; ; dir = filepath.Dir(dir) {
		partInfo, statErr := os.Lstat(dir)
		if statErr != nil || partInfo.Mode()&os.ModeSymlink != 0 {
			return "", false
		}
		if dir == versionRoot {
			break
		}
		if filepath.Dir(dir) == dir {
			return "", false
		}
	}
	for dir := filepath.Dir(path); ; dir = filepath.Dir(dir) {
		partInfo, statErr := os.Lstat(dir)
		if statErr != nil || !partInfo.IsDir() || partInfo.Mode()&os.ModeSymlink != 0 {
			return "", false
		}
		if dir == versionRoot {
			break
		}
		if filepath.Dir(dir) == dir {
			return "", false
		}
	}
	entryInfo, err := os.Lstat(path)
	if err != nil || !entryInfo.Mode().IsRegular() || entryInfo.Mode()&os.ModeSymlink != 0 || entryInfo.Size() < 1 || entryInfo.Size() > mobileProviderPackageLimit {
		return "", false
	}
	return path, true
}

type mobileProviderRuntime struct {
	mu        sync.Mutex
	spec      string
	entry     string
	options   map[string]any
	providers []string
	vm        *mobileVM
}

var mobileProviderRuntimes = struct {
	sync.Mutex
	bySpec map[string]*mobileProviderRuntime
}{bySpec: map[string]*mobileProviderRuntime{}}

func mobileProviderRuntimeFor(ctx context.Context, e Entry) (*mobileProviderRuntime, error) {
	entry, ok := mobileProviderEntry(e.Spec)
	if !ok {
		return nil, errMobile
	}
	mobileProviderRuntimes.Lock()
	defer mobileProviderRuntimes.Unlock()
	if current := mobileProviderRuntimes.bySpec[e.Spec]; current != nil && current.entry == entry {
		return current, nil
	}
	if len(mobileProviderRuntimes.bySpec) >= 8 {
		return nil, errors.New("iOS bundled provider runtime capacity reached")
	}
	vm, err := mobileOpen(ctx, e.Spec)
	if err != nil {
		return nil, err
	}
	current := &mobileProviderRuntime{spec: e.Spec, entry: entry, options: e.Options, vm: vm}
	var ids []string
	if err := vm.call(ctx, "providerInit", mobileProviderPayload(e, nil, "", ""), &ids); err != nil {
		return nil, err
	}
	current.providers = ids
	vm.providerIDs = make(map[string]struct{}, len(ids))
	for _, id := range ids {
		vm.providerIDs[id] = struct{}{}
	}
	mobileProviderRuntimes.bySpec[e.Spec] = current
	return current, nil
}

func mobileProviderPayload(e Entry, params map[string]any, provider, account string) map[string]any {
	payload := map[string]any{
		"spec":        e.Spec,
		"options":     e.Options,
		"config":      Load().Config,
		"provider":    provider,
		"account":     account,
		"proxy":       "",
		"auth":        map[string]any{},
		"authAccount": "",
	}
	for key, value := range params {
		payload[key] = value
	}
	if provider != "" {
		if key, auth := mobileProviderAuth(provider, account); key != "" {
			payload["authAccount"] = key
			payload["auth"] = auth
		}
	}
	return payload
}

func mobileProviderAuth(provider, account string) (string, map[string]any) {
	all := Auths(provider)
	if account != "" {
		if auth := all[account]; account != NewAccount && auth != nil {
			return account, auth
		}
		return "", map[string]any{}
	}
	keys := make([]string, 0, len(all))
	for key := range all {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i] == provider {
			return true
		}
		if keys[j] == provider {
			return false
		}
		return keys[i] < keys[j]
	})
	if len(keys) == 0 {
		return "", map[string]any{}
	}
	return keys[0], all[keys[0]]
}

func mobileProviderAccount(provider, account, again string, single bool) string {
	all := Auths(provider)
	if again != "" && again != "new" && strings.SplitN(again, "#", 2)[0] == provider {
		if _, ok := all[again]; ok {
			return again
		}
	}
	if account != "" && account != "new" && strings.SplitN(account, "#", 2)[0] == provider {
		if _, ok := all[account]; ok {
			return account
		}
		return account
	}
	if single {
		if key, _ := mobileProviderAuth(provider, ""); key != "" {
			return key
		}
	}
	if _, ok := all[provider]; !ok {
		return provider
	}
	for n := 1; n < 10000; n++ {
		key := fmt.Sprintf("%s#%d", provider, n)
		if _, ok := all[key]; !ok {
			return key
		}
	}
	return ""
}

func (h *mobileProviderRuntime) call(ctx context.Context, op string, payload map[string]any, out any) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return h.vm.call(ctx, op, payload, out)
}

func HasMobileBundle() bool {
	for _, entry := range Load().Plugins {
		if !entry.Off {
			if _, ok := mobileProviderEntry(entry.Spec); ok {
				return true
			}
		}
	}
	return false
}

func mobileProviderHosts(ctx context.Context) ([]*mobileProviderRuntime, []Entry) {
	var hosts []*mobileProviderRuntime
	var entries []Entry
	for _, e := range Load().Plugins {
		if ctx.Err() != nil {
			break
		}
		if e.Off {
			continue
		}
		if _, ok := mobileProviderEntry(e.Spec); !ok {
			continue
		}
		h, err := mobileProviderRuntimeFor(ctx, e)
		if err != nil {
			continue
		}
		hosts = append(hosts, h)
		entries = append(entries, e)
	}
	return hosts, entries
}

func mobileProviderLoaded(ctx context.Context, e Entry) Loaded {
	item := Loaded{Spec: e.Spec}
	h, err := mobileProviderRuntimeFor(ctx, e)
	if err != nil {
		item.Error = err.Error()
		return item
	}
	item.Provides = append([]string(nil), h.providers...)
	if len(e.Options) == 0 {
		e.Options = map[string]any{}
	}
	var tools []Tool
	if err := h.call(ctx, "list", map[string]any{"options": e.Options}, &tools); err != nil {
		item.Error = err.Error()
	} else {
		item.Tools = tools
	}
	return item
}

func mobileCallWithTimeout(ctx context.Context, method string, params, out any, timeout time.Duration) error {
	if ctx == nil {
		ctx = context.Background()
	}
	if timeout <= 0 {
		return mobileCall(ctx, method, params, out)
	}
	bounded, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	return mobileCall(bounded, method, params, out)
}

func mobileCall(ctx context.Context, method string, params, out any) error {
	if ctx == nil {
		ctx = context.Background()
	}
	if err := netproxy.Held(ctx); err != nil {
		return err
	}
	data, err := json.Marshal(params)
	if err != nil {
		return errMobile
	}
	var input map[string]any
	if len(data) > 0 && string(data) != "null" {
		if err := json.Unmarshal(data, &input); err != nil {
			return errMobile
		}
	}
	if input == nil {
		input = map[string]any{}
	}
	if method == "setProviderOptions" {
		hosts, entries := mobileProviderHosts(ctx)
		if len(entries) == 0 {
			return errors.New("iOS has no bundled Provider package")
		}
		var first error
		for i, h := range hosts {
			if err := h.call(ctx, "providerOptions", mobileProviderPayload(entries[i], input, "", ""), nil); err != nil && first == nil {
				first = err
			}
		}
		return first
	}
	if method == "providers" {
		hosts, entries := mobileProviderHosts(ctx)
		var providers []Provider
		var first error
		for i, h := range hosts {
			var rows []Provider
			payload := mobileProviderPayload(entries[i], input, "", "")
			auths, accounts := map[string]any{}, map[string]any{}
			for _, id := range h.providers {
				key, auth := mobileProviderAuth(id, "")
				auths[id], accounts[id] = auth, key
			}
			payload["providerAuths"], payload["providerAccounts"] = auths, accounts
			if err := h.call(ctx, "providerList", payload, &rows); err != nil {
				if first == nil {
					first = err
				}
				continue
			}
			for n := range rows {
				rows[n].Spec = h.spec
				mobileProviderAccounts(&rows[n])
				providers = append(providers, rows[n])
			}
		}
		if len(providers) == 0 && len(entries) > 0 && first != nil {
			return fmt.Errorf("iOS bundled provider listing failed: %w", first)
		}
		return mobileDecodeOutput(providers, out)
	}
	if method == "callback" || method == "authorize" {
		return fmt.Errorf("iOS bundled provider method %q is unsupported: OAuth sessions are not implemented", method)
	}
	provider, _ := input["provider"].(string)
	if provider == "" {
		return fmt.Errorf("iOS bundled provider method %q requires a provider id", method)
	}
	h, e, err := mobileProviderFor(ctx, provider)
	if err != nil {
		return err
	}
	payload := mobileProviderPayload(e, input, provider, mobileString(input["account"]))
	switch method {
	case "apiKey":
		return mobileProviderAPIKey(ctx, h, e, payload, out)
	case "load":
		if mobileString(payload["account"]) != "" && mobileString(payload["authAccount"]) == "" {
			return errors.New("所选插件账户已不可用，请重新选择")
		}
		var options Options
		if err := h.call(ctx, "providerLoad", payload, &options); err != nil {
			return err
		}
		return mobileDecodeOutput(options, out)
	case "prompt", "validate":
		return fmt.Errorf("iOS bundled provider method %q is unsupported: interactive method prompts are not implemented", method)
	default:
		return fmt.Errorf("iOS bundled provider method %q is unsupported", method)
	}
}

func mobileProviderFor(ctx context.Context, provider string) (*mobileProviderRuntime, Entry, error) {
	for _, e := range Load().Plugins {
		if e.Off {
			continue
		}
		if _, ok := mobileProviderEntry(e.Spec); !ok {
			continue
		}
		h, err := mobileProviderRuntimeFor(ctx, e)
		if err != nil {
			continue
		}
		for _, id := range h.providers {
			if id == provider {
				return h, e, nil
			}
		}
	}
	return nil, Entry{}, fmt.Errorf("iOS bundled provider %q is not loaded", provider)
}

func mobileProviderAPIKey(ctx context.Context, h *mobileProviderRuntime, e Entry, payload map[string]any, out any) error {
	var result struct {
		Type     string         `json:"type"`
		Error    string         `json:"error"`
		Provider string         `json:"provider"`
		Key      string         `json:"key"`
		Refresh  string         `json:"refresh"`
		Access   string         `json:"access"`
		Expires  any            `json:"expires"`
		Metadata map[string]any `json:"metadata"`
	}
	if err := h.call(ctx, "providerAPIKey", payload, &result); err != nil {
		return err
	}
	if result.Type == "failed" {
		return mobileDecodeOutput(map[string]any{"ok": false, "error": result.Error}, out)
	}
	if result.Type != "success" {
		return errors.New("iOS bundled provider API-key method returned no success result")
	}
	if result.Refresh != "" || result.Access != "" {
		return errors.New("iOS bundled provider API-key method returned OAuth credentials, which are unsupported")
	}
	provider, _ := payload["provider"].(string)
	if result.Provider != "" && result.Provider != provider {
		return errors.New("iOS bundled provider API-key method cannot sign in to another provider")
	}
	key, _ := payload["key"].(string)
	if result.Key != "" {
		key = result.Key
	}
	if key == "" {
		return mobileDecodeOutput(map[string]any{"ok": false, "error": provider + "'s sign-in gave no key"}, out)
	}
	var info struct {
		Single bool `json:"single"`
	}
	if err := h.call(ctx, "providerInfo", mobileProviderPayload(e, payload, provider, ""), &info); err != nil {
		return err
	}
	account, _ := payload["account"].(string)
	again, _ := payload["again"].(string)
	accountKey := mobileProviderAccount(provider, account, again, info.Single)
	if accountKey == "" {
		return errors.New("iOS bundled provider has no free account slot")
	}
	auth := map[string]any{"type": "api", "key": key}
	if len(result.Metadata) > 0 {
		auth["metadata"] = result.Metadata
	}
	if err := mobileProviderWriteAuth(provider, accountKey, auth); err != nil {
		return err
	}
	return mobileDecodeOutput(map[string]any{"ok": true, "provider": provider, "account": accountKey}, out)
}

func mobileProviderAccounts(p *Provider) {
	all := Auths(p.ID)
	keys := make([]string, 0, len(all))
	for key := range all {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i] == p.ID {
			return true
		}
		if keys[j] == p.ID {
			return false
		}
		return keys[i] < keys[j]
	})
	p.Accounts = make([]Account, 0, len(keys))
	for _, key := range keys {
		auth := all[key]
		var account struct {
			Type      string `json:"type"`
			AccountID string `json:"accountId"`
			Email     string `json:"email"`
			Key       string `json:"key"`
			Metadata  struct {
				Email string `json:"email"`
			} `json:"metadata"`
		}
		b, _ := json.Marshal(auth)
		_ = json.Unmarshal(b, &account)
		id := account.AccountID
		if id == "" {
			id = account.Metadata.Email
		}
		if id == "" {
			id = account.Email
		}
		row := Account{Key: key, Type: account.Type, AccountID: id}
		if account.Type == "api" && len(account.Key) >= 12 {
			row.Hint = account.Key[len(account.Key)-4:]
		}
		p.Accounts = append(p.Accounts, row)
	}
	p.SignedIn = len(p.Accounts) > 0
	if p.SignedIn {
		p.AuthType = p.Accounts[0].Type
		p.AccountID = p.Accounts[0].AccountID
	}
}

func mobileProviderWriteAuth(provider, account string, auth map[string]any) error {
	if provider == "" || account == "" || ProviderOf(account) != provider {
		return errors.New("iOS bundled provider account is invalid")
	}
	b, err := json.Marshal(auth)
	if err != nil || !json.Valid(b) {
		return errors.New("iOS bundled provider auth is invalid")
	}
	mobileStorage.Lock()
	defer mobileStorage.Unlock()
	unlock := lockAuth()
	defer unlock()
	all := map[string]json.RawMessage{}
	old, err := readAuthFile()
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if len(old) > 0 {
		if err := json.Unmarshal(old, &all); err != nil {
			return err
		}
	}
	all[account] = json.RawMessage(b)
	encoded, err := json.MarshalIndent(all, "", "  ")
	if err != nil {
		return err
	}
	if err := lastgood.Keep(AuthPath(), validAuth, 0o600); err != nil {
		return err
	}
	if err := writeWhole(AuthPath(), append(encoded, '\n')); err != nil {
		return err
	}
	addedOrRemoved(provider, account)
	return nil
}

func mobileDecodeOutput(value, out any) error {
	if out == nil {
		return nil
	}
	b, err := json.Marshal(value)
	if err != nil {
		return errMobile
	}
	if err := json.Unmarshal(b, out); err != nil {
		return errMobile
	}
	return nil
}

func mobileString(value any) string {
	text, _ := value.(string)
	return text
}

var mobileProviderClient = &http.Client{
	Transport: netproxy.Dispatch(&http.Transport{Proxy: netproxy.Func}),
}

func mobileFetch(ctx context.Context, r FetchRequest) (*http.Response, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if err := netproxy.Held(ctx); err != nil {
		return nil, err
	}
	if r.Provider == "" {
		return nil, errors.New("iOS bundled provider fetch requires a provider id")
	}
	host, entry, err := mobileProviderFor(ctx, r.Provider)
	if err != nil {
		return nil, err
	}
	account := r.Account
	if account == "" {
		account, _ = mobileProviderAuth(r.Provider, "")
	}
	payload := mobileProviderPayload(entry, map[string]any{"proxy": r.Proxy}, r.Provider, account)
	if r.Account != "" && mobileString(payload["authAccount"]) == "" {
		return nil, errors.New("所选插件账户已不可用，请重新选择")
	}
	var options Options
	if err := host.call(ctx, "providerLoad", payload, &options); err != nil {
		return nil, err
	}
	if options.Fetch {
		return nil, errors.New("iOS bundled provider custom loader fetch is unsupported")
	}
	target := strings.TrimSpace(r.URL)
	if target == "" {
		target = strings.TrimSpace(options.BaseURL)
	}
	parsed, err := url.ParseRequestURI(target)
	if err != nil || parsed.Host == "" || parsed.Scheme != "http" && parsed.Scheme != "https" || parsed.User != nil {
		return nil, errors.New("iOS bundled provider fetch URL is invalid")
	}
	method := strings.TrimSpace(r.Method)
	if method == "" {
		method = http.MethodPost
	}
	choice := r.Proxy
	if choice == "" {
		choice = netproxy.Choice(ctx)
	}
	requestContext := netproxy.With(ctx, choice)
	request, err := http.NewRequestWithContext(requestContext, method, parsed.String(), bytes.NewReader(r.Body))
	if err != nil {
		return nil, err
	}
	if r.NPM == "@ai-sdk/anthropic" || r.NPM == "@ai-sdk/google-vertex/anthropic" {
		if options.APIKey != "" {
			request.Header.Set("x-api-key", options.APIKey)
		}
	} else if r.NPM == "@ai-sdk/google" {
		if options.APIKey != "" {
			request.Header.Set("x-goog-api-key", options.APIKey)
		}
	} else if options.APIKey != "" {
		request.Header.Set("Authorization", "Bearer "+options.APIKey)
	}
	for key, value := range options.Headers {
		request.Header.Set(key, value)
	}
	for key, value := range r.Headers {
		if !strings.HasPrefix(strings.ToLower(key), "x-magpie-") {
			request.Header.Set(key, value)
		}
	}
	response, err := mobileProviderClient.Do(request)
	if err != nil {
		return nil, err
	}
	return response, nil
}

func mobileProviderFetchRequest(ctx context.Context, target string, request mobileFetchInput) (map[string]any, error) {
	method := request.Method
	if method == "" {
		method = http.MethodGet
	}
	parsed, err := url.ParseRequestURI(target)
	if err != nil || parsed.Host == "" || parsed.Scheme != "http" && parsed.Scheme != "https" || parsed.User != nil {
		return nil, errors.New("iOS bundled fetch URL is invalid")
	}
	requestContext := netproxy.With(ctx, request.Proxy)
	req, err := http.NewRequestWithContext(requestContext, method, parsed.String(), strings.NewReader(request.Body))
	if err != nil {
		return nil, err
	}
	for key, value := range request.Headers {
		req.Header.Set(key, value)
	}
	response, err := mobileProviderClient.Do(req)
	if err != nil {
		return map[string]any{"error": err.Error()}, nil
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, mobileProviderPackageLimit+1))
	if err != nil {
		return map[string]any{"error": err.Error()}, nil
	}
	if len(body) > mobileProviderPackageLimit {
		return map[string]any{"error": "iOS bundled fetch response exceeds 30 MiB"}, nil
	}
	headers := map[string]string{}
	for key := range response.Header {
		headers[key] = response.Header.Get(key)
	}
	return map[string]any{"status": response.StatusCode, "headers": headers, "body": string(body)}, nil
}
