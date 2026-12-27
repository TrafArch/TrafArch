import 'dart:async';

import 'package:flutter/services.dart';

import '../../../platform/nfc/felica_channel.dart';
import '../../../platform/nfc/nfc_models.dart';
import '../../../platform/nfc/nfc_service.dart';
import '../../../platform/nfc/nfc_session_id.dart';
import '../../../platform/nfc/transport_failure_mapper.dart';
import '../../../protocols/felica/felica.dart' show FelicaReadStateInfo;
import '../../../protocols/transport/transport_failure.dart';
import '../domain/card_read_outcome.dart';
import '../domain/captured_frame.dart';
import 'card_read_coordinator.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../../shared/diagnostics/diagnostic_event.dart';
import '../../../shared/diagnostics/raw_data_category.dart';
import 'card_diagnostic_capture.dart';
import 'parser_diagnostic_capture.dart';
import 'response_diagnostic_capture.dart';

enum ScanPhase {
  idle,
  waiting,
  reading,
  processing,
  complete,
  failed,
  cancelled,
}

/// Single owner of acquisition, generation checks and native session teardown.
class ScanController extends OwnedNotifier {
  ScanController({
    required this.channel,
    required this.felicaChannel,
    required this.coordinator,
    required this.logEvent,
    this.diagnostics,
  });
  final NfcChannel channel;
  final FelicaChannel felicaChannel;
  final CardReadCoordinator coordinator;
  final void Function(String) logEvent;
  final DiagnosticRecorder? diagnostics;
  final _recordings = <String, _ScanRecording>{};
  Future<void> Function(CardReadOutcome, String, DateTime, bool Function())?
  onCompleted;
  void Function()? onStarted;
  void Function(NfcScanResult tag)? onTagDiscovered;
  ScanPhase phase = ScanPhase.idle;
  String? _session;
  // A logical capture can own successive physical sessions, never concurrently.
  final _probeSessions = <String, String>{};
  NfcScanResult? tag;
  CardReadOutcome? outcome;
  String? error;
  String? _errorCode;
  String? releaseError;
  String? _closing;
  String? _released;
  final _pendingCloses = <String, Future<void>>{};
  TransportFailure? _terminalFailure;
  int? progress;
  bool autoScanConsumed = false;
  bool get scanning => phase == ScanPhase.waiting || parsing;
  bool get parsing =>
      phase == ScanPhase.reading || phase == ScanPhase.processing;
  final List<String> _trace = [];
  final List<CapturedFrame> _frames = [];
  List<CapturedFrame> get frames => List.unmodifiable(_frames);
  List<String> get trace => List.unmodifiable(_trace);

  bool _current(String id) => !disposed && _session == id;

  static bool _adapterError(String? code) =>
      code == 'NFC_DISABLED' || code == 'NFC_UNAVAILABLE';

  // Only Android's explicit registration rejection proves this ID never
  // owned a handle. Older discovery failures can omit session details too.
  bool _rejectedBeforeRegistration(PlatformException failure) =>
      failure.details == null &&
      (_adapterError(failure.code) ||
          (channel is SessionNfcChannel &&
              failure.code == 'NFC_SCAN_FAILED' &&
              failure.message == '无法登记 NFC 会话，请重试'));

  bool get failedForNfcAdapter => _adapterError(_errorCode);

  /// Only a failed connection or a lost first exchange can be retried without
  /// replacing any received card evidence. Unknown I/O is not proof of loss.
  bool get lostBeforeFirstResponse =>
      tag != null &&
      (_terminalFailure?.kind == TransportFailureKind.disconnected ||
          _terminalFailure?.kind == TransportFailureKind.tagLost) &&
      !_frames.any((frame) => frame.response != null);

  void adapterEnabled() {
    if (disposed || !failedForNfcAdapter) return;
    _errorCode = null;
    error = null;
    if (phase == ScanPhase.failed) phase = ScanPhase.idle;
    notifyListeners();
  }

  // An armed reader has no diagnostic record, progress or UI result of its
  // own. The same physical session is promoted on the first accepted tap.
  String? _listening;
  bool get listening => _listening != null;

  // Discovery may already have failed and cleared the live session while
  // native retirement is still in flight. All later stops share its reply.
  bool get releasing =>
      _session == null && _pendingCloses.containsKey(_closing);

  Future<NfcScanResult?> waitForTag({bool silentRetry = false}) async {
    final native = channel;
    if (native is! ForegroundNfcChannel ||
        disposed ||
        scanning ||
        listening ||
        releaseError != null ||
        _pendingCloses.isNotEmpty) {
      return null;
    }
    final id = nextNfcSessionId();
    _session = _listening = id;
    try {
      final result = await native.waitForTag(id, silentRetry: silentRetry);
      if (!_current(id)) return null;
      if (result.sessionId != id) {
        throw PlatformException(code: 'STALE_SESSION');
      }
      return result;
    } on PlatformException catch (failure) {
      final rejected = _rejectedBeforeRegistration(failure);
      if (!_current(id)) {
        if (rejected) _clearUnregisteredClose(id);
        return null;
      }
      if (rejected) {
        _session = _listening = null;
      } else {
        await stopListening();
      }
      if (failure.code == 'NFC_STOPPED') return null;
      rethrow;
    } catch (_) {
      if (!_current(id)) return null;
      await stopListening();
      rethrow;
    }
  }

  // A concurrent stop can receive STALE_SESSION before discovery reports
  // that discovery never registered this ID. Never retire another attempt.
  void _clearUnregisteredClose(String id) {
    if (disposed || _closing != id || _session != null) return;
    _closing = null;
    releaseError = null;
    notifyListeners();
  }

  Future<void> stopListening() async {
    final id = _listening ?? (releasing ? _closing : null);
    if (id == null) return;
    _session = _listening = null;
    _closing = id;
    await _close(id);
    if (_closing == id && releaseError == null) _closing = null;
  }

  // Keep the last accepted evidence available if a foreground candidate is
  // declined. Session IDs, close ownership and diagnostics are never restored.
  void Function() preserveEvidence() {
    final previousTag = tag;
    final previousOutcome = outcome;
    final previousTrace = trace;
    final previousFrames = frames;
    return () {
      tag = previousTag;
      outcome = previousOutcome;
      _trace
        ..clear()
        ..addAll(previousTrace);
      _frames
        ..clear()
        ..addAll(previousFrames);
    };
  }

  Future<void> scanOnce({NfcScanResult? discovered}) async {
    if (disposed || scanning || releasing) return;
    if (discovered != null &&
        (!listening || discovered.sessionId != _listening)) {
      return;
    }
    if (discovered == null && listening) await stopListening();
    if (disposed || scanning || releaseError != null) return;
    final id = discovered?.sessionId ?? nextNfcSessionId();
    _listening = null;
    final recording = _ScanRecording(diagnostics?.startSession(id));
    recording.started = recording.sink?.recording == true;
    _recordings[id] = recording;
    final attemptDone = Completer<void>();
    recording.done = attemptDone;
    recording.sink?.event('scan_waiting', phase: DiagnosticPhase.waiting);
    _session = id;
    phase = ScanPhase.waiting;
    error = null;
    _errorCode = null;
    releaseError = null;
    _terminalFailure = null;
    progress = null;
    tag = null;
    outcome = null;
    _trace.clear();
    _frames.clear();
    onStarted?.call();
    notifyListeners();
    var discoveryReturned = false;
    var rejectedBeforeRegistration = false;
    var releaseRequested = false;
    try {
      final native = channel;
      final found =
          discovered ??
          (native is SessionNfcChannel
              ? await native.scanSession(id)
              : await native.scanOnce());
      discoveryReturned = true;
      if (!_current(id)) return;
      if (found?.sessionId != null && found!.sessionId != id) {
        throw const TransportFailure(
          kind: TransportFailureKind.staleSession,
          code: 'STALE_SESSION',
          message: '原生返回了不属于当前读取的标签',
        );
      }
      // Waiting for discovery does not yet consume any card data. A logging
      // switch enabled during that wait must apply to this first card too.
      refreshWaitingDiagnostics();
      tag = found;
      if (found == null) {
        recording.result = DiagnosticOutcome.noCard;
        phase = ScanPhase.complete;
        return;
      }
      recording.sink?.event(
        'tag_discovered',
        phase: DiagnosticPhase.reading,
        data: {
          'isoDepConnected': found.isoDepConnected,
          'felicaConnected': found.felicaConnected,
          'technologies': found.technologies,
        },
      );
      for (final issue in found.metadataIssues) {
        _log(
          'NFC metadata [${issue.stage}] ${issue.exception}: ${issue.message ?? ""}',
          persist: false,
        );
        recording.sink?.event(
          'metadata_issue',
          level: DiagnosticSeverity.warning,
          phase: DiagnosticPhase.reading,
          data: {
            'stage': issue.stage,
            'exception': issue.exception,
            'message': issue.message,
          },
        );
      }
      autoScanConsumed = true;
      phase = ScanPhase.reading;
      onTagDiscovered?.call(found);
      notifyListeners();
      final result = await coordinator.read(
        found,
        selectRadio: native is NfcProbeChannel
            ? (radio) {
                // A checkpoint or cancellation can happen before the UID
                // recheck. Only expose the second radio once it is bound.
                recording.companion ??= (
                  frames: <CapturedFrame>[],
                  trace: <String>[],
                  primaryFailure: _terminalFailure,
                );
                return _selectRadio(native, id, radio);
              }
            : null,
        apdu: (bytes) => _exchange(id, bytes, false),
        felica: (bytes) => _exchange(id, bytes, true),
        onStage: (stage) {
          if (_current(id)) {
            recording.stage = stage;
            _log('== $stage ==', persist: false);
            recording.sink?.event(
              'protocol_stage',
              phase: DiagnosticPhase.reading,
              data: {'name': stage},
            );
          }
        },
        onProgress: (value) {
          if (!_current(id) || !parsing) return;
          // Finishing one interface can still leave a companion probe and
          // UID recheck. The logical read owns the final 100%.
          if (value >= 100 || (progress != null && value <= progress!)) return;
          progress = value.clamp(0, 99);
          notifyListeners();
        },
      );
      if (!_current(id)) return;
      if (recording.companion case final companion?) {
        recording.companion = null;
        if (result is TransitReadOutcome && result.felica != null) {
          _frames.addAll(companion.frames);
          _trace.addAll(companion.trace);
        } else {
          // Keep the physical probe in diagnostics without decoding it as
          // part of the first card.
          recording.frames.length = _frames.length;
          _terminalFailure = companion.primaryFailure;
        }
      }
      // All physical frames have been copied. The attempt ID remains owned by
      // this scan for decoding/publication, independently of the radio handle.
      releaseRequested = true;
      await _close(id);
      if (!_current(id)) return;
      outcome = result;
      final applications = switch (result) {
        TransitReadOutcome(:final applications) ||
        UnsupportedReadOutcome(:final applications) => applications,
        FelicaReadOutcome(:final applications) => applications,
      };
      _terminalFailure ??= applications
          .map((a) => a.transportFailure)
          .whereType<TransportFailure>()
          .where((f) => f.stopsSession)
          .firstOrNull;
      for (final decoded in captureResponseFields(result, recording.frames)) {
        recording.sink?.event(
          'response_fields',
          phase: DiagnosticPhase.processing,
          data: decoded,
        );
      }
      recording.sink?.event(
        'card_info',
        phase: DiagnosticPhase.processing,
        data: captureCardInfo(result),
      );
      if (recording.sink?.recording == true) {
        try {
          for (final record in captureParserRecords(result)) {
            recording.sink?.event(
              'parser_record',
              phase: DiagnosticPhase.processing,
              data: record,
            );
          }
        } catch (_) {
          recording.sink?.event(
            'capture_gap',
            level: DiagnosticSeverity.warning,
            data: {'reason': 'parser_fields_unavailable'},
          );
        }
      }
      if (result case TransitReadOutcome(:final card)) {
        for (final record in captureProcessRecords(card)) {
          recording.sink?.event(
            'process_record',
            phase: DiagnosticPhase.processing,
            data: record,
          );
        }
      }
      recording.result = switch (result) {
        UnsupportedReadOutcome() => DiagnosticOutcome.unsupported,
        _ => DiagnosticOutcome.success,
      };
      recording.sink?.event(
        'read_result',
        phase: DiagnosticPhase.processing,
        data: {
          'family': switch (result) {
            TransitReadOutcome() => 'transit',
            FelicaReadOutcome() => 'felica',
            UnsupportedReadOutcome() => 'unsupported',
          },
          'frames': recording.frameCount,
        },
      );
      // Empty or unexpected Polling replies also leave us without an IDm.
      // A platform failure keeps its own code and reconnect policy below.
      if (result case FelicaReadOutcome(:final card)
          when card.idm == null &&
              _terminalFailure == null &&
              card.state.isFailure) {
        final status = card.statuses.firstWhere((s) => s.state.isFailure);
        error = '${status.stage}：${status.message}';
        _errorCode = status.rawResponse?.isEmpty == true
            ? 'FELICA_NO_RESPONSE'
            : 'FELICA_MALFORMED';
        recording.result = DiagnosticOutcome.failed;
        recording.sink?.event(
          'scan_error',
          level: DiagnosticSeverity.error,
          data: {'errorCode': _errorCode, 'error': error},
        );
        phase = ScanPhase.failed;
        return;
      }
      if (_terminalFailure case final failure?) {
        error = failure.toString();
        _errorCode = failure.code;
        // A lost first exchange produced no data to process. Finish the
        // foreground attempt as failed as soon as its close is confirmed.
        if (discovered != null && lostBeforeFirstResponse) {
          phase = ScanPhase.failed;
          return;
        }
      }
      phase = ScanPhase.processing;
      notifyListeners();
      await onCompleted?.call(result, id, found.timestamp, () => _current(id));
      if (!_current(id)) return;
      phase = error == null ? ScanPhase.complete : ScanPhase.failed;
      if (error == null && releaseError == null) progress = 100;
    } on PlatformException catch (e) {
      rejectedBeforeRegistration =
          !discoveryReturned && _rejectedBeforeRegistration(e);
      recording.failure(e.code, '$e', details: e.details);
      if (e.code == 'NFC_STOPPED') recording.cancelled = true;
      if (_current(id) && e.code != 'NFC_STOPPED') {
        error = e.message ?? e.code;
        _errorCode = e.code;
        phase = ScanPhase.failed;
      }
    } catch (e) {
      recording.failure(
        e is TransportFailure ? e.code ?? e.kind.name : 'SCAN_FAILED',
        '$e',
      );
      if (_current(id)) {
        error = '$e';
        if (e is TransportFailure) _terminalFailure ??= e;
        _errorCode = e is TransportFailure ? e.code : null;
        phase = ScanPhase.failed;
      }
    } finally {
      if (!rejectedBeforeRegistration && !releaseRequested) {
        // Even a stale attempt closes only its own native handle.
        await _close(id);
      } else if (rejectedBeforeRegistration) {
        _clearUnregisteredClose(id);
      }
      recording.finish();
      _recordings.remove(id);
      attemptDone.complete();
      if (_current(id)) {
        if (rejectedBeforeRegistration) _session = null;
        if (scanning) {
          phase = error == null ? ScanPhase.complete : ScanPhase.failed;
        }
        notifyListeners();
      }
    }
  }

  Future<NfcScanResult?> _selectRadio(
    NfcProbeChannel native,
    String id,
    NfcProbeRadio radio,
  ) async {
    void checkCurrent() {
      if (!_current(id)) throw PlatformException(code: 'STALE_SESSION');
    }

    checkCurrent();
    try {
      await native.closeSession(_probeSessions[id] ?? id);
    } catch (failure) {
      checkCurrent();
      if (failure is! TimeoutException &&
          !(failure is PlatformException &&
              failure.code == 'NFC_CLOSE_FAILED')) {
        rethrow;
      }
      // Abort the optional switch. The final close still owns this exact
      // handle and must confirm retirement before the first read can be saved.
      _recordings[id]?.sink?.event(
        'probe_close_failed',
        level: DiagnosticSeverity.warning,
        phase: DiagnosticPhase.reading,
        data: {'radio': radio.name, 'error': '$failure'},
      );
      return null;
    }
    checkCurrent();
    final physicalId = nextNfcSessionId();
    _probeSessions[id] = physicalId;
    final recording = _recordings[id];
    recording?.selectedApplication = null;
    recording?.selectedDirectory = null;
    final NfcScanResult? next;
    try {
      next = await native.probeSession(physicalId, radio);
    } on PlatformException catch (failure) {
      if (_rejectedBeforeRegistration(failure) &&
          _probeSessions[id] == physicalId) {
        // The preceding radio has already acknowledged its close and the
        // replacement never registered. There is no remaining physical ID.
        _probeSessions.remove(id);
        recording?.closing();
        recording?.closed();
        if (_current(id)) _released = id;
        _clearUnregisteredClose(id);
      }
      checkCurrent();
      if (failure.code == 'NFC_SCAN_FAILED' ||
          failure.code == 'NFC_DISCOVERY_TIMEOUT') {
        return null;
      }
      rethrow;
    }
    checkCurrent();
    if (next != null && next.sessionId != physicalId) {
      throw PlatformException(code: 'STALE_SESSION');
    }
    // A terminal error on the closed radio does not invalidate this new
    // physical connection. Its original failed frame remains in diagnostics.
    if (next != null) _terminalFailure = null;
    return next;
  }

  Future<List<int>> _exchange(String id, List<int> bytes, bool isFelica) async {
    if (!_current(id)) {
      throw const TransportFailure(
        kind: TransportFailureKind.staleSession,
        code: 'STALE_SESSION',
        message: '读取会话已失效',
      );
    }
    final failure = _terminalFailure;
    if (failure != null && failure.stopsSession) throw failure;
    final at = DateTime.now();
    final clock = Stopwatch()..start();
    final recording = _recordings[id];
    final frameIndex = recording?.frameCount ?? _frames.length;
    final coordinates = classifyRawCommand(bytes, felica: isFelica);
    final context = <String, Object?>{
      'category': coordinates.category.name,
      'categoryLabel': coordinates.category.label,
      'sfi': coordinates.sfi,
      'recordNumber': coordinates.recordNumber,
      'protocolStage': recording?.stage,
      'selectedApplication': recording?.selectedApplication,
      'selectedDirectory': recording?.selectedDirectory,
    };
    var recorded = false;
    recording?.sink?.event(
      'exchange_started',
      phase: DiagnosticPhase.reading,
      data: {
        'index': frameIndex,
        'transport': isFelica ? 'nfc-f' : 'iso-dep',
        'command': bytes,
        ...context,
      },
    );
    try {
      final physicalId = _probeSessions[id] ?? id;
      final nfc = channel;
      final nfcF = felicaChannel;
      final response = isFelica
          ? (nfcF is SessionFelicaChannel
                ? await nfcF.exchangeSession(physicalId, bytes)
                : await nfcF.transceive(bytes))
          : (nfc is SessionNfcChannel
                ? await nfc.exchangeSession(physicalId, bytes)
                : await nfc.transceive(bytes));
      // A delivered response is evidence for its captured attempt even if UI
      // publication was cancelled while the physical exchange was pending.
      recording?.frame(
        bytes,
        response,
        isFelica,
        frameIndex,
        at,
        clock.elapsedMicroseconds,
        context: context,
      );
      if (!isFelica &&
          recording != null &&
          bytes.length >= 5 &&
          bytes[1] == 0xA4 &&
          bytes[4] > 0 &&
          bytes.length >= 5 + bytes[4] &&
          response.length >= 2 &&
          response[response.length - 2] == 0x90 &&
          response.last == 0) {
        final name = _hex(bytes.sublist(5, 5 + bytes[4]));
        if (bytes[2] == 4) {
          recording.selectedApplication = name;
          recording.selectedDirectory = null;
        } else if (bytes[2] == 0 && bytes[4] == 2) {
          if (name == '3F 00') recording.selectedApplication = null;
          recording.selectedDirectory = name;
        }
      }
      recorded = true;
      if (!_current(id)) {
        recording?.sink?.event(
          'late_response_ignored',
          data: {'index': frameIndex},
        );
        throw PlatformException(code: 'STALE_SESSION');
      }
      (recording?.companion?.frames ?? _frames).add(
        CapturedFrame(
          sessionId: id,
          index: frameIndex,
          transport: isFelica ? 'nfc-f' : 'iso-dep',
          capturedAt: at,
          command: bytes,
          response: response,
        ),
      );
      _log(
        '>> ${isFelica ? 'FeliCa ' : ''}${_hex(bytes)}\n<< ${_hex(response)}',
        persist: false,
      );
      return response;
    } catch (e, stack) {
      final failure = mapNfcFailure(e, stack);
      // Keep this attempt's failed command even after cancellation/replacement.
      if (!recorded) {
        recording?.frame(
          bytes,
          null,
          isFelica,
          frameIndex,
          at,
          clock.elapsedMicroseconds,
          failure: failure,
          context: context,
        );
      }
      if (_current(id)) {
        if (failure.stopsSession) _terminalFailure = failure;
        (recording?.companion?.frames ?? _frames).add(
          CapturedFrame(
            sessionId: id,
            index: frameIndex,
            transport: isFelica ? 'nfc-f' : 'iso-dep',
            capturedAt: at,
            command: bytes,
            error: '$e',
            errorCode: e is PlatformException ? e.code : null,
          ),
        );
        _log(
          '>> ${isFelica ? 'FeliCa ' : ''}${_hex(bytes)}\n!! $e',
          persist: false,
        );
      }
      throw failure; // Failure is never converted into an empty card response.
    }
  }

  void _log(String message, {bool persist = true}) {
    final recording = _recordings[_session];
    (recording?.companion?.trace ?? _trace).add(message);
    if (!persist && diagnostics == null) {
      logEvent(message);
    }
    // All frames remain available for the current read; persistent logging is
    // governed independently by SettingsController.
    if (persist) {
      final sink = recording?.sink;
      if (sink != null) {
        sink.event(
          'message',
          phase: DiagnosticPhase.processing,
          data: {'message': message},
        );
      } else {
        logEvent(message);
      }
    }
  }

  void addDiagnostic(String message) => _log(message);

  void refreshWaitingDiagnostics() {
    final id = _session;
    final recording = _recordings[id];
    if (disposed ||
        phase != ScanPhase.waiting ||
        id == null ||
        recording == null ||
        recording.started) {
      return;
    }
    final sink = diagnostics?.startSession(id);
    if (sink?.recording != true) return;
    recording.sink = sink;
    recording.started = true;
    sink!.event(
      'scan_waiting',
      phase: DiagnosticPhase.waiting,
      data: {'loggingEnabledWhileWaiting': true},
    );
  }

  void addStructuredDiagnostic(
    String id,
    String type,
    Map<String, Object?> data,
  ) {
    if (!_current(id)) return;
    _recordings[id]?.sink?.event(
      type,
      phase: DiagnosticPhase.processing,
      data: data,
    );
  }

  /// Shutdown joins accepted acquisition before closing its diagnostic writer.
  Future<void> finishPending() async {
    await Future.wait([
      for (final recording in _recordings.values)
        if (recording.done != null) recording.done!.future,
    ]);
  }

  Future<void> _close(String id) {
    // A cancelled exchange can outlive the next successful read. Retain its
    // close acknowledgement until this particular attempt finishes unwinding.
    if (_released == id || _recordings[id]?.releaseConfirmed == true) {
      return Future.value();
    }
    final pending = _pendingCloses[id];
    if (pending != null) return pending;
    final done = Completer<void>();
    _pendingCloses[id] = done.future;
    _release(id).whenComplete(() {
      _pendingCloses.remove(id);
      done.complete();
    });
    return done.future;
  }

  Future<void> _release(String id) async {
    final recording = _recordings[id];
    recording?.closing();
    try {
      final native = channel;
      if (native is SessionNfcChannel) {
        await native.closeSession(_probeSessions[id] ?? id);
        _probeSessions.remove(id);
      } else if (_session == id || (_session == null && _closing == id)) {
        await native.stopScan();
      } else {
        return;
      }
      _released = id;
      recording?.closed();
      if (!disposed && (_session == id || _closing == id)) {
        releaseError = null;
      }
    } catch (e) {
      recording?.closed(error: e);
      if (!disposed &&
          (_session == id || (_session == null && _closing == id))) {
        releaseError = 'NFC 连接释放失败：$e';
        if (recording?.sink == null) logEvent(releaseError!);
        notifyListeners();
      }
    }
  }

  Future<void> stop() async {
    if (listening || releasing) return stopListening();
    final id = _session ?? (releaseError == null ? null : _closing);
    if (id != null) {
      _recordings[id]?.cancelled = true;
      _recordings[id]?.sink?.event(
        'scan_cancelled',
        phase: DiagnosticPhase.closing,
      );
    }
    if (id != null) _closing = id;
    _session = null;
    phase = ScanPhase.cancelled;
    progress = null;
    error = null;
    _errorCode = null;
    notifyListeners();
    if (id != null) {
      await _close(id);
      if (!disposed && _closing == id && releaseError == null) {
        _closing = null;
      }
      if (!disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }

  static String _hex(List<int> bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');
}

class _ScanRecording {
  _ScanRecording(this.sink);
  DiagnosticSessionSink? sink;
  bool started = false;
  Completer<void>? done;
  DiagnosticOutcome result = DiagnosticOutcome.failed;
  int frameCount = 0;
  int successfulFrames = 0;
  bool cancelled = false;
  bool failed = false;
  bool closeFailed = false;
  bool releaseConfirmed = false;
  bool _closing = false;
  bool _closed = false;
  String? stage;
  String? selectedApplication;
  String? selectedDirectory;
  ({
    List<CapturedFrame> frames,
    List<String> trace,
    TransportFailure? primaryFailure,
  })?
  companion;
  final frames = <Map<String, Object?>>[];

  void frame(
    List<int> command,
    List<int>? response,
    bool felica,
    int index,
    DateTime at,
    int elapsedMicros, {
    TransportFailure? failure,
    Map<String, Object?> context = const {},
  }) {
    frameCount++;
    if (response != null) successfulFrames++;
    if (failure != null) failed = true;
    frames.add({
      'index': index,
      ...context,
      'command': List<int>.of(command),
      'response': response == null ? null : List<int>.of(response),
      'transport': felica ? 'nfc-f' : 'iso-dep',
    });
    sink?.event(
      'physical_frame',
      level: failure == null
          ? DiagnosticSeverity.info
          : DiagnosticSeverity.error,
      phase: DiagnosticPhase.reading,
      data: {
        'index': index,
        ...context,
        'transport': felica ? 'nfc-f' : 'iso-dep',
        'capturedAt': at.toUtc().toIso8601String(),
        'command': command,
        'response': response,
        'durationMicros': elapsedMicros,
        'commandLength': command.length,
        'responseLength': response?.length,
        if (!felica && response != null && response.length >= 2)
          'statusWord': (response[response.length - 2] << 8) | response.last,
        if (failure != null) ...{
          'errorCode': failure.code,
          'failureKind': failure.kind.name,
          'error': failure.message,
          if (failure.details != null) 'errorDetails': failure.details,
        },
      },
    );
  }

  void failure(String code, String error, {Object? details}) {
    failed = true;
    sink?.event(
      'scan_error',
      level: DiagnosticSeverity.error,
      data: {'errorCode': code, 'error': error, 'errorDetails': ?details},
    );
  }

  void closing() {
    if (_closing) return;
    _closing = true;
    sink?.event('close_started', phase: DiagnosticPhase.closing);
  }

  void closed({Object? error}) {
    if (error == null) releaseConfirmed = true;
    if (_closed) return;
    _closed = true;
    closeFailed = error != null;
    sink?.event(
      'close_result',
      phase: DiagnosticPhase.closing,
      level: error == null ? DiagnosticSeverity.info : DiagnosticSeverity.error,
      data: {
        'success': error == null,
        if (error != null)
          'errorCode': error is PlatformException
              ? error.code
              : 'NFC_CLOSE_FAILED',
        if (error != null) 'error': '$error',
        if (error is PlatformException && error.details != null)
          'errorDetails': error.details,
      },
    );
  }

  void finish() {
    sink?.end(
      cancelled
          ? DiagnosticOutcome.cancelled
          : (failed || closeFailed)
          ? successfulFrames > 0
                ? DiagnosticOutcome.partial
                : DiagnosticOutcome.failed
          : result,
    );
  }
}
