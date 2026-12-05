import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/application/response_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/cards/macau_pass_card.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';

void main() {
  test('selects Macau Pass only with the wallet-name FCI evidence', () async {
    final info = CardInfo();
    final card = MacauPassCard(
      ApduExchange(
        transceive: (_) async => [
          0x6F,
          0x42,
          0x84,
          0x0A,
          ...MacauPassCard.walletName,
          0xA5,
          0x34,
          0x9F,
          0x08,
          0x01,
          0x02,
          0x9F,
          0x0C,
          0x2D,
          0x00,
          0x01,
          0x08,
          0x53,
          0x00,
          0x00,
          0x00,
          0x00,
          0x01,
          0x01,
          0x00,
          0x00,
          0xEF,
          0x90,
          0xC3,
          0xC9,
          0xF5,
          0x13,
          0x35,
          0x76,
          0x20,
          0x24,
          0x01,
          0x26,
          0x20,
          0x24,
          0x10,
          0x31,
          0x55,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x61,
          0x32,
          0x76,
          0x62,
          0x47,
          0x01,
          0x00,
          0x00,
          0x00,
          0x00,
          0x90,
          0x00,
        ],
      ),
    );

    expect(await card.select(info, []), isTrue);
    expect(info.isMacauPass, isTrue);
    expect(info.cardKindLabel, '澳门通');
    expect(info.currencyCode, 'MOP');
    expect(info.cardNumber, '6132766247');
  });

  test('rejects a successful SELECT without Macau Pass FCI evidence', () async {
    final card = MacauPassCard(
      ApduExchange(transceive: (_) async => [0x6F, 0x00, 0x90, 0x00]),
    );
    expect(await card.select(CardInfo(), []), isFalse);
  });

  test('reads big-endian balance and strict BCD transaction time', () async {
    final responses = <List<int>>[
      [0x6A, 0x82], // Optional SFI 15.
      [0x00, 0x00, 0x00, 0xA5, 0x90, 0x00],
      [
        0x01,
        0x5F,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x0F,
        0x09,
        0x00,
        0x00,
        0x00,
        0x04,
        0x29,
        0x98,
        0x20,
        0x26,
        0x07,
        0x18,
        0x13,
        0x16,
        0x28,
        0x90,
        0x00,
      ],
      [0x6A, 0x83],
    ];
    final card = MacauPassCard(
      ApduExchange(transceive: (_) async => responses.removeAt(0)),
    );
    final info = CardInfo()..isMacauPass = true;
    final records = <ApduRecord>[];

    await card.readBalanceAndRecords(info, records);

    expect(info.observedBalance, 650);
    expect(records, hasLength(1));
    expect(records.single.rawBody, hasLength(23));
    expect(records.single.timestamp, DateTime.utc(2026, 7, 18, 5, 16, 28));
    expect(records.single.type, 0);
  });

  test('keeps invalid timestamp raw without inventing a date', () async {
    final responses = <List<int>>[
      [0x6A, 0x82],
      [0x00, 0x00, 0x00, 0x00, 0x90, 0x00],
      [...List<int>.filled(16, 0), 0x20, 0x26, 0x13, 0x40, 0, 0, 0, 0x90, 0x00],
      [0x6A, 0x83],
    ];
    final records = <ApduRecord>[];
    await MacauPassCard(
      ApduExchange(transceive: (_) async => responses.removeAt(0)),
    ).readBalanceAndRecords(CardInfo(), records);

    expect(records.single.rawBody, hasLength(23));
    expect(records.single.timestamp.millisecondsSinceEpoch, 0);
  });

  test('逐应用探测读取实卡余额、资料、序号、终端和交易方向', () async {
    final cmds = <String>[];
    final scan = await _scanWallet(
      (cmd) => switch (cmd) {
        '00B0950000' => _ok(
          '01020304050607080029000000000000000102AB2023040320430403',
        ),
        '805C000204' => _ok('000002F3'),
        '00B201C417' => _ok(_purchase),
        '00B202C417' => _ok('0014000000000000000900000000000120251002092408'),
        '00B203C417' => _ok('0003000000000003E80200000000000120250502145922'),
        '00B204C417' => _ok('00120000000000001E7700000000000120250231120000'),
        '00B205C417' => _ok('00110000000100001E0600000000000120250502194149'),
        '00B206C417' => _ok('00' * 23),
        '00B207C417' => _ok('0001'),
        _ => _missingRecord,
      },
      commands: cmds,
      printedNumber: true,
    );
    final wallet = scan.result!.readResult;
    expect(scan.result!.parsedCard.selectedAidHex, 'B0C4C3C5CDA8C7AEB0FC');
    expect(wallet.info.observedBalance, 6550);
    expect(wallet.info.currencyCode, 'MOP');
    expect(wallet.info.cardNumber, '0123456789');
    expect(wallet.info.issuerCode, '0102030405060708');
    expect(wallet.info.issueDate, DateTime.utc(2023, 4, 3));
    expect(wallet.info.expiryDate, DateTime.utc(2043, 4, 3));
    expect(wallet.extras.slots['macau.applicationSerialHex'], '000102AB');
    expect(wallet.extras.slots['macau.versionHex'], '29');
    expect(wallet.extras.slots['macau.balanceUnitsHex'], '000002F3');
    expect(wallet.extras.slots['macau.record.7'], '0001');
    expect(cmds.last, '00B208C417');
    final rows = wallet.records;
    expect(rows.map((r) => r.recordNumber), [1, 2, 3, 4, 5]);
    expect(rows.first.statusCode, 21);
    expect(rows.first.terminalHex, '100000051959');
    expect(rows.first.timestamp, DateTime.utc(2025, 10, 2, 2, 58, 12));
    expect(rows.map((r) => r.posType), [6, 9, 2, 0x77, 6]);
    expect(rows.map(MacauPassCard.amountMinor), [-4000, 0, 10000, null, null]);
    expect(rows[3].timestamp.millisecondsSinceEpoch, 0);
    expect(rows[4].rawBody![5], 1);
    expect(wallet.extras.slots['macau.recordsObserved'], true);

    final outcome = TransitReadOutcome(
      scan.result!.parsedCard,
      applications: scan.applications,
    );
    final parsed = captureParserRecords(outcome).where(
      (item) =>
          item['parserId'] == 'macau' &&
          item['fieldCategory'] == 'localRecords',
    );
    expect(parsed.map((item) => (item['fields'] as Map)['balanceDelta']), [
      -4000,
      0,
      10000,
      null,
      null,
    ]);
    for (final item in parsed) {
      final fields = item['fields'] as Map;
      expect(fields['currency'], 'MOP');
      expect(fields.containsKey('balanceAfter'), isFalse);
      expect(fields.containsKey('cityCode'), isFalse);
      expect(fields.containsKey('isMetro'), isFalse);
    }
    final physical = captureResponseFields(outcome, [
      for (final row in rows)
        {
          'index': row.recordNumber,
          'selectedApplication': 'B0C4C3C5CDA8C7AEB0FC',
          'command': [0, 0xB2, row.recordNumber, 0xC4, 0x17],
          'response': [...row.rawBody!, 0x90, 0],
        },
    ]).toList();
    expect(
      physical.map((frame) => frame['fields']),
      parsed.map((item) => item['fields']),
    );
  });

  test('仅有澳门通 SELECT 或不可用余额均不生成钱包结果', () async {
    for (final raw in [null, '800002F3', '0002F3']) {
      final scan = await _scanWallet(
        (cmd) => cmd == '805C000204' && raw != null ? _ok(raw) : _missingFile,
      );
      final evidence = scan.applications.singleWhere((e) => e.appId == 'macau');
      expect(scan.result, isNull);
      expect(evidence.state, ApplicationProbeState.confirmed);
      expect(evidence.balanceFen, isNull);
      expect(evidence.readSucceeded, isFalse);
    }
  });

  test('可选文件缺失时仍读负余额并扫描到第 30 槽', () async {
    final cmds = <String>[];
    final scan = await _scanWallet((cmd) {
      if (cmd == '00B0950000') return _missingFile;
      if (cmd == '805C000204') return _ok('00000000');
      if (cmd == '00B21EC417') return _ok(_purchase);
      return _ok('00' * 23);
    }, commands: cmds);
    final wallet = scan.result!.readResult;
    expect(wallet.info.observedBalance, -1000);
    expect(wallet.records.single.recordNumber, 30);
    expect(cmds.last, '00B21EC417');
  });

  test('6985 只重选一次，收续用 00 C0，记录失败保留已读余额', () async {
    final commands = <String>[];
    var balanceAttempts = 0;
    final scan = await _scanWallet(
      (cmd) => switch (cmd) {
        '805C000204' => ++balanceAttempts == 1 ? [0x69, 0x85] : [0, 0, 0x61, 2],
        '00C0000002' => _ok('02F3'),
        '00B201C417' => [0x69, 0x85],
        _ => _missingFile,
      },
      commands: commands,
    );
    expect(scan.result!.readResult.info.observedBalance, 6550);
    expect(commands.where((c) => c == _walletSelect), hasLength(3));
    expect(commands.where((c) => c == '00B201C417'), hasLength(2));
    expect(
      scan.result!.readResult.extras.slots['macau.recordsObserved'],
      isNull,
    );
  });

  test('交易读取遇 6700 仅回退一次 Le=00，回退后仍验证 23 字节', () async {
    final commands = <String>[];
    final scan = await _scanWallet((cmd) {
      if (cmd == '805C000204') return [0x67, 0];
      if (cmd == '805C000200') return _ok('000002F3');
      if (cmd == '00B201C400') return _ok(_purchase);
      if (cmd == '00B202C400') return _ok('1234');
      return cmd.startsWith('00B2') ? [0x67, 0] : _missingFile;
    }, commands: commands);
    final wallet = scan.result!.readResult;
    expect(commands.where((c) => c.startsWith('00B2')), [
      '00B201C417',
      '00B201C400',
      '00B202C417',
      '00B202C400',
      '00B203C417',
      '00B203C400',
    ]);
    expect(wallet.records.single.recordNumber, 1);
    expect(MacauPassCard.amountMinor(wallet.records.single), -4000);
    expect(wallet.extras.slots['macau.record.2'], '1234');
    final balanceFrame = captureResponseFields(
      TransitReadOutcome(
        scan.result!.parsedCard,
        applications: scan.applications,
      ),
      [
        {
          'selectedApplication': scan.result!.parsedCard.selectedAidHex,
          'command': [0x80, 0x5C, 0, 2, 0],
          'response': _ok('000002F3'),
        },
      ],
    ).single;
    expect(balanceFrame['parserId'], 'macau');
    expect((balanceFrame['fields'] as Map)['balanceMinorUnits'], 6550);
  });
}

const _walletSelect = '00A404000AB0C4C3C5CDA8C7AEB0FC00';
const _purchase = '0015000000000001900610000005195920251002105812';
const _missingFile = [0x6a, 0x82];
const _missingRecord = [0x6a, 0x83];

List<int> _ok(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
  0x90,
  0x00,
];

Future<IsoDepScan> _scanWallet(
  List<int> Function(String) reply, {
  List<String>? commands,
  bool printedNumber = false,
}) {
  var selected = false;
  return LocalCardReader((apdu) async {
    final cmd = apdu
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    if (apdu[1] == 0xA4) {
      selected = cmd == _walletSelect;
      if (!selected) return _missingFile;
      commands?.add(cmd);
      final profile = '9F0C2D${'00' * 35}0123456789${'00' * 5}';
      return _ok(
        printedNumber
            ? '6F3E840AB0C4C3C5CDA8C7AEB0FCA530$profile'
            : '6F0C840AB0C4C3C5CDA8C7AEB0FC',
      );
    }
    if (!selected) return _missingFile;
    commands?.add(cmd);
    return reply(cmd);
  }).scan();
}
