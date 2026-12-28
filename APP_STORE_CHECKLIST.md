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
- [x] Developer account is a company account (5.4). Check that Membership details in the Apple Developer site say **Organization**.

## Must be done before you submit

- [ ] Replace the demo with a real tunnel that uses Apple's `NEVPNManager` API (5.4). Apple rejects demo apps (2.1).
- [ ] Make the kill switch, auto reconnect, public Wi-Fi and AI auto fix work, or remove them (2.1)
- [ ] Publish a privacy policy. Set `AppLinks.privacyPolicy` and add it in App Store Connect. It must promise not to sell, use or share VPN data. (5.1.1, 5.4)
- [ ] Connect support messages to a real inbox. "Within 12 hours" has to be true.
- [ ] Connect "Delete my data" to the server, so it also deletes what the server keeps (5.1.1)
- [ ] Finish the legal check on "no logs". Turn off logs on the servers and at the hosting company, or change the words.
- [ ] Decide what "AI" means here. AI Help runs fixed rules today, so calling it AI may be seen as misleading (2.3.1).
- [ ] Keep "It never goes up" only if you will never raise a price
- [ ] Change the bundle ID `com.example.privateip`
- [ ] Create `privateip.monthly` ($8.99) and `privateip.yearly` ($69.99, 1 week free) in App Store Connect, in one group
- [ ] Fill in the App Privacy form and `PrivacyInfo.xcprivacy` to match what the server keeps: purchase number, device key, support messages
- [ ] Answer the export compliance question. A VPN uses encryption, so do not choose "none".
- [ ] Choose countries. Some need a VPN licence. If one does, put the licence in App Review Notes (5.4).
- [ ] Explain the VPN, AI Help and the trial in App Review Notes (2.3.1)
