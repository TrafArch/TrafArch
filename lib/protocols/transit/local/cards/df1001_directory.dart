import '../../../iso7816/ber_tlv.dart';
import '../../tunion/tunion_apdu.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';

/// Files 04 and 05 belong to MF. DF 1001 is a relative file identifier;
/// successful selection alone cannot identify the issuer or purse layout.
class Df1001Directory {
  Df1001Directory(this.apdu);
  final ApduExchange apdu;
  List<int>? issuer;
  List<int>? basic;
  List<int>? fci;

  Future<bool> select(List<ApduRecord> records) async {
    issuer = basic = fci = null;
    final select = apdu.reader(records);
    final mf = await select(CardAid.selectMf, 'SELECT MF');
    if (mf != null && _matchesFid(mf, 0x3F00)) {
      final read = apdu.reader(records, strict: true);
      issuer = await read(TUnionApdu.readBinary(4, le: 60), 'MF 0x04');
      basic = await read(TUnionApdu.readBinary(5, le: 32), 'MF 0x05');
    }
    final selected = await select(CardAid.select1001, 'SELECT DF 1001');
    if (selected == null || !_matchesFid(selected, 0x1001)) return false;
    fci = selected;
    return true;
  }

  // FID 83 is optional. A conflicting explicit identifier means the requested
  // directory was not established even if the response status was 9000.
  static bool _matchesFid(List<int> response, int fid) {
    final roots = BerTlvParser.parse(response).roots;
    final templates = [
      for (final r in roots) ...[
        if (r.tagHex == '62' || r.tagHex == '6F') r,
        if (r.tagHex == '6F')
          ...r.children.where((child) => child.tagHex == '62'),
      ],
    ];
    final ids = templates
        .expand((tag) => tag.children)
        .where((tag) => tag.tagHex == '83');
    return ids.every(
      (tag) =>
          tag.value.length == 2 && ((tag.value[0] << 8) | tag.value[1]) == fid,
    );
  }
}
