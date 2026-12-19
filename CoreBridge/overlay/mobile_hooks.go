package plugin

import (
	"bytes"
	"context"
	"encoding/json"
	"reflect"
	"sync"
	"time"
)

type mobileObserver struct {
	vm      *mobileVM
	timeout time.Duration
}

type GatewayRun struct {
	Body      json.RawMessage
	Quiet     bool
	mu        sync.Mutex
	observers []mobileObserver
	budget    time.Duration
}

var mobileStats = struct {
	sync.Mutex
	bySpec map[string]GatewayState
}{bySpec: make(map[string]GatewayState)}

func GatewayStates(ctx context.Context) map[string]GatewayState {
	catalog, _ := IOSActiveCatalog()
	mobileStats.Lock()
	defer mobileStats.Unlock()
	out := make(map[string]GatewayState)
	for _, e := range catalog.Entries {
		if item, ok := mobileStats.bySpec[e.Spec]; ok {
			out[e.Spec] = item
		}
	}
	return out
}

func mobileResult(spec string, started time.Time, code string, n uint64) {
	mobileStats.Lock()
	defer mobileStats.Unlock()
	stats := mobileStats.bySpec[spec]
	stats.Calls++
	stats.AvgMillis += (float64(time.Since(started))/float64(time.Millisecond) - stats.AvgMillis) / float64(stats.Calls)
	stats.LastOutcome, stats.LastBytes = code, 0
	switch code {
	case "ready":
		stats.LastBytes = n
	case "invalid", "unavailable", "unauthorized", "error", "timeout":
		stats.Failures++
	}
	mobileStats.bySpec[spec] = stats
}

func validMobileRewrite(original, modified []byte) bool {
	parse := func(b []byte) map[string]any {
		var obj map[string]any
		decoder := json.NewDecoder(bytes.NewReader(b))
		decoder.UseNumber()
		if decoder.Decode(&obj) != nil {
			return nil
		}
		return obj
	}
	a, b := parse(original), parse(modified)
	if a == nil || b == nil {
		return false
	}
	same := func(a, b map[string]any, keys ...string) bool {
		for _, key := range keys {
			v, ok := a[key]
			w, has := b[key]
			if ok != has || !reflect.DeepEqual(v, w) {
				return false
			}
		}
		return true
	}
	ac, _ := a["config"].(map[string]any)
	bc, _ := b["config"].(map[string]any)
	return same(a, b, "model", "stream", "tools", "tool_choice", "functions", "function_call", "toolConfig") && same(ac, bc, "tools", "toolConfig")
}

func GatewayBegin(ctx context.Context, body []byte, info GatewayContext) *GatewayRun {
	if ctx.Err() != nil || !HasGateway() || !json.Valid(body) {
		return nil
	}
	budget := gatewayLook().budget
	ctx, cancel := context.WithTimeout(ctx, budget)
	defer cancel()
	run := &GatewayRun{Body: body, Quiet: true, budget: budget}
	catalog, _ := IOSActiveCatalog()
	for _, e := range catalog.Entries {
		if ctx.Err() != nil {
			break
		}
		root := catalog.Resolve(e.Spec)
		if root == "" {
			continue
		}
		file := mobileHookEntry(root)
		if file == "" {
			continue
		}
		run.apply(ctx, e, &info, file)
	}
	return run
}

func (r *GatewayRun) apply(parent context.Context, e Entry, info *GatewayContext, file string) {
	ctx, cancel := context.WithTimeout(parent, gatewayTimeout(e.Options))
	defer cancel()
	start := time.Now()
	vm, err := mobileOpen(ctx, file)
	var result struct {
		Body                   json.RawMessage
		Skip, Changed, Observe bool
	}
	if err == nil {
		if e.Options == nil {
			e.Options = map[string]any{}
		}
		err = vm.call(ctx, "onRequest", mobilePayload{Options: e.Options, Info: info, Body: r.Body}, &result)
	}
	switch {
	case ctx.Err() != nil:
		mobileResult(e.Spec, start, "timeout", 0)
	case err != nil:
		mobileResult(e.Spec, start, "error", 0)
	case result.Skip:
		return
	case result.Changed && !validMobileRewrite(r.Body, result.Body):
		mobileResult(e.Spec, start, "invalid", 0)
	default:
		if result.Changed {
			r.Body = result.Body
			if vm.outcome == "skipped" {
				vm.outcome = "ready"
			}
		}
		if result.Observe {
			r.observers = append(r.observers, mobileObserver{vm: vm, timeout: gatewayTimeout(e.Options)})
			r.Quiet = false
		}
		mobileResult(e.Spec, start, vm.outcome, vm.count)
	}
}

func (r *GatewayRun) Finish(ctx context.Context, reply json.RawMessage, success bool, request ...json.RawMessage) {
	if r == nil {
		return
	}
	r.mu.Lock()
	list := r.observers
	budget := r.budget
	r.observers = nil
	r.mu.Unlock()
	if len(list) == 0 {
		return
	}
	var sent json.RawMessage
	if len(request) > 0 && json.Valid(request[0]) {
		sent = bytes.Clone(request[0])
	}
	if !json.Valid(reply) {
		reply, success = nil, false
	}
	input := map[string]any{"reply": json.RawMessage(bytes.Clone(reply)), "success": success, "request": sent}
	go func() {
		total, stop := context.WithTimeout(context.WithoutCancel(ctx), budget)
		defer stop()
		for _, observer := range list {
			if total.Err() != nil {
				break
			}
			deadline, cancel := context.WithTimeout(total, observer.timeout)
			started := time.Now()
			err := observer.vm.call(deadline, "onResponse", input, nil)
			timedOut := deadline.Err() != nil || total.Err() != nil
			cancel()
			if err != nil {
				outcome := "error"
				if timedOut {
					outcome = "timeout"
				}
				mobileResult(observer.vm.file, started, outcome, 0)
			} else {
				mobileResult(observer.vm.file, started, "ready", 0)
			}
		}
	}()
}

func (r *GatewayRun) Close() {
	if r == nil {
		return
	}
	r.mu.Lock()
	r.observers = nil
	r.mu.Unlock()
}

func GatewaySignIn(ctx context.Context, ev SignInEvent) {
	if !HasGateway() {
		return
	}
	go func() {
		total, stop := context.WithTimeout(context.WithoutCancel(ctx), gatewayWait())
		defer stop()
		catalog, _ := IOSActiveCatalog()
		for _, e := range catalog.Entries {
			root := catalog.Resolve(e.Spec)
			if root == "" {
				continue
			}
			file := mobileHookEntry(root)
			if file == "" {
				continue
			}
			deadline, cancel := context.WithTimeout(total, gatewayTimeout(e.Options))
			if vm, err := mobileOpen(deadline, file); err == nil {
				if e.Options == nil {
					e.Options = map[string]any{}
				}
				_ = vm.call(deadline, "onSignIn", mobilePayload{Options: e.Options, Event: &ev}, nil)
			}
			cancel()
		}
	}()
}
