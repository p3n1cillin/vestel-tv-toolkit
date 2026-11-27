# MB120 update strategy

## Factory platform

- Board: Vestel MB120, 1.5 GB profile
- Firmware: V2.41.6.0
- Kernel: Linux 3.10.40, vendor build from 2016
- Factory userland: BusyBox 1.18.4 and glibc 2.18
- Root and vendor filesystems: read-only UBI volumes

The kernel, bootloader, panel timing, tuner drivers, DRM components, browser and
Aurora middleware form one appliance firmware image. They must not be upgraded
as independent Linux packages. A normal distribution upgrade is not supported
and could prevent the TV from booting or driving its panel correctly.

An official complete firmware image can only be evaluated after recording the
exact Toshiba model and part number from the rear label. MB120 identifies a
board family, not a flash-compatible television model.

## Reversible modernization layer

Custom software is installed only on writable storage:

- `/data/codex-runtime`: private static command-line tools
- `/data/codex-ssh`: key-only maintenance access
- `/data/codex-ui`: launcher and its loopback-only web service
- `/conf/browser/starturl.txt`: Internet-button launcher URL

BusyBox 1.31.0 is installed from the official ARMv7 musl-static build. Its
SHA-256 is pinned as
`cd04052b8b6885f75f50b2a280bfcbf849d8710c8e61d369c533acf307eda064`.
It does not replace any factory executable.

## Current security boundary

- SSH accepts only the project key and is bound to the Wi-Fi address.
- SSH password login and TCP forwarding are disabled.
- The launcher/status service listens only on `127.0.0.1`.
- The TV's factory test-tool and browser-debug ports remain available on the
  local network; they are useful during development but prevent treating this
  device as a hardened general-purpose Linux server.
- The TV should remain on a trusted home network or isolated IoT VLAN.

## Before any future firmware flash

1. Record the complete rear-label model and part number.
2. Obtain a model-matched official image from Toshiba/Vestel.
3. Preserve the original software, hardware and language profiles offline.
4. Prepare and test a USB recovery path.
5. Never write MBOOT, panel or profile partitions merely to update utilities.
