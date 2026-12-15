package plugin

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"math/big"
	"net/http"
	"net/url"
	"testing"
	"time"
)

func TestMobileProviderOAuthLoopbackAndRSA(t *testing.T) {
	source := `import http from "node:http"; import crypto from "node:crypto"; export default async function Plugin() { return { auth: { provider: "fixture", methods: [{ type: "oauth", label: "Fixture", authorize: async () => { const keys = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 }); const publicKey = keys.publicKey.export({ type: "pkcs1", format: "der" }).toString("base64url"); let complete; const back = new Promise(resolve => complete = resolve); const server = http.createServer((req, res) => { const query = new URL(req.url, "http://127.0.0.1").searchParams; if (!req.headers.host) { complete(""); res.statusCode = 500; res.end(); return } complete(query.get("token")); res.statusCode = 302; res.setHeader("Location", "https://example.test"); res.end() }); await new Promise((resolve, reject) => { server.once("error", reject); server.listen(0, "127.0.0.1", resolve) }); return { url: "http://127.0.0.1:" + server.address().port + "/callback?pub=" + publicKey, method: "auto", async callback() { const token = await back; const access = crypto.privateDecrypt({ key: keys.privateKey, padding: crypto.constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha256" }, Buffer.from(token, "base64url")).toString("utf8"); return { type: "success", access, refresh: "fixture-refresh", accountId: "fixture-account" } } } } } ] }, provider: { id: "fixture", name: "Fixture", models: {} } } }`
	root := mobileProviderFixture(t, source)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	entry, err := AddExact(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = Remove(context.Background(), entry.Spec) }()
	var authorization Authorization
	if err := Call(ctx, "authorize", map[string]any{"provider": "fixture", "method": 0, "account": "new"}, &authorization); err != nil {
		t.Fatal(err)
	}
	callbackURL, err := url.Parse(authorization.URL)
	if err != nil {
		t.Fatal(err)
	}
	publicDER, err := base64.RawURLEncoding.DecodeString(callbackURL.Query().Get("pub"))
	if err != nil {
		t.Fatal(err)
	}
	publicKey, err := x509.ParsePKCS1PublicKey(publicDER)
	if err != nil {
		t.Fatal(err)
	}
	ciphertext, err := rsa.EncryptOAEP(sha256.New(), rand.Reader, publicKey, []byte("fixture-access"), nil)
	if err != nil {
		t.Fatal(err)
	}
	query := callbackURL.Query()
	query.Set("token", base64.RawURLEncoding.EncodeToString(ciphertext))
	callbackURL.RawQuery = query.Encode()
	callbackDone := make(chan error, 1)
	go func() {
		var result map[string]any
		callErr := Call(ctx, "callback", map[string]any{"session": authorization.Session}, &result)
		if callErr == nil && result["ok"] != true {
			callErr = errMobile
		}
		callbackDone <- callErr
	}()
	callbackClient := &http.Client{Transport: &http.Transport{Proxy: nil}, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }, Timeout: 5 * time.Second}
	response, err := callbackClient.Get(callbackURL.String())
	if err != nil {
		t.Fatal(err)
	}
	_, _ = io.Copy(io.Discard, response.Body)
	_ = response.Body.Close()
	if response.StatusCode != http.StatusFound || response.Header.Get("Location") != "https://example.test" {
		t.Errorf("callback status = %d, expected 302 with fixture location", response.StatusCode)
	}
	select {
	case err := <-callbackDone:
		if err != nil {
			t.Fatal(err)
		}
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	found := false
	for _, auth := range Auths("fixture") {
		if auth["access"] == "fixture-access" && auth["refresh"] == "fixture-refresh" {
			found = true
		}
	}
	if !found {
		t.Fatal("OAuth credentials were not saved")
	}
}

func TestMobileProviderRSARawPaddingRoundTrip(t *testing.T) {
	generated, err := mobileRSAGenerate(2048)
	if err != nil {
		t.Fatal(err)
	}
	var pair struct {
		ID     string `json:"id"`
		Public string `json:"public"`
	}
	if err := json.Unmarshal([]byte(generated), &pair); err != nil {
		t.Fatal(err)
	}
	defer mobileRSAForget(pair.ID)
	publicDER, err := hex.DecodeString(pair.Public)
	if err != nil {
		t.Fatal(err)
	}
	publicKey, err := x509.ParsePKCS1PublicKey(publicDER)
	if err != nil {
		t.Fatal(err)
	}
	message := []byte{0, 2, 1, 2, 3, 0, 'o', 'k'}
	encoded := new(big.Int).Exp(new(big.Int).SetBytes(message), big.NewInt(int64(publicKey.E)), publicKey.N).FillBytes(make([]byte, publicKey.Size()))
	decoded, err := mobileRSADecrypt(pair.ID, "none", "", encoded)
	if err != nil {
		t.Fatal(err)
	}
	if len(decoded) != publicKey.Size() || !bytes.HasSuffix(decoded, []byte("ok")) {
		t.Fatal("raw RSA output did not preserve its padded bytes")
	}
}
