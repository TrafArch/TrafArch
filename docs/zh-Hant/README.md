![TrafArch 途光 — 歸途有數，餘程微光](../../assets/TrafArch-Banner-3x1-light.svg)

[简体中文](../../README.md) · **繁體中文** · [English](../../README_EN.md)

![Android 8.0+](https://img.shields.io/badge/Android-8.0%2B-3D5A80?style=for-the-badge&logo=android&logoColor=white&labelColor=1E293B) ![Flutter Dart](https://img.shields.io/badge/Flutter-Dart-3D5A80?style=for-the-badge&logo=flutter&logoColor=white&labelColor=1E293B) [![License MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-3D5A80?style=for-the-badge&labelColor=1E293B)](../../LICENSE) [![Last Commit](https://img.shields.io/github/last-commit/TrafArch/TrafArch?style=for-the-badge&label=Last%20Commit&logo=git&logoColor=white&labelColor=1E293B&color=3D5A80)](https://github.com/TrafArch/TrafArch/commits/main)

[![Google Play 下載](https://img.shields.io/badge/Google_Play-%E4%B8%8B%E8%BC%89-188038?style=for-the-badge&logo=googleplay&logoColor=white&labelColor=1E293B)][play] [![CNB 下載][cnb-badge]][cnb] [![GitHub Releases](https://img.shields.io/badge/GitHub-Releases-475569?style=for-the-badge&logo=github&logoColor=white&labelColor=1E293B)][releases]

[卡片支援範圍][cards] · [更新紀錄](../../CHANGELOG.md) · [開發文件](../README.md) · [問題回饋][feedback]

# TrafArch

**歸途有數，餘程微光**

TrafArch 是一款開放原始碼的 Android 應用程式，可透過 NFC 讀取交通卡並管理乘車紀錄。將實體交通卡靠近手機，即可查看卡片提供的餘額與交易明細。搭配已下載至手機的交通資料，TrafArch 還能將零散的刷卡紀錄整理成巴士與地鐵行程。

上次在哪一站下車，車費是多少？這一年，你又在哪些城市搭過地鐵？將紀錄存入卡包，日後就能翻閱行程、統計交通支出，回顧自己的年度足跡。

> TrafArch 2.x 目前處於 Beta 階段。應用程式僅讀取實體卡，不提供加值、支付、寫卡或模擬交通卡過閘功能。

<!-- 應用預覽：待補充已去識別化的首頁、行程、卡包、消費統計、年度足跡與知識庫截圖。 -->

## 從一次貼卡開始

1. **開啟 NFC。** 在首頁點「開始讀取」，將交通卡貼近手機的 NFC 感應區，保持不動，直到讀取結束。
2. **查看行程。** 核對餘額與最近交易。進出站紀錄能夠相互印證時，TrafArch 會把它們整理成一張行程票據。
3. **儲存到卡包。** 給卡片取個名字，換上喜歡的卡面。以後再讀同一張卡，卡包會合併能夠確認的重複紀錄。

實體卡通常只保留最近幾筆紀錄。建議**定期讀卡並儲存到卡包**，以免舊紀錄遭到覆寫。

## 你可以用 TrafArch 做什麼？

### 查詢餘額，核對每一筆交易

查看卡片類型、發行資訊、有效期、餘額，以及卡片允許讀取的加值和消費紀錄。部分計次卡還可以查看剩餘次數。

一張卡裡可能有多個錢包。例如，讀取八達通全國通時，港幣錢包與交通聯合人民幣錢包會分開展示。上海交通卡和八達通的餘額是否計入可透支額度，也可以在設定中分別調整。

### 把刷卡紀錄整理成行程

搭一趟地鐵可能留下三筆紀錄：進站、出站和錢包扣款。TrafArch 會將彼此吻合的紀錄整理成行程，依日期列出城市、路線、車站、時間與車費。若只讀到進站或出站紀錄，就只顯示能確認的那一站。

### 管理卡片，回顧年度足跡

在「卡包」中，你可以為通勤卡和旅行時收藏的交通卡分別建檔，自訂卡名與卡面，依卡片查看行程與消費變化。「年度足跡」會根據已儲存的行程，統計搭乘大眾運輸及軌道運輸的次數，並列出造訪過的城市。

### 查詢路線，查看原始明細

| 功能 | 可以查看的內容 |
| --- | --- |
| 交通知識庫 | 按城市、路線、站名或完整編碼搜尋路線與車站，查看可用的路線配色和交通標誌。 |
| 乘車碼解析 | 使用相機掃描乘車碼或從相簿匯入圖片，解析符合 JT/T 1179 標準的交通一卡通乘車碼。普通付款碼不在支援範圍內。 |
| 專家模式 | 查看卡片應用、交易流水、終端機編號及原始回應，對照行程與卡內紀錄。 |

## 支援的卡片

| 類別 | 已支援或部分支援的卡片與應用 |
| --- | --- |
| 通用交通卡標準 | 交通聯合（TU）、城市一卡通（CU） |
| 中國內地地方交通卡 | 北京市政交通一卡通、嶺南通、深圳通、武漢通、蘇州市民卡、天府通等 |
| 中國香港 | 八達通、八達通全國通 |
| 中國澳門 | 澳門通 |
| 日本 | Suica |
| Amusement IC 遊戲卡 | 部分 Aime、Banapass、e-amusement 和 NESiCA 卡片，可識別品牌、查看可讀取的 Access Code 並儲存至卡包。 |

手機能感應到卡片，並不代表餘額、交易和車站都能讀出。實際可讀取的資訊取決於卡片版本、手機支援的 NFC 規格與讀卡時的連線品質。八達通、Suica 及部分遊戲卡還需要裝置支援 NFC-F。

**[查看各卡種能讀取的內容與已知限制 →][cards]**

## 下載安裝與更新

需要 **Android 8.0 或更高版本**。讀取實體卡需要手機支援並開啟 NFC。

| 下載管道 | 安裝與更新方式 |
| --- | --- |
| [Google Play][play] | 透過商店安裝和更新。在應用程式內點選「檢查更新」會開啟 Google Play 詳情頁。 |
| [CNB Releases][cnb] | 從 CNB 下載獨立版 APK。 |
| [GitHub Releases][releases] | 從 GitHub 下載獨立版 APK。 |

### 更新交通資料

交通資料和應用程式版本分別更新。同意使用條款後，應用程式會在啟動時檢查交通資料。也可以前往「設定 → 關於 TrafArch → 檢查交通資料更新」手動檢查。

已啟用的資料可以離線使用。首次使用時即使沒有網路，仍可讀卡和查看已儲存的檔案，但部分路線、站名或圖示可能暫時無法顯示。

<details>
<summary>獨立版安裝、驗證與更新</summary>

不確定手機的處理器架構時，請下載 `Universal` 通用版。各架構安裝套件共用一份 [SHA-256 檢查碼清單](../CNB.md#现场安装)。

獨立版會在冷啟動時向 CNB 檢查是否有新版本，也可以在「設定 → 關於 TrafArch → 檢查更新」手動檢查。確認後才會下載安裝套件。驗證通過後，依照 Android 提示授權並確認安裝。

**如果覆蓋安裝失敗，請先備份卡包，不要直接解除安裝。** 不同管道的簽章可能不同，安裝較低版本也可能失敗。請先核對安裝來源與版本。應用程式套件名稱為 `com.kajolno.TrafArch`。

</details>

## 資料備份與移轉

在「設定 → 資料與備份」中管理卡片紀錄。如需單獨匯出某張卡的紀錄，請前往該卡的詳細資訊頁面。

| 你想做什麼 | 推薦方式 |
| --- | --- |
| 換手機或保留完整歷史 | 選擇「完整備份」，產生 TrafArch JSON。匯入時先核對預覽，再確認合併。 |
| 整理自己的通勤表 | 選擇「按欄位匯出」，勾選日期、路線、車站、金額或幣別。重新匯入時會另存為獨立紀錄，未匯出的資訊無法恢復。 |
| 從 TU-Reader 行旅錄移轉資料 | 在「匯入卡片紀錄」中選擇行旅錄資料庫，核對來源卡片與比對結果，再確認匯入。 |

每個 JSON 檔案上限為 32 MiB，超出時可按卡片分別匯出。完整備份含有原始讀卡資料，請妥善保管。

[查看範例 JSON](../examples/trafarch-records.example.json) · [了解欄位與檔案格式](../JSON_ARCHIVE_FORMAT.md)

## 隱私與資料安全

**你的乘車紀錄儲存在自己的裝置上。**

- **本機處理。** 讀卡、乘車碼解析和車站比對均在本機完成。卡包與診斷日誌儲存在本機，正常讀卡不會自動上傳卡號和行程。匯出檔案由你選擇儲存位置。
- **網路連線。** 交通資料檢查與下載需要連線。Google Play 版透過商店更新應用程式；獨立版向 CNB 請求公開版本清單。獨立版檢查更新時不會傳送卡號、行程、日誌或裝置識別碼。伺服器可取得一般連線資訊及要求下載的檔名。
- **權限與分析。** 使用相機掃描乘車碼時需要相機權限。Firebase 分析選項可隨時在「設定 → 隱私」中調整。

首次使用前，請閱讀並確認[最終使用者授權合約](https://www.trafarch.top/eula.html)和[隱私政策](https://www.trafarch.top/privacy.html)。

## 常見問題

<details>
<summary>貼卡後沒有反應怎麼辦？</summary>

請確認手機支援並已開啟 NFC，將其他卡片和金屬配件移開，再嘗試移動卡片，找到手機的 NFC 感應區。讀取八達通、Suica 等卡片時，還需確認手機支援 NFC-F。

</details>

<details>
<summary>為什麼有時只顯示路線、編碼或「未知」？</summary>

先檢查交通資料是否已下載並啟用。如果資料尚未覆蓋該站，或同一編碼對應多個候選車站，TrafArch 會保留能夠確認的路線或原始編碼，不會隨意指定站名。

</details>

<details>
<summary>為什麼交易紀錄數、票據數和乘車次數對不上？</summary>

一趟行程可能同時留下進站、出站和扣款紀錄，而這些紀錄在卡內的保留筆數又可能不同。只讀到進站紀錄時，出站紀錄可能已被覆蓋或本次未讀到，並不代表你還在乘車。

</details>

<details>
<summary>為什麼紀錄裡的餘額與扣款金額對不上？</summary>

部分卡片記錄的是扣款前的餘額。只有在資訊充分時，TrafArch 才會另列行程後的餘額。若使用上海交通卡或八達通，還可以在「設定 → 讀卡與資料 → 餘額與透支額度」中檢查顯示方式。

</details>

<details>
<summary>能找回實體卡裡已經消失的歷史紀錄嗎？</summary>

如果以前儲存過，可以在卡包中查看，或從已有備份恢復。已經被實體卡覆蓋、又從未儲存過的紀錄無法補回。

</details>

<details>
<summary>儲存到卡包後，能直接刷手機乘車嗎？</summary>

不能。卡包儲存的是讀卡檔案，不會把實體卡複製到手機中，也不提供加值、支付或過閘功能。

</details>

## 問題回饋

遇到讀卡失敗、站名識別有誤或其他問題，可以透過「設定 → 幫助與支援 → 問題回饋」、[回饋問卷][feedback]或[電子郵件](mailto:support@trafarch.top)聯絡我們。

請盡量說明手機型號、Android 版本、TrafArch 版本與建置編號、卡種、操作步驟，以及預期結果和實際結果。

<details>
<summary>如何提供診斷日誌？</summary>

1. 在「設定 → 日誌」中開啟「記錄執行日誌」。
2. 重現一次問題，然後停止記錄日誌。
3. 在「診斷日誌」中選擇該次操作的紀錄，檢查內容後再匯出和分享。

**請勿公開分享未經去識別化的日誌、卡面、QR Code 或備份。** 這些資料可能包含卡號、UID、Access Code、交易及個人行程。請勿直接上傳至公開 Issue、群組聊天室或第三方對話服務。

</details>

## 開發與貢獻

TrafArch 使用 Flutter 與 Dart 開發介面、協定解析和檔案管理，使用 Kotlin 處理 Android NFC 通訊等平台功能。應用程式的進入點為 [lib/main.dart](../../lib/main.dart)。

可以先閱讀[技術架構與專案實作](../TECH_STACK.md)，或透過[選卡 APDU 與讀卡流程](../APDU.md)了解一次完整的讀卡過程。在 [CNB 儲存庫](https://cnb.cool/TrafArch/TrafArch)也可以向專案助手 `transit` 詢問實作細節。

歡迎協助支援新卡種、修正問題、設計介面或改善文件。新增卡種時，請透過逐一偵測卡片應用的流程加入迴歸測試，使用合成或已去識別化的範例，並註明哪些結果已用實體卡驗證。

<details>
<summary>開發環境與本機檢查</summary>

目前 [CNB 建置環境](../../.cnb/android.Dockerfile)使用 Flutter 3.47.6、Dart 3.13.5 和 JDK 17。專案文件與發布腳本檢查使用 Python 3.12。

在儲存庫根目錄執行以下指令進行檢查，不會產生安裝套件：

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
python -X utf8 -m unittest discover -s .cnb
```

交通聯合、城市一卡通、視覺資料及交通聯合公車資料庫由應用程式分別下載，儲存庫不包含這四類正式資料及發布清單。Suica 站名庫隨應用程式提供。詳見[交通資料更新與離線使用](../CITY_DATABASE_UPDATE.md)。

</details>

### 開發文件

- [架構與模組](../ARCHITECTURE.md) · [NFC 工作階段契約](../NATIVE_SESSION_CONTRACT.md) · [2.x 設計](../../design.md) · [檔案移轉](../MIGRATION.md)
- [城市資料更新](../CITY_DATABASE_UPDATE.md) · [路線圖示與來源](../LINE_ASSETS.md) · [CNB 發布與 transit 維護](../CNB.md) · [專案協作約束](../../AGENTS.md)

## 貢獻者

| 頭像 | 貢獻者 | 介紹 |
| :---: | --- | --- |
| <img src="../../assets/contributors/kajolno.jpg" width="56" alt="kajolno"> | [kajolno](https://github.com/kajolno) | TrafArch 發起人、主開發者 |
| <img src="../../assets/contributors/nightingale0504.jpg" width="56" alt="Nightingale0504"> | [Nightingale0504](https://github.com/Nightingale0504) | 鑽石贊助商、TrafArch 主開發者 |
| <img src="../../assets/contributors/makitoid.jpg" width="56" alt="Makitoid"> | [Makitoid](https://makitoid.github.io/) | 2.0 介面主設計者、主開發者 |
| <img src="../../assets/contributors/lintianyi.jpg" width="56" alt="林天仪"> | [林天仪](https://github.com/wanghao-create) | 鑽石贊助商，為專案開發提供了大量 AI 推理資源支援 |
| <img src="../../assets/contributors/mitkimi.jpg" width="56" alt="mitkimi"> | [mitkimi](https://www.mitkimi.com/) | 鑽石贊助商，澳門通與嶺南通模組開發者 |
| <img src="../../assets/contributors/daoshige.png" width="56" alt="倒是哥哥BG7LLA"> | 倒是哥哥BG7LLA | 鑽石贊助商，贊助騰訊雲邊緣安全加速 EO |
| <img src="../../assets/contributors/eyu.jpg" width="56" alt="鳄鱼宝宝"> | 鳄鱼宝宝 | 熱心網友、2.0 介面設計顧問 |
| <img src="../../assets/contributors/dearva-profile.jpg" width="56" alt="DearVa"> | [DearVa](https://github.com/DearVa) | 全能開發者、2.0 介面設計顧問 |

## 致謝

感謝原作者 kajolno，感謝參與卡種支援、設計與素材繪製的貢獻者，也感謝每一位提供去識別化讀卡範例、回饋問題和支持專案的使用者。

- 路線與車站資料包括 [domosekai 的讀卡識途公開資料](https://github.com/domosekai/tripreader-data)與 [HaoTian22 的社群資料](https://github.com/HaoTian22/tripreader-data)。專案按城市整理，保留原碼及來源資訊，兩份資料集沿用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。
- 部分路線色號來自 [Rail Map Generator Palette](https://github.com/railmapgen/rmg-palette)，該資料採用 GPL v3。[版本與授權](../../third_party/railmapgen_palette/README.md) · [卡片品牌素材](../../assets/gallery/BRAND_SOURCES.md)
- Amusement IC 使用的第三方資料見[來源與授權](../../third_party/amusement_ic/README.md)；Suica 離線站碼庫的來源與授權狀態見[隨附清單](../../assets/suica/manifest.json)。
- 浮動導覽列的外觀與拖曳選取方式參考 [BettBox Android 版](https://github.com/appshubcc/Bettbox)的 `GoogleBottomNavBar`。

## 授權條款

除另有說明外，TrafArch 的自有原始碼、測試和建置腳本採用 [Mozilla Public License 2.0（MPL-2.0）](../../LICENSE)。在 [CNB 發布頁](https://cnb.cool/TrafArch/TrafArch/-/releases)選擇版本，點選「源碼提交」即可查看對應安裝套件的原始碼。

本授權不涵蓋專案文件、交通資料庫、品牌標誌、頭像等資料和素材。第三方程式碼與資料的授權和來源見上方致謝及各自的聲明。

[play]: https://play.google.com/store/apps/details?id=com.kajolno.TrafArch
[cnb]: https://cnb.cool/TrafArch/TrafArch/-/releases/latest
[releases]: https://github.com/TrafArch/TrafArch/releases
[cards]: ../../SUPPORTEDCARDS.md
[feedback]: https://trafarch.feishu.cn/share/base/form/shrcniZ6QaPgqGazU1bpdmZyNPh
[cnb-badge]: https://img.shields.io/badge/CNB-%E4%B8%8B%E8%BC%89-2563EB?style=for-the-badge&labelColor=1E293B&logo=data:image/svg%2Bxml;base64,PHN2ZyB3aWR0aD0iMzIwIiBoZWlnaHQ9IjMyMCIgdmlld0JveD0iMCAwIDMyMCAzMjAiIGZpbGw9Im5vbmUiIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI%2BCjxwYXRoIGQ9Ik0yMjguOTA2IDQwLjI0MTJDMjI5Ljg4MiAzNy41MTA4IDIyOC45MDYgMzQuMzkwMyAyMjYuNzU5IDMyLjQ0QzIxOS4zNDIgMjYuMDA0IDIwMC43OTkgMTIuMzUxOSAxNzMuMDgyIDEwLjQwMTZDMTQxLjg1MiA4LjA2MTIxIDEyMi41MjggMTYuNDQ3NSAxMTIuNzY5IDIyLjY4ODVDMTA4LjQ3NCAyNS40MTg5IDEwOC4yNzkgMzEuNDY0OSAxMTIuMTgzIDM0LjM5MDNMMTkxLjYyNSA5Ni4yMTQ5QzE5OC42NTIgMTAxLjY3NiAyMDguOTk3IDk4LjU1NTMgMjExLjcyOSA5MC4xNjlMMjI4LjcxMSA0MC4yNDEySDIyOC45MDZaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0zMi45MzgxIDIyMy41NjRDMjkuNjE5OSAyMjUuNzEgMjguMjUzNiAyMjkuODA1IDI5LjIyOTUgMjMzLjUxMUMzMi4xNTczIDI0NC40MzIgNDEuMzMxMiAyNjYuODYxIDY2LjkwMDkgMjg3LjUzNEM5Mi40NzA2IDMwOC4wMTIgMTIyLjcyNSAzMTAuMzUzIDEzNS42MDcgMzA5Ljk2M0MxMzkuNTExIDMwOS45NjMgMTQyLjgyOSAzMDcuNDI3IDE0NCAzMDMuNzIyTDE5NC45NDUgMTQyLjYyN0MxOTguNjUzIDEzMC45MjUgMTg1LjU3NiAxMjEuMTczIDE3NS40MjYgMTI3Ljk5OUwzMi45MzgxIDIyMy41NjRaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik03MC4yMTY5IDUzLjQ5NTVDNjcuNjc5NCA1Mi41MjAzIDY0Ljk0NjggNTIuNzE1MyA2Mi42MDQ1IDUzLjg4NTVDNTMuMjM1NSA1OC45NTYzIDI5LjAzMiA3NC43NTM4IDE2LjU0IDEwNy4zMjRDNi43ODA1NCAxMzIuMjg4IDEwLjA5ODcgMTU5Ljk4MiAxMi44MzE0IDE3My40MzlDMTMuNjEyMSAxNzcuOTI1IDE4LjI5NjcgMTgwLjQ2IDIyLjU5MDggMTc4LjcwNUwxNzUuNDI0IDExOS4wMjZDMTg2LjM1NCAxMTQuNzM1IDE4Ni4zNTQgOTkuMzI3NiAxNzUuNDI0IDk1LjAzNjlMNzAuMjE2OSA1My40OTU1WiIgZmlsbD0iI2ZmZiIvPgo8cGF0aCBkPSJNMjk3LjAzIDE2OC45NjhDMzAxLjUxOSAxNzEuODkzIDMwNy41NyAxNjkuMzU4IDMwOC4zNTEgMTY0LjA5MkMzMTAuMzAzIDE1MC4wNSAzMTIuMDYgMTI1Ljg2NiAzMDQuMDU3IDEwNy4zMzhDMjkzLjMyMSA4Mi45NTkxIDI3NC45NzQgNjcuNzQ2OCAyNjYuMTkgNjEuNzAwOEMyNjMuNDU4IDU5Ljc1MDUgMjU5Ljc0OSA1OS45NDU2IDI1Ny4yMTIgNjIuMjg1OUwyMTguNTY0IDk2LjQxNjJDMjEyLjMxOCAxMDIuMDcyIDIxMi45MDQgMTEyLjAxOSAyMTkuOTMxIDExNi42OTlMMjk3LjAzIDE2OC45NjhaIiBmaWxsPSIjZmZmIi8%2BCjxwYXRoIGQ9Ik0xODkuMDg5IDI5OS40MjhDMTg4LjY5OSAzMDMuOTE0IDE5Mi42MDMgMzA3LjgxNCAxOTcuMDkyIDMwNy4yMjlDMjExLjczMSAzMDUuNjY5IDI0MS43OSAyOTkuODE4IDI2NC4yMzcgMjc4LjM2NUMyODYuMDk4IDI1Ny40OTYgMjkzLjMyIDIzMi43MjggMjk1LjI3MiAyMjIuNzgxQzI5NS44NTggMjIwLjA1MSAyOTUuMjcyIDIxNy4zMiAyOTMuNTE1IDIxNS4xNzVMMjI1Ljk4IDEzMS44OTdDMjE4Ljc1OCAxMjIuOTI1IDIwNC4xMTkgMTI3LjQxMSAyMDMuMTQzIDEzOC45MThMMTg5LjA4OSAyOTkuMjMzVjI5OS40MjhaIiBmaWxsPSIjZmZmIi8%2BCjwvc3ZnPgo%3D
