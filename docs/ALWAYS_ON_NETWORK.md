# PC-independent TV networking

## Physical connection required

Current cable: TV USB Ethernet -> PC's second Ethernet port. This only supplies
the direct maintenance link. Software on the TV cannot turn an unpowered PC
into an Ethernet switch/gateway.

Target: router LAN -> powered Ethernet switch (optional) -> TV USB Ethernet.
For a Fire Stick's wired internet, attach a separate adapter compatible with
that exact Fire Stick model to another router/switch port. Power the Fire Stick
and adapter according to their instructions. HDMI does not transfer the TV's
network connection. A passive cable splitter is not a substitute for a switch.

The user cannot move the cable yet (3 October 2026). Keep the verified direct
mode active until the router cable is available. Do not disable Wi-Fi.

## Prepared, not yet router-tested

Update, 4 October 2026: the refreshed home screen and status endpoint were
deployed using the UI-only path. Both uploaded hashes matched; the TV browser
reported ready=complete at 1280x720, eight tiles, Wi-Fi as default route and
the direct PC cable link. Screenshot: `.runtime-cache/ui-overhaul-tv.png`.
Original files: `/data/codex-recovery/launcher-20261004-221626/`.
The active bridge remains PID 1058 on this boot, with its original binary hash
`c4308a91731ffba02b968b1c6b6d273d20f4003c6a72df7c38114e441933e151`.
The repaired AppMgr configuration is unchanged. Cable-only pinned SSH passed.
The user also confirmed that Right, Down, OK on the physical remote opens
Snake on the refreshed screen; remote input remains responsive.

The separate file `/data/codex-runtime/mb120_ecm.router-candidate` passed its
PPP framing and DHCP parsing/lease validation selftests on the TV. Hash:
`069bf9c333ce73d1672f1b7a9f210206215048563fc72c2d1877816ef25490c4`.
It is not the running driver, has not opened the adapter in router mode, and
is not referenced by boot scripts. No gateway/default route was changed.

`driver/userspace_ecm/lan.h` adds opt-in `mb120_ecm --lan DEVICE`:

- DHCPv4 using the adapter's own Ethernet MAC, transaction validation, bounded
  option parsing and subnet/router validation.
- Three address-conflict probes before configuring the factory PPP conduit.
- ARP for local peers and a gateway for off-subnet IPv4, with bounded queues.
- Lease renewal/expiry; USB unplug closes the private conduit.
- No kernel module, vendor profile or factory firmware replacement.

`tools/mb120-lan-route.sh` is the explicitly started route supervisor. It only
promotes router Ethernet after a valid lease and a gateway ping bound to the
PPP interface. It temporarily preserves the original Wi-Fi default route at a
fallback metric and restores it on failed probes/stop. The TV kernel does not
support policy routing, so main-table defaults are used. A gateway answering
ping does **not** prove internet, DNS or streaming works: test those separately
before enabling router mode at boot. Current factory DNS is retained.

The provisional DHCP client broadcasts renewal requests; full DHCP state-machine
interoperability and DHCPDECLINE handling remain to be validated/extended before
router mode is treated as a reliable everyday connection.

Router mode is not native `eth0`: do not select wired Ethernet in the factory
menu. No IPv6, tagged VLANs, multicast discovery forwarding, DHCP option
overload, DHCPv6, routing for another device, or high-speed streaming guarantee.
Same-subnet Wi-Fi routes can still carry local traffic while Wi-Fi is active.
This prototype prioritises off-subnet internet traffic, not all LAN traffic.

## Activation when the cable is moved

Use `tools/Install-MB120RouterSupport.ps1` over Wi-Fi to stage the support. It
builds, checks the uploaded checksum, runs the TV-side binary selftests and
backs up the old bridge/control helper before atomically replacing files. It
does not stop the existing bridge, change routes or activate router mode.
This installer has not yet been run; only the separate candidate binary was
uploaded for selftesting. Wait until the router cable is available before
replacing any working networking components.

Use Wi-Fi SSH to keep a recovery path throughout. Preserve the old bridge
binary and scripts before replacing them. The new binary must pass `--selftest`
and direct-link ping/SSH before trying router mode. Upload the route helper to
`/data/codex-ssh/lan-route.sh`. Then, **after the cable is on the router**:

```sh
sh /data/codex-ssh/usb-ethernet.sh stop
sh /data/codex-ssh/usb-ethernet.sh start-lan
cat /tmp/mb120-usb-lan.lease
/data/codex-runtime/busybox ip -4 route
```

Check a router-assigned TV address, gateway, internet DNS/HTTP, long transfers,
remote responsiveness and cable-unplug Wi-Fi fallback. Only then enable boot
mode and test reboot. Router and internet tests are currently outstanding.

Rollback via Wi-Fi:

```sh
sh /data/codex-ssh/usb-ethernet.sh disable
sh /data/codex-ssh/usb-ethernet.sh stop
sh /data/codex-ssh/usb-ethernet.sh start 169.254.62.61 169.254.62.60
sh /data/codex-ssh/usb-ethernet.sh enable
```

Move the cable back to the PC for the original direct link. No PC network
settings were changed by this work.

## UI independence

The local home page is served from `/data/codex-ui` at `127.0.0.1:8090`; Home,
source switching and Snake do not require the PC or an external asset server.
Internet apps still need working internet, and any PC-hosted media library
still needs that PC. The refresh distinguishes a direct PC cable from a
router cable and labels the active default route, rather than treating a
successful local page request as proof of internet access.

Protocol references: [DHCPv4 RFC 2131](https://www.rfc-editor.org/rfc/rfc2131),
[IPv4 address conflict detection RFC 5227](https://www.rfc-editor.org/rfc/rfc5227).
