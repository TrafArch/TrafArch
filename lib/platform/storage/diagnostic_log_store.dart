import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class LogStoreEntry {
  const LogStoreEntry(this.id, this.bytes, this.modifiedAt);
  final String id;
  final int bytes;
  final DateTime modifiedAt;
}

typedef LogSnapshot = ({String raw, bool damaged, int bytes});

abstract interface class LogStore {
  Future<void> append(String id, String jsonLines);
  Future<List<LogStoreEntry>> entries();
  Future<String> read(String id);
  Future<void> delete(String id);
  Future<String?> readLegacy();
  Future<void> deleteLegacy();
}

// Keep paths on the current listing only. A subsequent read or prune always
// gets a fresh directory view, even if files changed outside the logger.
class _FileLogEntry extends LogStoreEntry {
  _FileLogEntry(
    super.id,
    super.bytes,
    super.modifiedAt,
    this._store,
    this._files,
  );

  final FileLogStore _store;
  final List<File> _files;

  // Subclasses may override readWithIntegrity or delete. Keep their I/O and
  // failure handling intact, even when they inherit FileLogStore.entries.
  bool _canReuse(LogStore store) =>
      identical(_store, store) && store.runtimeType == FileLogStore;
}

extension LogStoreEntryAccess on LogStore {
  Future<LogSnapshot> readEntry(LogStoreEntry entry) async {
    if (entry is _FileLogEntry && entry._canReuse(this)) {
      return entry._store._readFiles(entry._files);
    }
    if (this case final FileLogStore store) {
      return store.readWithIntegrity(entry.id);
    }
    return (raw: await read(entry.id), damaged: false, bytes: entry.bytes);
  }

  Future<void> deleteEntry(LogStoreEntry entry) {
    if (entry is _FileLogEntry && entry._canReuse(this)) {
      return entry._store._deleteFiles(entry.id, entry._files);
    }
    return delete(entry.id);
  }
}

/// Private JSONL segments; no database or rewriting of captured lines.
class FileLogStore implements LogStore {
  FileLogStore({
    Future<Directory> Function()? directory,
    this.segmentBytes = 1024 * 1024,
  }) : _directory = directory ?? getApplicationDocumentsDirectory;
  static const fileName = 'app_log.txt';
  final Future<Directory> Function() _directory;
  final int segmentBytes;
  final _tails = <String, (File, int, int)>{};
  static final _segmentName = RegExp(
    r'^([a-zA-Z0-9_-]{1,80})\.(\d{6})\.jsonl$',
  );

  Future<Directory> _root() async =>
      Directory('${(await _directory()).path}/trafarch_diagnostics_v1');
  void _validate(String id) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(id)) {
      throw ArgumentError('Invalid diagnostic session ID');
    }
  }

  Future<List<File>> _files(String id) async {
    _validate(id);
    final root = await _root();
    if (!await root.exists()) return [];
    final files = <File>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is File &&
          _segmentName.firstMatch(entity.uri.pathSegments.last)?.group(1) ==
              id) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  @override
  Future<void> append(String id, String jsonLines) async {
    _validate(id);
    var tail = _tails[id];
    if (tail == null) {
      final root = await _root();
      await root.create(recursive: true);
      final files = await _files(id);
      final part = files.isEmpty
          ? 0
          : int.parse(
              _segmentName
                  .firstMatch(files.last.uri.pathSegments.last)!
                  .group(2)!,
            );
      final file = files.isEmpty
          ? File('${root.path}/$id.000000.jsonl')
          : files.last;
      tail = (file, part, files.isEmpty ? 0 : await file.length());
    }
    final size = utf8.encode(jsonLines).length;
    var (file, part, length) = tail;
    if (length > 0 && length + size > segmentBytes) {
      part++;
      file = File(
        '${file.parent.path}/$id.${part.toString().padLeft(6, '0')}.jsonl',
      );
      length = 0;
    }
    try {
      await file.writeAsString(jsonLines, mode: FileMode.append, flush: true);
      _tails[id] = (file, part, length + size);
    } catch (_) {
      // A partial write must not consume the next intact JSON line.
      _tails[id] = (
        File(
          '${file.parent.path}/$id.${(part + 1).toString().padLeft(6, '0')}.jsonl',
        ),
        part + 1,
        0,
      );
      rethrow;
    }
  }

  @override
  Future<List<LogStoreEntry>> entries() async {
    final root = await _root();
    if (!await root.exists()) return [];
    final grouped = <String, _FileLogEntry>{};
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! File) continue;
      final match = _segmentName.firstMatch(entity.uri.pathSegments.last);
      if (match == null) continue;
      final id = match.group(1)!;
      final stat = await entity.stat();
      final old = grouped[id];
      grouped[id] = _FileLogEntry(
        id,
        stat.size + (old?.bytes ?? 0),
        old != null && old.modifiedAt.isAfter(stat.modified)
            ? old.modifiedAt
            : stat.modified,
        this,
        (old?._files ?? <File>[])..add(entity),
      );
    }
    for (final entry in grouped.values) {
      entry._files.sort((a, b) => a.path.compareTo(b.path));
    }
    return List<LogStoreEntry>.of(grouped.values);
  }

  @override
  Future<String> read(String id) async => (await readWithIntegrity(id)).raw;

  Future<LogSnapshot> readWithIntegrity(String id) async =>
      _readFiles(await _files(id));

  Future<LogSnapshot> _readFiles(List<File> files) async {
    final text = StringBuffer();
    var damaged = false;
    var size = 0;
    for (var i = 0; i < files.length; i++) {
      final bytes = await files[i].readAsBytes();
      size += bytes.length;
      String part;
      try {
        part = utf8.decode(bytes);
      } on FormatException {
        // A replacement character inside a JSON string can still parse.
        // Remember the loss without guessing from legitimate U+FFFD text.
        damaged = true;
        part = utf8.decode(bytes, allowMalformed: true);
      }
      text.write(part);
      if (part.isEmpty || !part.endsWith('\n')) {
        damaged = true;
        if (i < files.length - 1 && part.isNotEmpty) text.write('\n');
      }
    }
    return (raw: text.toString(), damaged: damaged, bytes: size);
  }

  @override
  Future<void> delete(String id) async => _deleteFiles(id, await _files(id));

  Future<void> _deleteFiles(String id, List<File> files) async {
    for (final file in files) {
      await file.delete();
    }
    _tails.remove(id);
  }

  @override
  Future<String?> readLegacy() async {
    final file = File('${(await _directory()).path}/$fileName');
    if (!await file.exists()) return null;
    return utf8.decode(await file.readAsBytes(), allowMalformed: true);
  }

  @override
  Future<void> deleteLegacy() async {
    final file = File('${(await _directory()).path}/$fileName');
    if (await file.exists()) await file.delete();
  }
}

class MemoryLogStore implements LogStore {
  final sessions = <String, String>{};
  String? legacy;
  @override
  Future<void> append(String id, String jsonLines) async =>
      sessions.update(id, (old) => old + jsonLines, ifAbsent: () => jsonLines);
  @override
  Future<List<LogStoreEntry>> entries() async => [
    for (final entry in sessions.entries)
      LogStoreEntry(entry.key, utf8.encode(entry.value).length, DateTime.now()),
  ];
  @override
  Future<String> read(String id) async => sessions[id] ?? '';
  @override
  Future<void> delete(String id) async {
    sessions.remove(id);
  }

  @override
  Future<String?> readLegacy() async => legacy;
  @override
  Future<void> deleteLegacy() async {
    legacy = null;
  }

  Future<String> readAll() async => sessions.values.join();
}
