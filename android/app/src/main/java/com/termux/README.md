Termux's terminal, from https://github.com/termux/termux-app, version 0.118.3
(commit 5b657c6), the `terminal-emulator` and `terminal-view` libraries. Both
come from Terminal Emulator for Android and are under the Apache License 2.0
(see LICENSE).

Changed for Doorman:

- `TerminalSession` is rewritten: it shows a shell on the router, not a program
  on the phone. `JNI`, `ByteQueue` and the native code are left out.
- `R` is imported from Doorman; "More" in the text selection menu is removed.
