package plugin

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"syscall"
	"testing"
	"testing/iotest"
	"time"
)

type iosDownloadTransport func(*http.Request) (*http.Response, error)

func (f iosDownloadTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

type iosDownloadBody struct {
	io.Reader
	closed bool
}

func (b *iosDownloadBody) Close() error {
	b.closed = true
	return nil
}

func TestIOSNPMDownloadInterrupted(t *testing.T) {
	for _, tc := range []struct {
		name     string
		status   int
		length   int64
		readErr  error
		attempts int
		want     string
	}{
		{"short body", 200, 6, nil, 2, "second"},
		{"interrupted stream", 200, -1, io.ErrUnexpectedEOF, 2, "second"},
		{"connection reset", 200, -1, syscall.ECONNRESET, 2, "second"},
		{"twice truncated", 200, 6, nil, 2, ""},
		{"over declared limit", 200, 7, nil, 1, ""},
		{"terminal read failure", 200, -1, errors.New("permanent"), 1, ""},
		{"not found", 404, 3, nil, 1, ""},
		{"over limit", 200, -1, nil, 1, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "https://fixture.invalid/archive", nil)
			if err != nil {
				t.Fatal(err)
			}
			var bodies []*iosDownloadBody
			client := &http.Client{Transport: iosDownloadTransport(func(r *http.Request) (*http.Response, error) {
				body := &iosDownloadBody{Reader: strings.NewReader("old")}
				if len(bodies) > 0 {
					if len(bodies) > 1 || !bodies[0].closed {
						t.Fatal("unbounded retry or previous response still open")
					}
					if tc.name != "twice truncated" {
						body.Reader = strings.NewReader("second")
					}
				} else if tc.readErr != nil {
					body.Reader = io.MultiReader(body.Reader, iotest.ErrReader(tc.readErr))
				} else if tc.name == "over limit" {
					body.Reader = strings.NewReader("oversize")
				}
				bodies = append(bodies, body)
				return &http.Response{StatusCode: tc.status, ContentLength: tc.length, Body: body}, nil
			})}
			data, err := iosGetPackage(client, req, 6, "tarball server returned", "too large")
			if len(bodies) != tc.attempts || (err == nil) != (tc.want != "") || string(data) != tc.want || err != nil && data != nil {
				t.Fatalf("attempts=%d data=%q err=%v", len(bodies), data, err)
			}
			if tc.status == 404 && !strings.HasPrefix(err.Error(), "tarball server returned 404") {
				t.Fatalf("lost dist fallback: %v", err)
			}
			for _, b := range bodies {
				if !b.closed {
					t.Fatal("response left open")
				}
			}
		})
	}
}

func TestIOSNPMDownloadCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	calls := 0
	data, err := iosRetryDownload(ctx, 0, func(context.Context) ([]byte, error) {
		calls++
		cancel()
		return []byte("partial"), io.ErrUnexpectedEOF
	})
	if !errors.Is(err, context.Canceled) || data != nil || calls != 1 {
		t.Fatalf("calls=%d data=%q err=%v", calls, data, err)
	}
}

type iosQueuedContext struct {
	context.Context
	waiting chan<- struct{}
}

func (ctx iosQueuedContext) Done() <-chan struct{} {
	select {
	case ctx.waiting <- struct{}{}:
	default:
	}
	return ctx.Context.Done()
}

func TestIOSNPMDownloadQueueCancellation(t *testing.T) {
	if err := iosAcquireInstall(t.Context()); err != nil {
		t.Fatal(err)
	}
	defer func() {
		select {
		case <-iosNPMInstallSlot:
		default:
			t.Error("canceled waiter released the active slot")
		}
	}()
	parent, cancel := context.WithCancel(t.Context())
	defer cancel()
	waiting := make(chan struct{}, 2)
	ctx := iosQueuedContext{Context: parent, waiting: waiting}
	results := make(chan error, 2)
	go func() {
		_, err := DownloadIOSPackage(ctx, "fixture")
		results <- err
	}()
	go func() {
		_, err := DownloadIOSGitPackage(ctx, "github:fixture/package#main")
		results <- err
	}()
	deadline := time.After(5 * time.Second)
	for range 2 {
		select {
		case <-waiting:
		case err := <-results:
			t.Fatalf("download did not queue: %v", err)
		case <-deadline:
			t.Fatal("download did not enter the queue")
		}
	}
	cancel()
	for range 2 {
		select {
		case err := <-results:
			if !errors.Is(err, context.Canceled) {
				t.Fatalf("queued download: %v", err)
			}
		case <-deadline:
			t.Fatal("canceled download waited for the active install")
		}
	}
}

func TestIOSNPMOptionalDependencyCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	state := &iosNPMResolveState{}
	manifest := iosNPMPackageVersion{OptionalDependencies: map[string]string{"fixture": "1.0.0"}}
	if err := state.installDependencies(ctx, manifest, "parent", ".", 0); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancellation treated as missing optional dependency: %v", err)
	}
}

func TestIOSNPMArchiveTrailer(t *testing.T) {
	archive := iosDiscoveryArchive(t, "package/package.json")
	corrupt := bytes.Clone(archive)
	corrupt[len(corrupt)-8] ^= 1
	for name, unpack := range map[string]func([]byte) (map[string][]byte, error){"npm": iosNPMTarballFiles, "git": iosGitTarballFiles} {
		files, err := unpack(archive)
		if err != nil || string(files["package.json"]) != "{}" {
			t.Fatalf("%s valid archive: %v", name, err)
		}
		for _, data := range [][]byte{archive[:len(archive)-1], corrupt} {
			if files, err := unpack(data); err == nil || files != nil {
				t.Fatalf("%s accepted damaged gzip trailer", name)
			}
		}
	}
}

func TestIOSNPMCachedDependencyLimits(t *testing.T) {
	const source = "node_modules/a"
	const target = "node_modules/b/node_modules/a"
	const key = "a@1.0.0"
	for _, tc := range []struct {
		name     string
		count    int
		size     int64
		conflict bool
		ok       bool
	}{
		{"exact fit", iosNPMFileLimit - 1, iosNPMExpandedLimit - 2, false, true},
		{"too many files", iosNPMFileLimit, 2, false, false},
		{"too many bytes", 1, iosNPMExpandedLimit - 1, false, false},
		{"conflicting file", 2, 5, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := &iosNPMResolveState{
				files:     map[string][]byte{source + "/package.json": []byte("{}")},
				installed: map[string]string{key: "1.0.0"},
				locations: map[string]string{key: source},
				count:     tc.count, bytes: tc.size,
			}
			if tc.conflict {
				s.files[target+"/package.json"] = []byte("old")
			}
			_, _, err := s.install(t.Context(), "a", "1.0.0", target, 2, false)
			if (err == nil) != tc.ok {
				t.Fatalf("cached dependency: %v", err)
			}
			if tc.ok && (s.count != iosNPMFileLimit || s.bytes != iosNPMExpandedLimit || string(s.files[target+"/package.json"]) != "{}") {
				t.Fatal("cached copy failed at the exact limit")
			}
			if !tc.ok && (s.count != tc.count || s.bytes != tc.size) {
				t.Fatal("failed copy consumed the remaining budget")
			}
		})
	}
}
