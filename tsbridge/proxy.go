package tsbridge

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"sync"
)

// The app shows the router's own web interface (LuCI) in a WebView. A WebView
// can't use the embedded Tailscale node directly, so this local proxy listens
// on 127.0.0.1 and forwards to the router over the tailnet.
//
// Other apps on the phone can also reach 127.0.0.1, so the proxy only serves
// a browser holding a random secret cookie. The WebView gets that cookie by
// first opening /__dg_auth?k=<secret>; anyone else gets 403.

const proxyCookie = "dg_proxy"

var (
	pxMu     sync.Mutex
	pxLn     net.Listener
	pxSrv    *http.Server
	pxSecret string
	pxLuci   string
	// What the running proxy serves: the router address, the first page to
	// open, and an Authorization header to add (terminal, AdGuard Home).
	pxTarget  string
	pxLanding string
	pxAuth    string
)

// StartProxy starts the proxy to target ("host:port", e.g. the router's
// tailnet IP and port 80) and returns "port|secret". If luciSession is not
// empty, the browser is also given LuCI's login cookie, so LuCI opens
// already logged in.
func StartProxy(target, luciSession string) (string, error) {
	return startProxy(target, luciSession, "/cgi-bin/luci/", "")
}

// StartWeb starts the proxy to another web page on the router (the terminal,
// AdGuard Home) and returns "port|secret". landing is the first path to show;
// auth, if not empty, is sent as the Authorization header with every request,
// so the page opens already logged in.
func StartWeb(target, landing, auth string) (string, error) {
	return startProxy(target, "", landing, auth)
}

func startProxy(target, luciSession, landing, auth string) (string, error) {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return "", errors.New("tailscale not started")
	}

	pxMu.Lock()
	defer pxMu.Unlock()
	pxLuci, pxAuth, pxLanding = luciSession, auth, landing
	if pxLn != nil && pxTarget == target {
		return fmt.Sprintf("%d|%s", pxLn.Addr().(*net.TCPAddr).Port, pxSecret), nil
	}
	if pxSrv != nil {
		pxSrv.Close()
		pxLn, pxSrv, pxSecret = nil, nil, ""
	}
	pxTarget = target

	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	secret := hex.EncodeToString(b)

	upstream := &url.URL{Scheme: "http", Host: target}
	rp := httputil.NewSingleHostReverseProxy(upstream)
	rp.Transport = &http.Transport{DialContext: s.Dial, ForceAttemptHTTP2: false}
	baseDirector := rp.Director
	rp.Director = func(r *http.Request) {
		baseDirector(r)
		r.Host = target
		dropCookie(r, proxyCookie)
		pxMu.Lock()
		a := pxAuth
		pxMu.Unlock()
		if a != "" {
			r.Header.Set("Authorization", a)
		}
	}
	// Redirects that name the router's address must stay on the proxy.
	rp.ModifyResponse = func(resp *http.Response) error {
		if loc := resp.Header.Get("Location"); loc != "" {
			for _, p := range []string{"http://" + target, "https://" + target, "http://" + strings.TrimSuffix(target, ":80")} {
				if strings.HasPrefix(loc, p) {
					resp.Header.Set("Location", strings.TrimPrefix(loc, p))
					break
				}
			}
		}
		return nil
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/__dg_auth", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("k") != secret {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		http.SetCookie(w, &http.Cookie{Name: proxyCookie, Value: secret, Path: "/", HttpOnly: true, SameSite: http.SameSiteStrictMode})
		pxMu.Lock()
		sid, landing := pxLuci, pxLanding
		pxMu.Unlock()
		if sid != "" {
			http.SetCookie(w, &http.Cookie{Name: "sysauth_http", Value: sid, Path: "/cgi-bin/luci/", HttpOnly: true, SameSite: http.SameSiteStrictMode})
		}
		if landing == "" {
			landing = "/"
		}
		http.Redirect(w, r, landing, http.StatusFound)
	})
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if c, err := r.Cookie(proxyCookie); err != nil || c.Value != secret {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		rp.ServeHTTP(w, r)
	})

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	hs := &http.Server{Handler: mux}
	go hs.Serve(ln)
	pxLn, pxSrv, pxSecret = ln, hs, secret
	return fmt.Sprintf("%d|%s", ln.Addr().(*net.TCPAddr).Port, secret), nil
}

// StopProxy closes the proxy (called when the router screen closes).
func StopProxy() {
	pxMu.Lock()
	defer pxMu.Unlock()
	if pxSrv != nil {
		pxSrv.Close()
	}
	pxLn, pxSrv, pxSecret = nil, nil, ""
}

// dropCookie removes one cookie from the request before it goes to the router.
func dropCookie(r *http.Request, name string) {
	var keep []string
	for _, c := range r.Cookies() {
		if c.Name != name {
			keep = append(keep, c.Name+"="+c.Value)
		}
	}
	r.Header.Del("Cookie")
	if len(keep) > 0 {
		r.Header.Set("Cookie", strings.Join(keep, "; "))
	}
}
