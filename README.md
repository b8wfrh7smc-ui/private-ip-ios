# Private IP

iPhone VPN app in SwiftUI. iOS 17.2 or later, Xcode 16 or later.

Until you set your own server in `Config/App.xcconfig`, the app runs as a **demo that does not protect any traffic**, and says so on screen.

**The real VPN has not been tried on an iPhone yet.** It needs a server, and iPhone VPNs do not run in the Simulator.

## Run the demo

Install Go (`brew install go`), open `PrivateIP.xcodeproj` and press Run. Purchases use the local test file, so nothing is charged.

## Run the real VPN

1. Set up the hub and at least one VPN server. See [server/README.md](server/README.md).
2. Fill in `Config/App.xcconfig`: bundle ID, Apple team and hub name.
3. Run on a real iPhone.

## Tests

```bash
swift test --package-path PrivateIPCore
```

To also test the app's code against the real hub:

```bash
mkdir -p /tmp/hub && (cd server && go run ./cmd/testhub /tmp/hub)
```

```bash
HUB_TEST_DIR=/tmp/hub swift test --package-path PrivateIPCore
```

## How it works

| Part | Where |
|---|---|
| Connect, failover, kill switch, automatic connect | `PacketTunnel` and `SystemVPN`, with WireGuard |
| Plans, trial, restore, reminder | StoreKit. The hub checks Apple's signature itself. |
| AI Help | Fixed rules in `FixEngine`. No AI model is used. |
| Support, devices, deletion | The hub. You answer in the admin panel. |
| Voice input | On the iPhone only |

In the demo, AI Help knows these test sites: `example.com` is blocked in New York only, any address with `bank` is blocked everywhere, and any address with `down` is offline.

## Folders

- `PrivateIP`: the app
- `PacketTunnel`: the VPN itself, which runs outside the app
- `Vendor/WireGuardKit`: WireGuard for Apple devices
- `server`: hub, admin panel and VPN server
- `PrivateIPCore`: logic with no user interface, and its tests
- `PrivateIPUITests`: walks through every screen and saves screenshots
- `tools/render_earth.py`: makes the globe backgrounds

See [APP_STORE_CHECKLIST.md](APP_STORE_CHECKLIST.md) before you submit.

## Credits

Font: Instrument Sans, SIL Open Font License. Globe textures: `three-globe` npm package, MIT. WireGuardKit: MIT.
