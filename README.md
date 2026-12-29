# LidStats

LidStats is a native macOS menu bar app for Apple Silicon MacBooks. It shows CPU, system power, network, thermal, and memory pressure readings, can keep a MacBook awake with the lid closed, and can run the fans on a quieter or cooler profile than macOS.

## Why I built it

I wanted something like MenuMeters with the stats I actually look at: CPU usage, upload and download speeds, and power draw. I also use my laptop to watch my coding agents from afar. Every so often someone would close the lid without knowing I still needed the machine running. I built LidStats to solve both problems from one spot in the menu bar.

I still prefer leaving the lid open whenever practical because a MacBook doing sustained work can heat up more easily with the lid closed.

## Closed-lid safety

**Keeping your MacBook awake with the lid closed is not advisable. Use LidStats at your own risk.** Leave the lid open when practical, keep the Mac on a hard, ventilated surface, and end the keep-awake session before putting it in a bag or any enclosed space.

LidStats attempts to switch to Low Power Mode when the lid closes and end the keep-awake session if macOS reports critical heat. Ending the session attempts to restore normal sleep. These measures **do not guarantee** that the Mac will cool down, sleep, shut down, or avoid damage. Damage caused by operation outside Apple’s published guidelines may be excluded from warranty coverage. [Apple’s Mac temperature guidance](https://support.apple.com/en-ie/102336) · [Apple’s warranty terms](https://www.apple.com/legal/warranty/)

## Install or build

When a signed release is available, download `LidStats.pkg` from the project’s GitHub Releases. End any active session before running the installer. If LidStats is open, the installer quits it and reopens it when it finishes. The package installs the app in Applications, sets up the helper for the signed-in account, and opens LidStats.

### Build from source

LidStats targets Apple Silicon MacBooks with macOS 13 or later. Building requires Xcode or the Command Line Tools. Keep-awake sessions require a Mac that reports its lid state and exposes an adapter energy mode.

Run these commands from the project directory:

```sh
./build.sh
open LidStats.app
```

CPU, system power, network, and thermal readings work without the power helper. To use closed-lid keep-awake and lid activity history, install the helper separately:

```sh
./setup-helper.sh install --local-development
```

Quit and reopen LidStats after installing the helper if you want it to offer a session on launch. The installer asks for administrator authentication. It installs a root-owned executable in `/Library/PrivilegedHelperTools` and registers a system LaunchDaemon. Local development mode permits requests from processes running as the installing account. See [Security and privacy](SECURITY.md) for what the helper can do and what it stores.

## Menu bar readings

| Stat | What it shows |
| --- | --- |
| **CPU** | Total utilization and a thin vertical bar that fills with load. |
| **CHG / SYS** | Charger input and total system draw in watts, read from the SMC power sensors about once a second, with the battery gauge as a fallback. Both numbers turn green when input exceeds system draw and red when system draw exceeds input. With the charger connected, they turn orange once the two stay within 10 W of each other for 10 seconds, which is common near full charge under load. Red with the charger connected means the charger can’t keep up and the battery covers the difference. On battery, CHG reads 0 W. Hover for the charger rating and battery flow. |
| **↑ / ↓** | Upload and download rates across active Wi-Fi and Ethernet interfaces. To save space, the menu bar shortens the units: **B**, **K**, **M**, and **G** stand for B/s, KB/s, MB/s, and GB/s. These are bytes, not bits. Hover for the full units. |
| **HEAT** | The current macOS thermal pressure. It appears only at Fair or higher and stays hidden while the state is OK. Hover over the stats to read the full state name. |
| **MEM** | The kernel’s memory pressure level, the same one Activity Monitor graphs. It appears only at **High** or **Crit** and stays hidden while memory pressure is normal. |

| HEAT | macOS thermal state | What it means |
| --- | --- | --- |
| **OK** | Nominal | Thermal pressure is within normal limits. |
| **Fair** | Fair | Thermal pressure is slightly elevated. macOS may reduce background work. |
| **High** | Serious | macOS takes steps to cool the system that reduce performance. |
| **Crit** | Critical | Heat is significantly affecting performance. LidStats ends an active session when macOS reports this state. |
| **—** | Unknown | LidStats couldn’t identify the thermal state. |

Thermal pressure describes the system’s response to heat. It doesn’t measure temperature or quantify the slowdown. [Apple’s thermal state documentation](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum)

Hover over the stats for a larger panel with one reading per line, including CPU and GPU temperatures, fan speeds, and the fan mode.

To save energy, LidStats stops updating the stats while the display is asleep, and reads the temperature and fan sensors only while the hover panel is open or VoiceOver is on.

Open **Settings…** to show, hide, recolor, or reorder each stat, and to pick the System Power colors for when CHG is higher, SYS is higher, or the two are close. Adjacent network rates stack by default. Turn off **Stack upload and download** to display them side by side. To make the stats easier to read:

- **Menu bar text size** sets **Standard**, **Large** (the default), or **Extra Large**, up to the height of the menu bar. The hover panel follows the same size.
- **Width** picks **Condensed** (the default), **Standard**, or **Compressed** letterforms. Narrower text keeps larger sizes from taking too much menu bar space.
- **High-contrast text** draws the stats in plain white or black and shows their colors as thin strips beside them. It is always on while macOS **Increase Contrast** is enabled.

## Fan control

On Apple Silicon Macs with fans, the **Fans** menu shows each fan's speed and the hottest CPU or GPU temperature, and switches between these modes. Fan control requires the current helper. Macs without fans, such as the MacBook Air, don't show the menu.

| Mode | What it does |
| --- | --- |
| **macOS Automatic** | macOS manages the fans. This is the default. |
| **Quiet** | Holds the fans at minimum until the hottest CPU or GPU sensor passes 95 °C, then ramps up to 60% of their range by 104 °C. At 105 °C it hands control back to macOS until temperatures stay below 95 °C for at least a minute. Expect the chip to throttle sooner under sustained load. |
| **Cool** | Leaves the fans to macOS while macOS reports normal thermal pressure. From **Fair** pressure up, it ramps from 50 °C to full speed at 95 °C, and returns control to macOS after 30 seconds back at normal. |
| **Max** | Runs the fans at full speed. |

The helper changes fan speed at most every 10 seconds, using the average temperature over that time, so the fans don't audibly hunt. Each fan runs at the same share of its own speed range. It returns the fans to macOS automatic control whenever a sensor or fan write fails, when the helper stops, and when it starts up, so a crash doesn't leave them at a fixed speed. The chip's own thermal protection keeps working in every mode.

## Keep-awake sessions

- Every session requires confirmation. With **Ask to Keep Awake on Launch** enabled, LidStats offers an indefinite session when the current helper is ready, the lid is open, and the Mac is plugged in or above the battery cutoff. Choose **Not Now** to skip it, or select **Don’t ask when LidStats opens** to turn the offer off. To start manually, choose **Keep Awake** or **Start With Timer**, then confirm **Start Session**.
- A slow rainbow gradient travels around the stats while a session is active. The moving highlight thickens the outline as it passes. The gradient stays still when macOS Reduce Motion is enabled. A dashed outline means LidStats can’t confirm the session state. If you hide all stats, a filled bolt indicates an active session. Choose **End Session** to restore normal sleep. The helper can keep a session running after you quit the menu bar app.
- After the lid closes, LidStats requests display sleep and switches the active energy profile to Low Power Mode when supported. Reopening the lid ends the session and attempts to restore the previous power settings. LidStats shows a recap with the time closed, estimated Low Power Mode time, available battery readings, and detected sleep. Use **Done** to dismiss it or **Start New Session** to open the usual safety confirmation.
- A session also ends on timer expiry, macOS reporting critical heat, or the battery reaching its cutoff while unplugged. The cutoff defaults to 10% and is adjustable from 5% to 100%. At the cutoff, LidStats restores normal sleep and asks macOS to sleep immediately if the lid is closed. On restart, the helper attempts to restore settings from the previous session.
- **Activity History…** shows up to 12 recent lid closures during sessions. It includes observed close and reopen times, available battery readings, measured Low Power Mode time, interruptions, and display-sleep failures. Low Power Mode time is estimated from periodic readings while the Mac is awake. Its system sleep check covers the interval between the recorded lid observations.

**Start at Login** and **Ask to Keep Awake on Launch** are separate under **Settings…**. You can launch the menu bar stats at login without a session prompt.

Before relying on a closed-lid run, try it with a short workload that writes timestamped output. Read the [closed-lid safety warning](#closed-lid-safety) first.

## Upgrade or remove the helper

End the current session and quit the app before upgrading or uninstalling. For a local build, run:

```sh
./build.sh
./setup-helper.sh upgrade --local-development
open LidStats.app
```

The upgrade preserves the recovery journal. If an upgrade is interrupted, rerun the setup command so it can recover the previous installation before retrying.

To upgrade a packaged installation, end any active session and run the newer `.pkg`. To uninstall the helper from a packaged installation, run:

```sh
/Applications/LidStats.app/Contents/Resources/setup-helper.sh uninstall
```

From a source checkout, use `./setup-helper.sh uninstall`. This keeps the saved battery cutoff and activity history for a future install. Add `--purge-data` to delete helper data after normal sleep settings have been restored. Turn off **Start at Login** in Settings if you also want to remove the app from your login items.

If LidStats offers **Restore Normal Sleep…**, use it to re-enable sleep when the helper can’t read its recovery journal. Check your energy mode afterward because the damaged journal may no longer contain the previous setting.

## Contributing and license

See [Contributing](CONTRIBUTING.md) for the code layout, verification steps, and Developer ID builds. See [Security and privacy](SECURITY.md) for reporting sensitive issues.

LidStats is available under the [MIT License](LICENSE).
