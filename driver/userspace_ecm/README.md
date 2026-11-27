# Userspace USB Ethernet recovery bridge

This bridge uses the factory USB filesystem API to operate the attached
ASIX `0b95:1790`, revision `0200`, in **CDC-ECM configuration 3**. It does not
load a foreign kernel module or replace the TV's firmware. Only the verified
descriptor layout is accepted: interface 0 for control, interface 1 alternate
1 for data, interrupt endpoint `81`, bulk endpoints `82` and `03`, packet size
1024. MAC comes from the adapter's CDC Ethernet string descriptor.

The TV lacks TUN/TAP, but its factory PPP generic and asynchronous drivers are
present. A local pseudo-terminal PPP channel supplies the native `pppN`
interface. The bridge translates between Ethernet IPv4/ARP and internally
framed PPP IPv4 packets. **The PC sees ordinary Ethernet, not PPP.** No remote
PPP negotiation is needed: both sides of the internal packet conduit are
configured locally through the existing kernel's documented ioctls.

References: [Linux userspace USB interface](https://www.kernel.org/doc/html/v4.11/driver-api/usb.html)
and [PPP generic driver](https://www.kernel.org/doc/html/latest/networking/ppp_generic.html).
Implementation was also checked against the local official Linux 3.10.40
`devio.c`, `ppp_generic.c`, `ppp_async.c` and UAPI headers.

## Current direct-link configuration

- TV: `169.254.62.61`, exposed internally as `ppp0`.
- PC: existing link-local `169.254.62.60` on **Ethernet**, MAC `60-CF-84-A9-CF-E2`.
- Adapter: MAC `9c:69:d3:41:01:38`; negotiated physical link 1 Gbps.
- PC's normal network interface **Ethernet 2** remains unchanged.
- Wi-Fi `eth1` retains the TV's default gateway and internet connectivity.

Windows refused an administrative static-address change. No PC IP, firewall,
DHCP or routing configuration was changed. Source-binding is necessary on this
PC because Tailscale also has a route for `169.254.0.0/16`.

```powershell
python .\tools\mb120_ssh.py --host 169.254.62.61 --source-address 169.254.62.60
.\tools\Start-MB120USBEthernet.ps1
```

The first command verifies the same pinned SSH host key as the Wi-Fi helper.
The second starts/verifies the installed bridge through Wi-Fi maintenance
access and then proves SSH over the cable. `-EnableAtBoot` enables the existing
startup hook. `-Stop` disables that hook and gracefully stops the bridge.

On-TV commands, through SSH:

```sh
sh /data/codex-ssh/usb-ethernet.sh status
sh /data/codex-ssh/usb-ethernet.sh stop
sh /data/codex-ssh/usb-ethernet.sh start
sh /data/codex-ssh/usb-ethernet.sh disable
```

## Build and checks

```powershell
.\tools\Build-MB120USBEthernet.ps1
```

Uses the already downloaded ARMv7 hard-float userspace cross compiler; output
is ignored `.runtime-cache/mb120_ecm`. The binary is static and deliberately
uses only stable userspace interfaces, not the generic kernel module ABI.

```sh
/data/codex-runtime/mb120_ecm --selftest
/data/codex-runtime/mb120_ecm --probe-ppp
/data/codex-runtime/mb120_ecm --usb-test /dev/bus/usb/007/002 15
/data/codex-runtime/mb120_ecm --bridge /dev/bus/usb/007/002 120 169.254.62.61 169.254.62.60
```

The current bus/device numbers are examples; the startup helper discovers
them from the exact USB identity each time. If the factory hotplug node is
missing at early boot, it creates a root-only private USB character node under
`/data/codex-runtime`, verifying its major/minor number. Boot initialization
runs in the background and retries briefly; cable SSH automatically returned
about 27 seconds after the verified reboot. Finite tests use monotonic time.
Bridge duration `0` means run until stopped. Signals terminate gracefully;
the native PPP interface disappears when its handles close, and the prior USB
configuration is restored on normal exit. No default route is added.

## 2026-11-17 revision (deployed, direct link verified)

Installed on the TV and verified in direct-PC mode; see `docs/USB_ETHERNET.md`
for measured throughput (about 1.5-1.8x the previous binary) and rollback.
Router mode and a full reboot with this revision are not yet tested.

- Table-driven PPP FCS and single-pass framing, escaping only `0x7e`/`0x7d`
  (receive asyncmap 0). The channel transmit asyncmap is also set to 0.
- `ppp0` txqueuelen 500 instead of PPP's default 3.
- 8 queued receive URBs. Transient USB errors are retried; the bridge stops on
  device loss or more than 50 consecutive errors.
- 16 asynchronous transmit URBs. A full queue drops and counts the frame after
  ≤50 ms, and a transmit stuck for more than 2 s is discarded.
- Live counters in `/tmp/mb120-usb-ethernet.stats`.
- `sh /data/codex-ssh/usb-ethernet.sh supervise` restart watchdog (10–60 s
  backoff). `enable`/`autostart` start it; `stop`/`disable` stop it first.

Verified so far on the PC only: `-Werror` ARM build; sanitized host
`--selftest`; `--probe-ppp` against a real (WSL) kernel PPP conduit; a fake-driver
watchdog test. On the TV, `--selftest`, `--probe-ppp`, the direct-link checks
and a throughput measurement are still outstanding. Keep the current binary
as a rollback copy.

Build note: Windows refused to execute the toolchain from the project drive
on 2026-11-17 ("Access is denied"). A copy on `C:` worked, passed with
`Build-MB120USBEthernet.ps1 -Compiler <path to copied ...-gcc.exe>`.

## Scope and limitations

This is an IPv4 **direct PC maintenance link**, not a production-performance
network driver. Ethernet negotiates 1 Gbps; raw TCP now measures about
3-5 MiB/s (SSH payload is slower because of the TV's legacy SSH cipher). One USB transmit timeout was observed during extended
testing; TCP recovered and all six 1 MiB checksum checks passed. Keep Wi-Fi as
backup. No internet gateway or Windows connection sharing is configured.

Only the configured peer is an outbound IPv4 destination. IPv6, VLANs,
multiple peers, arbitrary routing and native TV network-menu integration are
not implemented. Do not select the TV's built-in wired `eth0` in its network
menu expecting this separate userspace interface. A USB unplug ends the
process; run `start` again after reattaching. Unplugging only the cable is
handled through link notifications. Changes in the PC's link-local address
require updating both addresses with `start TV_IP PC_IP` after stopping.

Automatic startup is an optional hook in the **existing** maintenance script,
gated by `/data/codex-ssh/usb-ethernet.enabled`. Do not add another shell entry
to AppMgr or restore its old unbounded registration timeout. The previous
maintenance script is saved at
`/data/codex-recovery/2026-10-03/start.sh-before-usb-ethernet`.
