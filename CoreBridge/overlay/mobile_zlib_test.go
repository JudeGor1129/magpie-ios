package plugin

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestMobileZlibFormats(t *testing.T) {
	for _, pair := range [][2]string{{"gzip", "gunzip"}, {"deflate", "inflate"}, {"deflateRaw", "inflateRaw"}, {"brotliCompress", "brotliDecompress"}} {
		for _, input := range []string{"", "00ff807fc3a9"} {
			compressed, err := mobileZlib(pair[0], input, "1", "128")
			if err != nil || compressed == "" {
				t.Fatalf("%s: %v", pair[0], err)
			}
			plain, err := mobileZlib(pair[1], compressed, "-1", "6")
			if err != nil || plain != input {
				t.Fatalf("%s: %q, %v", pair[1], plain, err)
			}
			if pair[0] == "gzip" || pair[0] == "deflate" {
				if got, err := mobileZlib("unzip", compressed, "-1", "6"); err != nil || got != input {
					t.Fatalf("unzip %s: %q, %v", pair[0], got, err)
				}
			}
		}
	}
}

func TestMobileZlibLimits(t *testing.T) {
	const hello = "1f8b0800000000000003cb48cdc9c9070086a6103605000000"
	if got, err := mobileZlib("gunzip", hello, "-1", "5"); err != nil || got != "68656c6c6f" {
		t.Fatalf("gzip fixture: %q, %v", got, err)
	}
	for _, tc := range [][3]string{{"gunzip", hello + hello, "9"}, {"gzip", "", "1"}, {"inflate", strings.Repeat("00", mobileZlibLimit+1), "1"}} {
		if got, err := mobileZlib(tc[0], tc[1], "-1", tc[2]); got != "" || !errors.Is(err, errMobileZlibLimit) {
			t.Fatalf("%s limit: %d bytes, %v", tc[0], len(got)/2, err)
		}
	}
	for _, tc := range [][2]string{{"gunzip", hello[:len(hello)-2]}, {"gzip", "xx"}, {"inflate", hello}, {"invalid", ""}} {
		if got, err := mobileZlib(tc[0], tc[1], "-1", "100"); got != "" || err == nil {
			t.Fatalf("%s accepted invalid input", tc[0])
		}
	}
}

func TestMobileZlibRuntime(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	vm, err := mobileLoad(ctx, `module.exports.onRequest = async () => {
  const z = require('node:zlib')
  const input = new Uint8Array([5, 0, 255, 128, 7])
  const compressed = z.gzipSync(new DataView(input.buffer, 1, 3))
  const stream = z.createGunzip()
  stream.write(compressed.subarray(0, 3))
  stream.end(compressed.subarray(3))
  const chunks = []
  for await (const chunk of stream) chunks.push(chunk)
  const plain = await new Promise((resolve, reject) => {
    require('zlib').gunzip(compressed, (err, data) => err ? reject(err) : resolve(data))
  })
  const code = await new Promise(resolve => z.gunzip(compressed, {maxOutputLength:2}, err => resolve(err && err.code)))
  return Buffer.isBuffer(plain) && plain.toString('hex') === '00ff80' && Buffer.concat(chunks).equals(plain) && code === 'ERR_BUFFER_TOO_LARGE'
}`, "")
	if err != nil {
		t.Fatal(err)
	}
	var result struct{ Body bool }
	if err := vm.call(ctx, "onRequest", map[string]any{}, &result); err != nil || !result.Body {
		t.Fatalf("zlib bridge: %+v, %v", result, err)
	}
}
