package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
)

const body = `{"length":32,"pretrigger":13,"divider":1,"channel_mask":4294967295,"trigger_mask":8,"trigger_value":8}`

func TestWorkbenchAssets(t *testing.T) {
	const host = "192.168.1.95:8091"
	backend, _ := parseBackend("fifo")
	h := (&counterHTTP{host: host, client: netip.MustParseAddr("192.168.1.21"), backend: backend}).handler()
	for _, tc := range []struct{ path, mime, body string }{
		{"/", "text/html", `id="session-open"`},
		{"/app.mjs", "text/javascript", "paintScope"},
		{"/analysis.mjs", "text/javascript", "decodeI2C"},
		{"/scope.mjs", "text/javascript", "paintOverview"},
		{"/waveform.mjs", "text/javascript", "export function vcd"},
		{"/styles.css", "text/css", ".measurements-grid"},
	} {
		r := httptest.NewRequest(http.MethodGet, "http://"+host+tc.path, nil)
		r.RemoteAddr = "192.168.1.21:4545"
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != tc.mime+"; charset=utf-8" ||
			!strings.Contains(w.Body.String(), tc.body) || w.Header().Get("Content-Security-Policy") == "" {
			t.Errorf("serving workbench asset %s: %d, headers %v", tc.path, w.Code, w.Header())
		}
	}
}

func TestCaptureAPI(t *testing.T) {
	backend, _ := parseBackend("fifo")
	calls := 0
	fault := error(nil)
	h := (&counterHTTP{host: "192.168.1.95:8091", client: netip.MustParseAddr("192.168.1.21"), backend: backend,
		acquire: func(c captureConfig) (frame, error) {
			calls++
			if fault != nil {
				return frame{}, fault
			}
			return frame{Source: backend.source, PeriodNS: 40, TriggerIndex: c.Pretrigger, Config: c, Words: make([]uint32, c.Length)}, nil
		}}).handler()
	req := func(method, path, host, origin, remote, mime, data string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "http://"+host+path, strings.NewReader(data))
		r.RemoteAddr = remote + ":4545"
		if origin != "" {
			r.Header.Set("Origin", origin)
		}
		r.Header.Set("Content-Type", mime)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	const remote, host, origin, mime = "192.168.1.21", "192.168.1.95:8091", "http://192.168.1.95:8091", "application/json"
	post := func(data string) *httptest.ResponseRecorder {
		return req("POST", "/api/capture", host, origin, remote, mime, data)
	}
	for _, tc := range []struct {
		host, origin, remote, mime string
		status                     int
	}{
		{"example.com", origin, remote, mime, 403}, {host, "https://example.com", remote, mime, 403},
		{host, "", remote, mime, 403}, {host, origin, "192.168.1.32", mime, 403}, {host, origin, remote, "text/plain", 415},
	} {
		if w := req("POST", "/api/capture", tc.host, tc.origin, tc.remote, tc.mime, body); w.Code != tc.status {
			t.Fatalf("guard: %d %s", w.Code, w.Body)
		}
	}
	for _, data := range []string{`{}`, `[]`, body + "{}", strings.Replace(body, `"length":32`, `"length":32,"length":32`, 1),
		strings.Replace(body, `"trigger_mask":8`, `"trigger_mask":null`, 1), strings.Replace(body, `"length":32`, `"length":9999`, 1),
		strings.Replace(body, `"trigger_mask":8`, `"trigger_mask":9`, 1), strings.Replace(body, `"channel_mask":4294967295`, `"channel_mask":1`, 1),
		strings.Replace(body, `"trigger_value":8`, `"trigger_value":9`, 1), strings.Replace(body, `"trigger_mask":8`, `"TRIGGER_MASK":8`, 1),
	} {
		if w := post(data); w.Code != 400 {
			t.Fatalf("invalid request %s: %d %s", data, w.Code, w.Body)
		}
	}
	if w := post(body + strings.Repeat(" ", 4096)); w.Code != 413 {
		t.Fatalf("body limit: %d", w.Code)
	}
	if calls != 0 {
		t.Fatalf("invalid requests reached the device: %d", calls)
	}
	if w := req("GET", "/api/info", host, "", remote, "", ""); w.Code != 200 || !strings.Contains(w.Body.String(), `"source":"fpga-counter"`) {
		t.Fatalf("info: %d %s", w.Code, w.Body)
	}
	w := post(body)
	var f frame
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &f) != nil || f.Source != backend.source || f.TriggerIndex != 13 || f.PeriodNS != 40 || len(f.Words) != 32 {
		t.Fatalf("capture: %d %s", w.Code, w.Body)
	}
	for _, tc := range []struct {
		err  error
		code int
	}{{syscall.EBUSY, 409}, {syscall.ETIMEDOUT, 504}, {errors.New("bad frame"), 503}} {
		fault = fmt.Errorf("device: %w", tc.err)
		if w := post(body); w.Code != tc.code || strings.Contains(w.Body.String(), `"words"`) {
			t.Fatalf("failure: %d %s", w.Code, w.Body)
		}
	}
}

func TestReachableCounterTriggers(t *testing.T) {
	for _, tc := range []struct {
		divider, mask uint32
		ok            bool
	}{
		{65535, 0, true}, {0, 1 << 25, true}, {0, 1 << 26, false}, {0, 1 << 31, false},
		{1, 1, false}, {1, 2, true}, {7, 4, false}, {7, 8, true}, {65535, 1 << 31, false},
		{65535, 1 << 16, true}, {65535, 1 << 25, false},
	} {
		c := captureConfig{Length: 1024, Pretrigger: 1023, Divider: tc.divider, ChannelMask: ^uint32(0), TriggerMask: tc.mask}
		if got := validateConfig(c) == nil; got != tc.ok {
			t.Errorf("divider %d mask %#x: got %v", tc.divider, tc.mask, got)
		}
	}
}

func TestDeviceFrame(t *testing.T) {
	backend, _ := parseBackend("fifo")
	c := captureConfig{Length: 3, Pretrigger: 1, ChannelMask: ^uint32(0)}
	p := devicePacket{request: configRequest(c), clockHz: clockHz, triggerIndex: 1, count: 3}
	copy(p.samples[:], []uint32{0xfffffffe, 0xffffffff, 0})
	if f, err := verifiedFrame(backend, c, &p); err != nil || len(f.Words) != 3 || f.Words[2] != 0 {
		t.Fatalf("valid counter wrapping: %v %v", f, err)
	}
	for _, bad := range []func(*devicePacket){func(p *devicePacket) { p.clockHz++ }, func(p *devicePacket) { p.count++ }, func(p *devicePacket) { p.reserved++ },
		func(p *devicePacket) { p.triggerIndex++ }, func(p *devicePacket) { p.request.ABI++ }, func(p *devicePacket) { p.samples[3]++ }, func(p *devicePacket) { p.samples[2]++ }} {
		q := p
		bad(&q)
		if _, err := verifiedFrame(backend, c, &q); err == nil {
			t.Errorf("bad device response accepted")
		}
	}
}

func TestNoConcurrentCapture(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	h := (&counterHTTP{host: "192.168.1.95:8091", client: netip.MustParseAddr("192.168.1.21"), acquire: func(c captureConfig) (frame, error) {
		if calls.Add(1) == 1 {
			close(started)
			<-release
		}
		return frame{}, nil
	}}).handler()
	post := func(w http.ResponseWriter) {
		r := httptest.NewRequest("POST", "http://192.168.1.95:8091/api/capture", strings.NewReader(body))
		r.RemoteAddr = "192.168.1.21:4141"
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Origin", "http://192.168.1.95:8091")
		h.ServeHTTP(w, r)
	}
	done := make(chan bool)
	go func() { post(httptest.NewRecorder()); done <- true }()
	<-started
	w := httptest.NewRecorder()
	post(w)
	close(release)
	<-done
	if w.Code != 409 || calls.Load() != 1 {
		t.Fatalf("concurrent capture: %d %s (%d device calls)", w.Code, w.Body, calls.Load())
	}
}

func TestDDRWebSource(t *testing.T) {
	const host = "192.168.1.95:8091"
	want := "fpga-counter-ddr"
	backend, err := parseBackend("ddr")
	if err != nil || backend.fdName != "capture-ddr" || backend.device != "/dev/s9-la-ddr" || backend.source != want {
		t.Fatalf("unexpected DDR backend: %+v %v", backend, err)
	}
	fifo, err := parseBackend("fifo")
	if err != nil || fifo.fdName != "capture" || fifo.device != "/dev/s9-la-counter" || fifo.source != "fpga-counter" {
		t.Fatalf("unexpected FIFO backend: %+v %v", fifo, err)
	}
	for _, invalid := range []string{"demo", "auto", ""} {
		if _, err := parseBackend(invalid); err == nil {
			t.Fatalf("accepted backend %q", invalid)
		}
	}
	mismatch := false
	h := (&counterHTTP{host: host, client: netip.MustParseAddr("192.168.1.21"), backend: backend,
		acquire: func(c captureConfig) (frame, error) {
			p := devicePacket{request: configRequest(c), clockHz: clockHz, triggerIndex: c.Pretrigger, count: c.Length}
			for i := uint32(0); i < c.Length; i++ {
				p.samples[i] = 14 + i*2
			}
			b := backend
			if mismatch {
				b = fifo
			}
			return verifiedFrame(b, c, &p)
		}}).handler()
	get := func(method, path, data string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "http://"+host+path, strings.NewReader(data))
		r.RemoteAddr = "192.168.1.21:4545"
		if method == "POST" {
			r.Header.Set("Origin", "http://"+host)
			r.Header.Set("Content-Type", "application/json")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	if w := get("GET", "/api/info", ""); w.Code != 200 || !strings.Contains(w.Body.String(), `"source":"`+want+`"`) {
		t.Fatalf("DDR info: %d %s", w.Code, w.Body)
	}
	if w := get("POST", "/api/capture", body); w.Code != 200 || !strings.Contains(w.Body.String(), `"source":"`+want+`"`) {
		t.Fatalf("DDR capture: %d %s", w.Code, w.Body)
	}
	mismatch = true
	if w := get("POST", "/api/capture", body); w.Code != 503 || strings.Contains(w.Body.String(), `"words"`) {
		t.Fatalf("unexpected fallback: %d %s", w.Code, w.Body)
	}
}

func TestCaptureFDMatchesProtectedNode(t *testing.T) {
	node := syscall.Stat_t{Mode: syscall.S_IFCHR | 0600, Dev: 2, Ino: 411, Rdev: 1039}
	if !matchesCaptureDevice(node, node) {
		t.Fatal("rejected protected device")
	}
	for _, bad := range []func(*syscall.Stat_t){
		func(s *syscall.Stat_t) { s.Ino++ }, func(s *syscall.Stat_t) { s.Rdev++ },
		func(s *syscall.Stat_t) { s.Dev++ }, func(s *syscall.Stat_t) { s.Uid++ },
		func(s *syscall.Stat_t) { s.Gid++ }, func(s *syscall.Stat_t) { s.Mode |= 0044 },
		func(s *syscall.Stat_t) { s.Mode = syscall.S_IFREG | 0600 },
	} {
		modified := node
		bad(&modified)
		if matchesCaptureDevice(node, modified) {
			t.Errorf("accepted incorrect device: %+v", modified)
		}
	}
}

func TestExternalCaptureAPI(t *testing.T) {
	b, err := parseBackend("external")
	if err != nil || b.device != "/dev/s9-la-external" || b.fdName != "capture-external" || b.source != "fpga-external-ddr" {
		t.Fatalf("external backend: %+v %v", b, err)
	}
	const host = "192.168.1.95:8091"
	const externalBody = `{"length":3,"pretrigger":1,"divider":0,"channel_mask":4294967295,"trigger_mask":2147483648,"trigger_value":2147483648}`
	var fault error
	calls := 0
	h := (&counterHTTP{host: host, client: netip.MustParseAddr("192.168.1.21"), backend: b, acquire: func(c captureConfig) (frame, error) {
		calls++
		if fault != nil {
			return frame{}, fault
		}
		p := devicePacket{request: configRequest(c), clockHz: 50_000_000, triggerIndex: 1, count: 3,
			samples: [maxSamples]uint32{0, 0x80000000, 0x80000000}}
		return verifiedFrame(b, c, &p)
	}}).handler()
	send := func(method, path, data string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "http://"+host+path, strings.NewReader(data))
		r.RemoteAddr = "192.168.1.21:4141"
		r.Header.Set("Origin", "http://"+host)
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	w := send("GET", "/api/info", "")
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"timing":"nominal"`) ||
		!strings.Contains(w.Body.String(), `"sample_periods_ns":[5,10,20]`) || strings.Contains(w.Body.String(), `"clock_period_ns"`) {
		t.Fatalf("external info: %d %s", w.Code, w.Body)
	}
	for _, invalid := range []string{strings.Replace(externalBody, `"divider":0`, `"divider":1`, 1),
		strings.Replace(externalBody, `"channel_mask":4294967295`, `"channel_mask":1`, 1)} {
		if w := send("POST", "/api/capture", invalid); w.Code != 400 || calls != 0 {
			t.Fatalf("invalid external request reached hardware: %d %s (%d calls)", w.Code, w.Body, calls)
		}
	}
	fault = syscall.ETIMEDOUT
	if w := send("POST", "/api/capture", externalBody); w.Code != 504 || !strings.Contains(w.Body.String(), "cancelled") {
		t.Fatalf("recoverable timeout: %d %s", w.Code, w.Body)
	}
	fault = nil
	w = send("POST", "/api/capture", externalBody)
	var f frame
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &f) != nil || f.Source != b.source ||
		f.PeriodNS != 20 || len(f.Words) != 3 || f.Words[1] != 0x80000000 || calls != 2 {
		t.Fatalf("external capture: %d %s", w.Code, w.Body)
	}
	fault = syscall.EIO
	if w := send("POST", "/api/capture", externalBody); w.Code != 503 || !strings.Contains(w.Body.String(), "operator recovery required") || strings.Contains(w.Body.String(), `"words"`) {
		t.Fatalf("sticky hardware fault: %d %s", w.Code, w.Body)
	}
}

func TestExternalFrameProfiles(t *testing.T) {
	b, err := parseBackend("external")
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ mask, hz, period uint32 }{
		{0x80000000, 200_000_000, 5}, {0x8000007f, 200_000_000, 5},
		{0x800000ff, 100_000_000, 10}, {0x80007fff, 100_000_000, 10},
		{0x8000ffff, 50_000_000, 20}, {0xffffffff, 50_000_000, 20},
	} {
		c := captureConfig{Length: 3, Pretrigger: 1, ChannelMask: tc.mask, TriggerMask: 0x80000000, TriggerValue: 0x80000000}
		p := devicePacket{request: configRequest(c), clockHz: tc.hz, triggerIndex: 1, count: 3,
			samples: [maxSamples]uint32{0, tc.mask, tc.mask}}
		f, err := verifiedFrame(b, c, &p)
		if err != nil || f.PeriodNS != tc.period || f.Words[2] != tc.mask {
			t.Fatalf("mask %#x: %v %v", tc.mask, f, err)
		}
		for _, corrupt := range []func(*devicePacket){
			func(q *devicePacket) { q.clockHz /= 2 }, func(q *devicePacket) { q.request.Divider++ },
			func(q *devicePacket) { q.count = maxSamples + 1 }, func(q *devicePacket) { q.triggerIndex = maxSamples },
			func(q *devicePacket) { q.reserved = 1 }, func(q *devicePacket) { q.samples[1] = 0 },
			func(q *devicePacket) { q.samples[3] = tc.mask },
		} {
			q := p
			corrupt(&q)
			if _, err := verifiedFrame(b, c, &q); err == nil {
				t.Fatalf("corrupt %#x frame was accepted", tc.mask)
			}
		}
		if tc.mask != ^uint32(0) {
			p.samples[0] = ^tc.mask
			if _, err := verifiedFrame(b, c, &p); err == nil {
				t.Fatalf("disabled lanes were accepted for mask %#x", tc.mask)
			}
		}
	}
}
