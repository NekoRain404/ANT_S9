// SPDX-License-Identifier: GPL-2.0-only
package main

import (
	"bytes"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math/bits"
	"mime"
	"net/http"
	"net/netip"
	"sync"
	"syscall"
)

const (
	clockHz        = 50_000_000
	clockPeriodNS  = 20
	maxBody        = 4096
	maxSamples     = 1024
	timeoutMS      = 2000
	externalSource = "fpga-external-ddr"
)

type captureBackend struct {
	device string
	fdName string
	source string
}

func parseBackend(name string) (captureBackend, error) {
	switch name {
	case "fifo":
		return captureBackend{"/dev/s9-la-counter", "capture", "fpga-counter"}, nil
	case "ddr":
		return captureBackend{"/dev/s9-la-ddr", "capture-ddr", "fpga-counter-ddr"}, nil
	case "external":
		return captureBackend{"/dev/s9-la-external", "capture-external", externalSource}, nil
	default:
		return captureBackend{}, errors.New("backend must be fifo, ddr or external")
	}
}

var externalPeriodsNS = [...]uint32{5, 10, 20}

func externalPeriodNS(mask uint32) uint32 {
	count := bits.OnesCount32(mask)
	if count == 0 {
		return 0
	}
	if count <= 8 {
		return externalPeriodsNS[0]
	}
	if count <= 16 {
		return externalPeriodsNS[1]
	}
	return externalPeriodsNS[2]
}

//go:embed static/index.html static/styles.css static/app.mjs static/waveform.mjs static/analysis.mjs static/scope.mjs
var staticFiles embed.FS

var staticRoutes = map[string][2]string{
	"/": {"index.html", "text/html"}, "/styles.css": {"styles.css", "text/css"},
	"/app.mjs": {"app.mjs", "text/javascript"}, "/waveform.mjs": {"waveform.mjs", "text/javascript"},
	"/analysis.mjs": {"analysis.mjs", "text/javascript"}, "/scope.mjs": {"scope.mjs", "text/javascript"},
}

type captureConfig struct {
	Length       uint32 `json:"length"`
	Pretrigger   uint32 `json:"pretrigger"`
	Divider      uint32 `json:"divider"`
	ChannelMask  uint32 `json:"channel_mask"`
	TriggerMask  uint32 `json:"trigger_mask"`
	TriggerValue uint32 `json:"trigger_value"`
}

type frame struct {
	Source       string        `json:"source"`
	PeriodNS     uint32        `json:"period_ns"`
	TriggerIndex uint32        `json:"trigger_index"`
	Config       captureConfig `json:"config"`
	Words        []uint32      `json:"words"`
}

func parseConfig(data []byte) (captureConfig, error) {
	var c captureConfig
	dec := json.NewDecoder(bytes.NewReader(data))
	fields := map[string]*uint32{"length": &c.Length, "pretrigger": &c.Pretrigger, "divider": &c.Divider,
		"channel_mask": &c.ChannelMask, "trigger_mask": &c.TriggerMask, "trigger_value": &c.TriggerValue}
	invalid := errors.New("expected exactly six unique unsigned integer capture fields")
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return c, invalid
	}
	for dec.More() {
		t, err := dec.Token()
		key, ok := t.(string)
		if err != nil || !ok || fields[key] == nil {
			return c, invalid
		}
		var value *uint32
		if err := dec.Decode(&value); err != nil || value == nil {
			return c, invalid
		}
		*fields[key] = *value
		delete(fields, key)
	}
	if t, err := dec.Token(); err != nil || t != json.Delim('}') || len(fields) != 0 {
		return c, invalid
	}
	if _, err := dec.Token(); err != io.EOF {
		return c, invalid
	}
	return c, nil
}

func validateCommonConfig(c captureConfig) error {
	switch {
	case c.Length == 0 || c.Length > maxSamples:
		return errors.New("length must be in [1, 1024]")
	case c.Pretrigger >= c.Length:
		return errors.New("pretrigger must be less than length")
	case c.ChannelMask == 0 || c.TriggerMask & ^c.ChannelMask != 0:
		return errors.New("enable at least one channel and all trigger channels")
	case c.TriggerValue & ^c.TriggerMask != 0:
		return errors.New("trigger_value must only set bits selected by trigger_mask")
	}
	return nil
}

func (b captureBackend) validate(c captureConfig) error {
	if b.source != externalSource {
		return validateConfig(c)
	}
	if err := validateCommonConfig(c); err != nil {
		return err
	}
	if c.Divider != 0 {
		return errors.New("external acquisition requires divider=0; rate follows the enabled channel count")
	}
	return nil
}

func validateConfig(c captureConfig) error {
	if err := validateCommonConfig(c); err != nil {
		return err
	}
	if c.Divider > 65535 {
		return errors.New("divider must be in [0, 65535]")
	}
	// The FIFO cannot cancel a pending trigger; keep the same bounded
	// trigger contract for both web backends. In internal-counter mode,
	// at each sample the counter advances by step. Modulo 2^m (m is one
	// plus the highest trigger bit), the orbit visits every value with the
	// same fixed low bits. A trigger cannot depend on those invariant bits,
	// and the full orbit plus the requested samples must fit the time budget.
	step := uint64(c.Divider) + 1
	span := uint64(0)
	if c.TriggerMask != 0 {
		fixed := (step & -step)
		if uint64(c.TriggerMask)&(fixed-1) != 0 {
			return errors.New("this divider may skip the requested trigger; try an odd divisor or mask 0")
		}
		modulus := uint64(2)
		for remaining := c.TriggerMask; remaining > 1; remaining >>= 1 {
			modulus <<= 1
		}
		span = modulus / fixed
	}
	if (span+uint64(c.Length))*step*clockPeriodNS > 1_500_000_000 {
		return errors.New("counter trigger may exceed the capture deadline; select lower trigger bits, a faster rate, or mask 0")
	}
	return nil
}

type counterHTTP struct {
	backend   captureBackend
	host      string
	client    netip.Addr
	acquire   func(captureConfig) (frame, error)
	captureMu sync.Mutex
}

func jsonReply(w http.ResponseWriter, code int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(value)
}

func failure(w http.ResponseWriter, code int, text string) {
	jsonReply(w, code, map[string]string{"error": text})
}

func (s *counterHTTP) handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'")
		from, err := netip.ParseAddrPort(r.RemoteAddr)
		origins := r.Header.Values("Origin")
		if err != nil || from.Addr().Unmap() != s.client || r.Host != s.host ||
			(len(origins) > 0 && (len(origins) != 1 || origins[0] != "http://"+s.host)) ||
			(r.Method == http.MethodPost && len(origins) != 1) {
			failure(w, 403, "access only from the configured workstation and board URL")
			return
		}
		if r.URL.Path == "/api/capture" {
			if r.Method != http.MethodPost {
				w.Header().Set("Allow", "POST")
				failure(w, 405, "use POST")
				return
			}
			s.takeCapture(w, r)
			return
		}
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", "GET")
			failure(w, 405, "use GET")
			return
		}
		if r.URL.Path == "/api/info" {
			info := struct {
				Source          string   `json:"source"`
				ClockPeriodNS   uint32   `json:"clock_period_ns,omitempty"`
				SamplePeriodsNS []uint32 `json:"sample_periods_ns,omitempty"`
				Timing          string   `json:"timing,omitempty"`
			}{Source: s.backend.source}
			if s.backend.source == externalSource {
				info.SamplePeriodsNS, info.Timing = externalPeriodsNS[:], "nominal"
			} else {
				info.ClockPeriodNS = clockPeriodNS
			}
			jsonReply(w, 200, info)
			return
		}
		asset, ok := staticRoutes[r.URL.Path]
		if !ok {
			failure(w, 404, "not found")
			return
		}
		data, err := staticFiles.ReadFile("static/" + asset[0])
		if err != nil {
			failure(w, 500, "static asset unavailable")
			return
		}
		w.Header().Set("Content-Type", asset[1]+"; charset=utf-8")
		_, _ = w.Write(data)
	})
}

func (s *counterHTTP) takeCapture(w http.ResponseWriter, r *http.Request) {
	typ, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || typ != "application/json" || len(r.Header.Values("Content-Type")) != 1 {
		failure(w, 415, "use application/json")
		return
	}
	if r.ContentLength > maxBody {
		failure(w, 413, "request too large")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			failure(w, 413, "request too large")
		} else {
			failure(w, 400, "incomplete request")
		}
		return
	}
	c, err := parseConfig(data)
	if err == nil {
		err = s.backend.validate(c)
	}
	if err != nil {
		failure(w, 400, err.Error())
		return
	}
	if !s.captureMu.TryLock() {
		failure(w, 409, "another acquisition is in progress")
		return
	}
	defer s.captureMu.Unlock()
	if r.Context().Err() != nil {
		return
	}
	f, err := s.acquire(c)
	switch {
	case err == nil && f.Source == s.backend.source:
		jsonReply(w, 200, f)
	case err == nil:
		log.Print("capture frame source does not match configured backend")
		failure(w, 503, "hardware acquisition source mismatch")
	case errors.Is(err, syscall.EBUSY):
		failure(w, 409, "capture device is busy")
	case errors.Is(err, syscall.ETIMEDOUT) && s.backend.source == externalSource:
		failure(w, 504, "trigger timed out; acquisition was cancelled, try again")
	case errors.Is(err, syscall.ETIMEDOUT):
		failure(w, 504, "hardware acquisition timed out; operator recovery required")
	default:
		log.Print(fmt.Errorf("%s acquisition: %w", s.backend.source, err))
		failure(w, 503, "hardware acquisition unavailable; operator recovery required")
	}
}
