import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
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
        'version': 1,
        'sequence': sequence,
        'publishedAt': '2026-12-18T00:00:00.000Z',
        'schemaVersion': 1,
        'contentVersion': digest,
        'sqlite': {'sha256': digest, 'bytes': sqliteSize ?? sqlite.length},
        'gzip': {'sha256': gzipDigest, 'bytes': gzipSize ?? gzipBytes.length, 'path': path ?? '/reference/v1/$name/blobs/$gzipDigest.sqlite.gz'},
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

  test(
    'bus-tu rejects signed manifests from other reference streams',
    () async {
      gateway = _Gateway(ReferenceUpdateStream.busTu)
        ..blob = Uint8List.fromList(gzipBytes);
      for (final make in [
        () => issue(kind: 'trafarch.tu'),
        () => issue(path: '/reference/v1/tu/blobs/$gzipDigest.sqlite.gz'),
        () => issue(wrongSignature: true),
      ]) {
        gateway.calls.clear();
        await make();
        await expectLater(
          service().update(),
          failure(VisualUpdateFailure.invalidManifest),
        );
        expect(gateway.calls, ['manifest']);
      }
      expect(activated, isEmpty);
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
    for (final make in <Future<void> Function()>[
      () => issue(wrongKeyId: true),
      () => issue(wrongSignature: true),
      () => issue(kind: 'trafarch.cu'),
      () => issue(
        path:
            'https://example.com/reference/v1/visuals/blobs/$gzipDigest.sqlite.gz',
      ),
      () => issue(gzipSize: 16 * 1024 * 1024 + 1),
      () => issue(sqliteSize: 32 * 1024 * 1024 + 1),
    ]) {
      gateway.calls.clear();
      await make();
      await expectLater(
        service().update(),
        failure(VisualUpdateFailure.invalidManifest),
      );
      expect(gateway.calls, ['manifest']);
    }
    expect(activated, isEmpty);
  });

  test(
    'rejects rollback and same-sequence changed database before downloading',
    () async {
      active = (revision: 42, sha256: sqliteDigest);
      for (final make in <Future<void> Function()>[
        () => issue(sequence: 41),
        () => issue(sqliteSha: 'a' * 64),
      ]) {
        gateway.calls.clear();
        await make();
        await expectLater(
          service().update(),
          failure(VisualUpdateFailure.rollback),
        );
        expect(gateway.calls, ['manifest']);
      }
      expect(activated, isEmpty);
    },
  );

  test(
    'rejects corrupt gzip, bad SQLite hash and expansion above signed size',
    () async {
      await issue();
      gateway.blob[0] ^= 1;
      await expectLater(
        service().update(),
        failure(VisualUpdateFailure.invalidDownload),
      );
      gateway.blob[0] ^= 1;
      await issue(sqliteSha: 'b' * 64);
      await expectLater(
        service().update(),
        failure(VisualUpdateFailure.invalidDownload),
      );
      await issue(sqliteSize: 100);
      await expectLater(
        service().update(),
        failure(VisualUpdateFailure.invalidDownload),
      );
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
  _Gateway(ReferenceUpdateStream stream)
    : super(origin: Uri.https('gateway.example'), stream: stream);

  late Uint8List blob;
  late Map<String, dynamic> envelope;
  final calls = <String>[];

  @override
  Future<Map<String, dynamic>> fetchManifest() async {
    calls.add('manifest');
    return envelope;
  }

  @override
  Future<Uint8List> fetchBlob(String sha256) async {
    calls.add('blob:$sha256');
    return blob;
  }
}
