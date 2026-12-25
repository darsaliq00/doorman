package tsbridge

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

// SSH to a router with its admin password, for setting up Doorman on it from
// the iOS app (Android uses JSch). The password is only held for the session.

var (
	sshMu  sync.Mutex
	sshCli *ssh.Client
)

// SSHConnect logs in to host:22. knownKey is the router's host key from an
// earlier setup (base64), or "" the first time; a different key is refused
// before the password is sent. Returns the router's key (base64) to remember.
func SSHConnect(host, user, password, knownKey string) (string, error) {
	return SSHConnectKeys(host, 22, user, password, knownKey)
}

// SSHConnectKeys is SSHConnect on any port. keys are the only host keys to
// accept (base64, separated by spaces); empty accepts the first one seen.
func SSHConnectKeys(host string, port int, user, password, keys string) (string, error) {
	sshMu.Lock()
	defer sshMu.Unlock()
	if sshCli != nil {
		sshCli.Close()
		sshCli = nil
	}
	var seen string
	cfg := &ssh.ClientConfig{
		User: user,
		Auth: []ssh.AuthMethod{
			ssh.Password(password),
			ssh.KeyboardInteractive(func(_, _ string, qs []string, _ []bool) ([]string, error) {
				a := make([]string, len(qs))
				for i := range a {
					a[i] = password
				}
				return a, nil
			}),
		},
		HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
			seen = base64.StdEncoding.EncodeToString(key.Marshal())
			known := strings.Fields(keys)
			for _, k := range known {
				if k == seen {
					return nil
				}
			}
			if len(known) > 0 {
				return errors.New("hostkey-changed")
			}
			return nil
		},
		Timeout: 15 * time.Second,
	}
	c, err := ssh.Dial("tcp", net.JoinHostPort(host, strconv.Itoa(port)), cfg)
	if err != nil {
		msg := err.Error()
		switch {
		case strings.Contains(msg, "hostkey-changed"):
			return "", errors.New("The router at " + host + " has a different SSH key than last time. If you didn't reset or replace it, something else may be pretending to be your router, so the password wasn't sent.")
		case strings.Contains(msg, "unable to authenticate"):
			return "", errors.New("Wrong username or password (or the router only allows SSH keys).")
		case strings.Contains(msg, "timeout"), strings.Contains(msg, "refused"), strings.Contains(msg, "no route"):
			return "", fmt.Errorf("Can't reach %s on port %d. Is the phone on the router's WiFi, and is the address right?", host, port)
		}
		return "", err
	}
	sshCli = c
	go sshKeepAlive(c)
	return seen, nil
}

// sshKeepAlive closes a session whose router went away, so that a command
// waiting for it fails instead of hanging.
func sshKeepAlive(c *ssh.Client) {
	for {
		time.Sleep(10 * time.Second)
		done := make(chan error, 1)
		go func() {
			_, _, err := c.SendRequest("keepalive@openssh.com", true, nil)
			done <- err
		}()
		select {
		case err := <-done:
			if err != nil {
				return
			}
		case <-time.After(20 * time.Second):
			c.Close()
			return
		}
	}
}

// SSHFingerprint gives a key from SSHConnect as "SHA256:..." for showing.
func SSHFingerprint(key string) string {
	raw, err := base64.StdEncoding.DecodeString(key)
	if err != nil {
		return ""
	}
	h := sha256.Sum256(raw)
	return "SHA256:" + strings.TrimRight(base64.StdEncoding.EncodeToString(h[:]), "=")
}

// SSHRun runs a command (stderr merged into stdout) with optional input and
// returns its output followed by a last line "@@exit N".
func SSHRun(cmd string, stdin []byte) (string, error) {
	sshMu.Lock()
	c := sshCli
	sshMu.Unlock()
	if c == nil {
		return "", errors.New("not connected")
	}
	s, err := c.NewSession()
	if err != nil {
		return "", err
	}
	defer s.Close()
	var out bytes.Buffer
	s.Stdout = &out
	s.Stderr = &out
	if len(stdin) > 0 {
		s.Stdin = bytes.NewReader(stdin)
	}
	code := 0
	if err := s.Run(cmd); err != nil {
		var ee *ssh.ExitError
		if errors.As(err, &ee) {
			code = ee.ExitStatus()
		} else {
			return out.String(), err
		}
	}
	return fmt.Sprintf("%s\n@@exit %d", out.String(), code), nil
}

// SSHClose ends the session.
func SSHClose() {
	sshMu.Lock()
	defer sshMu.Unlock()
	if sshCli != nil {
		sshCli.Close()
		sshCli = nil
	}
}
