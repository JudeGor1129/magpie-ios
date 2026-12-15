package gateway

import (
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
)

func iosHoldGatewayRequest(t *testing.T, s *Server) func() {
	t.Helper()
	var entered chan struct{} = make(chan struct{})
	var release chan struct{} = make(chan struct{})
	var finished chan struct{} = make(chan struct{})
	var handler http.Handler = s.counted(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-release
	}))
	go func() {
		defer close(finished)
		handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodPost, "/v1/responses", nil))
	}()
	<-entered
	var finish func() = sync.OnceFunc(func() {
		close(release)
		<-finished
	})
	t.Cleanup(finish)
	return finish
}

func TestIOSGatewayBatchSnapshot(t *testing.T) {
	var s Server
	t.Cleanup(s.idle.stop)
	var batch IOSGatewayBatch
	defer batch.End()
	var current func() *Server = func() *Server { return &s }
	if batch.Begin(current) != 0 || batch.Pending(current) != 0 {
		t.Fatal("empty gateway started a batch")
	}
	var first func() = iosHoldGatewayRequest(t, &s)
	var second func() = iosHoldGatewayRequest(t, &s)
	if batch.Begin(current) != 2 || batch.Pending(current) != 2 {
		t.Fatal("missing original requests")
	}
	var later func() = iosHoldGatewayRequest(t, &s)
	if s.IOSGatewayPending() != 3 || batch.Pending(current) != 2 {
		t.Fatal("new request grew the batch")
	}
	second()
	if s.IOSGatewayPending() != 2 || batch.Pending(current) != 1 {
		t.Fatal("new request replaced a completed request")
	}
	first()
	if batch.Pending(current) != 0 || batch.Pending(current) != 0 || s.IOSGatewayPending() != 1 {
		t.Fatal("batch did not stay complete")
	}
	if batch.Begin(current) != 1 {
		t.Fatal("fresh snapshot missed the remaining request")
	}
	batch.End()
	batch.End()
	if batch.Pending(current) != 0 || s.IOSGatewayPending() != 1 {
		t.Fatal("ending tracking affected the live request")
	}
	later()
	if s.IOSGatewayPending() != 0 {
		t.Fatal("completed request still counted")
	}
}

func TestIOSGatewayBatchTracksRequestsStartedAfterBegin(t *testing.T) {
	var s Server
	t.Cleanup(s.idle.stop)
	var current func() *Server = func() *Server { return &s }
	defer IOSGatewayEndBatch()
	var first func() = iosHoldGatewayRequest(t, &s)
	if IOSGatewayBeginBatch(current) != 1 {
		t.Fatal("missing initial request")
	}
	var second func() = iosHoldGatewayRequest(t, &s)
	if IOSGatewayBatchPending(current) != 2 {
		t.Fatal("request started after continuation was not tracked")
	}
	first()
	if IOSGatewayBatchPending(current) != 1 {
		t.Fatal("completed request remained in the continuation batch")
	}
	second()
	if IOSGatewayBatchPending(current) != 0 {
		t.Fatal("completed continuation batch remained active")
	}
}

func TestIOSGatewayBatchLifecycle(t *testing.T) {
	var a, b Server
	t.Cleanup(a.idle.stop)
	t.Cleanup(b.idle.stop)
	var batch IOSGatewayBatch
	defer batch.End()
	var s *Server
	var current func() *Server = func() *Server { return s }
	if s.IOSGatewayPending() != 0 || batch.Begin(current) != 0 {
		t.Fatal("nil gateway reported requests")
	}
	iosHoldGatewayRequest(t, &a)
	iosHoldGatewayRequest(t, &b)
	s = &a
	if batch.Begin(current) != 1 {
		t.Fatal("missing first gateway request")
	}
	s = &b
	if batch.Pending(current) != 0 {
		t.Fatal("matched a reused ID on another gateway")
	}
	s = &a
	if batch.Pending(current) != 0 || batch.Begin(current) != 1 {
		t.Fatal("stale batch revived or new batch missing")
	}
	s = nil
	if batch.Pending(current) != 0 {
		t.Fatal("missing gateway retained the batch")
	}
	s = &b
	if batch.Begin(current) != 1 {
		t.Fatal("missing replacement gateway request")
	}
	b.endStreams()
	if batch.Pending(current) != 0 || batch.Begin(current) != 0 {
		t.Fatal("stopped gateway retained requests in the batch")
	}
}

func TestIOSGatewayRequestEvents(t *testing.T) {
	var s Server
	t.Cleanup(s.idle.stop)
	previous := IOSWorkChanged
	defer func() { IOSWorkChanged = previous }()
	var events []int
	IOSWorkChanged = func() { events = append(events, s.IOSGatewayPending()) }
	defer IOSGatewayEndBatch()
	first := iosHoldGatewayRequest(t, &s)
	second := iosHoldGatewayRequest(t, &s)
	if len(events) != 0 {
		t.Fatalf("unsolicited gateway events: %v", events)
	}
	if IOSGatewayBeginBatch(func() *Server { return &s }) != 2 {
		t.Fatal("expected a manual batch")
	}
	var other Server
	t.Cleanup(other.idle.stop)
	iosHoldGatewayRequest(t, &other)()
	if len(events) != 0 {
		t.Fatalf("notified for a different gateway: %v", events)
	}
	first()
	second()
	IOSGatewayEndBatch()
	iosHoldGatewayRequest(t, &s)()
	plain := s.counted(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	plain.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, "/health", nil))
	if len(events) != 2 || events[0] != 1 || events[1] != 0 {
		t.Fatalf("gateway events = %v", events)
	}
}

func TestIOSGatewayIdleWithoutBackgroundCallbacks(t *testing.T) {
	var s Server
	t.Cleanup(s.idle.stop)
	previous := IOSWorkChanged
	defer func() { IOSWorkChanged = previous }()
	calls := 0
	IOSWorkChanged = func() { calls++ }
	current := func() *Server { return &s }
	if IOSGatewayBeginBatch(current) != 0 {
		t.Fatal("empty batch was accepted")
	}
	for i := 0; i < 25; i++ {
		iosHoldGatewayRequest(t, &s)()
	}
	if calls != 0 || s.IOSGatewayPending() != 0 {
		t.Fatalf("idle callbacks: %d pending: %d", calls, s.IOSGatewayPending())
	}
	done := iosHoldGatewayRequest(t, &s)
	if IOSGatewayBeginBatch(current) != 1 {
		t.Fatal("manual batch did not begin")
	}
	IOSGatewayEndBatch()
	done()
	if calls != 0 {
		t.Fatalf("callbacks after cancellation: %d", calls)
	}
}
