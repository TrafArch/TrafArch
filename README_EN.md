![TrafArch — Every journey counts. A gentle glow ahead.](assets/TrafArch-Banner-3x1-light.svg)

[简体中文](README.md) · [繁體中文](docs/zh-Hant/README.md) · **English**

![Android 8.0+](https://img.shields.io/badge/Android-8.0%2B-3D5A80?style=for-the-badge&logo=android&logoColor=white&labelColor=1E293B) ![Flutter Dart](https://img.shields.io/badge/Flutter-Dart-3D5A80?style=for-the-badge&logo=flutter&logoColor=white&labelColor=1E293B) [![License MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-3D5A80?style=for-the-badge&labelColor=1E293B)](LICENSE) [![Last Commit](https://img.shields.io/github/last-commit/TrafArch/TrafArch?style=for-the-badge&label=Last%20Commit&logo=git&logoColor=white&labelColor=1E293B&color=3D5A80)](https://github.com/TrafArch/TrafArch/commits/main)

[![Google Play download](https://img.shields.io/badge/Google_Play-Download-188038?style=for-the-badge&logo=googleplay&logoColor=white&labelColor=1E293B)][play] [![CNB download][cnb-badge]][cnb] [![GitHub Releases](https://img.shields.io/badge/GitHub-Releases-475569?style=for-the-badge&logo=github&logoColor=white&labelColor=1E293B)][releases]

[Supported cards][cards] · [Changelog](CHANGELOG.md) · [Developer docs](docs/README.md) · [Feedback][feedback]

# TrafArch

**Every journey counts. A gentle glow ahead.**

TrafArch is an open-source Android app that reads transit cards via NFC and helps you keep track of your trips. Hold a card against your phone to check its balance and any available transactions. With route and stop data on your phone, TrafArch can piece individual taps together into bus and metro trips.

Where did you get off last time, and what did the ride cost? Which cities did you explore by metro this year? Save your card history in Wallet to revisit trips, track spending and look back on your year in transit.

> TrafArch 2.x is in beta. It reads physical cards without writing to them. It cannot top up a card, make payments or turn your phone into a pass for fare gates.

<!-- App preview: add redacted screenshots of Home, Trips, Wallet, spending, the annual review and the knowledge base. -->

## Read your first card

1. **Turn on NFC.** Tap **Start reading** on the home screen. Hold your card still against the NFC antenna on your phone until the scan is complete.
2. **Review your trip.** Check your balance and recent transactions. When entry and exit records match, TrafArch combines them into a single trip summary.
3. **Save to Wallet.** Give the card a name and choose a cover image. The next time you scan the card, Wallet merges records it can confirm are duplicates.

Most cards store only a few recent transactions. **Scan your card regularly and save the records to Wallet** before older entries are overwritten.

## What can you do with TrafArch?

### Check balances and transactions

See the card type, issuer, validity dates and balance, along with any available top-ups and purchases. Some ride passes also show how many rides you have left.

One card can hold several balances. For example, Octopus – China T-Union shows its Hong Kong dollar and renminbi balances separately. For Shanghai Public Transportation Cards and Octopus, you can choose whether the displayed balance includes the overdraft allowance.

### Turn individual taps into trips

One metro ride can leave three records: an entry, an exit and a fare deduction. TrafArch links matching records and groups trips by date, showing the city, line, stops, times and fare when available. If TrafArch can identify only the entry or exit station, it shows just that station.

### Organize your cards and look back on the year

Keep separate profiles for your everyday pass and cards collected on your travels. Customize each name and cover, browse trips and spending by card, or open the annual review to see how many trips you saved, how often you traveled by rail and which cities you visited.

Under Settings → Appearance, choose a local background image, adjust its transparency and select None, Mica, Mica Alt or Acrylic for surfaces such as trips and wallet cards. To customize a card, open Change cover, pick a color or enter RGB or HEX values, or choose a photo. Tap Done to save.

### Look up routes and inspect card records

| Feature | What you can see |
| --- | --- |
| Transit knowledge base | Search by city, line, station name or full code. View line colors and transit logos where available. |
| Transit QR codes | Scan with the camera or import an image to inspect a JT/T 1179 transit code. Ordinary payment codes are not supported. |
| Expert mode | Compare trips with card applications, transaction records, terminal IDs and raw responses. |

## Supported cards

| Category | Cards and applications with full or partial support |
| --- | --- |
| Transit standards | China T-Union (TU) and City Union (CU) |
| Local cards in mainland China | Beijing Yikatong, Lingnan Pass, Shenzhen Tong, Wuhan Tong, Suzhou Citizen Card, Chengdu Tianfu Tong and others |
| Hong Kong, China | Octopus and Octopus – China T-Union |
| Macao, China | Macau Pass |
| Japan | Suica |
| Amusement IC arcade cards | For supported Aime, Banapass, e-amusement and NESiCA cards, you can check the brand, view the Access Code when available and save the card to Wallet. |

Detecting a card does not guarantee access to its balance, transactions or stops. What you can read depends on the card version, your phone and the quality of the NFC connection. Octopus, Suica and some arcade cards also require NFC-F.

**[See available fields and known limitations by card →][cards]**

## Installation and updates

Requires **Android 8.0 or later**. To read physical cards, your phone must support NFC and have it turned on.

| Source | Installation and updates |
| --- | --- |
| [Google Play][play] | Install and update through the store. **Check for updates** opens the Google Play listing. |
| [CNB Releases][cnb] | Download the standalone APK from CNB. |
| [GitHub Releases][releases] | Download the standalone APK from GitHub. |

### Update transit data

TrafArch updates transit data independently of the app itself. Once you accept the terms, TrafArch checks for transit data at startup. To check manually, go to **Settings → About TrafArch → Check for transit data updates**.

Once installed, the data works offline. You can still read cards and browse saved records without a connection on first launch, but some routes, station names or icons may be missing.

<details>
<summary>Installing, verifying and updating the standalone edition</summary>

If you are unsure which CPU architecture your phone uses, choose the `Universal` APK. All variants share one [SHA-256 checksum list](docs/CNB.md#现场安装).

The standalone edition checks CNB for updates on a cold start. You can also use **Settings → About TrafArch → Check for updates**. Downloads start only after you confirm. Once verification succeeds, follow the Android prompts to authorize and install the update.

**If an update fails, back up Wallet before uninstalling anything.** Signing certificates may differ between channels, and Android may block an older version. Check the source and version first. The package name is `com.kajolno.TrafArch`.

</details>

## Backups and migration

Open **Settings → Data & backup** to manage your records, or export one card from its details screen.

| Goal | Recommended option |
| --- | --- |
| Move to a new phone or keep your full history | Create a **Full backup** in TrafArch JSON format. Review the import preview before merging. |
| Build a commute spreadsheet | Choose **Export by field** and select dates, lines, stops, amounts or currencies. Reimported entries are saved as separate records. Omitted fields cannot be recovered. |
| Migrate from TU-Reader (行旅录) | In **Import card records**, select the TU-Reader database. Check the source cards and proposed matches before importing. |

Each JSON file is limited to 32 MiB. Export cards separately if needed. Full backups contain raw card data, so keep them private.

[Example JSON](docs/examples/trafarch-records.example.json) · [Fields and archive format](docs/JSON_ARCHIVE_FORMAT.md)

## Privacy and data security

**Your saved trips stay on your device.**

- **On-device processing.** Your phone reads cards, decodes transit QR codes and matches stations locally. Wallet and diagnostic logs are stored on the device. Reading a card does not automatically upload card numbers or trips. You choose where to save exports.
- **Network access.** Checking for and downloading transit data requires an internet connection. Google Play handles store updates. The standalone edition requests a public release manifest from CNB without sending card numbers, trips, logs or device identifiers. Servers can see normal connection information and the requested filenames.
- **Permissions and analytics.** Scanning with the camera requires camera permission. You can change your Firebase Analytics preference at any time under **Settings → Privacy**.

Before first use, review and accept the [End User License Agreement](https://www.trafarch.top/eula.html) and [Privacy Policy](https://www.trafarch.top/privacy.html).

## Frequently asked questions

<details>
<summary>Why does nothing happen when I hold my card against my phone?</summary>

Check that your phone supports NFC and that NFC is on. Remove other cards and metal accessories, then move the card to locate the NFC antenna. For Octopus or Suica, check that your phone also supports NFC-F.

</details>

<details>
<summary>Why do I see a line, code or “Unknown” instead of a station name?</summary>

Check that transit data has been downloaded and enabled. If a station is missing or several stations share the same code, TrafArch keeps the known line or original code rather than guessing.

</details>

<details>
<summary>Why do the numbers of transactions, trip summaries and rides differ?</summary>

One trip may generate entry, exit and fare records. The card can retain different numbers of each. An entry without an exit may mean the exit was overwritten or not read. It doesn’t necessarily mean you’re still in transit.

</details>

<details>
<summary>Why doesn’t the recorded balance match the fare deduction?</summary>

Some cards record the balance before the fare is deducted. TrafArch shows a separate post-trip balance only when it can verify it. For Shanghai and Octopus cards, check **Settings → Card reading & data → Balance and overdraft allowance**.

</details>

<details>
<summary>Can I recover records that are no longer on the card?</summary>

Check Wallet or restore an existing backup if you saved them previously. Records overwritten before you saved them cannot be recovered.

</details>

<details>
<summary>Can I tap my phone to ride after saving a card to Wallet?</summary>

No. Wallet stores a history of card readings, not a working copy of the card. It cannot top up a card, pay fares or open gates.

</details>

## Feedback

Report a failed read, an incorrect station name or another issue through **Settings → Help & support → Feedback**, the [feedback form][feedback] or [email](mailto:support@trafarch.top).

Please include your phone model, Android version, TrafArch version and build number, card type, steps to reproduce, and what you expected versus what happened.

<details>
<summary>How do I share diagnostic logs?</summary>

1. Enable runtime logging under **Settings → Logs**.
2. Reproduce the issue once, then turn logging off.
3. Select the relevant session under **Diagnostic logs**. Review it before exporting or sharing.

**Never post unredacted logs, card images, QR codes or backups publicly.** They can contain card numbers, UIDs, Access Codes, transactions and trip details. Keep raw files out of public issues, group chats and third-party chat services.

</details>

## Development and contributions

TrafArch uses Flutter and Dart for the interface, protocol parsing and archives. Kotlin handles Android platform features such as NFC communication. Start at [lib/main.dart](lib/main.dart).

See the [technical overview](docs/TECH_STACK.md) or learn [how TrafArch selects card applications and reads data using APDUs](docs/APDU.md). You can also ask the `transit` project assistant in the [CNB repository](https://cnb.cool/TrafArch/TrafArch).

Contributions to card support, bug fixes, design and documentation are welcome. Test new card support through the per-application probing entry point, use synthetic or redacted samples and state which findings you verified on physical cards.

<details>
<summary>Development environment and local checks</summary>

The [CNB build environment](.cnb/android.Dockerfile) uses Flutter 3.47.6, Dart 3.13.5 and JDK 17. Documentation and release script checks use Python 3.12.

Run these checks from the repository root. They do not generate an app package:

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
```

TrafArch downloads TU, CU, visual assets and TU bus data separately. These datasets and their release manifests are not in the repository. The Suica station database ships with the app. See [Transit data updates and offline use](docs/CITY_DATABASE_UPDATE.md).

</details>

### Developer documentation

- [Architecture](docs/ARCHITECTURE.md) · [NFC session contract](docs/NATIVE_SESSION_CONTRACT.md) · [2.x design](design.md) · [Archive migrations](docs/MIGRATION.md)
- [City data updates](docs/CITY_DATABASE_UPDATE.md) · [Line icons and sources](docs/LINE_ASSETS.md) · [CNB releases and transit maintenance](docs/CNB.md) · [Contribution guidelines](AGENTS.md)

## Contributors

| Avatar | Contributor | Role |
| :---: | --- | --- |
| <img src="assets/contributors/kajolno.jpg" width="56" alt="kajolno"> | [kajolno](https://github.com/kajolno) | Founder and lead developer |
| <img src="assets/contributors/nightingale0504.jpg" width="56" alt="Nightingale0504"> | [Nightingale0504](https://github.com/Nightingale0504) | Diamond sponsor and lead developer |
| <img src="assets/contributors/makitoid.jpg" width="56" alt="Makitoid"> | [Makitoid](https://makitoid.github.io/) | Lead UI designer for 2.0 and lead developer |
| <img src="assets/contributors/lintianyi.jpg" width="56" alt="林天仪"> | [林天仪](https://github.com/wanghao-create) | Diamond sponsor providing AI inference resources |
| <img src="assets/contributors/mitkimi.jpg" width="56" alt="mitkimi"> | [mitkimi](https://www.mitkimi.com/) | Diamond sponsor and developer of the Macau Pass and Lingnan Pass modules |
| <img src="assets/contributors/daoshige.png" width="56" alt="倒是哥哥BG7LLA"> | 倒是哥哥BG7LLA | Diamond sponsor providing Tencent Cloud EdgeOne |
| <img src="assets/contributors/eyu.jpg" width="56" alt="鳄鱼宝宝"> | 鳄鱼宝宝 | Community contributor and UI advisor for 2.0 |
| <img src="assets/contributors/dearva-profile.jpg" width="56" alt="DearVa"> | [DearVa](https://github.com/DearVa) | All-round developer and UI advisor for 2.0 |

## Acknowledgments

Thank you to kajolno, the original author, to everyone who contributed card support, design and artwork, and to users who shared redacted samples, reported issues and supported the project.

- Route and station data includes [domosekai’s Trip Reader dataset](https://github.com/domosekai/tripreader-data) and [HaoTian22’s community dataset](https://github.com/HaoTian22/tripreader-data). TrafArch organizes both by city and retains the original codes and sources. Both datasets remain under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- Some line colors come from [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette), licensed under GPL v3. [Version and license](third_party/railmapgen_palette/README.md) · [Card brand assets](assets/gallery/BRAND_SOURCES.md)
- For Amusement IC data, see [sources and licenses](third_party/amusement_ic/README.md). See the [bundled Suica manifest](assets/suica/manifest.json) for the offline station database’s provenance and licensing status.
- The floating navigation bar and its drag-to-select interaction draw inspiration from `GoogleBottomNavBar` in [BettBox for Android](https://github.com/appshubcc/Bettbox).

## License

Unless otherwise noted, TrafArch’s own source code, tests and build scripts are licensed under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE). On the [CNB releases page](https://cnb.cool/TrafArch/TrafArch/-/releases), select a version and choose **Source commit** to inspect the corresponding source.

This license does not cover project documentation, transit databases, brand marks, avatars or other assets. See the acknowledgments above and individual notices for third-party code and data licenses.

[play]: https://play.google.com/store/apps/details?id=com.kajolno.TrafArch
[cnb]: https://cnb.cool/TrafArch/TrafArch/-/releases/latest
[releases]: https://github.com/TrafArch/TrafArch/releases
[cards]: SUPPORTEDCARDS.md
[feedback]: https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh
[cnb-badge]: https://img.shields.io/badge/CNB-Download-2563EB?style=for-the-badge&labelColor=1E293B&logo=data:image/svg%2Bxml;base64,PHN2ZyB3aWR0aD0iMzIwIiBoZWlnaHQ9IjMyMCIgdmlld0JveD0iMCAwIDMyMCAzMjAiIGZpbGw9Im5vbmUiIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI%2BCjxwYXRoIGQ9Ik0yMjguOTA2IDQwLjI0MTJDMjI5Ljg4MiAzNy41MTA4IDIyOC45MDYgMzQuMzkwMyAyMjYuNzU5IDMyLjQ0QzIxOS4zNDIgMjYuMDA0IDIwMC43OTkgMTIuMzUxOSAxNzMuMDgyIDEwLjQwMTZDMTQxLjg1MiA4LjA2MTIxIDEyMi41MjggMTYuNDQ3NSAxMTIuNzY5IDIyLjY4ODVDMTA4LjQ3NCAyNS40MTg5IDEwOC4yNzkgMzEuNDY0OSAxMTIuMTgzIDM0LjM5MDNMMTkxLjYyNSA5Ni4yMTQ5QzE5OC42NTIgMTAxLjY3NiAyMDguOTk3IDk4LjU1NTMgMjExLjcyOSA5MC4xNjlMMjI4LjcxMSA0MC4yNDEySDIyOC45MDZaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0zMi45MzgxIDIyMy41NjRDMjkuNjE5OSAyMjUuNzEgMjguMjUzNiAyMjkuODA1IDI5LjIyOTUgMjMzLjUxMUMzMi4xNTczIDI0NC40MzIgNDEuMzMxMiAyNjYuODYxIDY2LjkwMDkgMjg3LjUzNEM5Mi40NzA2IDMwOC4wMTIgMTIyLjcyNSAzMTAuMzUzIDEzNS42MDcgMzA5Ljk2M0MxMzkuNTExIDMwOS45NjMgMTQyLjgyOSAzMDcuNDI3IDE0NCAzMDMuNzIyTDE5NC45NDUgMTQyLjYyN0MxOTguNjUzIDEzMC45MjUgMTg1LjU3NiAxMjEuMTczIDE3NS40MjYgMTI3Ljk5OUwzMi45MzgxIDIyMy41NjRaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik03MC4yMTY5IDUzLjQ5NTVDNjcuNjc5NCA1Mi41MjAzIDY0Ljk0NjggNTIuNzE1MyA2Mi42MDQ1IDUzLjg4NTVDNTMuMjM1NSA1OC45NTYzIDI5LjAzMiA3NC43NTM4IDE2LjU0IDEwNy4zMjRDNi43ODA1NCAxMzIuMjg4IDEwLjA5ODcgMTU5Ljk4MiAxMi44MzE0IDE3My40MzlDMTMuNjEyMSAxNzcuOTI1IDE4LjI5NjcgMTgwLjQ2IDIyLjU5MDggMTc4LjcwNUwxNzUuNDI0IDExOS4wMjZDMTg2LjM1NCAxMTQuNzM1IDE4Ni4zNTQgOTkuMzI3NiAxNzUuNDI0IDk1LjAzNjlMNzAuMjE2OSA1My40OTU1WiIgZmlsbD0iI2ZmZiIvPgo8cGF0aCBkPSJNMjk3LjAzIDE2OC45NjhDMzAxLjUxOSAxNzEuODkzIDMwNy41NyAxNjkuMzU4IDMwOC4zNTEgMTY0LjA5MkMzMTAuMzAzIDE1MC4wNSAzMTIuMDYgMTI1Ljg2NiAzMDQuMDU3IDEwNy4zMzhDMjkzLjMyMSA4Mi45NTkxIDI3NC45NzQgNjcuNzQ2OCAyNjYuMTkgNjEuNzAwOEMyNjMuNDU4IDU5Ljc1MDUgMjU5Ljc0OSA1OS45NDU2IDI1Ny4yMTIgNjIuMjg1OUwyMTguNTY0IDk2LjQxNjJDMjEyLjMxOCAxMDIuMDcyIDIxMi45MDQgMTEyLjAxOSAyMTkuOTMxIDExNi42OTlMMjk3LjAzIDE2OC45NjhaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0xODkuMDg5IDI5OS40MjhDMTg4LjY5OSAzMDMuOTE0IDE5Mi42MDMgMzA3LjgxNCAxOTcuMDkyIDMwNy4yMjlDMjExLjczMSAzMDUuNjY5IDI0MS43OSAyOTkuODE4IDI2NC4yMzcgMjc4LjM2NUMyODYuMDk4IDI1Ny40OTYgMjkzLjMyIDIzMi43MjggMjk1LjI3MiAyMjIuNzgxQzI5NS44NTggMjIwLjA1MSAyOTUuMjcyIDIxNy4zMiAyOTMuNTE1IDIxNS4xNzVMMjI1Ljk4IDEzMS44OTdDMjE4Ljc1OCAxMjIuOTI1IDIwNC4xMTkgMTI3LjQxMSAyMDMuMTQzIDEzOC45MThMMTg5LjA4OSAyOTkuMjMzVjI5OS40MjhaIiBmaWxsPSIjZmZmIi8%2BCjwvc3ZnPgo%3D
