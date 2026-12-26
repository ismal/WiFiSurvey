# WiFi Survey

**Compare Wi-Fi coverage room by room on your Mac.** Track individual radios even when every access point broadcasts the same network name.

![WiFi Survey dashboard showing signal history for three pinned radios and a table of six radios with current, minimum and maximum RSSI](docs/dashboard.png)

*Both screenshots use simulated readings, fictional names and locally administered sample MAC addresses.*

## What you can measure

- **Live signal history.** Pin up to six radios to a five-minute graph. Scan every ten seconds or on demand.
- **Individual access points.** Give each BSSID a memorable name, such as “Loft · 5 GHz”. Filter by name, address or frequency band. Hide unnamed devices and hidden networks independently.
- **Signal range.** Compare current, minimum and maximum RSSI in dBm. Reset the range between rooms without clearing the graph.
- **Room snapshots.** Label a spot and export readings to CSV for comparison in a spreadsheet.

## Build and run

Requires macOS 14 or later, a Wi-Fi interface and the Xcode Command Line Tools. If needed, install the tools with `xcode-select --install`.

From the repository directory, run

```sh
./build.sh
open "WiFi Survey.app"
```

The build script compiles for your Mac’s architecture, signs the app locally and runs the built-in checks. No external Swift packages are required.

On first launch, click **Request access** and allow Location Services. macOS uses this permission to reveal network names and radio identifiers. If the list stays empty, check **System Settings → Privacy & Security → Location Services**, then reopen the app.

## Try a two-room survey

1. Filter by your network name. Click **Add name** beside each radio you recognize and pin the radios you want to compare.
2. In the first room, click **Reset Min/Max**. Wait for several scans. The minimum shows the weakest reading and the maximum shows the strongest. For example, −48 dBm is stronger than −71 dBm.
3. Enter a spot name and click **Record spot**. Repeat in the next room after a fresh scan.
4. Click **Export CSV** before quitting. Each spot captures all radios from the latest scan, including filtered rows. The CSV contains individual readings, not the session minimum and maximum.

Signal strength describes the link between your Mac and a radio. A nearby extender can show a strong signal even when its own connection to the router is weak.

## Compare channels at different spots

![Channels view showing simulated radio overlap and reported busy time](docs/channels.png)

Open **Channels** and pick a band. The list includes channels reported as supported by the Mac and any observed primary channels. A scan can miss radios. An empty row does not guarantee a free channel.

- **Primary** counts radios whose main channel matches the row. **Overlap** also counts radios that may extend into that 20 MHz channel. The estimate uses the advertised width and conventional channel groups. An unknown width defaults to 20 MHz.
- **Strongest signal** shows the strongest overlapping radio, including your own. Hover over the radio list to see names, channels and available widths. Network list filters do not affect these counts.
- **Busy time** is the highest channel utilization advertised in a BSS Load element by a router on that primary channel. This is measured at the router. A dash means no report was available. The Mac does not directly measure airtime here.

Use **Record spot** in the live view at each proposed access point location. Switch between saved readings in the **View** menu. Compare overlap and busy time alongside signal strength in the rooms you want to cover. CSV exports include each radio’s reported width and busy percentage when available.

## Privacy and storage

Scanning uses CoreWLAN. WiFi Survey does not collect GPS coordinates or upload scan results. Device names and checkbox preferences stay in local macOS settings. Graph history, signal ranges and recorded spots last for the current session.

**Review exports before sharing.** CSV files include nearby network names, BSSIDs, device labels and spot names. The repository ignores CSV files and compiled app bundles by default.
