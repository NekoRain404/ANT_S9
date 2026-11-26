// SPDX-License-Identifier: GPL-2.0-only
package main

import (
	"errors"
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

// Mirror the 32-bit-word ABI in device/s9_la_uapi.h. No native-sized fields.
type deviceRequest struct {
	ABI, Length, Pretrigger, Divider                  uint32
	ChannelMask, TriggerMask, TriggerValue, TimeoutMS uint32
}

type devicePacket struct {
	request                                deviceRequest
	clockHz, triggerIndex, count, reserved uint32
	samples                                [maxSamples]uint32
}

const packetBytes = unsafe.Sizeof(devicePacket{})
const captureIOCTL = 3<<30 | packetBytes<<16 | 'L'<<8 | 0x40
const externalCaptureIOCTL = 3<<30 | packetBytes<<16 | 'L'<<8 | 0x42

var _ [packetBytes - 4144]byte
var _ [4144 - packetBytes]byte
var _ [captureIOCTL - 0xd0304c40]byte
var _ [0xd0304c40 - captureIOCTL]byte
var _ [externalCaptureIOCTL - 0xd0304c42]byte
var _ [0xd0304c42 - externalCaptureIOCTL]byte
var _ [unsafe.Offsetof(devicePacket{}.samples) - 48]byte
var _ [48 - unsafe.Offsetof(devicePacket{}.samples)]byte

func configRequest(c captureConfig) deviceRequest {
	return deviceRequest{1, c.Length, c.Pretrigger, c.Divider, c.ChannelMask, c.TriggerMask, c.TriggerValue, timeoutMS}
}

func matchesCaptureDevice(fd, node syscall.Stat_t) bool {
	return fd.Mode&syscall.S_IFMT == syscall.S_IFCHR && node.Mode == syscall.S_IFCHR|0600 &&
		node.Uid == 0 && node.Gid == 0 && fd.Dev == node.Dev && fd.Ino == node.Ino && fd.Rdev == node.Rdev
}

func verifiedFrame(backend captureBackend, c captureConfig, p *devicePacket) (frame, error) {
	if err := backend.validate(c); err != nil {
		return frame{}, err
	}
	external := backend.source == externalSource
	period, hz := uint32(clockPeriodNS)*(c.Divider+1), uint32(clockHz)
	if external {
		period = externalPeriodNS(c.ChannelMask)
		hz = 1_000_000_000 / period
	}
	if p.request != configRequest(c) || p.clockHz != hz || p.triggerIndex != c.Pretrigger ||
		p.count != c.Length || p.reserved != 0 || p.count == 0 || p.count > maxSamples || p.triggerIndex >= p.count {
		return frame{}, errors.New("invalid capture frame header")
	}
	if p.samples[p.triggerIndex]&c.TriggerMask != c.TriggerValue {
		return frame{}, errors.New("capture trigger mismatch")
	}
	for i, w := range p.samples {
		if w & ^c.ChannelMask != 0 || (i >= int(p.count) && w != 0) {
			return frame{}, errors.New("invalid capture frame mask or padding")
		}
		if !external && i > 0 && i < int(p.count) && c.ChannelMask == ^uint32(0) && w-p.samples[i-1] != c.Divider+1 {
			return frame{}, errors.New("counter samples are not consecutive at the requested divider")
		}
	}
	return frame{backend.source, period, p.triggerIndex, c, p.samples[:p.count]}, nil
}

func captureFrom(f *os.File, backend captureBackend, c captureConfig) (frame, error) {
	if err := backend.validate(c); err != nil {
		return frame{}, err
	}
	cmd := captureIOCTL
	if backend.source == externalSource {
		cmd = externalCaptureIOCTL
	}
	p := devicePacket{request: configRequest(c)}
	_, _, status := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), cmd, uintptr(unsafe.Pointer(&p)))
	if status != 0 {
		return frame{}, fmt.Errorf("capture ioctl %#x: %w", cmd, status)
	}
	return verifiedFrame(backend, c, &p)
}
