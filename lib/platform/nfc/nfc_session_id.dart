import 'package:uuid/uuid.dart';

/// Both NFC entry points allocate IDs before invoking discovery. A fresh
/// isolate gets a new UUIDv8 scope; the last 48 bits count its attempts.
String _scope() => const Uuid().v4().substring(0, 24).replaceRange(14, 15, '8');

String _prefix = _scope();
int _sequence = 0;

String nextNfcSessionId() {
  if (_sequence > 0xffffffffffff) {
    _prefix = _scope();
    _sequence = 0;
  }
  return _prefix + (_sequence++).toRadixString(16).padLeft(12, '0');
}
