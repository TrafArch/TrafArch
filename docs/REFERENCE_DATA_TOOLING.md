# Offline reference data tooling

TU、CU SQLite 和参考清单在仓库中保留为离线制备、测试及 Seminar 基线对账源，不再随正式 APK 分发。线路素材、色号源和 `dev/gallery/metro_logo_seed.json` 同样只用于制备和测试；App 使用 Seminar 已签发并下载到私有目录的三套资料。每份独立启用，Suica 仍按下文保留内置。

## Suica 原始站点包（2026-11-16）

Suica 独立使用 `assets/suica/suica_stationcode.db` 与 `manifest.json`。它不是
TU/CU 城市扩充表，不经过 TU/CU schema 或 `regions` 查询。发布命令仅从本次
用户提供的 Suica Reader APK 中提取原库，不执行 APK 代码、不联网、不改写
SQLite；不依赖或替代当前本地缺失的旧 `tools.reference_data`。

```powershell
python -X utf8 dev/suica/publish_suica.py --source-apk C:\path\suicareader.apk
python -X utf8 dev/suica/publish_suica.py --source-apk C:\path\suicareader.apk --verify
$env:TRAFARCH_SUICA_SOURCE_APK='C:\path\suicareader.apk'
python -X utf8 -m unittest discover -s dev/suica -p test_publish_suica.py -v
```

脚本固定核对所审阅 APK 的 SHA256；更换来源必须重新审阅，不能任意覆盖。
`--verify` 只读比较原始字节和可重现清单；发布保留原库名、两张表、两个索引、
全部 6435 条站点记录及 `user_version=20261017`。源表字段为 `_id`、`areacode`、
`linecode`、`stationorder`、`companyname`、`linename`、`stationname`，nullable 文本
不补默认值；查询按区域/线路/站点三键精确匹配，冲突匹配返回未知。

| 证据 | SHA256 |
|---|---|
| 来源 APK | `5b407a0456f7cf4592ce2964511c642fc6352b04d6a0cc23e855a268df14a132` |
| 原库及发布库（字节相同） | `57d4fe1af5154e9adab0a4a38619fe8095c7f509ac28c743bf554ba199a43abd` |
| 独立 Suica manifest | `1abde5038c9a5f60ff0b4c7c4006d8bf215e20351bf1d3880afc3f361985864f` |

归属保留 Suica Reader（包名 `yanzm.products.suicareader`），数据来自用户提供的
安装包，不将 APK 内第三方依赖的 Apache NOTICE 当作站点库本身的授权声明。
来源许可未核定，清单如实记录此状态。解析器为依据字段事实的独立 Dart 实现，
未复制或执行 APK 中的应用代码。

运行时先核对清单大小与 SHA256，缓存到独立摘要命名文件，再以 SQLite
`OpenMode.readOnly` 打开；异常时保留原始码、报告站名不可用。读卡不依赖网络。
包中记录并不保证为当前运营线路，也不保证卡片所记计费站就是实际上下车站。
原库 `areacode`、`linecode`、`stationorder` 的键值使用十六进制文本语义。
SQLite INTEGER 亲和性使纯数字键以整数存储，含 a–f 的键仍为文本；查询参数应
与原读取器一致，传小写、不补零、不带0x前缀的十六进制字符串。不得通过改写库
把这些键转成十进制，或在查不到时跨区域猜匹配。发布库回归逐项核验6435个源键。
Suica/TU/CU 各自加载、各自释放，不修改档案数据库或既有 TU/CU 清单。

## Jinan CU Lines 2/3/8 user revision (2026-10-30)

The current CU revision adds 52 records to the existing `region_济南_2500`:

| Line | Records | First code/station | Last code/station |
|---|---:|---|---|
| 2 | 19 | `0000000000000201` 王府庄 | `0000000000000219` 彭家庄 |
| 3 | 19 | `0000000000000301` 龙洞 | `0000000000000319` 机场北(暂未开通) |
| 8 | 14 | `0000000000000801` 邢村立交桥东 | `0000000000000814` 清源大街 |

These names and ordering follow the three user screenshots and the same confirmed
16-digit decimal code rule as Line 4. The last Line 3 record retains the screenshot's
`暂未开通` label in both its name and raw source data; dictionary inclusion does not
assert operation. Existing Line 4 IDs, codes, names and provenance remain intact.
Jinan now has 85 records across four lines. Transfer stations retain separate
line-specific codes. TU remains byte-identical; other-city freshness is not audited.

Freeze the published packages and manifest **after** the initial Line 4 revision
as a new baseline (locally `data/reference/sources/cu-before-jinan-lines238-20261030`).
Do not replace or reuse the earlier pre-Line-4 baseline. Run:

```powershell
python -X utf8 -m tools.reference_data import-csv scripts/reference_data/inputs/jinan_cu_lines238.csv --protocol CU --source-id user-jinan-cu-lines238-20261030 --priority 500 --region 2500 --output scripts/reference_data/inputs/jinan_cu_lines238.review.json
python -X utf8 scripts/reference_data/publish_jinan_cu.py --revision lines238 --baseline-dir C:\path\cu-before-jinan-lines238
python -X utf8 scripts/reference_data/publish_jinan_cu.py --revision lines238 --baseline-dir C:\path\cu-before-jinan-lines238 --verify
python -X utf8 -m unittest discover -s scripts/reference_data -p test_publish_jinan_cu.py -v
```

The CLI rejects an already imported baseline instead of overwriting existing
codes. Verification rebuilds from the separate baseline without republishing.

## Initial Jinan CU Line 4 user revision (2026-10-30)

The initial Jinan CU publication added 33 stations in `region_济南_2500`, registered
through `regions.table_name` and the existing `stations` / `station_lookup`
views. Station order and names come from the user screenshot; the user confirmed
16-digit zero-padded codes `0000000000000401` through `0000000000000433`,
incremented in decimal. Match keys are exact and scoped to CU region `2500`.
This is user-supplied data, without physical-card or other-city freshness claims.
TU bytes and pre-existing CU business records remain unchanged.

The original ignored CLI and frozen inputs can be recovered from Git commit
`fafcfb6^` (`tools/` and `data/reference/`). These historical inputs predate the
currently published data: **do not run their default build against assets/data**,
as doing so would roll back later revisions. Recovery does not require downloading
or recreating tools. The original `import-csv` produces a review artifact only;
the tracked CU publisher implements its explicit mapping into the city schema:

```powershell
python -X utf8 -m tools.reference_data import-csv scripts/reference_data/inputs/jinan_cu_line4.csv --protocol CU --source-id user-jinan-cu-line4-20261030 --priority 500 --region 2500 --output scripts/reference_data/inputs/jinan_cu_line4.review.json
python -X utf8 scripts/reference_data/publish_jinan_cu.py --baseline-dir C:\path\cu-before-jinan
python -X utf8 scripts/reference_data/publish_jinan_cu.py --baseline-dir C:\path\cu-before-jinan --verify
```

Before publication freeze the then-current TU, CU and manifest together in the
separate baseline directory. This local run uses the ignored directory
`data/reference/sources/cu-before-jinan-20261030`. The publisher checks the CSV
against the CLI review, baseline manifest hashes, row preservation, runtime view
reachability, integrity, foreign keys and reproducible output; it updates only
CU and the manifest, with rollback on publication failure. Manifest audit records
pin the baseline, CSV, review, publisher and helper hashes. Other cities' data
freshness is outside this update's scope.

Developer-maintained TU city databases use the tracked offline publisher
documented in [CITY_DATABASE_UPDATE.md](CITY_DATABASE_UPDATE.md). Station records
remain in each existing city table. The former shared community table and its
importer have been removed; the earlier CU restoration is the baseline for the
Jinan revision described above.

The Python standard-library CLI builds TU and CU independently usable SQLite
assets from frozen local inputs. It performs no network requests and invokes no
Flutter, Gradle, Android, emulator, device, or test commands. Python 3.11 or newer
is required. Run the examples from the repository root.

The TU lookup regression uses the tracked frozen source in
`test/fixtures/reference/tu-lookup-20261021.json`, with provenance documented
beside it. Its hash is checked against the published manifest before assertions;
running Flutter tests does not require the ignored local `data/` directory.

## Published contract

Outputs retain the runtime asset names:

* `assets/data/TrafArch_Database_TU.sqlite`
* `assets/data/TrafArch_Database_CU.sqlite`
* `assets/data/reference_manifest.json`

Each package preserves every original table, row, index, view, raw identifier,
source field and `PRAGMA user_version`. The baseline build appends these two
publication tables; current developer city updates retain this structure:

```sql
CREATE TABLE reference_package(key TEXT PRIMARY KEY,value TEXT NOT NULL);
CREATE TABLE reference_documents(name TEXT PRIMARY KEY,json TEXT NOT NULL);
```

Metadata contains exactly four string-valued keys: `format_version` = `1`,
`protocol` = `TU` or `CU`, `content_version`, and `tool_version` = `1.0.0`.
Runtime documents are canonical compact JSON:

| Protocol | Document | Schema |
|---|---|---|
| TU | `card_prefixes` | `{"entries":[{"prefix","cardName","city","issuer","currency","province"}],"cardKinds":{...}}` |
| TU | `cities` | `{"entries":[{"code":"...","name":"...","province":null}]}` |
| TU | `issuers` | Existing issuer-fingerprint JSON, including metadata and `entries` |
| TU | `terminal_rules` | Existing terminal-rule JSON, including metadata and `rules` |
| TU | `card_meta` | Existing card-kind/currency metadata JSON |
| CU | `card_catalog` | Existing CU catalog (all entries/status fields unchanged), plus `issuerNames` and `nameOverrides` arrays of verbatim snake_case row objects from `cu_card_names` and `cu_name_overrides` |

The manifest has required top-level `format_version:1`, `tool_version`,
`sources:[...]`, and `packages:{TU:{...},CU:{...}}`. Each package contains `file`
(basename), final closed-file `sha256`, `bytes`, `content_version`, and
`tables:{table_name:row_count}`. Additional audit fields record `normalization`
(priorities, decisions, every conflict, field provenance, raw prefix records,
diagnostics), policy/baseline/tool hashes and the SQLite engine version. Runtime
consumers may ignore these additional audit fields.

The CU package's `station_lookup`, `terminal_index`, `stations`, `routes`,
`cu_prefix_dictionary`, `bus_routes`, rule tables and source provenance are all
local to that file. TU is not attached or queried. No `kb_*` rebuild is required:
runtime queries use the preserved original tables and indexes. This tool does not
edit Dart runtime behavior or install packages onto devices.

## Source and normalization policy

The seven files in `data/reference/sources/original-20261020/` were frozen from
the original assets before the first build. Their pinned hashes are checked on
every build/validation. The baseline copy under `sources/` is byte-identical to
the independent pre-refactor audit; rebuilding never regenerates that baseline.
Do not overwrite a frozen snapshot. A later source revision gets a new directory,
explicit source manifest changes and a reviewed baseline change.

The preceding TU revision is `sources/user-tu-afdaca5f8ff3-source-v3/`, derived from
user upload SHA256 `afdaca5f8ff314437f82f8fd0bc06fb70575409e467457e2186e281ac834fcd3`.
All uploaded station rows are preserved. Only Fuzhou two-line source metadata,
transport summary and provenance are corrected, along with the upload's accidental
Chuzhou summary count (121 restored to its actual 14); stale package tables are removed
from the new source copy and recreated by the CLI. This does not independently
verify official station codes or operating status. The new baseline retains the
original CU inventory. LF copies of `card_prefixes.json` and `tu-lookup-20261021.json`
retain their existing pinned hashes without modifying CRLF checkout originals.
The local ignored `tools/revise_uploaded_tu.py` reproduces the source revision;
run it with the upload path before the normal build workflow in a clean checkout.

The current TU source revision is `sources/tu-shenzhen-compat-20261025/`. It copies
that preceding frozen TU database and freezes `tu-shenzhen-5840.sqlite` (SHA256
`2bea9a453673e5a32615abc561f424722539878721860f7046989d8c5af5852e`).
The local ignored `tools/import_shenzhen_tu_compat.py` reproduces the import from
the pre-import `sources.json`; it refuses to overwrite an existing revision:

```powershell
python -X utf8 -m tools.import_shenzhen_tu_compat D:\iteam\TripReader-1.7.17-cn\analysis\reference-data\tu-shenzhen-5840.sqlite
python -X utf8 -m tools.reference_data build
python -X utf8 -m tools.reference_data validate
```

All 326 simplified-Chinese rows and raw values are preserved, including
`source_field=M0.y.b`, `source_key=5180...`, and `source_region_code=5840`.
There are 295 named station records and 31 prefix/operator records; nine unknown
transport types remain NULL. These are **compatibility data, not native TU codes**.
The reviewed rule from `C0597u0.java:592-596` applies only to TU city `5840`, a
16-HEX POS beginning `00000002`, and longest-prefix lookup (minimum length 5)
of `5180 + POS.substring(8)`. Region 42 identifies 深圳 / 广东 / 5840 while
`region_aliases` explicitly retains dictionary ownership under 5180.
Per-row provenance uses `copy_role=compatibility_copy` and
`native_namespace=lookup_key_namespace=local_terminal_or_route`.
`all_records` appends the provenance-joined rows; `native_records` filters
`copy_role='native'` so compatibility entries cannot be presented as native.
The transport summary retains the four known types; unknown counts are recorded
separately in metadata. Global counts are recomputed from actual records (41
regions, 7,811 dictionary records), correcting stale inherited totals without
changing the original 40 city tables. The CU baseline is retained unchanged.

Publication verification on 2026-10-25: after the user closed Navicat's database
connection, the normal `build` and `validate` commands successfully published to
`assets/data/`. Integrity, foreign keys and manifest provenance checks passed.
The TU package SHA256 is
`6632ff0aa4511eeb0d85cfe97da28203045aa2782f9d065c69eb8178ae4a517c`.
The separate `assets/shenzhen-compat-verification/` output is not used at runtime.

The preceding multilingual CU revision is `sources/cu-card-names-20261025/`. It copies the
original frozen CU file without changing any of its 20 tables, indexes, views or
user_version, then adds five tables. The baseline updates CU only; TU's source
and baseline inventory remain unchanged. The frozen incoming `cu-card-names.sqlite`
SHA256 is `82ca546ab9f16106b672bfc03641319a0cde046c406f3c11e78ec4fc7aa49ff8`.
The ignored local importer refuses to overwrite revisions:

```powershell
python -X utf8 -m tools.import_cu_card_names D:\iteam\TripReader-1.7.17-cn\analysis\reference-data\cu-card-names.sqlite
python -X utf8 -m tools.reference_data build
python -X utf8 -m tools.reference_data validate
```

Reproduce the import from the pre-import `sources.json` in a separate checkout.
`tools/` is ignored by git: retain/distribute the importer and modified
`tools/reference_data/normalize.py` separately when handing off the data.

The current CU revision is `sources/cu-card-names-zh-cn-20261025/`.
From the preceding revision's `sources.json`, reproduce it with:

```powershell
python -X utf8 -m tools.import_cu_card_names --simplify-zh-cn
python -X utf8 -m tools.reference_data build
python -X utf8 -m tools.reference_data validate
```

The importer refuses to overwrite an existing revision and retains the old frozen
multilingual snapshot. It drops only `name_zh_tw`, `name_en`, `name_ja` from the two
naming tables, preserving all 36 Chinese names, the Shanghai rule, and provenance
verbatim. The new baseline changes CU only. All 20 original tables and the 17
ordinary-CU number rules remain unchanged. Current schema:

* `cu_card_names` (36): `issuer_code TEXT PRIMARY KEY CHECK(length(issuer_code)=8)`,
  `name_zh_cn`, `source_field`, `source_path`
  (all TEXT NOT NULL), `source_line INTEGER NOT NULL`.
* `cu_name_overrides` (1): `rule_id TEXT PRIMARY KEY`, `issuer_code TEXT NOT NULL`
  references `cu_card_names(issuer_code)`; `requires_map_match`, `min_raw_length`,
  `byte_index`, `high_nibble` (INTEGER NOT NULL); `name_zh_cn` and `source_path`
  (TEXT NOT NULL), `source_line INTEGER NOT NULL`. The Shanghai override retains
  issuer `86982000`, map-match flag 1, minimum raw length 30, byte index 28 and
  high nibble 4. Indices are zero-based.
* `cu_recognition_steps` (7): `step_order INTEGER PRIMARY KEY`, `stage`, `logic`,
  `source_path` (TEXT NOT NULL), `source_line INTEGER NOT NULL`.
* `cu_name_metadata` (10): `key TEXT PRIMARY KEY, value TEXT NOT NULL`.
* `cu_card_number_rules` (17): `rule_id TEXT PRIMARY KEY`, nullable
  `city_code TEXT`, `branch_scope`, `logic`, `source_path`, `source_method`
  (TEXT NOT NULL), `source_line_start`, `source_line_end` (INTEGER NOT NULL).
  These are source-attributed ordinary-CU switch rules from TripReader 1.7.17-cn
  `C0304d.java:4582-4768`, method `m791g`: 16 city cases plus a NULL-city default.
  Helper names and branch exclusions are retained explicitly; these are metadata,
  not personal card numbers, executable runtime rules or an official CU registry.

`cu_name_metadata.language_order` is now `zh-CN (source language index 1)`.
Recognition step 6 describes the fixed Chinese projection, and step 5 uses the
retained Chinese override label. Other source-attributed technical English,
recognition steps and metadata are not UI translations and remain unchanged.
The generated `card_catalog.issuerNames` / `nameOverrides` contain only
`name_zh_cn` plus their existing identifiers, bounds and provenance.
Normalization validates exact naming field sets (rejecting removed language
fields), uppercase eight-hex issuer strings, uniqueness, nonempty Chinese names,
source locations, integer bounds and override issuer references. It neither
renames snake_case fields nor adds these names to legacy `entries`. No new runtime
JSON document is introduced. Rules and recognition metadata remain SQLite tables.
The shared normalizer tool hash changes both package content versions, so a CU-only
data revision also rebuilds TU bytes; this does not imply changes to TU dictionaries.

The TU prefix projection includes all **429** rows in `card_prefixes`, **428**
JSON supplement entries and **347** `issuer_city_codes` rows. All 1,204 input
records and their raw keys are preserved in manifest provenance; the original
tables and JSON snapshot bytes also remain intact. Numeric-looking identifiers
are strings throughout. The database's raw `\\r\\n310517001017` spelling is
retained even though its runtime prefix becomes `310517001017`.

The implementation follows the inspected `KnowledgeBase.fromJsonStrings`,
`_mergePrefixEntries` and `_regionCityInfos` semantics, with the approved addition
of the full prefix table and exclusion of CU cities:

| Domain | Priority (larger wins) |
|---|---|
| Prefix fields | Project supplement 500; currency metadata 400; issuer city table 300; full prefix table 200; JSON 100 |
| TU city objects | TU `regions` 300; TU issuer city table 200; JSON-derived city 100 |
| Issuer reverse lookup | Explicit decision required for differing prefixes sharing an issuer |
| Card kinds | Nonempty `card_meta.cardKinds` replaces JSON `cardKinds` as a whole, matching the current runtime |
| CU catalog | Original catalog order and status metadata preserved; divergent repeated keys require review |

Empty prefix fields do not erase known values unless an explicit decision preserves
the legacy null currency described below. City priority selects a complete
`{code,name,province}` object; a null province from the preferred source remains
null. Neither CU `regions` nor CU `region_codes` contributes to TU cities.
Thus TU `1210` remains 石家庄 and CU `1210` remains 锦州.

Three existing content conflicts have explicit candidate-hash decisions:

* `prefix_cardName:31050608`: keep `issuer_city_codes`'s 福路通·e通卡, matching
  the existing merge; retain 福路通·易通卡 in the full table and provenance.
* `city:8210`: keep TU `regions`' 兰州 / 兰州新区, matching the existing
  region-first city lookup; retain the individual source names.
* `prefix_currency:31048500`: keep the existing runtime's null currency. The
  previously unused full prefix table says `HKD`; that raw value remains intact.
  Adopting it would change wallet-display behavior and requires a separate review.

Configured priorities resolve differing ranks and are reported. Equal-priority
different values are rejected unless `decisions` names an exact candidate and
its candidate-set SHA-256 with a reason. A changed/stale/unused decision is also
rejected. Unnamed, unassigned, unmatched currency and extended prefix records are
listed separately. Unknown names, provinces, region codes and line codes are
never guessed. Extended prefix keys are retained: the inspected runtime currently
looks up prefix lengths 8 through 6, so retaining a longer key does not claim it
is newly recognized by the application.

## CLI commands

```powershell
python -X utf8 -m tools.reference_data --help
python -X utf8 -m tools.reference_data inspect
python -X utf8 -m tools.reference_data inspect data/reference/sources/original-20261020/TrafArch_Database_TU.sqlite
python -X utf8 -m tools.reference_data build
python -X utf8 -m tools.reference_data validate
python -X utf8 -m tools.reference_data diff data/reference/sources/original-20261020/TrafArch_Database_TU.sqlite assets/data/TrafArch_Database_TU.sqlite --original-only --expect-unchanged
python -X utf8 -m tools.reference_data diff data/reference/sources/original-20261020/TrafArch_Database_CU.sqlite assets/data/TrafArch_Database_CU.sqlite --original-only --expect-unchanged
```

Every subcommand accepts `--config` and `--report <local.json>`. Reports are
written atomically; a report cannot overwrite a pinned input, policy, baseline,
or published package. `inspect` without a database emits normalized documents,
all provenance, candidates and diagnostics, including unresolved conflicts.
`validate --baseline <absolute-audit-path>` additionally compares the independent
audit to the frozen baseline copy. `diff` reports schema differences and exact
added/removed row multisets, including raw values and duplicate counts. It works
on two SQLite files or two published package directories. `--original-only`
excludes only `reference_package` and `reference_documents`.

Exit codes: `0` success; `2` rejected/malformed input or unresolved conflicts;
`3` a difference when `diff --expect-unchanged` was requested. Without that flag,
`diff` is informational and returns `0` even when differences exist.

For an independent reproducibility build, choose a local scratch directory:

```powershell
$evidence = Join-Path (Split-Path (Get-Location).Path -Parent) 'work/refactor-20261020'
python -X utf8 -m tools.reference_data build --output-dir (Join-Path $evidence 'task2-repro') --report (Join-Path $evidence 'task2-build-repeat.json')
python -X utf8 -m tools.reference_data diff assets/data (Join-Path $evidence 'task2-repro') --expect-unchanged --report (Join-Path $evidence 'task2-reproducibility.json')
```

No timestamp, random path or absolute machine path enters published content.
The content version hashes the protocol's source descriptors, policy, documents,
tool version/source digest and SQLite engine version. For byte reproducibility,
use the same frozen inputs, policy, Python tool code and SQLite engine. Different
SQLite builds are not asserted to produce identical bytes; validation records and
checks the engine version. The three output hashes must match on the repeat build.

## CSV import and project supplements

Legacy compatibility accepts exactly `City,Code,Type,Line,Station` or
`Prefix,Code,Type,Line,Station`, case-insensitively. Quoted commas, quoted newlines,
UTF-8 BOM and leading zeroes are preserved. Short/extra rows, malformed quoting,
missing codes, absent region context and conflicting explicit City/region fail.
Prefix-mode station imports require `--region`; there is no inferred city from
the source key. Multiple City values stay in separate namespaces.

```powershell
python -X utf8 -m tools.reference_data import-csv local-input.csv --kind stations --protocol CU --source-id local-cu-20261021 --priority 500 --region 3100 --output data/reference/overrides/local-cu-review.json
```

This produces a **review artifact**, not a live station update. It retains all
raw cells, original file bytes in Base64, hashes, record numbers, region, raw key,
selected record references, conflicts and unknown-name diagnostics. Station CSV
cannot express the original databases' protocol-specific field mappings, terminal
context, encoded line-code rules or provenance dependencies. It must receive an
explicit mapping and a reviewed new source revision before publication. Build
rejects an unrecognized station source role instead of silently installing an
unused table or overwriting original source rows.

TU prefix imports have a directly consumable schema. Header:
`Prefix,Issuer,CardName,City,Province,Currency`.

```powershell
python -X utf8 -m tools.reference_data import-csv prefixes.csv --kind card-prefixes --protocol TU --source-id project-tu-20261021 --priority 500 --output data/reference/overrides/project-tu-20261021.json
```

After review, add a source descriptor with a unique `id`, `role:tu_overrides`,
`protocol:TU`, `kind:json`, the relative `file`, file `sha256`/`bytes`, `origin`,
`content_version`, and priority `500` to `sources.json`. Imported `entries` then
participate in the configured project override priority; original database rows
remain unchanged. Prefix supplements do not implicitly add TU city-code mappings.
An empty override document is already registered as the starting point.

For duplicate differing records, run import with `--report` to obtain candidates;
the destination is left unchanged. Provide `--decisions <local.json>` mapping
each emitted conflict id to `winner_record`, `candidates_sha256` and `reason`,
then repeat. All raw records remain in the resulting artifact, including losers.

## Failure behavior and path safety

The tool rejects URL inputs (`http:`, `https:`, `file:` and other schemes), UNC
network paths, `..` traversal components, encoded path components and alternate
data streams. Manifest paths must be relative and remain inside their manifest
directory after resolution, including symlinks. Explicit CLI paths may be local
absolute paths, so use an absolute path for evidence outside the repository.
Historical source URL strings inside JSON are attribution only; they are retained
as data and never fetched.

A build holds an exclusive output-directory lock and stages copied databases in
a temporary directory. It validates original table hashes/schema, SQLite integrity,
foreign keys, metadata, documents, counts and byte hashes **before** publication.
Each file uses `os.replace`; the manifest is replaced last. Existing files are
backed up before replacement, validation is repeated after publication, and any
exception restores previously replaced files (or removes newly created outputs).
A rollback failure preserves the backup directory and reports its location.
Frozen inputs are never mutated. A stale lock after a hard process termination
must be reviewed before removal.

This is per-file atomic replacement with exception rollback, not an OS transaction
across three filenames. Abrupt machine/process termination between replacements
can leave a detectable manifest/hash mismatch; runtime must reject it, and an
offline rebuild restores the set. Do not publish while another process edits the
source configuration. No failure-injection hooks, runtime write migrations or
database vacuum/rebuild operations are hidden in the CLI.

## Verification scope for this delivery

Task 2 uses Python AST/source review, SQLite integrity/foreign-key/content/schema
checks, CLI inspect/build/validate/diff/import, input-rejection evidence and repeat
build byte comparison. It does not run unit tests, APK builds, Gradle, emulators,
device calls, or real-card checks. Runtime integration is another task. Evidence,
changed paths and remaining limits are reported in
`../work/refactor-20261020/task2-report.md`.
