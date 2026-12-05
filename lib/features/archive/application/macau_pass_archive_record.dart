import '../../../protocols/transit/multiapp/local_application_capture.dart';
import '../domain/card_session_snapshot.dart';

export '../../../protocols/transit/multiapp/local_application_capture.dart'
    show captureMacauPassRecord;

Map<String, dynamic>? restoreMacauPassRecord(Map row) {
  final record = restoreMacauPassApplicationRecord(row);
  return record == null ? null : captureMacauPassRecord(record);
}

bool macauPassHistoryObserved(CardSessionSnapshot? snapshot) {
  final section = snapshot?.extensions['macauPass'];
  if (section is Map && _historyObserved(section)) return true;
  final applications = snapshot?.extensions['applicationEvidence'];
  if (applications is! List) return false;
  return applications.whereType<Map>().any((app) {
    final wallet = app['payload'];
    return app['appId'] == 'macau' &&
        app['confirmed'] == true &&
        wallet is Map &&
        wallet['kind'] == 'read_result' &&
        _historyObserved(wallet);
  });
}

bool macauPassRecordsReadWithoutError(Map observations) =>
    observations['macau.recordsObserved'] == true &&
    observations['macau.recordIssue'] == null;

bool _historyObserved(Map section) {
  if (section['historyObserved'] == true) return true;
  final observations = section['observations'];
  if (observations is Map && macauPassRecordsReadWithoutError(observations)) {
    return true;
  }
  final rows = section['records'];
  // Legacy readers saved initialized slots as rows. Such a slot establishes
  // that the history file was read, even when it contains no transactions.
  return rows is List &&
      rows.whereType<Map>().any(
        (row) =>
            row['fileSelector'] == 0xC4 &&
            row['recordNumber'] is int &&
            (row['recordNumber'] as int) > 0 &&
            macauPassRecordBody(row) != null,
      );
}
