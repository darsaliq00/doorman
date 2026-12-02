//go:build !android

package tsbridge

// SetInterfaces is only needed on Android (see ifaces_android.go); elsewhere
// Go reads the network interfaces itself.
func SetInterfaces(spec string) {}
