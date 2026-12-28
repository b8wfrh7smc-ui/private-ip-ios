WireGuardKit from https://github.com/WireGuard/wireguard-apple (commit 2fec12a, MIT licence, see COPYING).

Changes: the Makefile also builds for the Simulator, the Go packages are up to date, and `WireGuardKitC.h` includes `sys/types.h` so new Xcode versions accept it.
