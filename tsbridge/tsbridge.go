// Package tsbridge embeds a Tailscale node (tsnet) in the Device Guard Android
// app, so the app reaches the router over the tailnet without the Tailscale
// app or the phone's VPN slot. It is compiled to an .aar with gomobile; the
// exported functions below are what the Kotlin code calls.
package tsbridge

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"tailscale.com/net/netmon"
	"tailscale.com/tsnet"
)

var (
	mu  sync.Mutex
	srv *tsnet.Server
	hc  *http.Client

	ifMu   sync.Mutex
	ifList []netmon.Interface
)

func init() {
	// Android 11+ forbids reading the interface list through netlink, which
	// Tailscale's network monitor needs to know the phone is online. The app
	// reads the list with Java's NetworkInterface and hands it over through
	// SetInterfaces; this getter returns that list.
	netmon.RegisterInterfaceGetter(func() ([]netmon.Interface, error) {
		ifMu.Lock()
		defer ifMu.Unlock()
		return append([]netmon.Interface(nil), ifList...), nil
	})
}

// SetInterfaces receives the phone's network interfaces from Kotlin, one per
// line: "name|index|mtu|flags|addr/prefix,addr/prefix" where flags is a set of
// letters: u=up, l=loopback, p=point-to-point, m=multicast, b=broadcast.
func SetInterfaces(spec string) {
	var list []netmon.Interface
	for _, line := range strings.Split(strings.TrimSpace(spec), "\n") {
		f := strings.Split(line, "|")
		if len(f) != 5 {
			continue
		}
		idx, _ := strconv.Atoi(f[1])
		mtu, _ := strconv.Atoi(f[2])
		var flags net.Flags
		for _, c := range f[3] {
			switch c {
			case 'u':
				flags |= net.FlagUp | net.FlagRunning
			case 'l':
				flags |= net.FlagLoopback
			case 'p':
				flags |= net.FlagPointToPoint
			case 'm':
				flags |= net.FlagMulticast
			case 'b':
				flags |= net.FlagBroadcast
			}
		}
		var addrs []net.Addr
		for _, a := range strings.Split(f[4], ",") {
			if p, err := netip.ParsePrefix(strings.TrimSpace(a)); err == nil {
				addrs = append(addrs, &net.IPNet{IP: p.Addr().AsSlice(), Mask: net.CIDRMask(p.Bits(), p.Addr().BitLen())})
			}
		}
		list = append(list, netmon.Interface{
			Interface: &net.Interface{Index: idx, MTU: mtu, Name: f[0], Flags: flags},
			AltAddrs:  addrs,
		})
	}
	ifMu.Lock()
	ifList = list
	ifMu.Unlock()
}

// Start brings the node up. stateDir must be app-private storage; authKey is
// only needed the first time (the node keeps its identity in stateDir).
func Start(stateDir, authKey, hostname string) error {
	mu.Lock()
	defer mu.Unlock()
	if srv != nil {
		return nil
	}
	if pending != nil { // a sign-in is still open; don't start a second node
		pending.Close()
		pending = nil
	}
	s := newServer(stateDir, authKey, hostname)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if _, err := s.Up(ctx); err != nil {
		s.Close()
		return fmt.Errorf("tailscale up: %w", err)
	}
	srv = s
	hc = s.HTTPClient()
	hc.Timeout = 45 * time.Second
	return nil
}

// --- Sign in with Tailscale (no auth key) ---
//
// BeginLogin starts a node without a key and returns the Tailscale login page
// for the user to open in a browser ("" if the node is already signed in).
// The app then polls LoginStatus until it says "running".

var pending *tsnet.Server

func newServer(stateDir, authKey, hostname string) *tsnet.Server {
	os.Setenv("TS_NO_LOGS_NO_SUPPORT", "true") // no logs sent to Tailscale's log servers
	os.Setenv("HOME", stateDir)
	os.Setenv("TMPDIR", stateDir)
	return &tsnet.Server{
		Dir:      stateDir,
		Hostname: hostname,
		AuthKey:  strings.TrimSpace(authKey),
		// Goes to Android's logcat (tag GoLog); nothing is sent to Tailscale.
		Logf:     log.Printf,
		UserLogf: log.Printf,
	}
}

func BeginLogin(stateDir, hostname string) (string, error) {
	mu.Lock()
	defer mu.Unlock()
	if srv != nil {
		return "", nil
	}
	if pending == nil {
		s := newServer(stateDir, "", hostname)
		if err := s.Start(); err != nil {
			return "", fmt.Errorf("tailscale start: %w", err)
		}
		pending = s
	}
	lc, err := pending.LocalClient()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	asked := false
	for ctx.Err() == nil {
		st, err := lc.StatusWithoutPeers(ctx)
		if err == nil {
			if st.BackendState == "Running" {
				promote()
				return "", nil
			}
			if st.AuthURL != "" {
				return st.AuthURL, nil
			}
			if st.BackendState == "NeedsLogin" && !asked {
				asked = true
				lc.StartLoginInteractive(ctx)
			}
		}
		time.Sleep(300 * time.Millisecond)
	}
	return "", errors.New("Tailscale didn't give a login page in time")
}

// LoginStatus: "running" once signed in, "waiting" while the login page is
// open, "none" when no sign-in is going on.
func LoginStatus() string {
	mu.Lock()
	defer mu.Unlock()
	if srv != nil {
		return "running"
	}
	if pending == nil {
		return "none"
	}
	lc, err := pending.LocalClient()
	if err != nil {
		return "waiting"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := lc.StatusWithoutPeers(ctx)
	if err == nil && st.BackendState == "Running" {
		promote()
		return "running"
	}
	return "waiting"
}

// CancelLogin stops a sign-in the user gave up on.
func CancelLogin() {
	mu.Lock()
	defer mu.Unlock()
	if pending != nil {
		pending.Close()
		pending = nil
	}
}

// promote makes the signed-in node the one requests use. Caller holds mu.
func promote() {
	srv, pending = pending, nil
	hc = srv.HTTPClient()
	hc.Timeout = 45 * time.Second
}

// Running reports whether the node is up.
func Running() bool {
	mu.Lock()
	defer mu.Unlock()
	return srv != nil
}

// Address returns this node's tailnet IPv4, or "" if not up.
func Address() string {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return ""
	}
	v4, _ := s.TailscaleIPs()
	if !v4.IsValid() {
		return ""
	}
	return v4.String()
}

// Request performs an HTTP request over the tailnet with a bearer token and
// returns the response body. Non-2xx answers come back as an error that
// starts with the status code.
func Request(method, url, token string) (string, error) {
	return RequestBody(method, url, token, "")
}

// RequestBody is Request with a JSON body (used for settings changes).
func RequestBody(method, url, token, body string) (string, error) {
	mu.Lock()
	c := hc
	mu.Unlock()
	if c == nil {
		return "", errors.New("tailscale not started")
	}
	var rd io.Reader
	if body != "" {
		rd = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, url, rd)
	if err != nil {
		return "", err
	}
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := c.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	out, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return "", err
	}
	if resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("%d %s", resp.StatusCode, strings.TrimSpace(string(out)))
	}
	return string(out), nil
}

// Ping checks the router answers on the tailnet (TCP connect to host:port).
func Ping(hostPort string) error {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return errors.New("tailscale not started")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn, err := s.Dial(ctx, "tcp", hostPort)
	if err != nil {
		return err
	}
	return conn.Close()
}

// Stop shuts the node down (the identity stays in stateDir).
func Stop() {
	mu.Lock()
	defer mu.Unlock()
	if srv != nil {
		srv.Close()
		srv, hc = nil, nil
	}
	if pending != nil {
		pending.Close()
		pending = nil
	}
}

var _ net.Conn // keep net imported for gomobile's type checker on older toolchains
