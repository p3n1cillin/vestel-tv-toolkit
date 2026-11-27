# USB Ethernet on this MB120

Update (2026-11-17): **bridge throughput/robustness revision deployed and
verified on the TV** (direct PC link, cable still on the PC). Installed binary
SHA-256 `77ac19f25eb496a763381862fc2afc770e31020e8a6ab40721a43eaa8ca99b0a`.
On-TV `--selftest` and `--probe-ppp` passed. Raw TCP over the cable, measured
with `tools/mb120_link_test.py` (SHA-256 checked both ways):

| Direction | Previous binary (8 MiB) | New binary (2 x 16 MiB) |
|---|---|---|
| TV -> PC | 2.84 MiB/s | 4.17-5.25 MiB/s |
| PC -> TV | 2.08 MiB/s | 2.87-3.58 MiB/s |

About 70,000 frames each way with zero TX drops, stalls or RX errors. Killing
the bridge process made the new watchdog restart it within 16 s; cable ping
and cable SSH passed afterwards. A full TV reboot has **not** been repeated
with this revision. Previous binary and helper are saved in
`/data/codex-recovery/usb-ethernet-20261117/`. To roll back over Wi-Fi SSH:
stop, copy `mb120_ecm.c4308a91` back to `/data/codex-runtime/mb120_ecm` and
the saved `usb-ethernet.sh` to `/data/codex-ssh/`, then `start`. Router mode
is still untested.

Follow-up the same day: after a reboot the bridge autostarted (cable SSH back
27 s after power-on) with its watchdog running. With a backgrounded Netflix
stopped, the installed binary measured 5.1-5.4 MiB/s TV -> PC and 4.0-4.1 MiB/s
PC -> TV. The bridge itself used ~14% CPU with ~29% of the CPU idle, so it is
not CPU-bound. An experiment batching received frames into one pseudo-terminal
write per loop pass showed no gain over four runs (noise about +/-20%) and was
reverted; the source again rebuilds to the installed hash.
Changes, in `driver/userspace_ecm/` and `tools/mb120-usb-ethernet.sh`:

- Table-driven PPP FCS and single-pass framing: about 3.3x faster
  encode+decode on the PC (82 to 270 MB/s, x86 host benchmark; ARM gain unmeasured).
- Only `0x7e`/`0x7d` are escaped towards the kernel (receive asyncmap is 0),
  and the channel's transmit asyncmap is set to 0, so the kernel no longer
  escapes control characters either.
- `ppp0` txqueuelen raised from PPP's default of 3 to 500 (warning only on failure).
- 8 receive URBs stay queued (16 KiB each). Transient USB errors are counted
  and resubmitted; the bridge stops only on device-gone/shutdown/kill
  statuses or more than 50 consecutive errors.
- Transmit is asynchronous: 16 URBs in flight instead of a blocking 1 s bulk
  write that also stalled receive. When all 16 are busy it waits ≤50 ms, then
  drops and counts the frame. A transmit pending >2 s is discarded as a stall.
- Counters every 5 s in `/tmp/mb120-usb-ethernet.stats` (link, speed, frames,
  drops, stalls, errors, mode). The file is removed on exit.
- `usb-ethernet.sh supervise`: a restart watchdog with 10–60 s backoff, started by
  `enable` and `autostart` and stopped by `stop`/`disable`. Boot/watchdog
  restarts in router mode no longer delete the boot marker. A second
  `lan-route.sh` is never spawned.

Verification done: `-Werror` ARM cross-build. The host build with ASan/UBSan
passed `--selftest`, including table-vs-bitwise FCS and 500 random chunked
roundtrips. In WSL, `--probe-ppp` passed as root against a real kernel PPP
conduit with the new framing and ioctls. A watchdog behaviour test used a
fake driver (10 checks). Still required on the TV: run `--selftest` and
`--probe-ppp`, then the direct-link ping/SSH and checksum transfers, then
measure throughput against the 0.4–0.7 MiB/s baseline. Only then replace the
installed binary, keeping the old one for rollback.

Update (2026-10-03): **USB Ethernet now carries a working direct PC link**
through a userspace CDC-ECM bridge. Cable-only ping and pinned-key SSH passed.
The TV is `169.254.62.61`; the PC's dedicated Ethernet port retains its
existing `169.254.62.60` address. The adapter negotiates 1 Gbps; actual tested
SSH payload rate is about 0.4–0.7 MiB/s. Three 1 MiB downloads and three 1 MiB
uploads passed checksum checks. The user confirmed the remote remains working.
The bridge was stopped and restarted cleanly, restoring configuration 2 on
stop and activating ECM configuration 3 on start. Automatic boot recovery also
passed: cable SSH returned about 27 seconds after reboot. Wi-Fi at
`192.168.0.120` remains the internet/default route.

See `../driver/userspace_ecm/README.md` for implementation, tested limitations
and start/stop instructions. This is not a native vendor network driver, a
Windows internet-sharing setup, or a 1 Gbps throughput claim. No PC network
configuration was changed: an attempted temporary address addition was denied
by Windows, and the existing link-local address was used instead.

No candidate kernel module was loaded. The two unused `.ko` files remain
recoverable under `/data/codex-recovery/2026-10-03/`. The settings-database and
remote-control startup repairs are recorded in `RECOVERY_2026-10-03.md`.

## Working userspace route

`driver/userspace_ecm/mb120_ecm.c` uses the kernel's stable USB filesystem
API for CDC-ECM control requests and asynchronous receive/notification URBs.
The TV lacks TUN/TAP, but its factory PPP generic/asynchronous drivers work.
A local pseudo-terminal PPP channel creates `ppp0` inside the factory kernel;
the bridge translates ARP/Ethernet/IPv4 and internal PPP framing. A diagnostic
IPv4 echo successfully traversed the factory PPP RX/TX path before the USB
bridge was tested. The external PC sees normal Ethernet, not a PPP session.

The adapter was already attached when this investigation resumed, in unbound
NCM configuration 2. Changing it to its advertised ECM configuration 3 and
activating the data alternate/packet filter produced link and Ethernet frames
without a reset. The installed userspace binary's SHA-256 is
`c4308a91731ffba02b968b1c6b6d273d20f4003c6a72df7c38114e441933e151`.
One USB transmit timeout occurred during extended testing; TCP recovered and
all transfer checks passed. This remains a maintenance-link prototype.

The optional boot hook is in the **existing** `tools/tv-start.sh` maintenance
script, gated by `/data/codex-ssh/usb-ethernet.enabled`. It does not add a shell
service to AppMgr or change the bounded startup timeout. The old maintenance
script is saved at
`/data/codex-recovery/2026-10-03/start.sh-before-usb-ethernet`.

The first reboot test exposed a missing USB device-node race. The helper now
creates an identity-checked private character node under `/data/codex-runtime`
when the factory hotplug system has not yet created its normal node. The
observed private node is `usbfs-7-2`, major/minor `189:769`, matching the
adapter's sysfs device number. Boot initialization is backgrounded and retries
briefly, outside AppMgr's lifetime. The second reboot automatically restored
the direct link, pinned SSH and ping with zero loss in the three-packet check.

```powershell
python .\tools\mb120_ssh.py --host 169.254.62.61 --source-address 169.254.62.60
.\tools\Start-MB120USBEthernet.ps1
```

The explicit source address avoids the PC's competing Tailscale link-local
route. `-Stop` on the startup helper disables boot startup and stops the bridge.
No default route, firmware partition, profile, kernel or driver module was
changed. Do not select native wired `eth0` in the TV menu expecting this
separate `ppp0` connection. Internet over the cable would need a separate PC
gateway/sharing setup; internet currently still uses Wi-Fi.

## Previous state and experiments

An opt-in router mode is now prepared in `driver/userspace_ecm/lan.h`; it is
not installed/activated or router-tested. See `ALWAYS_ON_NETWORK.md`. The
verified direct-link binary and boot setup described above remain the TV's
last known installed state.

Status (2026-09-27): **USB Ethernet is not operational**. No experimental
driver starts at boot. After the latest in-memory driver test, the TV has not
yet reappeared on its last known Wi-Fi address and the PC port has no physical
carrier. Check the TV's screen and restore normal operation before any more
driver tests. A temporary `ax_usb_nic_poll.ko` may remain in
`/data/codex-runtime`; it is not configured to load at boot.

After a user restart, a photo showed the TV's standard "no signal for a long
time" standby notice, but the remote was not responding. A fresh scan of the
PC's `192.168.0.0/24` subnet found neither the TV's known Wi-Fi MAC address
nor its SSH service, and the PC's directly connected Ethernet port still had
no carrier. The alert alone does not establish a kernel crash. Recovery of
normal TV controls and Wi-Fi should be confirmed before any further module
load. If needed, disconnect the USB-Ethernet adapter while the TV is powered
off to isolate it from the control problem.

## Live test results (2026-09-27)

The corrected minimal compatibility probe loaded and unloaded cleanly in RAM.
The generic `usbnet.ko` also loaded without the adapter binding. These tests
only establish limited module-loader compatibility, not a safe network ABI.

The adapter has three USB configurations: 1 is vendor-specific ASIX, 2 is
CDC-NCM (its default after reboot), and 3 is CDC-ECM. The generic 3.10.40
`cdc_ncm.ko` loaded and unloaded while the adapter was deauthorized, but the
TV reset when it bound to the authorized adapter. The generic
`ax88179_178a.ko` also loaded while the adapter was deauthorized, then reset
the TV when loaded with configuration 1 active. Neither produced a usable
network interface.

I also compiled [ASIX's official driver](https://github.com/ASIXElectronics/asix-usb-nic-linux-driver),
which identifies `0b95:1790` with `bcdDevice 0x0200` as AX88179B/A. Its
`ax_usb_nic.ko` loaded while the adapter was deauthorized, but the TV reset
after the adapter was reauthorized and probed using the first generic
configuration. I then compared Vestel's available MB120 `3.10.23` config with
the generic build. The generic build had `CONFIG_NET_NS=y` and no
`CONFIG_WIRELESS_EXT`, while Vestel's config disables namespaces and enables
wireless extensions. Those options alter `struct net_device`. With that layout
corrected, the official ASIX driver bound to USB configuration 1 and created
`eth2`; its MAC was `9c:69:d3:41:01:38`. However, `ip link set eth2 up` reset
the TV. The PC briefly reported a 1 Gbps physical link, but no IP traffic was
established. Earlier resets recovered automatically; the latest one has not
yet been verified to recover. No crash trace survived in `dmesg`; this image
has no `/sys/fs/pstore`.

Further staged testing found another `struct net_device` layout mismatch:
the generic build put its transmit-queue pointer at offset `0x200`, while the
running kernel's pointer was at `0x1c0`. Disabling `CONFIG_RPS` and
`CONFIG_XPS` in the diagnostic build aligned that field. With the official
ASIX driver's interrupt-URB submission suppressed, `eth2` could be brought
up without an immediate reset, but there was still no carrier or usable data
path. The normal interrupt path reset the TV. Enabling the driver's polling
alternative also reset it, even with polling's PHY and link handling skipped.
This suggests an additional kernel ABI or callback incompatibility; it is not
proof of one particular cause. A minimal delayed-work probe has been built
locally to isolate scheduling compatibility, but **has not been loaded**.

This is strong evidence that compiling against generic Linux 3.10.40 headers
is insufficient for the customised Vestel kernel, even when `vermagic`,
`struct module` size, and exported symbol names match. Correcting two
network-structure options allowed binding, but did not make interface startup
safe. Do not install any candidate at startup. A
supported next attempt requires the exact TV kernel source/configuration and
toolchain, a matching vendor module bundle, or access to a serial console for
a captured crash trace. The [ASIX product guidance](https://www.asix.com.tw/en/product/USBEthernet/Super-Speed_USB_Ethernet/AX88179B)
also calls for building against the target platform's kernel source.

## Build attempt (2026-09-27)

I compiled `usbnet.ko`, `cdc_ncm.ko`, and `ax88179_178a.ko` locally from
[official Linux 3.10.40 source](https://cdn.kernel.org/pub/linux/kernel/v3.x/linux-3.10.40.tar.xz).
The ignored outputs are in `.runtime-cache/driver-candidates/`. The official
ASIX checkout and local build are in `.runtime-cache/asix-official/`. **These
are research artifacts, not installable drivers. Do not copy or load them on
the TV.**

Evidence from a minimal module-loader probe:

- The first build had the same `3.10.40 SMP preempt mod_unload ARMv7` version
  string but used Thumb relocations. The TV rejected it with `unknown
  relocation: 10`.
- An ARM-mode build removed that relocation, but loading the probe immediately
  reset the TV. It recovered automatically; SSH and the launcher were checked
  after reboot. The probe file was removed from the TV.
- The generic build's `struct module` section was `0x13c` bytes, versus
  `0x15c` in a factory module. Matching the available Vestel 3.10.23 tracing
  settings produced the same `0x15c` section size and init/exit offsets. The
  resulting probe loaded cleanly, but network-driver probing still reset the
  TV; the remaining ABI mismatch has not been identified.
- The three driver candidates compile for ARMv7, use the factory module's
  `0x15c` section size, and their required symbol names appear in the running
  kernel, loaded `usbcore`, or the candidate modules. Symbol names and one
  structure size are insufficient to prove ABI compatibility.

Vestel's [source hub](https://vosshub.com/) offers an MB120 archive labeled
`3.10.23` with a G6 configuration, but this TV runs `3.10.40`. That archive
also omits the referenced `drivers/mstar2` tree and `mpatch` generator, so it
cannot build this TV's kernel. The source-hub TLS certificate was expired at
the time of inspection; the archive was used for local research only.

## What the TV reports

- USB device: `0b95:1790`, `bcdDevice 0200` (ASIX AX88179B/AX88179A).
- Active USB configuration: 2. Interfaces `7-1:2.0` and `7-1:2.1` expose
  CDC-NCM control/data classes (`02/0d/00` and `0a/00/01`). Neither is bound
  to a driver.
- Only `eth0` (factory built-in Ethernet, no carrier) and `eth1` (Wi-Fi) appear
  in `/proc/net/dev`. No interface appears for the USB adapter.
- `/sys/bus/usb/drivers` has no ASIX, `usbnet`, or `cdc_ncm` driver.
- No `ax88179_178a.ko`, `usbnet.ko`, or `cdc_ncm.ko` was found on the TV.
  `/vendor/scripts/usbnet-start` references other USB-network modules, but
  those module files are absent too.
- Kernel: `3.10.40` ARMv7, `SMP preempt mod_unload`; no on-device kernel
  headers, build tree, or saved kernel configuration was found. A read-only
  copy of the kernel partition did not reveal an embedded kernel config.

## Driver path

ASIX publishes [AX88179B Linux driver source](https://github.com/ASIXElectronics/asix-usb-nic-linux-driver),
but it must be built against the **running kernel**. A generic prebuilt module
or a driver built against another `3.10.40` image is not a safe match for this
appliance. A CDC-NCM module has the same kernel-build requirement. Do not
flash generic TV firmware or force-load an incompatible module to solve this.

To pursue this particular adapter, obtain the exact MB120 `3.10.40` kernel
source, configuration and toolchain (or a demonstrably compatible module
bundle) for this TV firmware, then build the ASIX or CDC-NCM driver against
that tree. A serial-console crash trace would also help identify the failing
kernel interface. Make no boot-time changes until link and reboot recovery
have been verified.

Once normal operation returns, the project tools can discover the TV by its
Wi-Fi MAC address and verify the pinned SSH host key before connecting.
