import '../../../protocols/transit/local/local_hex.dart';

typedef _Entry = (String wallet, String directory, int file, String body);

/// A short reread can expose a row which LocalWalletSession suppressed as a
/// mirror on a complete read. Only the latter can establish the association.
class TftArchiveMirrors {
  final _targets = <_Entry, Set<String>>{};
  final _sources = <_Entry, Set<String>>{};
  final _visibleAt = <_Entry, Set<int>>{};
  static final _command = RegExp(r'^00B2([01][0-9A-F])(C4|84|4C)17$');

  TftArchiveMirrors(Iterable<Object?> observations) {
    var index = 0;
    for (final apps in observations.whereType<List>()) {
      for (final app in apps.whereType<Map>()) {
        if (app['appId'] != 'tft' || app['confirmed'] != true) continue;
        final payload = app['payload'];
        if (payload is! Map || payload['kind'] != 'read_result') continue;
        final wallet = payload['cardNumber'] ?? app['cardNumber'];
        final rows = payload['records'];
        if (wallet is! String || wallet.isEmpty || rows is! List) continue;
        _observe(wallet, rows.whereType<Map>(), index++);
      }
    }
  }

  void _observe(String wallet, Iterable<Map> rows, int index) {
    final frames = <(String, int), Map<String, int>>{};
    final decoded = <(String, int, int, String)>{};
    for (final row in rows) {
      final directory = row['directory'];
      final raw = row['rawBody'];
      if (directory is! String ||
          (directory != 'TFT' && directory != '1002') ||
          raw is! List ||
          (raw.length != 23 && raw.length != 25) ||
          !raw.every((b) => b is int && b >= 0 && b <= 255) ||
          row['hasError'] == true) {
        continue;
      }
      final body = LocalHex.bytesToHex(raw.cast<int>().sublist(0, 23));
      final file = row['fileSelector'];
      final slot = row['recordNumber'];
      if (row['type'] == 2 && raw.length == 23 && file is int && slot is int) {
        decoded.add((directory, file, slot, body));
        if (file == 0x84 || file == 0x4c) {
          (_visibleAt[(wallet, directory, file, body)] ??= {}).add(index);
        }
        continue;
      }
      final command = row['commandHex'];
      if (command is! String ||
          raw.length != 25 ||
          raw[23] != 0x90 ||
          raw[24] != 0) {
        continue;
      }
      final match = _command.firstMatch(command);
      if (match == null) continue;
      final number = int.parse(match[1]!, radix: 16);
      if (number == 0) continue;
      final selector = int.parse(match[2]!, radix: 16);
      (frames[(directory, selector)] ??= {}).putIfAbsent(body, () => number);
    }
    for (final directory in ['TFT', '1002']) {
      // As in readTransactions, each preceding purchase can account for
      // only one row per auxiliary file. Its first five bytes may differ.
      final earlier = <String, List<String>>{};
      for (final file in [0xc4, if (directory == 'TFT') 0x84, 0x4c]) {
        final responses = frames[(directory, file)];
        if (responses == null) continue;
        final consumed = <String, int>{};
        final visible = <String>[];
        for (final entry in responses.entries) {
          final body = entry.key;
          if (decoded.contains((directory, file, entry.value, body))) {
            visible.add(body);
            continue;
          }
          final suffix = body.substring(10);
          final candidates = earlier[suffix];
          final index = consumed[suffix] ?? 0;
          if (candidates == null || index >= candidates.length) continue;
          consumed[suffix] = index + 1;
          final target = candidates[index];
          (_targets[(wallet, directory, file, body)] ??= {}).add(target);
          (_sources[(wallet, directory, file, target)] ??= {}).add(body);
        }
        for (final body in visible) {
          (earlier[body.substring(10)] ??= []).add(body);
        }
      }
    }
  }

  String identity(
    String wallet,
    String directory,
    Object? file,
    List<int> raw,
  ) {
    final body = LocalHex.bytesToHex(raw);
    if (file is! int) return body;
    final source = (wallet, directory, file, body);
    final target = _targets[source]?.singleOrNull;
    if (target == null || target == body) return body;
    final other = (wallet, directory, file, target);
    final visible = _visibleAt[other];
    // Never collapse two distinct purchases seen in the same file.
    if (_sources[other]?.singleOrNull != body ||
        (visible != null &&
            _visibleAt[source]?.any(visible.contains) == true)) {
      return body;
    }
    return target;
  }
}
