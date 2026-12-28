# App Store checklist

Checked against Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [subscription rules](https://developer.apple.com/app-store/subscriptions/) on 28 December 2026. Read them again before you submit.

## Done in the app

- [x] Data screen before buying, restoring or using the VPN (5.4)
- [x] Says what is kept, what it is used for, and that it is never sold or shared (5.4)
- [x] Plan name, length and full price on the price screen. The full price is larger than the monthly figure. (3.1.2)
- [x] Trial length and the price after it. Only shown to people who can get the trial. (3.1.2)
- [x] Prices come from the App Store in the user's currency
- [x] Restore, terms, and manage or cancel (3.1.1, 3.1.2)
- [x] Notifications and the microphone are optional (4.5.4, 5.1.1)
- [x] Voice stays on the iPhone, and nothing goes to an outside AI service (5.1.2)
- [x] Uses Apple's `NEVPNManager` API through a Packet Tunnel extension (5.4)
- [x] "Delete my data" also deletes everything on the server (5.1.1)
- [x] The VPN writes no logs
- [x] Developer account is a company account (5.4). Check that Membership details in the Apple Developer site say **Organization**.

## Must be done before you submit

- [ ] Set your hub in `Config/App.xcconfig` and test the real VPN on an iPhone: connect, change city, kill switch, public Wi-Fi, airplane mode, server switched off. Apple rejects demo apps (2.1).
- [ ] Publish a privacy policy. Set `AppLinks.privacyPolicy` and add it in App Store Connect. It must promise not to sell, use or share VPN data. (5.1.1, 5.4)
- [ ] Answer support in the admin panel every day. "Within 12 hours" has to be true.
- [ ] Finish the legal check on "no logs". Turn off logs on the servers and at the hosting company, or change the words.
- [ ] Decide what "AI" means here. AI Help runs fixed rules today, so calling it AI may be seen as misleading (2.3.1).
- [ ] Keep "It never goes up" only if you will never raise a price
- [ ] Set your bundle ID and team in `Config/App.xcconfig`. In the Apple Developer site, turn on Network Extensions, Keychain Sharing and Access Wi-Fi Information for the app, and the first two for the `.tunnel` extension.
- [ ] Create `privateip.monthly` ($8.99) and `privateip.yearly` ($69.99, 1 week free) in App Store Connect, in one group
- [ ] Fill in the App Privacy form in App Store Connect: purchase history, device ID and customer support. Linked to the user, not used for tracking. `PrivacyInfo.xcprivacy` already says the same.
- [ ] Answer the export compliance question. A VPN uses encryption, so do not choose "none".
- [ ] Choose countries. Some need a VPN licence. If one does, put the licence in App Review Notes (5.4).
- [ ] In App Store Connect, set the server notification address to `https://YOUR-HUB/apple/notifications`, so refunds end the plan
- [ ] Explain the VPN, AI Help and the trial in App Review Notes (2.3.1)
