![TrafArch banner](assets/TrafArch-Banner-3x1-light.svg)

[简体中文](README.md) · [English](README_EN.md)

[![Last Commit](https://img.shields.io/github/last-commit/TrafArch/TrafArch?style=for-the-badge&label=Last%20Commit&logo=git&logoColor=white&labelColor=1E293B&color=2563EB)](https://github.com/TrafArch/TrafArch/commits/main)
[![Tech Stack Flutter](https://img.shields.io/badge/Tech%20Stack-Flutter-027DFD?style=for-the-badge&labelColor=1E293B&logo=flutter&logoColor=white)](https://flutter.dev)
[![Source code license MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-3D5A80?style=for-the-badge&labelColor=1E293B)](LICENSE)
[![Download for Android](https://img.shields.io/badge/Download-Android-15803D?style=for-the-badge&labelColor=1E293B&logo=android&logoColor=white)](https://cnb.cool/TrafArch/TrafArch/-/releases/latest)
[![GitHub Releases](https://img.shields.io/badge/GitHub-Releases-181717?style=for-the-badge&labelColor=57606A&logo=github&logoColor=white)](https://github.com/TrafArch/TrafArch/releases)
[![Supported Cards](https://img.shields.io/badge/Supported-Cards-3D5A80?style=for-the-badge&labelColor=1E293B)](SUPPORTEDCARDS.md)
[![Changelog](https://img.shields.io/badge/Changelog-CHANGELOG-3D5A80?style=for-the-badge&labelColor=1E293B)](CHANGELOG.md)
[![Docs](https://img.shields.io/badge/Docs-docs-3D5A80?style=for-the-badge&labelColor=1E293B)](docs/README.md)

# TrafArch

**Where did you tap in, where did you tap out, and how much did you pay?**

Tap **Start reading** on the home screen and hold your transit card against an Android phone. TrafArch reads the balance and transactions the card exposes, then uses line and station data downloaded to your phone to organize the records into trips. Save a card to your wallet to review its history, track spending, or export your travel data.

> [!IMPORTANT]
> TrafArch 2.x is currently in **Beta** and still being polished, so you may run into rough edges or bugs. Feedback is always welcome.

> [!NOTE]
> Requires Android 8.0 or later. Reading physical cards needs a phone with NFC enabled, plus NFC-F for cards such as Octopus and Suica. TrafArch only reads and displays card information; it does not support top-ups, payments, writing to cards, or tapping through fare gates with a phone.

## Download

<a href="https://cnb.cool/TrafArch/TrafArch/-/releases/latest"><img src=".github/assets/cnb-release-qr.png" width="147" height="147" alt="Scan with your phone to open TrafArch's latest release page on CNB"></a>

Scan the QR code above with your phone, or open the [latest CNB release page](https://cnb.cool/TrafArch/TrafArch/-/releases/latest) and pick the build for your device (choose `Universal` if you're not sure). Builds are also available on [GitHub Releases](https://github.com/TrafArch/TrafArch/releases). All four packages share one [SHA256 checksum list](docs/CNB.md#现场安装).

## Features

### Reading cards and trips

| What you want to do | Where to go |
| --- | --- |
| Read a card | **Home**（首页）— hold a card to your phone to read its balance and recent trips. Whether cards such as Shanghai Public Transport Card or Octopus count their overdraft allowance in the displayed balance can be adjusted separately in Settings. |
| Scan a QR code | **Home**（首页）— import a JT/T 1179 transit QR code image from your gallery and inspect the decoded fields. |
| Review trips | **Trips**（行程）— organized by date; entry and exit records that can confirm each other are combined into a single ticket. |
| Manage cards | **Wallet**（卡包）— view spending, trips, card type, and more for each saved card. |
| Inspect raw details | **Expert**（专家）— view card applications, transaction details, terminal IDs, and raw responses. |
| Look up lines and stations | After downloading the reference data, search the on-device **Knowledge Base**（知识库）by city, line, station name, or full code. |

### Supported cards

A single physical card can hold Transit Union (TU), City Union (CU), and local wallet applications at the same time. TrafArch reads each application separately and keeps its own currency and source. For example, with an Octopus China T-Union card, the HKD wallet and the CNY balance on the Transit Union side are shown separately. Beyond the common standards, the project also adapts selected local products from Beijing, Lingnan Tong, Shenzhen Tong, Wuhan Tong, Tianfu Tong, Suzhou, Macau Pass, Suica, and more.

Which fields can actually be read depends on the card version, the phone, and that particular read. See [supported cards and limitations](SUPPORTEDCARDS.md) for details.

### Backup, switching phones, and export

Import or export card records under **Settings → Data & Backup**（设置 → 数据与备份）, or export a single card from its detail page.

| Use case | What to choose and what you get |
| --- | --- |
| Moving to a new phone or keeping full history | Choose **Full Backup**（完整备份） to create a TrafArch JSON file. When importing, review the preview before confirming the merge. Backups contain raw card data, so store them safely. |
| Building your own commute sheet | Choose **Export by field**（按字段导出） and tick only the date, line, station, fare, or currency you need. Re-importing saves these as standalone records, and any data you didn't export cannot be recovered. [Example JSON](docs/examples/trafarch-records.example.json) · [Field reference](docs/JSON_ARCHIVE_FORMAT.md) |
| Migrating from TU-Reader（行旅录） | Choose **Import card records**（导入卡片记录）, pick the TU-Reader database, check the source cards and matched results, then confirm the import. |

> [!NOTE]
> A single JSON file is capped at 32 MiB; if you have more data, export card by card. **If an in-place update fails, back up first instead of uninstalling** — a different signing key or a lower Android version code can both cause installation to fail. The application ID is `com.kajolno.TrafArch`.

## FAQ

**Why don't record counts, ticket counts, and ride counts match?**

A card may only keep the most recent entries for fare transactions and for ride processes, and each has its own limit. One subway ride can leave separate entry, exit, and wallet-deduction records, with three records mapping to one ticket. When you tap a card multiple times, the wallet merges duplicate records that have enough evidence to confirm they're the same. If only an entry record was read, the exit may not have been read or may already have been overwritten — that doesn't mean you're still on the ride.

**Why do some stations show only a line, a raw code, or "Unknown"?**

Station names depend on where the card was ridden and on the raw code. If reference data is missing, or one code has multiple candidates, TrafArch only shows the line, the original code, or "Unknown"（未知）.

**Why might the balance not match the fare, and can records be lost?**

The balance stored in a card record may be the value before the deduction; TrafArch only shows a separate post-trip balance when there is enough evidence. Save your cards regularly — records that have been overwritten on the card and were never saved cannot be recovered.

## Privacy and feedback

- **Your data stays on device.** Card reading, QR decoding, and station matching all happen locally. Your wallet and diagnostic logs are stored on device, and exported files go wherever you choose to save them. QR scanning with the camera requires camera permission.
- **First-launch agreements.** On first launch you need to accept the [End User License Agreement](https://www.trafarch.top/eula.html) and [Privacy Policy](https://www.trafarch.top/privacy.html). Builds with Firebase Analytics have the analytics option checked by default on first confirmation; you can uncheck it and continue. Analytics is only enabled after you confirm and allow it, and you can change this later under **Settings → Privacy**（设置 → 隐私）.
- **Card not reading, or want to report an issue?** If the phone doesn't react, check that NFC is on, move other cards and metal objects away, and try holding the card in a different spot. You can send feedback via **Settings → Help & Support → Feedback**（设置 → 帮助与支持 → 问题反馈）, the [feedback form](https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh), or [email](mailto:support@trafarch.top). Please include your phone model, Android version, app version and build number, card type, and reproduction steps.
- **When you need diagnostic logs.** Turn on **Record runtime logs**（记录运行日志） under **Settings → Logs**（设置 → 日志）, reproduce the issue once, turn it off, then select the session under **Diagnostic logs**（诊断日志）. **Complete logs, card images, QR codes, and backups may expose card numbers, UIDs, transactions, and trips**, so review and redact them before sharing, and never post raw files directly to public issues, group chats, or NPC conversations.

## Development and contributing

Explore the [tech stack and modules](docs/TECH_STACK.md), follow [application selection and APDU exchanges](docs/APDU.md), or ask the project assistant `transit` about the implementation in the [CNB repository](https://cnb.cool/TrafArch/TrafArch).

The entry point is [lib/main.dart](lib/main.dart). Flutter and Dart handle the UI, protocol parsing, and archive, while Kotlin handles platform capabilities such as NFC communication on Android. When adding support for a new card type, add regression tests at the per-application probing entry point, provide synthetic or redacted samples, and note which findings were verified on physical cards.

A clean checkout is sufficient for builds and tests. The app downloads TU, CU, visual assets (line icons, colors, and metro logos), and TU bus data independently. These four packages and their release manifests stay outside the source tree. The Suica station database still ships with the app.

The [CNB build environment](.cnb/android.Dockerfile) uses Flutter 3.47.6, Dart 3.13.5, and JDK 17. The documentation and release script checks use Python 3.12. Run the following checks from the repository root.

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
```

- [Architecture and modules](docs/ARCHITECTURE.md) · [NFC session contract](docs/NATIVE_SESSION_CONTRACT.md) · [2.x design](design.md) · [Archive migration](docs/MIGRATION.md)
- [Transit data updates](docs/CITY_DATABASE_UPDATE.md) · [Line icons and sources](docs/LINE_ASSETS.md) · [CNB releases and transit maintenance](docs/CNB.md) · [Project collaboration guidelines](AGENTS.md)

Most design and maintenance documentation is currently written in Chinese.

## License

Unless otherwise noted, TrafArch's own source code, tests, and build scripts are licensed under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE). To find the source for a specific APK, select its version on the [CNB releases page](https://cnb.cool/TrafArch/TrafArch/-/releases) and follow the commit link labeled “源码提交”.

This license grant excludes project documentation, transit databases, logos, avatars, and other media assets. For third-party code and data, see the [credits](#credits) and the notices that accompany each item.

## Contributors

| Avatar | Contributor | About |
| :---: | --- | --- |
| <img src="assets/contributors/kajolno.jpg" width="56" alt="kajolno's avatar"> | [kajolno](https://github.com/kajolno) | Founder and lead developer of TrafArch |
| <img src="assets/contributors/nightingale0504.jpg" width="56" alt="Nightingale0504's avatar"> | [Nightingale0504](https://github.com/Nightingale0504) | Diamond sponsor · Lead developer of TrafArch |
| <img src="assets/contributors/makitoid.jpg" width="56" alt="Makitoid's avatar"> | [Makitoid](https://makitoid.github.io/) | 2.0 UI lead designer and lead developer |
| <img src="assets/contributors/lintianyi.jpg" width="56" alt="林天仪's avatar"> | [林天仪](https://github.com/wanghao-create) | Diamond sponsor — provided a huge amount of tokens for development! |
| <img src="assets/contributors/mitkimi.jpg" width="56" alt="mitkimi's avatar"> | [mitkimi](https://www.mitkimi.com/) | Diamond sponsor · Developer of the Macau Pass and Lingnan Tong modules |
| <img src="assets/contributors/daoshige.png" width="56" alt="倒是哥哥BG7LLA's avatar"> | 倒是哥哥BG7LLA | Diamond sponsor — sponsored Tencent Cloud EdgeOne (EO) |
| <img src="assets/contributors/eyu.jpg" width="56" alt="鳄鱼宝宝's avatar"> | 鳄鱼宝宝 | Community contributor · 2.0 UI design consultant |
| <img src="assets/contributors/dearva-profile.jpg" width="56" alt="DearVa's avatar"> | [DearVa](https://github.com/DearVa) | Full-stack developer · provided lots of help with the 2.0 UI design |

## Credits

Thanks to original author kajolno, the contributors who helped with card support and artwork, and the users who shared redacted card samples.

- Line and station data draws on [domosekai's TripReader public data](https://github.com/domosekai/tripreader-data) and [HaoTian22's community data](https://github.com/HaoTian22/tripreader-data). The project organizes it by city and keeps original codes and source information. Both datasets are licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- Some line colors come from [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette), which is licensed under GPL v3. [Version and license](third_party/railmapgen_palette/README.md) · [Card brand assets](assets/gallery/BRAND_SOURCES.md)
- Third-party data used by Amusement IC is documented in [sources and licenses](third_party/amusement_ic/README.md); the source and license status of the offline Suica station code database are in the [bundled manifest](assets/suica/manifest.json).
- The floating bottom bar's shape and drag-to-select interaction are modeled after `GoogleBottomNavBar` in [BettBox for Android](https://github.com/appshubcc/Bettbox).
