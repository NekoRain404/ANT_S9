// SPDX-License-Identifier: GPL-2.0-only
package main

import (
	"flag"
	"log"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"syscall"
	"time"
)

func main() {
	bindArg := flag.String("listen", "", "board IPv4:port (non-privileged port)")
	clientArg := flag.String("client", "", "allowed workstation IPv4 address")
	backendArg := flag.String("backend", "fifo", "capture backend (fifo, ddr or external)")
	flag.Parse()
	backend, err := parseBackend(*backendArg)
	if err != nil {
		log.Fatal(err)
	}
	bind, bindErr := netip.ParseAddrPort(*bindArg)
	client, clientErr := netip.ParseAddr(*clientArg)
	if bindErr != nil || !bind.Addr().Is4() || !bind.Addr().IsGlobalUnicast() || bind.Port() < 1024 ||
		clientErr != nil || !client.Is4() || !client.IsGlobalUnicast() || flag.NArg() != 0 {
		log.Fatal("specify a concrete board IPv4:port and workstation IPv4")
	}
	if os.Getuid() == 0 || os.Geteuid() == 0 {
		log.Fatal("refusing to serve as root")
	}
	// One O_RDWR descriptor opened by systemd, not permission to reopen the
	// root-only device node. There is deliberately no recover/program route.
	if os.Getenv("LISTEN_PID") != strconv.Itoa(os.Getpid()) || os.Getenv("LISTEN_FDS") != "1" || os.Getenv("LISTEN_FDNAMES") != backend.fdName {
		log.Fatalf("requires one systemd OpenFile descriptor named %s", backend.fdName)
	}
	const fd = 3
	var stat, node syscall.Stat_t
	flags, _, status := syscall.Syscall(syscall.SYS_FCNTL, fd, syscall.F_GETFL, 0)
	if syscall.Fstat(fd, &stat) != nil || syscall.Lstat(backend.device, &node) != nil ||
		!matchesCaptureDevice(stat, node) || status != 0 || flags&syscall.O_ACCMODE != syscall.O_RDWR {
		log.Fatalf("capture descriptor must refer to %s opened read/write", backend.device)
	}
	syscall.CloseOnExec(fd)
	dev := os.NewFile(fd, backend.device)
	defer dev.Close()
	service := &counterHTTP{host: bind.String(), client: client, backend: backend,
		acquire: func(c captureConfig) (frame, error) { return captureFrom(dev, backend, c) }}
	httpd := &http.Server{Addr: bind.String(), Handler: service.handler(), ReadHeaderTimeout: 2 * time.Second,
		ReadTimeout: 4 * time.Second, WriteTimeout: 4 * time.Second, IdleTimeout: 10 * time.Second, MaxHeaderBytes: 4096}
	log.Printf("serving %s on %s, for %s", backend.source, bind, client)
	log.Fatal(httpd.ListenAndServe())
}
