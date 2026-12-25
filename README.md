# mac-check

Inspect a second-hand Apple Silicon Mac (M1 and later) before you buy it. One command shows how old it is, how hard it has been used, and whether the battery numbers look tampered with.

The standard report is read-only, needs no `sudo` or installation on the seller's Mac, and takes a few seconds. Intel Macs are not supported.

## Quick start

Run it without installing:

```sh
curl -fsSL https://raw.githubusercontent.com/faridulreza/mac-check/main/mac-check.sh | bash
```

Install it as a `mac-check` command:

```sh
curl -fsSL https://raw.githubusercontent.com/faridulreza/mac-check/main/install.sh | bash
```

Or with `wget` (macOS does not include it by default):

```sh
wget -qO- https://raw.githubusercontent.com/faridulreza/mac-check/main/install.sh | bash
```

The installer uses `/usr/local/bin` if it is writable, otherwise `~/.local/bin`. Set `MAC_CHECK_DIR` to choose another folder. To uninstall, delete the `mac-check` file.

**No internet at the meet-up?** Put `mac-check.sh` on a USB stick and run `bash mac-check.sh`.

## Example

Made-up readings for a Mac whose cycle count was reset:

```text
  MAC-CHECK REPORT  25 Dec 2026, 13:42
  MacBook Air, Apple M2, 8 GB memory, 251.0 GB storage
  ────────────────────────────────────────────────────────────────────────

  STOP: 2 red flags. Do not pay until explained.

  RED FLAGS
    ✗ macOS health (97%) and raw capacity (78%) disagree by 19 points:
      tampered or uncalibrated battery.
    ✗ Only 14 cycles but 78% health: cycle count was probably reset.

  ASK THE SELLER
    ! Battery at 78%: below Apple's 80% service line. Budget for
      replacement.
    ! Only 14 cycles, yet SSD shows heavy use (3100 h, 96 TB written):
      battery replaced, count reset, or always plugged in.

  ────────────────────────────────────────────────────────────────────────

  KEY CHECKS
  Battery          ✗ SUSPICIOUS: signs of tampering or a bad battery
  Display          ✓ Original: matches the factory record
  Locks            ✓ No iCloud lock or company management found
  macOS            ✓ Not modified: readings come from genuine Apple tools

  Condition        ███████████████░░░░░  75/100  unverified, see red flags
  Battery health   ████████████████░░░░  78%  14 cycles
  SSD life left    ██████████████████░░  91%  96.4 TB written
  Age              3.4 years, made 24 Jul 2023
  First used       about Dec 2023, or earlier if it was erased then
  Estimated use    1.7 to 3.4 years, typical for its age

  ────────────────────────────────────────────────────────────────────────
```

The full report continues with the checks that passed and the raw numbers.

## Options

| Command | What it does |
|---|---|
| `mac-check` | Full report. Changes nothing |
| `mac-check --test-hardware` | Guided test of keyboard, screen, speakers, trackpad, camera, mic, Touch ID, hinge and ports |
| `mac-check --battery-test 5` | Adds a 5 minute load test. Unplug the charger first |
| `mac-check --speed-test` | Measures SSD speed. Writes a 1 GB temporary file, then deletes it |
| `mac-check --full` | All three tests above |
| `mac-check --save [folder]` | Also saves the report as a PDF, on the Desktop by default |
| `mac-check --redact` | Hides serial numbers, for sharing the report |
| `sudo mac-check` | Also asks Apple whether a company or school manages the Mac (needs internet) |

To use options without installing: `curl -fsSL <mac-check.sh URL> | bash -s -- --redact`

**Do the load test.** A well-faked battery chip can pass every number check, but a worn battery usually gives itself away under load. Start at 30-60% charge, because even weak batteries look fine when full.

## What it checks

| Trick or problem | How it is caught |
|---|---|
| Cycle count reset | Few cycles, but a worn battery or heavy SSD use |
| Battery capacity reset | Many cycles, but about 100% health |
| Faked health percentage | macOS figure disagrees with raw battery capacity |
| Cycle count rolled back | Battery was last calibrated at a higher cycle than it now claims |
| Rewritten battery chip | Two clocks inside the chip disagree |
| Replaced or wrong battery | Battery's internal clock, serial date or design capacity does not fit the Mac |
| Replaced screen | Display ID differs from the factory record |
| Lying about age | Date inside the Apple factory certificate stored on the Mac |
| Worn or failing SSD | SMART wear, media errors, power-on hours |
| Hidden earlier use | SSD counters survive an erase, and show more use than fits since activation |
| Modified macOS | System Integrity Protection, sealed system volume, tool signatures |
| Locked or company-owned Mac | Activation Lock, device management status, and the company record saved at setup |
| Unstable hardware | Kernel panic logs |
| Missing or dead parts | Detects Wi-Fi, Bluetooth, speakers, microphone, camera, trackpad and Touch ID |

## When a reading is missing

Not every Mac or battery chip provides everything, so mac-check falls back in this order:

| Reading | Order |
|---|---|
| Build date | Factory certificate, factory folder date, factory volume date, then model release month as an upper limit |
| Battery age | Both chip clocks, one clock if it fits the Mac's age, battery serial date, then cycle count against SSD use |
| Battery health | Raw capacity, then the figure macOS shows |
| SSD | Full wear data, then the basic macOS status |

If nothing is left to check, the report says so instead of passing it.

## Limits

- **It gives evidence, not proof.** The factory certificate's date is read, but its signature is not verified. A skilled attacker could defeat these checks.
- **Purchase date is an estimate** based on activation. After a recent erase you only get the manufacture date. Check the serial at [checkcoverage.apple.com](https://checkcoverage.apple.com).
- **An erase clears** crash logs and refreshes the saved company record.
- **Usage estimate is rough.** It assumes 1.5-5 active hours, 20-80 GB written and 1-3 power cycles a day, takes the median, and reports a range. A Mac used for video editing, or one short on memory, will look older than it is.
- **SSD counters can start over** if the storage or logic board is replaced. That is hard on MacBooks, but Mac mini (M4), Mac Studio and Mac Pro have removable modules.
- **Tested on one Mac so far:** a 15" MacBook Air M2 on macOS 27.3. Other models are covered by tests with made-up readings only.
- **Apple SSDs under-report hours.** They appear to count active time only.
- **The condition score is a rule of thumb** for battery, SSD and by-hand tests. It is not an Apple standard.

For the best protection, have the seller erase the Mac in front of you, set it up over Wi-Fi, then run mac-check.

## Privacy

mac-check sends nothing anywhere. The one exception is running it with `sudo`, which makes macOS ask Apple about device management. Reports contain serial numbers unless you use `--redact`.

## Development

macOS has no built-in command for SSD SMART data, so `mac-check.sh` embeds a small compiled helper. Its source is `src/nvme_smart.c`, and you can rebuild it yourself:

```sh
./build.sh       # needs Xcode command line tools
./tests/run.sh   # feeds fake tampered readings to the script
```

Edit the files in `src/`, not `mac-check.sh`, then run `./build.sh`. Reports from other Mac models are welcome as issues; please use `--redact`.

## Related projects

- [Battery Guardian](https://github.com/Dannyjay-hub/Battery-Guardian-for-Mac): deeper battery chip forensics. The battery clock and calibration checks here follow its approach.
- [RonyCohen1997/mac](https://github.com/RonyCohen1997/mac): source of the company record check that needs no `sudo`.
- [MacCheck](https://github.com/andyhuo520/MacCheck): an app with more detailed interactive tests. It inspired the by-hand tests, speed test and PDF report here. Not affiliated, and no code is shared.

## License

[MIT](LICENSE)
