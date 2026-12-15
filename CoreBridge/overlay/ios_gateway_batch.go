package gateway

import (
	"sync"
	"sync/atomic"
)

var IOSWorkChanged = func() {}

func iosBatchWorkChanged(s *Server) {
	if iosGatewayBatch.observed.Load() == s {
		IOSWorkChanged()
	}
}

func (s *Server) IOSGatewayPending() int {
	if s == nil {
		return 0
	}
	return int(s.inFlight.Load())
}

type IOSGatewayBatch struct {
	observed   atomic.Pointer[Server]
	mu         sync.Mutex
	ending     <-chan struct{}
	done       chan struct{}
	ids        []int64
	continuous bool
}

func (b *IOSGatewayBatch) clearLocked() {
	b.observed.Store(nil)
	if b.done != nil {
		close(b.done)
	}
	b.done = nil
	b.ending = nil
	b.ids = nil
}

func (b *IOSGatewayBatch) watch(ending <-chan struct{}, done <-chan struct{}) {
	select {
	case <-done:
	case <-ending:
		b.mu.Lock()
		if b.done == done {
			b.clearLocked()
		}
		b.mu.Unlock()
	}
}

func (b *IOSGatewayBatch) Begin(current func() *Server) int {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.clearLocked()
	var s *Server = current()
	if s == nil {
		return 0
	}
	var ending <-chan struct{} = s.streamsEnding()
	s.active.mu.Lock()
	var ids []int64 = make([]int64, 0, len(s.active.m))
	var id int64
	for id = range s.active.m {
		ids = append(ids, id)
	}
	s.active.mu.Unlock()
	if len(ids) == 0 || current() != s {
		return 0
	}
	select {
	case <-ending:
		return 0
	default:
	}
	b.ids = ids
	b.ending = ending
	b.done = make(chan struct{})
	b.observed.Store(s)
	go b.watch(ending, b.done)
	return len(ids)
}

func (b *IOSGatewayBatch) Pending(current func() *Server) int {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.done == nil {
		return 0
	}
	var s *Server = current()
	if s == nil || s.streamsEnding() != b.ending {
		b.clearLocked()
		return 0
	}
	if b.continuous {
		pending := s.IOSGatewayPending()
		select {
		case <-b.ending:
			pending = 0
		default:
		}
		if pending == 0 || current() != s {
			b.clearLocked()
			return 0
		}
		return pending
	}
	s.active.mu.Lock()
	var remaining []int64 = b.ids[:0]
	var id int64
	for _, id = range b.ids {
		if s.active.m[id] != nil {
			remaining = append(remaining, id)
		}
	}
	s.active.mu.Unlock()
	b.ids = remaining
	if len(remaining) == 0 || current() != s {
		b.clearLocked()
		return 0
	}
	select {
	case <-b.ending:
		b.clearLocked()
		return 0
	default:
		return len(remaining)
	}
}

var iosGatewayBatch = IOSGatewayBatch{continuous: true}

func IOSGatewayBeginBatch(current func() *Server) int {
	return iosGatewayBatch.Begin(current)
}

func IOSGatewayBatchPending(current func() *Server) int {
	return iosGatewayBatch.Pending(current)
}

func IOSGatewayEndBatch() {
	iosGatewayBatch.End()
}

func (b *IOSGatewayBatch) End() {
	b.mu.Lock()
	b.clearLocked()
	b.mu.Unlock()
}
