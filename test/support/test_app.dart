import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'test_database.dart';

/// Inject an instrumented wallet repository, leaving its probes with the test.
class WalletTestApp<R extends CardRepository> extends AppDependencies {
  WalletTestApp(this.cardRepository)
    : super(
        database: cardRepository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );

  @override
  final R cardRepository;
}

TransitCardAnalyzerApp appWithoutUpdates(AppDependencies app) =>
    TransitCardAnalyzerApp(
      createDependencies: () => app,
      enableUpdateChecks: false,
    );
