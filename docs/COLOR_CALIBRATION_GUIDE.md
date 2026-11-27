# Vestel MB120 Color Calibration & Blue-Screen Reduction Guide

## Why is the Screen Turning Blue?
In aging LED-backlit LCD TVs (particularly Vestel MB120, Toshiba, JVC, Hitachi, and LG displays manufactured between 2014–2018), white LED backlights are made of high-intensity blue LEDs coated with yellow/green phosphor.

Over years of thermal cycles, this phosphor degrades and flakes away, causing the backlights to emit harsh, cold blue or violet light.

There are two primary ways to counteract this:
1. **Software Launcher Warmth Filter** (built into the Signal TV Launcher, active in UI, screensaver, and games).
2. **Hardware White Balance Calibration** (active TV-wide across **Live TV, HDMI 1, YouTube, and all video sources**).

---

## Method 1: Standard TV Picture Settings (Fastest)

Using your physical TV remote control:
1. Press the **`MENU`** button.
2. Navigate to **`Picture`** and press **`OK`**.
3. Set **`Picture Mode`** to **`Cinema`** or **`Natural`** (avoid `Dynamic` or `Sports`, which boost blue saturation).
4. Navigate to **`Colour Temperature`** (or `Color Temp`).
5. Change it from `Normal` / `Cool` to **`Warm`**.
   - This immediately commands the LCD panel matrix to attenuate blue light and boost red/amber tones across all video inputs.

---

## Method 2: Vestel Factory Service Menu (Deep Hardware Calibration)

To permanently reduce blue drive at the hardware controller level:

### Step 1: Open the Service Menu
1. Turn on the TV to any standard source (e.g. Live TV or HDMI 1).
2. Press **`MENU`** on the remote.
3. While the menu is visible, quickly press the number keys: **`4` `7` `2` `5`**.
4. The **Vestel Service Menu** (blue/gray technical overlay) will appear on screen.

### Step 2: Navigate to White Balance
1. Using the remote arrow keys (`▲` / `▼`), scroll down to **`Picture Settings`** (or **`White Balance`**).
2. Press **`OK`** to enter the sub-menu.

### Step 3: Adjust RGB Gains
You will see the RGB Gain and Offset parameters:
- **`R Gain`** (Red Gain) - Default: `128`
- **`G Gain`** (Green Gain) - Default: `128`
- **`B Gain`** (Blue Gain) - Default: `128`
- **`R Offset`**, **`G Offset`**, **`B Offset`**

### Step 4: Apply Recommended Anti-Blue Settings
To offset degraded phosphor backlights:
- **`B Gain` (Blue Gain)**: Reduce from `128` down to **`70 – 85`** (reduces harsh blue intensity).
- **`R Gain` (Red Gain)**: Increase from `128` up to **`140 – 150`** (adds warmth and natural skin tones).
- **`G Gain` (Green Gain)**: Leave at **`125 – 128`** or adjust slightly if greens look unnatural.
- **`B Offset`**: If dark/black scenes still have a blue glow, reduce `B Offset` from `128` down to **`115 – 120`**.

### Step 5: Save & Exit
1. Press the **`BACK`** or **`RETURN`** key to return to the main Service Menu.
2. Press **`EXIT`** or **`MENU`** to close the Service Menu.
3. The settings are saved directly to `/conf/sqlite_db/settingsDB.db` (`SMHSettings.m_white_balance_level`) and persist across power cycles!

---

## Method 3: Signal TV Launcher Display Warmth Filter

For the Smart TV Launcher, Games, and Screensaver:
1. On the home screen, select the **`Settings`** tile and press **`OK`**.
2. Select **`Display Warmth`** using `▲` / `▼`.
3. Press `◄` / `►` or `OK` to switch between:
   - **`Off`**: Normal color rendering.
   - **`Warm`**: 25% blue attenuation (gentle evening warmth).
   - **`Warmer`**: 50% blue attenuation (optimal for moderate blue backlight wear).
   - **`Warmest`**: 75% blue attenuation (heavy amber filter for severe phosphor degradation).
4. The preference is saved locally and applies instantly without any reboot needed.
