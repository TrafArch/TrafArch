import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/updates/cnb_release.dart';
import 'package:transit_card_analyzer/features/updates/cnb_transport.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';

Map<String, dynamic> sample() =>
    jsonDecode(File('test/fixtures/cnb/latest-2338.json').readAsStringSync())
        as Map<String, dynamic>;

const digestAbc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

CnbResponse response(
  int status, {
  String? location,
  String? mime = 'application/octet-stream',
  int? length,
  List<List<int>> chunks = const [],
  String? encoding,
}) => CnbResponse(
  status,
  Stream.fromIterable(chunks),
  location: location,
  length: length,
  mime: mime,
  encoding: encoding,
);

void main() {
  const manifest =
      'https://cnb.cool/TrafArch/TrafArch/-/releases/latest/download/latest.json';
  const cdn = 'https://asset.cnb.cool/opaque?sig=ABC%2F1';
  test('真实清单只用实际构建号比较，选包尊重系统顺序并锁定标签', () async {
    final service = UpdateService(
      currentBuild: 2337,
      manifestUrl: manifest,
      fetch: (uri, limit) async {
        expect(uri.toString(), manifest);
        expect(limit, 262144);
        return File('test/fixtures/cnb/latest-2338.json').readAsBytes();
      },
    );
    final update = (await service.checkNow())!;
    expect(update.isNewerThan(2337), isTrue);
    expect(update.isNewerThan(2338), isFalse);
    expect(update.isNewerThan(2339), isFalse);
    final release = update.release!;
    expect(release.minSdk, 26);
    expect(release.previousTag, 'v2.0.0-beta.5-2337');
    expect(release.select(['x86_64', 'arm64-v8a'])!.bytes, 40647591);
    expect(release.select(['armeabi-v7a', 'arm64-v8a'])!.bytes, 34551331);
    expect(
      release.select(['unknown', 'arm64-v8a'])!.uri.toString(),
      'https://cnb.cool/TrafArch/TrafArch/-/releases/download/v2.0.0-beta.5-2338/TrafArch-2.0.0-beta.5-2338-arm64-v8a.apk',
    );
    expect(release.select(['x86']), isNull);
    expect(release.select([]), isNull);
    expect(release.apks['universal']!.bytes, 98156705);
    expect(
      release.apks['universal']!.sha256,
      '5165c5ec0bd48da3a1af43ca0b4ce19b9c4c4dcad557c984cba4c9c861dd28a7',
    );
  });

  test('CNB 严格拒绝伪造文件、发布页、缺包或非法字段，旧 CDN 契约仍可用', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (app) => app.remove('apks'),
      (app) => app['apks'].remove('x86_64'),
      (app) => app['apks']['universal']['file'] = '../bad.apk',
      (app) =>
          app['apks']['arm64-v8a']['file'] = app['apks']['universal']['file'],
      (app) => app['apks']['arm64-v8a']['bytes'] = 268435457,
      (app) => app['apks']['arm64-v8a']['bytes'] = 0,
      (app) => app['apks']['arm64-v8a']['sha256'] = 'Z' * 64,
      (app) => app['build'] = '2338',
      (app) => app['min_sdk'] = -1,
      (app) => app['tag'] = 'v2.0.0-beta.5-2339',
      (app) => app['download_url'] = 'https://example.org/release',
      (app) => app['checksums']['file'] = 'SHA256SUMS-2222.txt',
    ]) {
      final raw = sample();
      mutate(raw['app']);
      expect(
        () => UpdateManifest.fromJson(raw, requireCnb: true),
        throwsFormatException,
      );
    }
    final old = sample();
    old['app'].remove('apks');
    expect(UpdateManifest.fromJson(old).release, isNull);
    expect(
      () => UpdateManifest.fromJson({
        ...sample(),
        'format_version': 1.0,
      }, requireCnb: true),
      throwsFormatException,
    );
  });

  test('CNB 使用独立、逐跳受限的 GET，保留对象地址及查询串', () async {
    for (final status in [301, 302, 303, 307, 308]) {
      final requested = <String>[];
      final http = CnbTransport(
        request: (uri) async {
          requested.add(uri.toString());
          if (requested.length == 1) return response(status, location: cdn);
          return response(
            200,
            mime: 'application/json',
            chunks: [utf8.encode('{}')],
          );
        },
      );
      expect(await http.manifest(Uri.parse(manifest), 2), [123, 125]);
      expect(requested, [manifest, cdn]);
    }
  });

  test('清单允许仓库内固定标签跳转，核对返回的标签，不允许跨版本跳转', () async {
    Future<Uint8List> read(String build, {bool changeTag = false}) {
      final tagged =
          '/TrafArch/TrafArch/-/releases/download/v2.0.0-beta.5-$build/latest.json';
      final transport = CnbTransport(
        request: (uri) async {
          if (uri.toString() == manifest) {
            return response(302, location: tagged);
          }
          if (uri.path == tagged) {
            return response(
              302,
              location: changeTag ? tagged.replaceFirst('-2338', '-2339') : cdn,
            );
          }
          return response(200, chunks: [utf8.encode(jsonEncode(sample()))]);
        },
      );
      return transport.manifest(Uri.parse(manifest), 262144);
    }

    expect(jsonDecode(utf8.decode(await read('2338'))), sample());
    await expectLater(read('2339'), throwsA(isA<UpdateFailure>()));
    await expectLater(
      read('2338', changeTag: true),
      throwsA(isA<UpdateFailure>()),
    );
  });

  test('非法目标、循环及中途越界均在网络请求前被拦住', () async {
    for (final location in [
      null,
      manifest,
      '//cnb.cool/unrelated',
      'http://asset.cnb.cool/key',
      'https://asset.cnb.cool.evil.com/key',
      'https://bad@asset.cnb.cool/key',
      'https://asset.cnb.cool:444/key',
      'https://asset.cnb.cool/key#x',
      'https://asset.cnb.cool./key',
      r'https://asset.cnb.cool\@example.org/key',
      'https://asset%2Ecnb.cool/key',
    ]) {
      var calls = 0;
      final http = CnbTransport(
        request: (uri) async {
          calls++;
          return response(302, location: location);
        },
      );
      await expectLater(
        http.manifest(Uri.parse(manifest), 20),
        throwsA(isA<Exception>()),
      );
      expect(calls, 1, reason: location);
    }
    var calls = 0;
    final limit = CnbTransport(
      request: (uri) async =>
          response(302, location: 'https://asset.cnb.cool/key/${++calls}'),
    );
    await expectLater(
      limit.manifest(Uri.parse(manifest), 20),
      throwsA(isA<Exception>()),
    );
    expect(calls, 4);
    final blocked = CnbTransport(
      request: (uri) async => fail('must not connect'),
    );
    await expectLater(
      blocked.manifest(Uri.parse('https://example.org/'), 20),
      throwsA(isA<Exception>()),
    );
  });

  test('丢弃错误页、压缩响应、截断、超限和部分响应', () async {
    for (final item in [
      response(
        200,
        mime: null,
        chunks: [
          [1, 2],
        ],
      ),
      response(200, mime: 'text/html'),
      response(200, encoding: 'gzip'),
      response(
        200,
        length: 1,
        chunks: [
          [1, 2],
        ],
      ),
      response(
        206,
        chunks: [
          [1],
        ],
      ),
      response(200, length: 3),
      response(
        200,
        chunks: [
          [1],
          [2, 3],
        ],
      ),
    ]) {
      final client = CnbTransport(request: (_) async => item);
      await expectLater(
        client.manifest(Uri.parse(manifest), 2),
        throwsA(isA<Exception>()),
      );
    }
  });

  group('APK 传输', () {
    late Directory dir;
    late File file;
    late ApkTarget target;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('ta-cnb-');
      file = File('${dir.path}/candidate.apk');
      final raw = sample();
      raw['app']['apks']['arm64-v8a'].addAll({'sha256': digestAbc, 'bytes': 3});
      target = UpdateManifest.fromJson(
        raw,
        requireCnb: true,
      ).release!.apks['arm64-v8a']!;
    });
    tearDown(() async => dir.delete(recursive: true));
    test('长度未知时按清单流式计数、摘要通过后才交付文件', () async {
      final counts = <int>[];
      final transport = CnbTransport(
        request: (uri) async => uri.host == 'cnb.cool'
            ? response(302, location: cdn)
            : response(
                200,
                mime: 'application/vnd.android.package-archive',
                chunks: [
                  [97],
                  [98, 99],
                ],
              ),
      );
      await transport.download(target, file, counts.add);
      expect(counts.last, 3);
      expect(await file.readAsBytes(), [97, 98, 99]);
      expect(dir.listSync(), hasLength(1));
    });
    test('同长度损坏、提前结束、多余字节或错误类型不留下候选', () async {
      for (final bad in [
        response(
          200,
          chunks: [
            [97, 98, 100],
          ],
        ),
        response(
          200,
          chunks: [
            [97, 98],
          ],
        ),
        response(
          200,
          chunks: [
            [97, 98, 99, 0],
          ],
        ),
        response(200, length: 4),
        response(
          200,
          mime: 'text/html',
          chunks: [
            [97, 98, 99],
          ],
        ),
      ]) {
        await expectLater(
          CnbTransport(request: (_) async => bad)
              .download(target, file, (_) {}),
          throwsA(isA<Exception>()),
        );
        expect(dir.listSync(), isEmpty);
      }
    });
    test('主动取消会断开数据流并清除半成品', () async {
      final stream = StreamController<Uint8List>();
      final started = Completer<void>();
      final transport = CnbTransport(
        request: (_) async =>
            CnbResponse(200, stream.stream, mime: 'application/octet-stream'),
      );
      final pending = transport.download(
        target,
        file,
        (_) => started.complete(),
      );
      stream.add(Uint8List.fromList([97]));
      await started.future;
      final result = expectLater(pending, throwsA(isA<Exception>()));
      transport.cancel();
      await result.timeout(const Duration(seconds: 3));
      expect(dir.listSync(), isEmpty);
      expect(stream.hasListener, isFalse);
      await stream.close();
    });
  });
}
