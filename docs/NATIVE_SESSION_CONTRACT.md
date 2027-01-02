# Android native session and channel contract

Task 5, approved refactor dated 2026-10-20; integration keys confirmed with the parent on 2026-10-21.
The install package identity is applicationId `com.kajolno.TrafArch`, which is also the Kotlin
namespace. The NFC wire interface, permissions, Dart protocol, APDU construction,
and response interpretation remain unchanged. The Application class additionally
owns the separate memory adaptation described below.

## Android key attestation exchange

The independent `transit_card_analyzer/android_key_attestation` channel exposes
`createExchangePayload` with `{'challenge': String}`. The challenge is the
server-issued canonical unpadded base64url encoding of 32 bytes. Android puts
those decoded bytes in the attestation extension and signs the original UTF-8
challenge string with `SHA256withECDSA` using the newly attested P-256 key.

The payload contains only `challenge`, `certificateChain` (leaf first), and
`proof` (ASN.1 DER ECDSA signature). Certificates and proof use standard base64
of DER bytes, with padding when required. The app deletes the per-exchange
Keystore alias before returning. Invalid input returns `INVALID_CHALLENGE`;
Keystore failures return `ATTESTATION_FAILED`. Producing a payload does not
establish hardware trust: the server verifies the chain, extension, proof, and
security level. The channel does not make network requests and has no app-flow
call sites.

## NFC wire interface

Memory adaptation uses a separate `transit_card_analyzer/memory` channel. It does
not change the NFC methods, payload keys, session IDs, or physical-close contract.
On HONOR KILL, Dart invalidates its acquisition generation and requests stop,
but the memory reply has its own 2.4-second native deadline and does not wait for
the NFC close barrier. A successful memory reply means the continuation file and
accepted persistence completed; it does not acknowledge physical NFC closure.
Restored data never reconnects an old session. See `ARCHITECTURE.md` for the
memory channel and private recovery-file lifecycle.
If a cold start cannot read the existing checkpoint, waiting for a tag alone
does not discard it. Until a new tag is discovered Dart preserves the unread
file and cannot acknowledge a successful replacement checkpoint.

Channel: **`transit_card_analyzer/nfc`**. All existing method names remain unchanged.

| Method | Session-aware arguments | Legacy arguments | Success |
|---|---|---|---|
| `getFelicaReaderSupport` | none | none | `true` when Android advertises NFC with an adapter (CDD 7.4.4 requires NFC-F reader/writer); `false` with no adapter; `null` if unknown. Does not check HCE-F or individual card compatibility. |
| `scanOnce` | `{'sessionId': String}` | no arguments / null | Existing tag metadata map plus `sessionId: String` |
| `transceive` | `{'sessionId': String, 'apdu': Uint8List or List<int>}` | Direct Uint8List or List<int> | Uint8List containing the unchanged ISO-DEP response, including SW1/SW2 |
| `transceiveFelica` | `{'sessionId': String, 'frame': Uint8List or List<int>}` | Direct Uint8List or List<int> | Uint8List containing the unchanged complete NFC-F response, including LEN |
| `stopScan` | `{'sessionId': String}` | no arguments / null | null, after the requested session's physical close work has finished successfully |

The exact payload keys are **`apdu`** and **`frame`**, not `data`. Both payload types
are accepted in either form. A map may omit `sessionId` for legacy active-session
selection. Payload bytes are copied when accepted; numeric list conversion keeps
the existing low-byte conversion. No framing, status handling, Le correction,
retry, APDU filtering or FeliCa parsing occurs in native transport.

Generate a fresh UUID string in Dart **before invoking `scanOnce`**. Native registers
it synchronously when it receives the method call, before enabling discovery or
queuing connection work. Echoed IDs are identical strings. This allows cancellation
while the discovery future is pending. IDs must be nonblank strings and must never
be reused; a duplicate ID during a controller lifetime is rejected without replacing
the current session. If omitted, native generates a UUID and returns it in the scan
response. The caller cannot target that generated ID before receiving the response.

The ordinary, dedicated NFC-F and native default generators use UUIDv8 strings:
a random scope and a 48-bit attempt counter. Both Dart entry points share one
generator per isolate. Native compresses sequential accepted IDs into ranges,
retaining full retirement work only while close is pending or failed. Legacy
caller-chosen nonblank IDs remain exact. Excess legacy IDs and unusually sparse
sequences use a controller-private, delete-on-close temporary index.

Legacy calls resolve the active session at **method acceptance**, then capture that
session and connection for queued work. Native never re-reads a global connection
when that work executes. A legacy `stopScan()` still means "stop whichever session is
active when the request arrives"; native cannot infer which old Dart attempt sent it.
The parent must use IDs for all new transports and cleanup paths.

### Android foreground discovery

The companion MethodChannel `transit_card_analyzer/nfc_foreground` exposes
`waitForTag` with an explicit fresh `sessionId`. It returns the same metadata
map and echoed ID as ordinary discovery. `NfcSessionController` owns the
waiting session. The ordinary `stopScan` with that ID cancels discovery and
joins its physical close. On delivery Dart promotes the connected session to
one logical read, starting diagnostics and the ordinary application probes.
Idle waiting preserves the last displayed result.

Dart arms discovery on the visible home page after a manual read request.
Backgrounding suspends waiting. If the physical close fails, the home page
exits the waiting prompt and offers a manual retry. The retry must confirm
retirement of the same session before starting a fresh passive wait. As on
the first attempt, no new card evidence is staged until a tag arrives. The normal
scan and directed probe channels share the same retirement barrier.
The UI's discovery guard ends when a tag is promoted to a read. Once the
native close has succeeded, a cancelled exchange's late callback can finish
its original diagnostics without delaying or resetting a new discovery.
Keep a successful release acknowledgement for each outstanding scan until
its final callback returns, even if a later scan has also closed. A failed
close remains eligible for retry.

For a manual home read, Dart can retry discovery once if ISO-DEP or NFC-F
could not connect, or if the link was lost before any response arrived.
The retry requires a successful physical close and uses the existing
`waitForTag` method with a fresh session ID. The rediscovery window lasts
at most two seconds. A received response or failed close prevents this
automatic retry. A retry does not replay exchanges on the old connection.

Only the bounded rediscovery after an actual tag was lost uses the optional
`silentRetry: true` argument of `nfc_foreground.waitForTag`. Android applies
`FLAG_READER_NO_PLATFORM_SOUNDS` throughout that wait, including if the user
needs more time to move the card. A new manual request sends only `sessionId`
and has normal feedback immediately. No wall-clock guess, retained UID or
`NfcAdapter.ignore` is involved. Each wait claims a single discovery. The
main NFC channel, bytes, ownership and close acknowledgements are unchanged.

### Application probe discovery

The ordinary scan polls NFC-A, NFC-B, NFC-F and NFC-V together from the start. It starts a fresh discovery cycle so that a card already held against the phone during foreground idle polling can be delivered to the active scan. The first connected interface determines where the application probes start. ISO-DEP runs its full application pass on the live connection. Dart requests a separate NFC-F session only when the completed ISO-DEP result is eligible for cross-radio association. When NFC-F is available first, the Octopus application can read its purse before the transit applications.

Dart checks eligibility for cross-radio association before leaving either
starting interface. A system code in discovery metadata or an ordinary
Octopus purse alone cannot trigger a directed ISO-DEP probe. A terminal
failure during initial NFC-F Polling preserves the failed frame and original
error. A later purse failure can still leave sufficient product evidence to
associate the other interface. A single discovery with both interfaces
connected still runs both application passes directly.

The companion channel **`transit_card_analyzer/nfc_probe`** accepts **`scanOnce`** with an explicit fresh **`sessionId`** and **`radio`** of **`nfcF`** or **`isoDep`**. It returns ordinary tag metadata on acquisition, or null when the bounded discovery window expires. The radio-specific discovery shares the native controller, retirement barrier and session history with normal discovery. Dart keeps a separate logical attempt ID across physical sessions. Each physical close and subsequent exchange targets its own ID. Cross-radio association uses matching product evidence and rechecks the UID on the *starting* radio. A Type A UID cannot be compared directly with an NFC-F IDm.

Dart skips both directed discoveries if the starting UID is missing, is not
a complete hex byte string, consists only of 00 or FF bytes, or is an NFC-F
identifier of a length other than eight bytes. The starting interface still
runs its application probes. A single discovery providing both connections
requires no UID recheck.

Android permits normal platform feedback on the initial discovery. Both
directions of a companion probe and the starting-radio UID recheck set
`FLAG_READER_NO_PLATFORM_SOUNDS` before discovery. Radio selection, callback
filtering and the NFC-F presence-check delay are independent of this flag.
The standalone NFC-F reader keeps its normal initial feedback.

On each exchange the worker checks the captured connection once. A disconnected
NFC-F handle returns `FELICA_NOT_CONNECTED`. If the link drops during the
exchange, the bridge propagates the transport's original exception, including
`TagLostException`, without a second presence check.

After claiming a tag, the controller first queues connection work on the NFC
worker. A slow reader-mode update cannot hold up submission of that work.
In the same main-loop callback an audible reader then updates only
`FLAG_READER_NO_PLATFORM_SOUNDS` so another discovery during connect or
exchange can stay quiet. The update uses the same callback, technology mask
and presence-check options. It never disables reader mode or replaces the
session. A rejected update leaves the first tag eligible for reading. Silent
retries and directed probes require no additional registration. A new manual
read starts with its own normal feedback flags.

If Android rejects a directed probe before registering its physical ID,
the previous radio has already closed. That rejection leaves no live handle.
A registered probe still requires its own close acknowledgement.

If the close before an optional switch or UID recheck fails or times out,
skip that switch. The final close retries the same physical ID. Only the
starting radio's observations are eligible for saving, and only after a
successful release. A failed retry keeps the release error visible.

While the UID recheck is pending, the live card trace and memory checkpoint
contain only the starting radio's frames. A successful match appends the
companion frames in exchange order. Opt-in diagnostics still record every
attempted exchange even if a cancellation prevents the recheck.
An unbound NFC-F probe may report an IDm mismatch in its error text. Only
its probe status and a generic association note enter the starting card's
application evidence. The original reply remains in opt-in diagnostics.

### Legacy dedicated NFC-F entry point

Channel **`transit_card_analyzer/octopus_nfc`** accepts `scanOnce`,
`transceiveFelica`, and `stopScan` with the session-aware arguments and success
results above. Each call requires an explicit nonblank `sessionId`. `scanOnce`
captures NFC-F reader mode and `FLAG_READER_SKIP_NDEF_CHECK` for that session.
The compatibility channel supplies `EXTRA_READER_PRESENCE_CHECK_DELAY = 500` ms,
retained for the local Octopus balance reader. The Dart balance flow does not
run network waits or periodic keep-alive exchanges. Other readers keep their
existing options. Pause and resume retain these settings. The FeliCa exchange uses `frame` and
returns the complete NFC-F response including LEN. The Dart adapter propagates
platform errors and treats a missing or empty exchange response as a failure.

Both channels share the controller, ID history, active session, command queue,
and retirement barrier. A scan on either channel retires the previous active
session. An ID-scoped stop joins retirement for that ID, even after a later
scan has been accepted. The application probe coordinator checks card association. The scan controller owns session release. The controller skips raw frame logging for its
NFC-F-only sessions.

`NfcDiscoveryLifecycle` starts each discovery with a guarded `disableReaderMode` →
`enableReaderMode` sequence. It checks active-session, foreground and stopped
state before disabling and again before enabling. An NFC-F-only session requires
`android.nfc.tech.NfcF` in the callback before claiming `DISCOVERING`. The
ISO-DEP-specific probe likewise requires `android.nfc.tech.IsoDep`.

The dedicated session has a **55-second native discovery deadline**, starting
when the session is registered. Its callback acts only on that same active,
unstopped session in `WAITING` or `DISCOVERING`. Both this deadline and the
900 ms directed probe deadline leave the main queue on discovery success or
retirement, including replacement, power loss and engine disposal. They do
not cancel the separate physical close timeout. A dedicated NFC-F session
that expires returns `NFC_DISCOVERY_TIMEOUT` with
`sessionId` and the fixed `details.discoveryPhase` value, then retires the session:

| `discoveryPhase` | Native state | Meaning |
|---|---|---|
| `waiting_for_tag` | `WAITING` | No acceptable NFC-F tag has been claimed; an incompatible callback may have been ignored |
| `connecting` | `DISCOVERING` | A tag was claimed, but metadata/connection publication has not completed |

The deadline continues while a waiting session is paused. Dart keeps its
**60-second fallback** and uses the same error code if native does not complete;
that fallback does not invent a native discovery phase. Neither timeout proves
physical release: Dart still performs ID-scoped cleanup and observes the existing
close acknowledgement. Only the two fixed phase values may enter sanitized
diagnostics; arbitrary error details, identifiers and payloads do not.

The reset is informed by [AOSP `NfcService.java`](https://android.googlesource.com/platform/packages/modules/Nfc/+/refs/heads/main/NfcNci/src/com/android/nfc/NfcService.java):
the zero-flags reader-mode branch calls `StopPresenceChecking`, while
`applyRouting` can defer reconfiguration when a tag remains present. The supplied
APK's `com.octopus.f1MOT.F1Detector` uses `ignore(tag, 1, ...)` on some mode switches;
`com.octopus.f1.F1Detector` disables/enables reader mode on pause/resume. These are
comparison evidence, not proof of this device's failure point. TrafArch does not
copy `ignore` or the vendor's complete mode-switching policy.

## Dart ownership and cancellation

```dart
const channel = MethodChannel('transit_card_analyzer/nfc');
// Allocate once per attempt, before invoking native. Never reuse this value.
final String attemptId = createUuid();
final scanFuture = channel.invokeMapMethod<String, dynamic>(
  'scanOnce', <String, Object>{'sessionId': attemptId},
);
// Cancellation can happen here, before scanFuture completes:
// await channel.invokeMethod<void>('stopScan', {'sessionId': attemptId});

try {
  final metadata = await scanFuture;
  if (!isCurrentAttempt(attemptId)) return;
  if (metadata?['sessionId'] != attemptId) {
    throw StateError('Native NFC session mismatch');
  }
  final response = await channel.invokeMethod<Uint8List>(
    'transceive', {'sessionId': attemptId, 'apdu': commandBytes},
  );
  // FeliCa uses 'transceiveFelica' and {'sessionId': attemptId, 'frame': frameBytes}.
  if (!isCurrentAttempt(attemptId)) return;
  // Retain raw bytes and partial results under this immutable attempt ID.
} finally {
  // The captured ID stays valid for idempotent cleanup of this attempt, even if
  // another attempt has started. Do not read a mutable "current ID" here.
  try {
    await channel.invokeMethod<void>('stopScan', {'sessionId': attemptId});
  } on PlatformException catch (error) {
    recordCloseOutcome(attemptId, error); // Preserve any earlier read failure/data.
  }
}
```

This is integration pseudocode, not an executed test. Install a handler on the scan
future immediately so its `NFC_STOPPED` cancellation is consumed. Use independent
failure handling for read and close so cleanup cannot erase an earlier error or
partial evidence. The parent owns the Dart adapter/controller edits.

The coordinator alone closes a session. Parsers borrow immutable session-bound
transport functions. Carry the same attempt guard through awaits, progress,
parsing, publication and archive dispatch; a native guard does not protect later
Dart state updates. Already delivered bytes/metadata belong to their attempt and
must survive a later transport error. Cancellation suppresses not-yet-delivered
native results; it does not manufacture an empty successful response.

## Lifecycle and ordering

The separate EventChannel `transit_card_analyzer/nfc_status` sends an adapter
snapshot on subscription and tracks Android adapter-state broadcasts. Its string
values are `enabled`, `disabled` (including transitions), and `unavailable`
(no adapter). Resume reconciles the current state after background changes.
Only a fully enabled adapter can start a read.
If foreground discovery reports a power error after waiting for its close
reply, it cannot replace a newer adapter state received during that wait.

If `scanOnce` or `waitForTag` rejects an attempt before registration with
`NFC_DISABLED` or `NFC_UNAVAILABLE` and no details, there is no session to
close. A concurrent stop of that same ID can receive `STALE_SESSION` first.
Once rejection is known, the unregistered ID no longer blocks a fresh attempt.
The session-aware discovery calls also recognize the native ID history's
specific registration rejection (`NFC_SCAN_FAILED`, message
`无法登记 NFC 会话，请重试`, no details). An ordinary discovery failure,
even one with no details or an empty foreground reply, still requires an
acknowledged close. The same rules apply to directed probes and UID rechecks.
If power is lost after
registration, pending discovery or exchange replies carry `NFC_DISABLED` with
`details.sessionId`. The accepted session still goes through normal retirement
and its ID-scoped close barrier.
During an exchange, Dart treats this adapter shutdown as the end of the
logical attempt. It keeps the original adapter error code and issues no
companion discovery or UID recheck on behalf of the retired session.
When foreground discovery fails after registration, stopping again joins the
pending close even after the listening flag clears. Manual reads and QR acquisition
wait for that reply. A failed release blocks both until a successful retry.

Native states are `WAITING`, `DISCOVERING`, `CONNECTED`, `METADATA_ONLY`, `CLOSED`.
Reader callbacks capture both the session and its reader registration. A resumed
wait retains its session ID, but callbacks queued before the pause cannot claim
the new registration. The main looper claims only the first eligible discovery
for that same active waiting session. The worker registers every
technology handle before connecting, including the existing optional MIFARE probe.
Connection/metadata publication checks identity again on the main looper.

Normal NFC work is FIFO on one process-wide worker: metadata probes, connects and
transceives. At most **64 uncompleted transceives per session** are accepted, counting
the running command and responses waiting for main-loop delivery. No command can
overtake a previous command on that connection. Process-wide scheduling also keeps
old retirement work ahead of a replacement Activity/engine's later connection work.

Retirement detaches and marks a session closed first, replaces its reader mode
with the foreground idle reader (or disables it outside the foreground) on the
main looper, completes its pending scan/commands with `NFC_STOPPED`, and removes
its queued work. A separate background close worker can interrupt the exact old
technology while its I/O is blocked; no monitor is held across that I/O. A FIFO
retirement barrier waits off-main for abort and the old worker, then sweeps remaining
handles. Once discovery has finished, an acknowledged close removes its handle
from the sweep so a later rediscovery cannot turn that success into a failure.
During discovery the sweep still covers an interrupted handle because an
already-entered `connect()` can complete after abort. Failed closes remain
eligible for the sweep and retry. **A successor cannot connect
until this sweep finishes**, and background cleanup never disables successor reader
mode or reads successor handles. No tag `connect`, `transceive`, `readBlock` or
`close` runs on the main looper.

The ordinary Dart scan waits for the captured session's close reply after acquisition
and before reference-data processing, completion callbacks and archive writes. A
physical release error remains visible alongside any usable observations. Each
published FeliCa system uses the IDm returned by polling that system.

Repeated close of a known retired ID joins an unfinished retirement. After a
failed sweep it retries only unresolved actions on the old handles. A confirmed
close stays idempotent and a retry never changes the current session.
Unknown/stale IDs return `STALE_SESSION` without disabling reader mode. Retired IDs
and duplicate prevention are scoped to the native controller lifetime; Dart IDs
must remain unique across Activity/engine recreation as well.

Close success is an actual completion acknowledgement, not a timeout interpreted
as success. After **10 seconds**, an unfinished close replies `NFC_CLOSE_FAILED`
with `details.closing == true` and `reason == 'close_timeout'`. The physical close
continues, and the successor connection still waits behind the retirement barrier.
Repeating close while that timeout persists returns the same unfinished outcome;
after retirement completes, a repeated close returns success or retries failed actions. Each
individual MethodChannel request receives at most one final reply. Read/discovery
requests cancelled by stop are completed immediately, independently of close time.
The parent's old one-second Dart stop timeout must not be treated as proof of release.

Pause only disables discovery in `WAITING`; resume re-enables the captured waiting
session. An accepted discovery/connected read remains alive while backgrounded,
preserving the existing policy. Starting a scan while paused waits for resume.
Destroy/engine cleanup disposes every handler idempotently and cancels its pending
replies. NFC retirement barriers drain on the shared scheduler; its idle threads
expire without shutting down another controller's scheduler.

While the Activity is foreground and no scan session is active, reader mode stays
enabled with an empty callback and no platform sounds. Accidental tags on other
pages are ignored by the app instead of being dispatched to Android's tag prompt.
Starting a scan replaces that callback with the session-bound discovery callback;
retirement returns to the empty callback. Pausing or disposing the Activity removes
idle reader mode, so the system handles tags normally outside the app. Discovery
and connected reads keep the pause behavior described above.

## Tag metadata compatibility

Existing response keys and meanings are retained:

```text
uid, technologies, atqa, sak, ats, historicalBytes, hiLayerResponse,
nfcBApplicationData, nfcBProtocolInfo, nfcFSystemCode, nfcFManufacturer,
nfcVDsfId, nfcVResponseFlags, mifareType, mifareSize, mifareSectorCount,
mifareBlockCount, mifareManufacturerBlock, mifareBccValid, cardType,
atsDescription, maxTransceiveLength, tagDescription, isoDepConnected,
felicaConnected, timestamp
```

`sessionId` is additive. Optional `metadataIssues` is a list of maps containing
`stage`, `exception` (Java class name) and nullable `message`; failed optional probes
do not discard the other metadata. `ats` remains an alias of historical bytes and
is **not** the full ATS. Existing uppercase spaced-hex encoding and card descriptions
are retained. Full reader mode prefers ISO-DEP and falls back to NFC-F. NFC-F-only discovery explicitly selects NFC-F. Timeouts remain ISO-DEP 5000 ms and NFC-F 3000 ms. The existing best-effort
MIFARE block-0 read is preserved; no authentication or new card capability is added.

If neither interface connected and Android reported an `ISO-DEP` or
`NFC-F connect` issue, the application probes report a connection failure
and retain the discovered tag for diagnostics. When `connect()` returns but
`isConnected` is already false, the attempted interface reports the same
stage with an `IOException` and releases its handle. A connected fallback
interface remains usable. Missing technologies and optional metadata errors
alone do not turn an unsupported card into a failed read.

ISO-DEP historical bytes and the higher-layer response are captured from Android's
discovery metadata before `connect()`. A later connection or APDU failure therefore
does not erase the activation evidence already supplied with the successful scan.
Provider-name lookup and reset-information decoding remain in Dart. The native
transport does not consult the bundled provider registry or add a new MethodChannel.

## NFC errors

| Code | Message / details | Meaning |
|---|---|---|
| `BAD_ARGUMENT` | `APDU 数据格式错误`, `FeliCa 帧格式错误` | Existing payload errors, including malformed list elements |
| `BAD_ARGUMENT` | `sessionId 数据格式错误` | Added: ID exists but is not a nonblank string |
| `NFC_UNAVAILABLE` | `当前设备没有 NFC` | Existing unavailable adapter |
| `NFC_DISABLED` | `请先打开系统 NFC` | Existing disabled adapter |
| `TAG_NOT_CONNECTED` | `ISO-DEP 未连接` | Existing missing/wrong/disconnected ISO-DEP transport |
| `FELICA_NOT_CONNECTED` | `NFC-F 未连接` | Existing missing/wrong/disconnected NFC-F transport |
| `TRANSCEIVE_FAILED` | Original exception message; additive `sessionId`, `exception` details | Existing I/O failure code; does not imply that every failure is tag loss |
| `NFC_STOPPED` | `扫描已停止` | Cancelled/replaced/disposed scan or accepted outstanding command |
| `STALE_SESSION` | `NFC 会话已失效`; `sessionId`, optional `activeSessionId` | Added: stale/unknown ID or reused scan ID; no current-session mutation |
| `NFC_BUSY` | `NFC 指令队列已满`; `sessionId` | Added: bounded command queue full; command was not sent |
| `NFC_SCAN_FAILED` | `无法登记 NFC 会话，请重试` without details, or exception message with session/exception details | Rejected session registration, reader-mode setup or fatal discovery error |
| `NFC_DISCOVERY_TIMEOUT` | `八达通 NFC-F 发现超时，请重新贴卡。`; `sessionId`, fixed `discoveryPhase` | Dedicated NFC-F discovery/connection deadline; retires the session, not a close-success acknowledgement |
| `NFC_CLOSE_FAILED` | `NFC 连接关闭失败`; `sessionId`, `closing`, plus `errors` or timeout `reason` | Added: truthful incomplete/failed close acknowledgement |

Unknown methods remain `notImplemented`. Platform errors remain errors, never empty
successful frames. Native keeps exception class/message rather than guessing a
protocol diagnosis. Full typed failure translation and partial archive retention
belong to the parent Dart integration.

Android NFC warnings in system logs use fixed operation names and optionally
the exception class. The framework may include a tag identifier in an exception
message. Original metadata issues and close errors remain in the private channel
replies. This does not change the separate debug-only ISO-DEP trace.

## QR and file channels

| Channel | Methods | Preserved results |
|---|---|---|
| `transit_card_analyzer/qr_image` | `pickImage` | Cached absolute image path; null on user cancellation |
| `transit_card_analyzer/export` | `saveToDownloads` with `fileName`, `content` | `Download/<actual name>` on API 29+ or `Download/` if the name cannot be queried after publication. Older Android returns an absolute path. |

On API 29+, writing the stream alone does not complete the export. Clearing
`IS_PENDING` must update the inserted item. A failed write or publication
returns `EXPORT_FAILED` and attempts to discard only that pending item.
Once published, the optional name lookup waits at most 500 ms. A blocked
provider leaves the download intact and the channel returns `Download/`.
Check cancellation before opening the stream and again after closing it,
before clearing `IS_PENDING`. Disposal or interruption before that final
check discards the pending item. Publication already in progress remains
subject to the system I/O boundary below.

Permission request codes remain storage **1001**, image picker **1002**. API 29+
uses MediaStore Downloads; older supported Android requests the existing
`WRITE_EXTERNAL_STORAGE` permission. Photo picker/GET_CONTENT fallback is retained.
For the photo picker and SAF documents, cancellation still returns null.
A confirmed selection without a URI releases the request and reports
`IMAGE_READ_FAILED`, `DOCUMENT_READ_FAILED` or `DOCUMENT_WRITE_FAILED`
according to the operation. The user can immediately retry.
On API 26–28 the export is staged in a hidden temporary file in the same
directory. The worker checks cancellation, reserves an unused name, then
moves the complete file into place. On cancellation or a failed move it
attempts to remove its own temporary file and empty reservation only.
Exports whose file name ends in `.json` use the `application/json` MIME type;
other text exports retain `text/plain`. The method name and argument keys are unchanged.
After the Dart picker times out, a late success is used only to release that
request's private cached copy. A late failure cannot alter a later selection.
Once the picker result arrives, an unfinished copy is retired at the original
five-minute deadline, on a retry after that deadline, or on handler disposal.
The worker registers its own path before opening the provider. Cancellation
also removes that undelivered path off the UI thread without waiting for the
provider to close. The worker checks cancellation between blocks. A second worker lets
one retry proceed if a provider is still blocked. Further work fails promptly
if both are blocked. A system chooser still awaiting its result keeps code
1002 until that result arrives, and an expired result starts no copy.
If Android disposes the handler before a worker can return its copy, the
worker's completion discards that file without sending another channel reply.
The picker closes the input stream and its descriptor before returning a path.
If either close fails after copying, it removes the undelivered private copy.
Each request reserves its own `picked_<digits>.img` under `qr_picked`.
Only the first request per process sweeps leftover copies from a previous
process. Further picks leave paths still used by the QR or card-face decoder
alone. Each consumer releases its own path after use.
Camera scanning uses the in-app scanner; the Google Code Scanner channel and module
warm-up have been removed.

Both UI shells use a shared acquisition owner. Before opening the camera or
photo picker it awaits the ordinary and Octopus NFC close acknowledgements;
NFC cannot restart while acquisition or camera teardown is pending. The
QR page and acquisition owner preserve local card processing and saving
when the NFC session has already acknowledged a successful close. The
scanner serializes camera start/stop around permission and foreground changes.
The scanner uses the root navigator so a rail selection cannot bypass its
close confirmation. The QR result page itself keeps ordinary navigation.
If the scanner mounts while the app is inactive, hidden, paused or detached,
it waits for the resumed lifecycle event before requesting camera startup.
Frames delivered while the app is inactive are ignored, including callbacks
already queued before camera stop. They cannot dismiss the scan page.
Back or barcode detection waits for camera stop before popping; a failed stop
keeps the camera screen open for retry. On Android the retry uses the installed
`mobile_scanner` 7.5 channel's existing forced stop, because both the Dart
controller and the plugin cache can already report stopped after a failed
call. No TrafArch NFC or file method names or arguments change.
Cancellation/failure codes/messages at these boundaries are:
`PICK_IN_PROGRESS`, `PICKER_UNAVAILABLE`, `IMAGE_READ_FAILED`, `IMAGE_READ_BUSY`,
`IMAGE_TOO_LARGE`, `PICK_CANCELLED`, `PICK_TIMEOUT`,
`BAD_ARGUMENT`, `PERMISSION_DENIED`, `EXPORT_FAILED`, `EXPORT_CANCELLED`.
The image picker maps provider failures to fixed messages. It does not log
provider exception messages or include a user's URI in error replies.

`EXPORT_IN_PROGRESS` / `导出正在等待存储权限` is additive: a second permission-waiting
export is rejected instead of overwriting the first pending result. Image selection
remains busy through its cache copy. Disposal cancels in-flight copy/write replies
as well as UI/permission waits. Late callbacks target their captured once-only reply;
they cannot take a successor request. File/copy operations already inside system I/O
may finish after cancellation; cancellation is not a rollback of a completed write.

## Android app updates

The independent `transit_card_analyzer/updates` channel is registered in
`MainActivity`. The NFC session contract and all its method names are unchanged.
The activity reports whether it is resumed. File and package work runs on one
process-wide executor shared with the internal install receiver. UI launches
and replies run on the main thread.

| Method | Input | Result |
| --- | --- | --- |
| `claimColdStart` | none | A process-wide Boolean claim for one automatic check after consent. The first claim also prunes old private files. |
| `device` | none | Installed `version`, `build`, `sdk`, ordered `abis`, `distributionChannel` (`direct`, `googlePlay`, `unknown`) and `trusted` (direct APK updates only). |
| `openPlayStoreDetails` | none | Foreground Play builds only. Opens the fixed TrafArch listing, returning `store`, `web` or `unavailable`. No APK fallback. |
| `prepare` | target | Native-owned staging path inside the update cache. Only Dart appends `.part` while streaming. |
| `inspect` | target | Returns true after verifying and promoting the staged APK. |
| `cancelDownload` | none | Releases the channel's own unverified attempt. |
| `cached` / `discard` | target | Reverify a ready file, or explicitly remove the specified download. |
| `prepareInstaller` | target | Recheck the cached APK and its full digest, identity and ABI. Issue an opaque, single-use ticket for this engine. |
| `openInstaller` | ticket | After another safety check, open the verified APK in Android's chosen handler. Return `returned`, `cancelled` or `failed`. An unavailable handler raises `installer_unavailable`. |
| `cancelInstaller` | ticket | Invalidate an interrupted handoff without deleting the verified file. |
| `canInstall` / `openSettings` | none | Only for the explicitly selected fallback. Query the per-source grant or open this package's settings after a user action. |
| `stageInstall` | target | Recheck identity and hash the exact bytes written to an unsealed Android session. Return the prepared session ID. |
| `submit` | session ID | After Flutter rechecks unsaved data and visibility, seal this engine's prepared session and return its ID. |
| `cancelInstall` | session ID | Release the matching uncommitted session while retaining the verified APK. |
| `status` | none | Reconcile the installed version and recorded session. Returns `state` and, where available, `sessionId`, `build`, `sha256`, `canAbandon`. |
| `confirm` / `abandon` | session ID | Launch a matching live confirmation in the foreground or cancel an eligible recorded session on user request. |
| `installChanged` | native → Dart | Signal a status refresh. Never carries an Intent or APK. |

The target contains only `version`, `build`, `minSdk`, `abi`, `bytes`, and
`sha256`. Dart cannot supply an arbitrary install path or package name.
The default path uses the foreground activity and an implicit `ACTION_VIEW`
with the APK MIME type. `UpdateFileProvider` grants temporary read permission
only for that APK. Android resolves the installer. Request codes in the range
`0x3000` through `0x3fff` are independent of QR and document requests. A
return without a result or a cancellation keeps the verified APK. Only a
trusted installed build at or above the target confirms completion. A cold
start rechecks the current installation and never replays the launch.

If the launch is unavailable or the handler explicitly reports failure, the
user can retry or select the session fallback. For this path only, the
explicit, non-exported receiver checks an unguessable per-session token and
session ID. The confirmation intent remains in process memory. The small
atomic record in no-backup storage survives process death. Neither a submitted
session nor returning to the foreground implies success. See the
[reconciliation and device test guide](ANDROID_UPDATES.md).

## Verification boundary

This contract describes source implementation and required Dart integration.
The Octopus addition has Dart channel/lifecycle tests, Kotlin type checking and
an isolated JVM lifecycle smoke check; no APK build or emulator run was performed
for this change. The local balance reader's frame flow was additionally captured
from the supplied third-party app on a real Octopus card on 2026-11-17: that
logging establishes the card command/response bytes and the balance formula, not
TrafArch's own end-to-end native transport on a device. These checks do not
establish driver abort latency or final Android package compatibility.
