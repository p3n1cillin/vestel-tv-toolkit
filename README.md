# Vestel TV Toolkit

Give an ageing Vestel-platform smart TV a fast, clean, streaming-stick style
home screen, and make it work properly with a Fire TV Stick. Everything is
reversible: the toolkit only writes to the TV's writable data partitions and
never flashes firmware.

Built and tested on a **Toshiba 49" 4K TV on the Vestel MB120 board**
(firmware V2.41.6.0, Linux 3.10.40, Opera OMI browser = Chrome 44). Other TVs
built on Vestel's platform (sold as Toshiba, Hitachi, JVC, Telefunken, Finlux,
Bush, Luxor, Techwood and others) share the same middleware and browser, so
much of this should carry over, but **only the MB120 has been tested**.

## What it does

- **Signal home screen** (`dist/index.html`): a grid of your Fire TV apps
  shown with each app's own official TV banner, plus HDMI and Live TV
  inputs, a clock and a few settings. It opens automatically about 20 seconds
  after the TV is switched on, and from the remote's Internet button.
- **Fire TV integration**: picking an app opens it on the Fire TV Stick and
  switches the TV to the stick's input. A tiny static ARM ADB client
  (`firetv/mb120_adb.c`) runs on the TV itself, so no PC is needed day to day.
- **Back goes home, Home goes to the Fire TV**: backing out of a Fire TV app
  opened from Signal returns to the Signal home screen. Pressing Home on the
  Fire remote (or the Fire TV button) hands the screen to the stick's own home
  screen and leaves it there. Behind Signal the stick is parked on a silent
  blank screen so its autoplaying trailers aren't heard.
- **Responsive on old hardware**: no animations or shadows during navigation.
  On this browser those added 400-800 ms between a key press and the screen
  updating; without them a frame takes about 20 ms.
- **Maintenance access**: key-only SSH (Dropbear), a private static BusyBox,
  a browser debugging helper and a diagnostics script.
- **USB Ethernet** (experimental): a userspace CDC-ECM bridge for USB network
  adapters the stock kernel has no driver for. See `docs/USB_ETHERNET.md`.

## Is your TV similar?

Signs that your TV runs the same platform:

- Its software menus look like Vestel's (Toshiba/Hitachi/JVC style), and
  *Settings > About* (or the service menu) mentions an `MB1xx` board.
- Its browser (the Internet or Opera app) identifies as Opera with a Chrome 4x
  engine.
- On your network it answers on TCP ports 1986 (middleware commands), 4725
  (browser remote debugging) and 56789 (DIAL).

This toolkit assumes you already have a root shell on your own TV. How you get
one differs between models and firmware versions and is not covered here. On
the tested MB120, `tools/Start-MB120Services.ps1` starts the maintenance
services through the TV's own command service on the local network. Only work
on a TV you own, and keep it on a trusted home network.

## Requirements

- Windows PC with PowerShell 7 and Python 3.10+ (`pip install paramiko
  cryptography`). The scripts are plain Python/PowerShell and port easily.
- Node.js, to run the launcher's regression test.
- Android platform-tools (`adb`) and `pip install androguard pillow`, to copy
  app banners from the Fire TV Stick.
- An ARM cross-compiler (e.g. `arm-linux-gnueabihf-gcc`) to build the TV-side
  ADB client and the USB Ethernet bridge.

## Setup

1. **Configure.** Copy `tv.config.example.json` to `tv.config.json` (kept out
   of Git) and set your TV's Wi-Fi MAC address, home subnet and, once known,
   your Fire TV Stick's address. `TV_HOST` and the other settings can also be
   given as environment variables (see `tools/tv_config.py`).
2. **SSH.** Put a Dropbear server, its host key and your public key in
   `/data/codex-ssh` on the TV (layout in `tools/tv-start.sh`), keep the
   private key at `.secrets/mb120_codex`, and pin the host key fingerprint as
   `ssh_host_key` in `tv.config.json`. Then:

   ```powershell
   .\tools\Start-MB120Services.ps1
   python .\tools\mb120_ssh.py "id; uname -a"
   ```

3. **Private userland.** Installs a checksum-pinned static BusyBox under
   `/data/codex-runtime`, without replacing any factory file:

   ```powershell
   .\tools\Install-MB120Runtime.ps1
   ```

4. **Fire TV Stick.** Enable *ADB debugging* in the stick's developer options,
   then create a key and build the TV-side client:

   ```powershell
   python .\tools\New-MB120AdbKey.py
   .\tools\Build-MB120Adb.ps1
   ```

   Upload the key to `/data/codex-ssh/firetv.adbkey` and the client to
   `/data/codex-runtime/mb120_adb`, write `/data/codex-ssh/firetv.conf` as
   `IP DIAL-UUID`, then run any `mb120_adb` command once with the TV showing
   the stick and accept *Allow USB debugging* (tick *Always allow*).
   Set the stick's HDMI source index in `tv-root/cgi-bin/firetv`
   (`HDMI_INDEX`; on the MB120, HDMI 1-4 are sources 7-10).

5. **App logos.** Copies each installed app's own TV banner into `dist/logos`
   (kept out of Git). Run it again after installing apps:

   ```powershell
   python .\tools\Update-MB120AppLogos.py
   ```

6. **Deploy the home screen.**

   ```powershell
   .\tools\Deploy-MB120Launcher.ps1          # page, CGI scripts, logos, start-up script
   .\tools\Deploy-MB120Launcher.ps1 -UIOnly  # just the page, CGI scripts and logos
   ```

   Each deploy stages and hash-checks the files, backs up the previous
   versions to `/data/codex-recovery/launcher-*`, swaps them in atomically and
   clears the browser's cache so the new page shows.

## Remote control

| Key | Action |
| --- | --- |
| Arrows, OK | Move and open |
| Back | Return to the first app (inside Fire TV apps, Back works as normal) |
| Red / Green / Yellow | Netflix / YouTube / Disney+ |
| Blue | Settings (warmth, clock, screensaver, refresh apps) |
| 1-3, 4, 0 | HDMI 1-3, Fire TV home, Live TV |
| Home (Fire remote) | Fire TV home screen; Internet on the TV remote brings Signal back |

## Layout

| Path | Purpose |
| --- | --- |
| `dist/index.html` | Home screen (ES5 + CSS, 1280x720) |
| `tv-root/cgi-bin/` | TV-side endpoints: `action` (inputs), `firetv` (apps, launch, home, park), `status` |
| `tools/tv-start.sh` | Start-up script on the TV: SSH, web server, watchers, home screen at power-on |
| `tools/firetv-watch.sh` | Tells Fire remote Home (show the Fire TV) from Back out of an app (return to Signal) |
| `firetv/mb120_adb.c` | Minimal ADB-over-TCP client for the TV (RSA auth, shell, DIAL discovery) |
| `tools/mb120_ssh.py` | SSH with the old algorithms Dropbear 2012 needs, pinned to your TV only |
| `tools/mb120_browser.py` | Browser remote-debugging helper: open URLs, screenshots, cache refresh |
| `tools/Diagnose-MB120.ps1` | Health report |
| `tools/preview_launcher.py` | Serves the home screen on your PC with mocked TV endpoints |
| `driver/userspace_ecm/` | USB Ethernet bridge (CDC-ECM over a PPP pty) |
| `docs/` | Platform notes, USB Ethernet findings, recovery records |

## Developing the home screen

```powershell
python .\tools\preview_launcher.py 8091   # then open http://localhost:8091
node .\tools\Test-MB120Launcher.js
```

Keep the page ES5 (the test enforces it) and avoid CSS transitions, shadows
and large blended layers in anything that changes on a key press. Measure on
the TV with `mb120_browser.py --expression` and `requestAnimationFrame`.

## Platform notes

- **Inputs.** Aurora's command port takes `SELECTSOURCE n`: 0 is the tuner,
  1 EXT1, 5 rear AV, 7-10 HDMI 1-4, 11 YPbPr, 12 VGA. The browser stays on top
  after a source change, so the CGI closes it to reveal the picture.
- **Audio.** The browser is drawn over the current source and that source's
  sound keeps playing. That is why the home screen parks the Fire TV Stick.
- **DIAL.** The TV's own Netflix starts through DIAL on port 56789. YouTube
  refuses the TV's built-in app (HTTP 503), so apps run on the stick.
- **Browser cache.** Opera caches the home page heuristically; the deploy
  script clears it through the remote-debugging port.

## Safety

- Only `/data` and the browser start URL in `/conf/browser` are written.
  Factory firmware, profiles, the kernel and drivers are never modified.
- Do not flash firmware or edit hardware/software profiles without a
  model-matched official image and a tested recovery path
  (`docs/UPDATE_STRATEGY.md`).
- The TV's factory command and browser-debugging ports stay open on the LAN.
  Keep the TV on a trusted network or an isolated IoT VLAN.

Not affiliated with Vestel, Toshiba, Amazon or any app vendor. App banners
are copied from your own device at setup time and are not included here.

## Licence

MIT, see `LICENSE`.
