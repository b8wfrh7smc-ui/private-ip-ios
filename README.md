# Private IP

iPhone VPN app in SwiftUI. iOS 17.2 or later, Xcode 16 or later.

**This is a demo build. It does not protect any traffic yet**, and the app says so on screen.

## Run

Open `PrivateIP.xcodeproj` and press Run. Purchases use the local test file, so nothing is charged.

```bash
swift test --package-path PrivateIPCore
```

## What is real and what is demo

| Part | State |
|---|---|
| 15 screens | Real |
| Subscriptions, trial, restore, manage, renewal reminder | Real, through StoreKit |
| Voice input | Real, on the iPhone only |
| AI Help steps and checks | Real rules in `FixEngine`, run against a demo network. No AI model is used. |
| VPN connection, delay, load, speed | Demo |
| Kill switch, auto reconnect, public Wi-Fi, AI auto fix | Saved, but they do nothing yet |
| Support messages | Stay on the iPhone. Nobody receives them. |
| Devices | Always shows 1 of 5 |

To add the real VPN, write one type for `Tunnel` and one for `NetworkChecker` (`PrivateIPCore/Services.swift`) and use them in `AppModel.init`.

Demo sites for AI Help: `example.com` is blocked in New York only, any address with `bank` is blocked everywhere, and any address with `down` is offline.

## Folders

- `PrivateIP`: the app
- `PrivateIPCore`: logic with no user interface, and its tests
- `PrivateIPUITests`: walks through every screen and saves screenshots
- `tools/render_earth.py`: makes the globe backgrounds

See [APP_STORE_CHECKLIST.md](APP_STORE_CHECKLIST.md) before you submit.

## Credits

Font: Instrument Sans, SIL Open Font License. Globe textures: `three-globe` npm package, MIT.
