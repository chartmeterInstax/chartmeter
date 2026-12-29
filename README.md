 # ChartMeter — Test A: iPhone EV calibration for instant-film metering

ChartMeter is an iPhone light-meter app in development for instant film (Instax/Polaroid). Before you shoot, it will show which parts of the scene are likely to blow out to white or crush to black on the print.

**Test A** is the first calibration step: how accurately does each iPhone's main camera turn brightness differences into EV differences? We need real measurements from real devices, grouped by camera hardware generation.

Status: beta calibration test (Test A) — testers wanted, see below.

## Testers wanted — most-needed models

| Group | Preferred | Alternative |
|---|---|---|
| 1 | iPhone 12 or 13 | — |
| 2 | iPhone 14 | 13 Pro |
| 3 | iPhone 15 or 16 | 17 |
| 4 | iPhone 15 Pro | 14 Pro |
| 5 | iPhone 17 Pro | 16 Pro |

iOS 16+. SE / mini / Air / e models are out of scope for this round. First round closes **2027-01-31**, or earlier when all groups are filled.

## Two ways to help

- **Full Test A (most wanted):** you have a ColorChecker or similar grayscale chart. Chart readings under 3 lighting conditions (auto + locked white balance) plus the automatic exposure-ladder test. About 15 minutes.
- **Exposure ladder only:** no chart needed. Point the phone at a plain, evenly lit gray wall; the app steps the shutter automatically. Still useful, and you can upgrade to full Test A later.

You also need: a tripod (full test), a computer (Windows or Mac), and a cable. The test app is not on the App Store; it installs by sideloading the unsigned IPA with your own free Apple ID (Sideloadly / SideStore / i4Tools). Full step-by-step guides are included in English, Chinese and Japanese.

## Files in this release

- `ChartMeter-unsigned.ipa` — test app v1.0 (1), bundle ID `com.chartmeter.app`, iOS 16+
- `ChartMeter_Source.zip` and the `source/` folder — the test app's Swift source, open source under the MIT License (see `LICENSE`), so you can verify what it does before sideloading
- `ChartMeter_TestA_Guide_en.pdf` / `_zh.pdf` / `_ja.pdf` — 12-page test guides
- `SHA256SUMS.txt` — checksums for all files above

## Privacy & safety

- **Never send your Apple ID password to anyone, including us.** It only goes into the sideloading tool on your own computer.
- The app requests only camera access (to measure the chart) and photo-library *add* access (to save measurement cards). The published source contains no networking code; results stay on your phone until you export and send the CSV yourself.
- The CSV contains device model, iOS version, ISO/shutter, white balance and patch readings. No photos are included unless you choose to attach a measurement card.
- Sideloaded apps signed with a free Apple ID expire after 7 days. Export your CSV before deleting the app — deleting it removes its local records.

## How to join / send data

Open an issue in this repository with: iPhone model, iOS version, chart (yes/no, which one), computer OS, and which lighting conditions you can do. Attach your CSV files to the issue when done (chart CSV + ladder CSV), plus your chart model and any notes (HDR status, red-box patches, crashes).

No GitHub account? Email **chartmeter@muse.ai** instead, with the same details and CSV attachments.

## Thank-you

Testers who return usable data get the Pro features free when the app launches, and a credit in the app (opt-in).

## License note

The ChartMeter test app source code (the `source/` folder and `ChartMeter_Source.zip`) is open source under the [MIT License](LICENSE). The test guides and other documentation in this repository remain © chen, all rights reserved.  The ChartMeter metering app itself is still in development and is not covered by this license; this test app is a calibration data-collection tool, not the metering app, and is and will remain completely free.
