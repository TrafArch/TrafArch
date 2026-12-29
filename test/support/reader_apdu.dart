/// Scripted by INS for the legacy offline tests. Strict CU cases use
/// whole-command comparisons instead of this fixture.
class ReaderApduScript {
  ReaderApduScript.tu() : _isTu = true {
    enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
    enqueue(0xA4, sw9000(const [])); // 选择电子钱包 AID
  }
  ReaderApduScript.cu({bool selectWallet = true}) : _isTu = false {
    enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
    if (selectWallet) enqueue(0xA4, sw9000(const [])); // 选择城市一卡通 AID
  }

  final bool _isTu;
  // A null slot is a scripted record-not-found (6A83), distinct from
  // an exhausted command queue (6A82).
  void records(Iterable<List<int>?> slots) {
    for (final row in slots) {
      enqueue(0xB2, row == null ? const [0x6A, 0x83] : sw9000(row));
    }
  }

  final Map<int, List<List<int>>> _queues = {};
  bool _transactionBulkSucceeded = false;

  void enqueue(int ins, List<int> resp) =>
      _queues.putIfAbsent(ins, () => []).add(resp);

  Future<List<int>> call(List<int> apdu) async {
    final ins = apdu.length > 1 ? apdu[1] : -1;
    // These legacy fixtures describe the complete 0x18 file in their bulk
    // response. Its continuation ends here; later B2 responses belong to 1A/1E.
    // Individual-only fixtures still consume their explicitly queued records.
    if (_isTu && ins == 0xB2 && apdu[3] == 0xC4 && _transactionBulkSucceeded) {
      return const [0x6A, 0x83];
    }
    final queue = _queues[ins];
    if (queue == null || queue.isEmpty) return const [0x6A, 0x82];
    final response = queue.removeAt(0);
    if (_isTu && ins == 0xB2 && apdu[3] == 0xC5) {
      _transactionBulkSucceeded =
          response.length >= 2 &&
          response[response.length - 2] == 0x90 &&
          response.last == 0;
    }
    return response;
  }
}

List<int> sw9000(List<int> data) => [...data, 0x90, 0x00];
