import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';

void main() {
  test('bundled reference signing public key matches production key ID', () {
    expect(
      _digest(base64Decode(productionReferenceSigningSpkiBase64)),
      '6ca180cb1c08b80a348840237e57b8ffd4c5e5a56747f1aba96a167fd09208bf',
    );
  });

  late SimpleKeyPair signingKey;
  late List<int> spki;
  late _Gateway gateway;
  late ({int revision, String? sha256}) active;
  late List<Uint8List> activated;

  final sqlite = Uint8List.fromList(List.generate(4096, (i) => i % 10));
  final gzipBytes = gzip.encode(sqlite);
  final sqliteDigest = _digest(sqlite);
  final gzipDigest = _digest(gzipBytes);

  setUp(() async {
    signingKey = await Ed25519().newKeyPair();
    spki = [
      48,
      42,
      48,
      5,
      6,
      3,
      43,
      101,
      112,
      3,
      33,
      0,
      ...(await signingKey.extractPublicKey()).bytes,
    ];
    gateway = _Gateway(ReferenceUpdateStream.visuals)
      ..blob = Uint8List.fromList(gzipBytes);
    active = (revision: 0, sha256: null);
    activated = [];
  });

  VisualUpdateService service({
    bool pinned = true,
    bool failStorage = false,
    ReadCachedReferenceRevision? readCache,
  }) => VisualUpdateService(
    gateway: gateway,
    trustedSpkiBase64: pinned ? [base64Encode(spki)] : [],
    readActiveRevision: () async => active,
    readCachedRevision: readCache,
    activate:
        ({required revision, required sha256, required sqliteBytes}) async {
          if (failStorage) throw StateError('private path');
          active = (revision: revision, sha256: sha256);
          activated.add(sqliteBytes);
        },
  );

  Future<void> issue({
    int sequence = 42,
    int? schemaVersion,
    int version = 1,
    String? kind,
    String? path,
    String? sqliteSha,
    int? sqliteSize,
    int? gzipSize,
    bool wrongKeyId = false,
    bool wrongSignature = false,
    Object? releaseNotes,
  }) async {
    final name = gateway.stream == ReferenceUpdateStream.busTu
        ? 'bus-tu'
        : gateway.stream.name;
    final digest = sqliteSha ?? sqliteDigest;
    // Preserve whitespace to exercise verification of original signed bytes.
    final payload = utf8.encode(
      ' ${jsonEncode({
        'kind': kind ?? 'trafarch.$name',
        'version': version,
        'sequence': sequence,
        'publishedAt': '2026-12-18T00:00:00.000Z',
        'schemaVersion': schemaVersion ?? gateway.version.schemaVersion,
        'contentVersion': digest,
        'sqlite': {'sha256': digest, 'bytes': sqliteSize ?? sqlite.length},
        'gzip': {'sha256': gzipDigest, 'bytes': gzipSize ?? gzipBytes.length, 'path': path ?? gateway.blobPath(gzipDigest)},
        'releaseNotes': ?releaseNotes,
      })}\n',
    );
    final signature = await Ed25519().sign(
      wrongSignature ? [...payload, 0] : payload,
      keyPair: signingKey,
    );
    gateway.envelope = {
      'algorithm': 'Ed25519',
      'keyId': wrongKeyId ? 'a' * 64 : _digest(spki),
      'payload': _base64url(payload),
      'signature': _base64url(signature.bytes),
    };
  }

  test(
    'exposes signed notes only once a new revision has been activated',
    () async {
      await issue(
        releaseNotes: {
          'summary': ' 更新了一条线路 ',
          'items': ['更新深色图标'],
        },
      );
      final updater = service();
      final detail = updater.updateWithDetails();
      expect(updater.updateWithDetails(), same(detail));
      expect(await updater.update(), VisualUpdateResult.updated);
      final applied = await detail;
      expect(activated, hasLength(1));
      expect(applied.revision, 42);
      expect(applied.releaseNotes?.summary, '更新了一条线路');
      expect(applied.releaseNotes?.items, ['更新深色图标']);
      final unchanged = await updater.updateWithDetails();
      expect(unchanged.result, VisualUpdateResult.upToDate);
      expect(unchanged.releaseNotes, isNull);
    },
  );

  test(
    'missing or malformed notes never block otherwise valid packages',
    () async {
      final cases = [
        null,
        'text',
        {'summary': ' ', 'items': []},
        {'summary': '🚇' * 81, 'items': []},
        {'summary': '标题', 'items': List.filled(13, '条目')},
        {
          'summary': '标题',
          'items': ['🚇' * 121],
        },
        {
          'summary': '标题',
          'items': [null],
        },
      ];
      for (final (index, notes) in cases.indexed) {
        await issue(sequence: index + 1, releaseNotes: notes);
        final applied = await service().updateWithDetails();
        expect(applied.result, VisualUpdateResult.updated);
        expect(applied.releaseNotes, isNull);
      }
      expect(activated, hasLength(cases.length));
    },
  );

  test('accepts item-only notes', () async {
    await issue(
      releaseNotes: {
        'summary': '',
        'items': ['仅更新深色图标'],
      },
    );
    final result = await service().updateWithDetails();
    expect(result.releaseNotes?.summary, '');
    expect(result.releaseNotes?.items, ['仅更新深色图标']);
  });

  Matcher failure(VisualUpdateFailure reason) => throwsA(
    isA<VisualUpdateException>().having((e) => e.failure, 'reason', reason),
  );

  test(
    'V2 verifies manifest version 1, schema 2 and only its own blob path',
    () async {
      gateway = _Gateway(
        ReferenceUpdateStream.visuals,
        version: ReferenceGatewayVersion.v2,
      )..blob = Uint8List.fromList(gzipBytes);
      for (final buildManifest in <Future<void> Function()>[
        () => issue(schemaVersion: 1),
        () => issue(version: 2),
        () => issue(path: '/reference/v1/visuals/blobs/$gzipDigest.sqlite.gz'),
        () => issue(wrongSignature: true),
      ]) {
        gateway.calls.clear();
        await buildManifest();
        await expectLater(
          service().update(),
          failure(VisualUpdateFailure.invalidManifest),
        );
        expect(gateway.calls, ['manifest']);
        expect(activated, isEmpty);
      }
      gateway.calls.clear();
      await issue(sequence: 1);
      expect(await service().update(), VisualUpdateResult.updated);
      expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
      expect(activated.single, sqlite);
    },
  );

  test('资料包返回 503 后复用已验签清单，只重新取包并启用一次', () async {
    await issue(releaseNotes: {'summary': '新资料', 'items': []});
    gateway.blobError = const ReferenceGatewayException(
      'private-response',
      statusCode: 503,
    );
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      if (stream == ReferenceUpdateStream.visuals) {
        return service().updateWithDetails();
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    });
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(gateway.calls, ['manifest', 'blob:$gzipDigest', 'blob:$gzipDigest']);
    expect(activated.single, sqlite);
    expect(report[2].status, ReferenceUpdateStatus.updated);
    expect(report[2].releaseNotes?.summary, '新资料');
  });

  test('重取到的压缩包仍须通过签名清单约束，不再追加重试', () async {
    await issue();
    gateway.blobError = const ReferenceGatewayException(
      'temporary',
      statusCode: 502,
    );
    gateway.blob[0] ^= 1;
    final updates = ReferenceUpdateCoordinator(
      (stream) async => stream == ReferenceUpdateStream.visuals
          ? service().update()
          : VisualUpdateResult.upToDate,
    );
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(gateway.calls, ['manifest', 'blob:$gzipDigest', 'blob:$gzipDigest']);
    expect(activated, isEmpty);
    expect(report[2].message, contains('校验未通过'));
  });

  for (final change in ['restored', 'newer', 'conflict']) {
    test('等待补包期间本地副本变化时重新核对版本和可用性 $change', () async {
      await issue();
      gateway.blobError = const ReferenceGatewayException(
        'temporary',
        statusCode: 503,
      );
      var changed = false;
      final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
        if (stream == ReferenceUpdateStream.visuals) {
          return service(
            readCache: () async => (
              revision: changed && change == 'newer' ? 43 : 42,
              sha256: changed && change == 'conflict' ? 'a' * 64 : sqliteDigest,
              available: changed,
            ),
          ).updateWithDetails();
        }
        if (stream == ReferenceUpdateStream.busTu) changed = true;
        return (
          result: VisualUpdateResult.upToDate,
          revision: 1,
          releaseNotes: null,
        );
      });
      addTearDown(updates.dispose);
      final report = await updates.checkManually();
      expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
      expect(activated, isEmpty);
      if (change == 'restored') {
        expect(report[2].status, ReferenceUpdateStatus.upToDate);
        expect(report[2].releaseNotes, isNull);
      } else {
        expect(report[2].message, contains('校验未通过'));
      }
    });
  }

  test('同版资料已恢复不消耗补查 GET，另外两个失败项仍能恢复', () async {
    gateway = _Gateway(ReferenceUpdateStream.tu)
      ..blob = Uint8List.fromList(gzipBytes)
      ..blobError = const ReferenceGatewayException(
        'temporary',
        statusCode: 503,
      );
    await issue();
    final calls = <ReferenceUpdateStream, int>{};
    var restored = false;
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      final n = calls.update(stream, (n) => n + 1, ifAbsent: () => 1);
      if (stream == ReferenceUpdateStream.tu) {
        return service(
          readCache: () async =>
              (revision: 42, sha256: sqliteDigest, available: restored),
        ).updateWithDetails();
      }
      if (stream == ReferenceUpdateStream.busTu) {
        restored = true;
      } else if (n == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('temporary', statusCode: 502),
        );
      }
      return (
        result: VisualUpdateResult.upToDate,
        revision: 1,
        releaseNotes: null,
      );
    });
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(calls[ReferenceUpdateStream.cu], 2);
    expect(calls[ReferenceUpdateStream.visuals], 2);
    expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
    expect(activated, isEmpty);
    expect(
      report.every((e) => e.status == ReferenceUpdateStatus.upToDate),
      isTrue,
    );
    final tu = jsonDecode(
      updates.diagnostics!,
    )['rounds'].single['results']['tu'];
    expect(tu['retries'], 0);
    expect(tu['retrySkipped'], 'restored');
  });

  test('已接收部分字节的资料包超时不从头重复下载', () async {
    await issue();
    gateway.blobError = const ReferenceGatewayException(
      'private',
      kind: ReferenceGatewayIssue.timeout,
      statusCode: 200,
      receivedBytes: 5,
    );
    final updates = ReferenceUpdateCoordinator(
      (stream) async => stream == ReferenceUpdateStream.visuals
          ? service().update()
          : VisualUpdateResult.upToDate,
    );
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
    expect(activated, isEmpty);
    expect(report[2].message, contains('资料包下载超时'));
    expect(report[2].message, isNot(contains('保留现有资料')));
    final failure = jsonDecode(
      updates.diagnostics!,
    )['rounds'].single['failures'].single;
    expect(failure['stage'], 'blob');
    expect(failure['receivedBytes'], 5);
  });

  test('补包前本地版本读取失败时不发出 GET，也不把读取失败记成安装失败', () async {
    await issue();
    gateway.blobError = const ReferenceGatewayException(
      'temporary',
      statusCode: 502,
    );
    var reads = 0;
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      if (stream != ReferenceUpdateStream.visuals) {
        return (
          result: VisualUpdateResult.upToDate,
          revision: 1,
          releaseNotes: null,
        );
      }
      return service(
        readCache: () async {
          if (++reads > 1) throw StateError('private-dir');
          return (revision: 1, sha256: null, available: true);
        },
      ).updateWithDetails();
    });
    addTearDown(updates.dispose);
    final report = await updates.checkManually();
    expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
    expect(activated, isEmpty);
    expect(report[2].message, contains('本地版本读取失败'));
    expect(report[2].message, isNot(contains('保留现有资料')));
    final text = updates.diagnostics!;
    expect(text, isNot(contains('private-dir')));
    final round = jsonDecode(text)['rounds'].single;
    expect(round['failures'].last['stage'], 'cache');
    expect(round['results']['visuals']['retries'], 0);
    expect(round['results']['visuals']['retrySkipped'], 'cacheUnavailable');
  });

  for (final dispose in [true, false]) {
    test('资料包收完后核验期间区分应用释放和仅网络预算用尽 dispose=$dispose', () async {
      late ReferenceUpdateCoordinator updates;
      updates = ReferenceUpdateCoordinator.scoped((stream, scope) async {
        if (stream != ReferenceUpdateStream.visuals) {
          return (
            result: VisualUpdateResult.upToDate,
            revision: 1,
            releaseNotes: null,
          );
        }
        gateway = _Gateway(stream, scope: scope)
          ..blob = Uint8List.fromList(gzipBytes)
          ..afterBlob = () => scheduleMicrotask(() {
            if (dispose) {
              updates.dispose();
            } else {
              scope.expireRequests();
            }
          });
        await issue();
        return service().updateWithDetails();
      });
      addTearDown(() {
        if (!updates.disposed) updates.dispose();
      });
      final report = await updates.checkManually();
      expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
      if (dispose) {
        expect(report, isEmpty);
        expect(activated, isEmpty);
        expect(active.revision, 0);
      } else {
        expect(activated.single, sqlite);
        expect(report[2].status, ReferenceUpdateStatus.updated);
      }
    });
  }

  for (final stream in ReferenceUpdateStream.values) {
    test('anonymously updates ${stream.name} and skips re-download', () async {
      gateway = _Gateway(stream)..blob = Uint8List.fromList(gzipBytes);
      await issue();
      final updater = service();
      final update = updater.update();
      expect(identical(update, updater.update()), isTrue);
      expect(await update, VisualUpdateResult.updated);
      expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
      expect(activated.single, sqlite);
      expect(active, (revision: 42, sha256: sqliteDigest));
      gateway.calls.clear();
      expect(await updater.update(), VisualUpdateResult.upToDate);
      expect(gateway.calls, ['manifest']);
    });
  }

  Future<void> rejectManifests(
    List<Future<void> Function()> variants,
    VisualUpdateFailure expected,
  ) async {
    for (final make in variants) {
      gateway.calls.clear();
      await make();
      await expectLater(service().update(), failure(expected));
      expect(gateway.calls, ['manifest']);
    }
    expect(activated, isEmpty);
  }

  test(
    'bus-tu rejects signed manifests from other reference streams',
    () async {
      gateway = _Gateway(ReferenceUpdateStream.busTu)
        ..blob = Uint8List.fromList(gzipBytes);
      await rejectManifests([
        () => issue(kind: 'trafarch.tu'),
        () => issue(path: '/reference/v1/tu/blobs/$gzipDigest.sqlite.gz'),
        () => issue(wrongSignature: true),
      ], VisualUpdateFailure.invalidManifest);
    },
  );

  test('an unconfigured build makes no gateway request', () async {
    await expectLater(
      service(pinned: false).update(),
      failure(VisualUpdateFailure.unconfigured),
    );
    expect(gateway.calls, isEmpty);
  });

  test(
    'repairs only the exact signed bytes of an unavailable active revision',
    () async {
      active = (revision: 42, sha256: sqliteDigest);
      var available = false;
      final updater = service(
        readCache: () async => (
          revision: active.revision,
          sha256: active.sha256,
          available: available,
        ),
      );
      await issue(sequence: 41);
      await expectLater(
        updater.update(),
        failure(VisualUpdateFailure.rollback),
      );
      await issue(sqliteSha: 'a' * 64);
      await expectLater(
        updater.update(),
        failure(VisualUpdateFailure.rollback),
      );
      expect(gateway.calls, ['manifest', 'manifest']);
      gateway.calls.clear();
      await issue();
      expect(await updater.update(), VisualUpdateResult.updated);
      expect(activated.single, sqlite);
      expect(gateway.calls, ['manifest', 'blob:$gzipDigest']);
      available = true;
      gateway.calls.clear();
      expect(await updater.update(), VisualUpdateResult.upToDate);
      expect(gateway.calls, ['manifest']);
    },
  );

  test('rejects wrong key, signature, stream, URL and signed size bounds', () async {
    await rejectManifests([
      () => issue(wrongKeyId: true),
      () => issue(wrongSignature: true),
      () => issue(kind: 'trafarch.cu'),
      () => issue(
        path:
            'https://example.com/reference/v1/visuals/blobs/$gzipDigest.sqlite.gz',
      ),
      () => issue(gzipSize: 16 * 1024 * 1024 + 1),
      () => issue(sqliteSize: 32 * 1024 * 1024 + 1),
    ], VisualUpdateFailure.invalidManifest);
  });

  test(
    'rejects rollback and same-sequence changed database before downloading',
    () async {
      active = (revision: 42, sha256: sqliteDigest);
      await rejectManifests([
        () => issue(sequence: 41),
        () => issue(sqliteSha: 'a' * 64),
      ], VisualUpdateFailure.rollback);
    },
  );

  Future<void> expectInvalidDownload() => expectLater(
    service().update(),
    failure(VisualUpdateFailure.invalidDownload),
  );

  test(
    'rejects corrupt gzip, bad SQLite hash and expansion above signed size',
    () async {
      await issue();
      gateway.blob[0] ^= 1;
      await expectInvalidDownload();
      gateway.blob[0] ^= 1;
      await issue(sqliteSha: 'b' * 64);
      await expectInvalidDownload();
      await issue(sqliteSize: 100);
      await expectInvalidDownload();
      expect(activated, isEmpty);
    },
  );

  test(
    'failed activation does not report success or advance revision',
    () async {
      await issue();
      await expectLater(
        service(failStorage: true).update(),
        failure(VisualUpdateFailure.activation),
      );
      expect(activated, isEmpty);
      expect(active.revision, 0);
    },
  );
}

String _digest(List<int> bytes) => crypto.sha256.convert(bytes).toString();
String _base64url(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

class _Gateway extends ReferenceGatewayClient {
  _Gateway(ReferenceUpdateStream stream, {super.scope, super.version})
    : super(origin: Uri.https('gateway.example'), stream: stream);

  late Uint8List blob;
  late Map<String, dynamic> envelope;
  final calls = <String>[];
  Exception? blobError;
  void Function()? afterBlob;

  @override
  Future<Map<String, dynamic>> fetchManifest() async {
    calls.add('manifest');
    return envelope;
  }

  @override
  Future<Uint8List> fetchBlob(String sha256) async {
    calls.add('blob:$sha256');
    if (blobError case final error?) {
      blobError = null;
      throw error;
    }
    afterBlob?.call();
    return blob;
  }
}
