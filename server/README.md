# Private IP server

- **hub**: one central server. It checks Apple purchases, keeps the device list, receives support messages and has the admin panel. A small server is enough.
- **node**: runs on each VPN server. It lets paying devices in and reports how busy it is.

## Set up

1. Point a domain to the hub's machine (Ubuntu 24.04), copy this repository there and run:

   ```bash
   sudo ./server/deploy/setup-hub.sh vpn.example.com com.yourcompany.privateip
   ```

2. Make your admin login. You also get a key for your authenticator app.

   ```bash
   sudo privateip-hub set-admin
   ```

3. Open `https://vpn.example.com/admin`, go to Servers and add a city. Run the command it shows on that VPN server (Ubuntu 22.04 or 24.04, or Debian 12). It comes online by itself.
4. In App Store Connect, set the Server Notifications address (version 2, production and sandbox) to `https://vpn.example.com/apple/notifications`.

VPN servers need UDP 51820 and TCP 51821 open. The hub needs TCP 80 and 443.

## What is kept

The full list is the schema at the top of `internal/hub/store.go`: Apple's purchase number, plan and end date, a key and the day it was added for each device, and support messages. No IP addresses, sites or connection times.

Messages are deleted after 90 days. Customers are deleted 90 days after their plan ends, or at once with "Delete my data". Backups keep deleted data for up to 7 more days.

The WireGuard part of Linux holds a connected phone's current address in memory, because it has to answer it. It is never read or written down. **Check that your hosting company does not log traffic either.** We can't switch that off for you.

## Test

```bash
cd server && go test ./...
```

`sudo test/e2e.sh` sends real traffic through a real tunnel and checks that private networks are blocked, customers without a plan are refused, and nothing is logged.
