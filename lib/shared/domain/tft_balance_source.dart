enum TftBalanceSource {
  tu('交通联合（TU）余额'),
  local('地方钱包余额'),
  busPass('公交次卡余额');

  const TftBalanceSource(this.label);
  final String label;
}

enum TftCardKind {
  tunion('天府通交通联合卡', TftBalanceSource.values),
  standalone('天府通单标卡', [TftBalanceSource.local, TftBalanceSource.busPass]);

  const TftCardKind(this.label, this.sources);
  final String label;
  final List<TftBalanceSource> sources;

  TftBalanceSource get defaultSource => sources.first;

  TftBalanceSource restore(String? name) =>
      sources.where((source) => source.name == name).firstOrNull ??
      defaultSource;
}
