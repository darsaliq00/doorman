//go:build android

package tsbridge

import (
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"

	"tailscale.com/net/netmon"
)

// Android only: iOS lets Go read the interface list itself.

var (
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

