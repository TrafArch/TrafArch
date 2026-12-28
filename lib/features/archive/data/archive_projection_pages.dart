import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A complete snapshot, including all off-screen rows, travels in one BLOB.
/// Its directory contains byte offsets, not a materialized tree of tickets.
/// Every page is independently compressed so seeking to the last row never
/// requires inflating its predecessors.
const _magic = 0x54415632; // TAV2
const _prefix = 12;
const _rowsPerPage = 24;
const _maxPageBytes = 16 * 1024 * 1024;
const _maxBundleBytes = 128 * 1024 * 1024;
final _codec = ZLibCodec(level: 1);
final _encoder = JsonUtf8Encoder();
final _decoder = utf8.decoder.fuse(json.decoder);

/// Detect storage damage even in pages that haven't been opened yet.
/// The database revision and owner checks establish freshness separately.
final _crcTable = _crcSlices();

Uint32List _crcSlices() {
  final table = Uint32List(8 * 256);
  for (var i = 0; i < 256; i++) {
    var n = i;
    for (var j = 0; j < 8; j++) {
      n = (n >>> 1) ^ (n.isOdd ? 0xedb88320 : 0);
    }
    table[i] = n;
  }
  for (var i = 256; i < table.length; i++) {
    final previous = table[i - 256];
    table[i] = (previous >>> 8) ^ table[previous & 255];
  }
  return table;
}

int _checksum(Uint8List bytes) {
  var value = 0xffffffff;
  final table = _crcTable;
  final data = ByteData.sublistView(bytes);
  var i = 8;
  // Slicing-by-eight CRC32, with an unaligned little-endian read for
  // database subviews. The final 0..7 bytes use the same base table.
  for (; i + 8 <= bytes.length; i += 8) {
    final a = value ^ data.getUint32(i, Endian.little);
    final b = data.getUint32(i + 4, Endian.little);
    value =
        table[7 * 256 + (a & 255)] ^
        table[6 * 256 + ((a >>> 8) & 255)] ^
        table[5 * 256 + ((a >>> 16) & 255)] ^
        table[4 * 256 + (a >>> 24)] ^
        table[3 * 256 + (b & 255)] ^
        table[2 * 256 + ((b >>> 8) & 255)] ^
        table[256 + ((b >>> 16) & 255)] ^
        table[b >>> 24];
  }
  for (; i < bytes.length; i++) {
    value = (value >>> 8) ^ table[(value ^ bytes[i]) & 255];
  }
  return value ^ 0xffffffff;
}

class ArchiveProjectionWriter {
  final _directory = <String, List<int>>{};
  final _payload = BytesBuilder(copy: false)..add(Uint8List(_prefix));
  bool _finished = false;

  void add(String name, int count, Object? Function(int index) value) {
    if (_finished) throw StateError('展示索引已经完成');
    if (count < 0 || _directory.containsKey(name)) {
      throw ArgumentError('无效的展示分段');
    }
    final offsets = _directory[name] = [count, _payload.length];
    for (var first = 0; first < count; first += _rowsPerPage) {
      final end = first + _rowsPerPage;
      _append([for (var i = first; i < end && i < count; i++) value(i)]);
      offsets.add(_payload.length);
    }
  }

  void _append(Object value) {
    final raw = _encoder.convert(value);
    if (raw.length > _maxPageBytes) {
      throw const FormatException('单个展示分块过大');
    }
    final encoded = _codec.encode(raw);
    if (_payload.length + encoded.length > _maxBundleBytes) {
      throw const FormatException('展示索引过大');
    }
    _payload.add(encoded);
  }

  Uint8List finish(Map<String, dynamic> metadata) {
    if (_finished) throw StateError('展示索引已经完成');
    _finished = true;
    final start = _payload.length;
    _append([metadata, _directory]);
    final bytes = _payload.takeBytes();
    final prefix = ByteData.sublistView(bytes);
    prefix.setUint32(0, _magic);
    prefix.setUint32(8, start);
    prefix.setUint32(4, _checksum(bytes));
    return bytes;
  }
}

class ArchiveProjectionPages {
  ArchiveProjectionPages._(this._bytes, this.metadata, this._sections);

  final Uint8List _bytes;
  final Map<String, dynamic> metadata;
  final Map<String, List<int>> _sections;

  static bool matches(Uint8List bytes) =>
      bytes.length >= _prefix &&
      ByteData.sublistView(bytes).getUint32(0) == _magic;

  factory ArchiveProjectionPages.open(Uint8List bytes) {
    if (!matches(bytes) || bytes.length > _maxBundleBytes) {
      throw const FormatException('展示分块格式或大小无效');
    }
    final prefix = ByteData.sublistView(bytes);
    final start = prefix.getUint32(8);
    if (start < _prefix ||
        start >= bytes.length ||
        prefix.getUint32(4) != _checksum(bytes)) {
      throw const FormatException('展示分块校验失败');
    }
    final header = _unpack(bytes, start, bytes.length);
    if (header case [
      final Map<String, dynamic> metadata,
      final Map<String, dynamic> directory,
    ]) {
      var offset = _prefix;
      final sections = <String, List<int>>{};
      for (final entry in directory.entries) {
        final values = entry.value;
        if (values is! List || values.length < 2 || values.first is! int) {
          throw const FormatException('展示分块目录无效');
        }
        final count = values.first as int;
        if (count < 0 ||
            values[1] != offset ||
            (count + _rowsPerPage - 1) ~/ _rowsPerPage != values.length - 2) {
          throw const FormatException('展示分块行数无效');
        }
        final offsets = List<int>.from(values);
        for (var i = 2; i < offsets.length; i++) {
          if (offsets[i] <= offset || offsets[i] > start) {
            throw const FormatException('展示分块位置无效');
          }
          offset = offsets[i];
        }
        sections[entry.key] = offsets;
      }
      if (offset != start) throw const FormatException('展示分块目录不完整');
      return ArchiveProjectionPages._(bytes, metadata, sections);
    }
    throw const FormatException('未知展示分块目录');
  }

  List<T> rows<T>(String name, T Function(Object? value) decode) {
    final offsets = _sections[name];
    if (offsets == null) throw const FormatException('缺少展示分段');
    return _PageRows(_bytes, offsets, decode);
  }

  static Object? _unpack(Uint8List bytes, int start, int end) {
    final output = _BoundedPage();
    final sink = _codec.decoder.startChunkedConversion(output);
    try {
      for (var i = start; i < end; i += 4096) {
        sink.addSlice(bytes, i, i + 4096 < end ? i + 4096 : end, false);
      }
    } finally {
      sink.close();
    }
    return _decoder.convert(output.bytes.takeBytes());
  }
}

class _BoundedPage implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (chunk.length > _maxPageBytes - bytes.length) {
      throw const FormatException('展示分块超过大小限制');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

class _PageRows<T> extends ListBase<T> {
  _PageRows(this._bytes, this._offsets, this._decode);

  final Uint8List _bytes;
  final List<int> _offsets;
  final T Function(Object?) _decode;
  final _pages = <int, List<T>>{};

  @override
  int get length => _offsets.first;

  @override
  T operator [](int index) {
    RangeError.checkValidIndex(index, this);
    final page = index ~/ _rowsPerPage;
    final rows = _pages[page] ??= _read(page);
    return rows[index % _rowsPerPage];
  }

  List<T> _read(int page) {
    final value = ArchiveProjectionPages._unpack(
      _bytes,
      _offsets[page + 1],
      _offsets[page + 2],
    );
    final remaining = length - page * _rowsPerPage;
    if (value is! List ||
        value.length != (remaining < _rowsPerPage ? remaining : _rowsPerPage)) {
      throw const FormatException('展示分块行数不符');
    }
    return value.map<T>(_decode).toList(growable: false);
  }

  @override
  void operator []=(int index, T value) => throw UnsupportedError('只读展示分块');

  @override
  set length(int value) => throw UnsupportedError('只读展示分块');
}
