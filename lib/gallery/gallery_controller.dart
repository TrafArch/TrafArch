import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show LicenseEntry, LicenseParagraph, Uint8List;
import 'package:flutter/material.dart';

import '../features/trips/journey_transport_icon.dart'
    show JourneyTransportVisual;
import '../shared/domain/tft_balance_source.dart';
import 'annual_letter.dart';
import 'gallery_data.dart';
import 'gallery_knowledge_index.dart';

abstract interface class GalleryLiveAdapter {
  Future<void> start();
  Future<void> cancel();
  Future<void> save(String name);
  Future<void> rename(String name);
  Future<void> setAutoSaveEnabled(bool value);
  Future<void> setIncludeOverdraft(bool value);
  Future<void> setIncludeOctopusOverdraft(bool value);
  Future<void> setLogs(bool value);
  Future<void> setHaptic(bool value);
  Future<void> setMonet(bool value);
  Future<void> setThemeMode(ThemeMode value);
  Future<void> setManualPalette(String value);
  Future<void> setDockedNavigation(bool value);
}

enum GalleryPage {
  home,
  trips,
  expert,
  cards,
  footprints,
  detail,
  settings,
  overdraftSettings,
  knowledge,
  qr,
  feedback,
  acknowledgements,
  licenses,
  knowledgeSearch,
  knowledgeCity,
  annual,
  annualRanks,
  annualList,
}

enum AnnualTripFilterKind { all, month, station, line, city, earliestDay }

typedef AnnualTripFilter = ({
  AnnualTripFilterKind kind,
  String title,
  int year,
  String? key,
});

enum GalleryOverlay {
  save,
  face,
  trip,
  cardMenu,
  rename,
  delete,
  source,
  mode,
  annualYear,
  tftTunionBalance,
  tftStandaloneBalance,
  export,
  importPreview,
  contributors,
  licenseDetail,
  annualLetter,
}

extension GalleryOverlaySurface on GalleryOverlay {
  TftCardKind? get tftKind => switch (this) {
    GalleryOverlay.tftTunionBalance => TftCardKind.tunion,
    GalleryOverlay.tftStandaloneBalance => TftCardKind.standalone,
    _ => null,
  };

  bool get isMenu => switch (this) {
    GalleryOverlay.cardMenu ||
    GalleryOverlay.source ||
    GalleryOverlay.mode ||
    GalleryOverlay.annualYear => true,
    _ => tftKind != null,
  };

  bool get isBottomSheet => switch (this) {
    GalleryOverlay.face ||
    GalleryOverlay.trip ||
    GalleryOverlay.export ||
    GalleryOverlay.importPreview ||
    GalleryOverlay.contributors ||
    GalleryOverlay.licenseDetail ||
    GalleryOverlay.annualLetter => true,
    _ => false,
  };
}

enum GalleryReadState { unread, reading, success, failed }

enum GalleryRouteKind { main, page, qrAcquisition, overlay }

/// Selection retained by one city route, including its search highlight.
class GalleryKnowledgeSelection {
  GalleryKnowledgeSelection(
    this.city, {
    this.line,
    this.station,
    this.code,
    this.source,
    Set<String>? expandedLines,
    required this.reveal,
  }) : expandedLines = expandedLines ?? <String>{};
  final GalleryKnowledgeCityView city;
  final String? line;
  String? station;
  String? code;
  final String? source;
  final Set<String> expandedLines;
  final int reveal;
}

/// A stable presentation entry. Payload belongs to this route, including while
/// it is animating out; it must not be read from the next selected route.
@immutable
class GalleryRouteEntry {
  const GalleryRouteEntry({
    required this.id,
    required this.kind,
    required this.page,
    required this.cardId,
    this.qrView = 'inspect',
    this.overlay,
    this.trip,
    this.tripVisual,
    this.knowledge,
    this.annualFilter,
    this.license,
    this.exportText = '',
    this.exportTitle = '',
    this.anchor,
    this.anchorId,
  });
  final String id;
  final GalleryRouteKind kind;
  final GalleryPage page;
  final String cardId;
  final String qrView;
  final GalleryOverlay? overlay;
  final GalleryRecord? trip;
  final JourneyTransportVisual? tripVisual;
  final GalleryKnowledgeSelection? knowledge;
  final AnnualTripFilter? annualFilter;
  final LicenseEntry? license;
  final String exportText, exportTitle;
  final Rect? anchor;
  final String? anchorId;
}

/// UI-only session. No repositories, platform channels, IO or real card models.
class GalleryCardRemoval {
  const GalleryCardRemoval._(this.card, this.generation);
  final GalleryCard card;
  final int generation;
}

/// Temporary face-image editing session (spec 2.4). It lives only while the
/// face overlay is open; the outer sheet's 完成 commits it onto the card,
/// while closing the sheet discards it.
class GalleryFaceCropSession {
  GalleryFaceCropSession({
    required this.cardId,
    required this.image,
    required this.sourceSize,
  });

  final String cardId;
  final Uint8List image;
  final Size sourceSize;

  GalleryFaceCrop detail = const GalleryFaceCrop();
  GalleryFaceCrop list = const GalleryFaceCrop();
  bool editing = true;
}

/// UI-only session. No repositories, platform channels, IO or real card models.
class GalleryController extends ChangeNotifier {
  @Deprecated('随时读取已在正式版移除，仅用于旧测试兼容。')
  bool readAnytime = false;
  GalleryController(this.data) {
    qr = GalleryQrController(data)..addListener(_qrChanged);
    _reset();
    _syncNavigation();
  }

  final GalleryData data;
  late final GalleryQrController qr;
  static final clock = DateTime.parse('2026-10-27T09:41:00+08:00');
  static const visibleMainPages = [
    GalleryPage.home,
    GalleryPage.trips,
    GalleryPage.expert,
    GalleryPage.cards,
  ];
  late List<GalleryCard> cards;
  late List<GalleryRecord> trips;
  // Only the Trips page includes this read's independent cash purchases.
  List<GalleryRecord>? liveTripPageRecords;
  List<GalleryRecord> get tripPageRecords => liveTripPageRecords ?? trips;
  bool get hasCashPurchases => tripPageRecords.length > trips.length;
  late List<GalleryRecord> footprints;
  int? annualYear;
  AnnualTripFilter? _annualFilter;
  AnnualLetterSnapshot? annualLetterSnapshot;
  bool annualLetterCardMode = false;
  bool annualLetterNicknameEditing = false;
  String annualLetterNickname = '';
  bool? annualLetterNight;
  int? annualLetterDraftYear;
  final Set<int> annualLetterOpenedYears = {};
  GalleryPage page = GalleryPage.home;
  final _history = <({GalleryPage page, int detailTab})>[];
  List<GalleryRouteEntry> _routes = [];
  int _routeSerial = 0;
  Rect? _overlayAnchor;
  String? _overlayAnchorId;
  JourneyTransportVisual? _overlayTripVisual;
  GalleryOverlay? overlay;
  GalleryReadState readState = GalleryReadState.unread;
  bool hasRead = false;
  bool autoSaveEnabled = false;
  bool includeOverdraft = false;
  bool includeOctopusOverdraft = false;
  final tftBalanceSources = <TftCardKind, TftBalanceSource>{};
  Future<void> Function(TftCardKind, TftBalanceSource)? _saveTftBalanceSource;
  bool monet = true;
  bool logsEnabled = false;

  /// 系统触感反馈（震动）偏好。缺省开启；live 模式由设置持久化，
  /// 样例模式只在当前会话内生效。
  bool hapticEnabled = true;
  bool docked = false;
  ThemeMode themeMode = ThemeMode.system;
  String palette = 'blue';
  String selectedCardId = 'shanghai';
  String expertKind = 'card';
  int expertTab = 0;
  int detailTab = 0;
  String source = '全部来源';
  String mode = '全部方式';
  String knowledgeTab = 'tu';
  bool knowledgeMetadata = false;
  final _sessionKnowledgeExpanded = <String>{};
  Set<String> get knowledgeExpanded =>
      _knowledge?.expandedLines ?? _sessionKnowledgeExpanded;

  GalleryKnowledgeSelection? _knowledge;
  int _nextKnowledgeReveal = 0;
  GalleryKnowledgeCityView? get selectedKnowledgeCity => _knowledge?.city;
  String? get knowledgeCityLine => _knowledge?.line;
  String? get knowledgeCityStation => _knowledge?.station;
  String? get knowledgeCityCode => _knowledge?.code;

  final Set<String> expanded = {};
  final List<String> logs = [];
  GalleryRecord? selectedTrip;
  LicenseEntry? selectedLicense;

  /// Parsed license text is cached per session: LicenseEntryWithLineBreaks
  /// reparses on every paragraphs access, and a reopened sheet must reuse it.
  final Map<LicenseEntry, List<LicenseParagraph>> licenseParagraphs =
      Map.identity();
  String exportText = '';
  String exportTitle = '导出预览';
  int _faceEditRevision = 0;
  int get faceEditRevision => _faceEditRevision;
  GalleryFaceCropSession? _faceCrop;
  GalleryFaceCropSession? get faceCrop => _faceCrop;
  set faceCrop(GalleryFaceCropSession? value) {
    _faceEditRevision++;
    _faceCrop = value;
  }

  // Even unfinished text supersedes a pending picker. Keep the previous
  // preview until the user has entered a complete color.
  void editFaceColor({required bool valid}) {
    _faceEditRevision++;
    if (valid) _faceCrop = null;
  }

  String? sceneId;
  int generation = 0;
  Timer? _readTimer;
  bool _disposed = false;
  final Map<String, GalleryCardRemoval> _removedCards = {};
  GalleryLiveAdapter? live;
  String currentCardId = 'shanghai';
  // A retained scan can outlive the saved card it used to represent.
  GalleryCard? retainedSummary;
  Map<String, List<GalleryRecord>> liveLedgers = const {};

  GalleryCard get current =>
      retainedSummary ??
      cards.firstWhere(
        (card) => card.id == currentCardId,
        orElse: () => cards.first,
      );
  GalleryCard get selectedCard =>
      cards.firstWhere((c) => c.id == selectedCardId, orElse: () => current);

  List<String> _walletOrder = const [];
  ValueChanged<List<String>>? _saveWalletOrder;
  bool get hasManualWalletOrder => _walletOrder.isNotEmpty;

  void loadWalletOrder(Iterable<String> ids) {
    if (_disposed) return;
    _walletOrder = List.unmodifiable(ids.toSet());
  }

  List<GalleryCard> get savedCards =>
      applyWalletOrder(cards.where((c) => c.saved).toList(), (card) => card.id);

  List<T> applyWalletOrder<T>(List<T> rows, String Function(T) idOf) {
    if (_walletOrder.isEmpty) return rows;
    final remaining = {for (final row in rows) idOf(row): row};
    final ranked = [for (final id in _walletOrder) ?remaining.remove(id)]
        .iterator;
    // New cards retain their positions in the live index. Previously arranged
    // cards fill the other positions in the user's manual order.
    return [
      for (final row in rows)
        if (remaining.containsKey(idOf(row)))
          row
        else
          (ranked..moveNext()).current,
    ];
  }

  List<GalleryScene> get visibleScenes => data.scenes
      .where((scene) => scene.query['screen'] != 'footprints')
      .toList(growable: false);
  // The dormant footprints frontend remains a main page for internal previews.
  bool get isMainPage => page.index < 5;
  GalleryPage get mainPage => isMainPage
      ? page
      : _history
            .map((entry) => entry.page)
            .firstWhere((p) => p.index < 5, orElse: () => GalleryPage.home);
  List<GalleryRouteEntry> get navigationStack => List.unmodifiable(_routes);
  void _syncNavigation() {
    final desired =
        <
          ({
            GalleryRouteKind kind,
            GalleryPage page,
            String qrView,
            GalleryOverlay? overlay,
          })
        >[
          (
            kind: GalleryRouteKind.main,
            page: mainPage,
            qrView: 'inspect',
            overlay: null,
          ),
          for (final p in [
            for (final entry in _history)
              if (entry.page.index >= 5) entry.page,
            if (!isMainPage) page,
          ])
            (
              kind: GalleryRouteKind.page,
              page: p,
              qrView: 'inspect',
              overlay: null,
            ),
          if (page == GalleryPage.qr && qr.view != 'inspect')
            (
              kind: GalleryRouteKind.qrAcquisition,
              page: page,
              qrView: qr.view,
              overlay: null,
            ),
          if (overlay != null)
            (
              kind: GalleryRouteKind.overlay,
              page: page,
              qrView: qr.view,
              overlay: overlay,
            ),
        ];
    var prefixMatches = true;
    _routes = [
      for (var i = 0; i < desired.length; i++)
        (() {
          final d = desired[i];
          final old = i < _routes.length ? _routes[i] : null;
          prefixMatches =
              prefixMatches &&
              old != null &&
              old.id.startsWith('$generation:') &&
              old.kind == d.kind &&
              (d.kind == GalleryRouteKind.main || old.page == d.page) &&
              old.qrView == d.qrView &&
              old.overlay == d.overlay;
          final currentCity =
              d.kind == GalleryRouteKind.page &&
              d.page == GalleryPage.knowledgeCity &&
              page == d.page &&
              i == desired.length - (overlay == null ? 1 : 2);
          if (prefixMatches &&
              (!currentCity || identical(old!.knowledge, _knowledge))) {
            return old!;
          }
          return GalleryRouteEntry(
            id: '$generation:${_routeSerial++}',
            kind: d.kind,
            page: d.page,
            cardId: selectedCardId,
            knowledge: d.page == GalleryPage.knowledgeCity ? _knowledge : null,
            annualFilter: d.page == GalleryPage.annualList
                ? _annualFilter
                : null,
            qrView: d.qrView,
            overlay: d.overlay,
            trip: selectedTrip == null ? null : Map.unmodifiable(selectedTrip!),
            tripVisual: d.overlay == GalleryOverlay.trip
                ? _overlayTripVisual
                : null,
            license: d.overlay == GalleryOverlay.licenseDetail
                ? selectedLicense
                : null,
            exportText: exportText,
            exportTitle: exportTitle,
            anchor: _overlayAnchor,
            anchorId: d.overlay == null ? null : _overlayAnchorId,
          );
        })(),
    ];
  }

  /// A system/gesture pop commits only the entry that is still on top.
  void didPopRoute(String id) {
    if (_routes.length > 1 && _routes.last.id == id) back();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    // The crop session belongs to the face overlay alone; leaving the overlay
    // by any path cancels the uncommitted edit.
    if (overlay != GalleryOverlay.face && faceCrop != null) faceCrop = null;
    // A sidebar destination can cover the report without ending its session.
    if (page != GalleryPage.annual &&
        page != GalleryPage.annualRanks &&
        page != GalleryPage.annualList &&
        !_history.any((entry) => entry.page == GalleryPage.annual)) {
      _clearAnnualLetterSession();
    }
    _syncNavigation();
    super.notifyListeners();
  }

  void beginFaceCrop(String cardId, Uint8List image, Size sourceSize) {
    faceCrop = GalleryFaceCropSession(
      cardId: cardId,
      image: image,
      sourceSize: sourceSize,
    );
    record('选择卡面图片');
    notifyListeners();
  }

  void updateFaceCrop({GalleryFaceCrop? detail, GalleryFaceCrop? list}) {
    final session = faceCrop;
    if (session == null) return;
    if (detail != null) session.detail = detail;
    if (list != null) session.list = list;
    _faceEditRevision++;
    notifyListeners();
  }

  void exitFaceCrop() {
    final session = faceCrop;
    if (session == null || !session.editing) return;
    session.editing = false;
    _faceEditRevision++;
    notifyListeners();
  }

  void resumeFaceCrop() {
    final session = faceCrop;
    if (session == null || session.editing) return;
    session.editing = true;
    _faceEditRevision++;
    notifyListeners();
  }

  void _qrChanged() {
    if (!_disposed) notifyListeners();
  }

  void _reset() {
    cancelRead();
    qr.reset();
    retainedSummary = null;
    cards = data.cards.map(GalleryCard.fromJson).toList();
    trips = data.trips.map((r) => Map<String, dynamic>.from(r)).toList();
    liveTripPageRecords = null;
    footprints = data.footprints
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
    annualYear = null;
    _annualFilter = null;
    page = GalleryPage.home;
    _history.clear();
    overlay = null;
    readState = GalleryReadState.unread;
    autoSaveEnabled = false;
    hasRead = includeOverdraft = logsEnabled = docked = false;
    includeOctopusOverdraft = false;
    tftBalanceSources.clear();
    monet = true;
    hapticEnabled = true;
    themeMode = ThemeMode.system;
    palette = 'blue';
    selectedCardId = 'shanghai';
    expertKind = 'card';
    expertTab = detailTab = 0;
    source = '全部来源';
    mode = '全部方式';
    knowledgeTab = 'tu';
    knowledgeMetadata = false;
    _sessionKnowledgeExpanded.clear();
    _knowledge = null;
    expanded.clear();
    logs.clear();
    selectedTrip = null;
    _overlayTripVisual = null;
    selectedLicense = null;
    licenseParagraphs.clear();
    _removedCards.clear();
    _walletOrder = const [];
    sceneId = null;
    generation++;
  }

  void reset() {
    _reset();
    notifyListeners();
  }

  void attachLive(
    GalleryLiveAdapter value, {
    ValueChanged<List<String>>? saveWalletOrder,
    Future<void> Function(TftCardKind, TftBalanceSource)? saveTftBalanceSource,
  }) {
    live = value;
    _saveWalletOrder = saveWalletOrder;
    _saveTftBalanceSource = saveTftBalanceSource;
  }

  void record(String action) {
    if (!logsEnabled) return;
    logs.add('2026-10-27 09:41:00 ${page.name} $action');
    if (logs.length > 500) logs.removeAt(0);
  }

  void update(VoidCallback change, [String action = '界面操作']) {
    change();
    record(action);
    notifyListeners();
  }

  void navigate(GalleryPage target) {
    if (target == page) return;
    // Live navigation already releases the radio before opening QR. Only
    // the simulation needs its pending read timer cancelled here.
    if (target == GalleryPage.qr && live == null) cancelRead();
    if (target.index < 5) {
      _history.clear();
    } else {
      _history.add((page: page, detailTab: detailTab));
    }
    overlay = null;
    page = target;
    record('打开 ${target.name}');
    notifyListeners();
  }

  void openAnnualRanks() => navigate(GalleryPage.annualRanks);

  void openAnnualList(AnnualTripFilter filter) {
    if (page == GalleryPage.annualList) return;
    _annualFilter = filter;
    navigate(GalleryPage.annualList);
  }

  void openAnnualLetter(AnnualLetterSnapshot snapshot) {
    annualLetterSnapshot = snapshot;
    if (annualLetterDraftYear != snapshot.year) {
      annualLetterDraftYear = snapshot.year;
      annualLetterNickname = '';
      annualLetterNight = null;
    }
    annualLetterCardMode = false;
    annualLetterNicknameEditing = false;
    annualLetterOpenedYears.add(snapshot.year);
    showOverlay(GalleryOverlay.annualLetter);
  }

  void enterAnnualLetterCard() {
    annualLetterCardMode = true;
    annualLetterNicknameEditing = false;
    notifyListeners();
  }

  void exitAnnualLetterCard() {
    annualLetterCardMode = false;
    annualLetterNicknameEditing = false;
    notifyListeners();
  }

  void closeAnnualLetter() {
    if (overlay != GalleryOverlay.annualLetter) return;
    overlay = null;
    exitAnnualLetterCard();
  }

  void _clearAnnualLetterSession() {
    annualLetterSnapshot = null;
    annualLetterCardMode = false;
    annualLetterNicknameEditing = false;
    annualLetterNickname = '';
    annualLetterNight = null;
    annualLetterDraftYear = null;
    annualLetterOpenedYears.clear();
    if (overlay == GalleryOverlay.annualLetter) overlay = null;
  }

  void back() {
    if (overlay == GalleryOverlay.face && faceCrop?.editing == true) {
      exitFaceCrop();
      return;
    }
    if (overlay == GalleryOverlay.annualLetter && annualLetterNicknameEditing) {
      annualLetterNicknameEditing = false;
      notifyListeners();
      return;
    }
    if (overlay == GalleryOverlay.annualLetter && annualLetterCardMode) {
      exitAnnualLetterCard();
      return;
    }
    if (overlay != null) {
      overlay = null;
    } else if (page == GalleryPage.qr && qr.view != 'inspect') {
      qr.cancel();
      return;
    } else if (_history.isNotEmpty) {
      if (page == GalleryPage.qr) qr.cancel(notify: false);
      if (page == GalleryPage.annualList) _annualFilter = null;
      final previous = _history.removeLast();
      page = previous.page;
      if (page == GalleryPage.detail || page == GalleryPage.knowledgeCity) {
        final entry = _routes.lastWhere(
          (route) => route.kind == GalleryRouteKind.page && route.page == page,
        );
        if (page == GalleryPage.detail) {
          selectedCardId = entry.cardId;
          detailTab = previous.detailTab;
        } else {
          _knowledge = entry.knowledge;
        }
      }
    }
    notifyListeners();
  }

  void showOverlay(
    GalleryOverlay value, {
    GalleryCard? card,
    GalleryRecord? trip,
    JourneyTransportVisual? tripVisual,
    Rect? anchor,
    String? anchorId,
  }) {
    if (card != null) selectedCardId = card.id;
    if (trip != null) selectedTrip = trip;
    overlay = value;
    _overlayAnchor = anchor;
    _overlayAnchorId = anchorId;
    _overlayTripVisual = tripVisual;
    record('打开 ${value.name}');
    notifyListeners();
  }

  void showLicense(LicenseEntry entry) {
    selectedLicense = entry;
    showOverlay(GalleryOverlay.licenseDetail);
  }

  void openCard(GalleryCard card) => openCardId(card.id);

  void openCardId(String id) {
    selectedCardId = id;
    detailTab = 0;
    if (page == GalleryPage.detail) {
      // Only explicit navigation may replace this route. Changes to the
      // underlying selection must never retarget an open popup or its page.
      final index = _routes.lastIndexWhere(
        (e) => e.kind == GalleryRouteKind.page && e.page == GalleryPage.detail,
      );
      if (index >= 0 && _routes[index].cardId != id) {
        _routes.removeRange(index, _routes.length);
      }
      overlay = null;
      notifyListeners();
      return;
    }
    navigate(GalleryPage.detail);
  }

  // 普通重进沿用会话记录。相同体系、城市仍在下层时，从最近一层复制，
  // 让新搜索的自动展开和手动开合都不影响返回时的页面。
  Set<String> _cityExpansions(GalleryKnowledgeCityView city) {
    for (final route in _routes.reversed) {
      final previous = route.knowledge;
      if (previous == null ||
          previous.city.system != city.system ||
          previous.city.code != city.code) {
        continue;
      }
      if (page == GalleryPage.knowledgeCity &&
          identical(previous, _knowledge)) {
        return previous.expandedLines;
      }
      return Set.of(previous.expandedLines);
    }
    return _sessionKnowledgeExpanded;
  }

  /// 首页城市卡片入口：携带城市标识进入二级城市详情页。
  void openKnowledgeCity(GalleryKnowledgeCityView city) {
    _knowledge = GalleryKnowledgeSelection(
      city,
      expandedLines: _cityExpansions(city),
      reveal: ++_nextKnowledgeReveal,
    );
    _openKnowledgeCityRoute();
  }

  void openKnowledgeResult(GalleryKnowledgeResult result) {
    // spec §7.1／§12：线路、站点、编码结果一律定位到二级城市详情页。
    // 编码详情并入城市页：预先展开含该编码的线路卡，并在站点行原样展示
    // 匹配编码，不再创建站点详情路由（spec §2.1）。
    final line = result.line;
    final city = GalleryKnowledgeCityView.fromCity(result.city);
    _knowledge = GalleryKnowledgeSelection(
      city,
      line: line?.name,
      station: result.kind == GalleryKnowledgeKind.line
          ? null
          : result.station?.name,
      code: result.kind == GalleryKnowledgeKind.code ? result.code : null,
      source: result.source,
      expandedLines: _cityExpansions(city),
      reveal: ++_nextKnowledgeReveal,
    );
    if (line != null) {
      knowledgeExpanded.add(
        GalleryKnowledgeLineView.idFor(city.system, city.code, line.name),
      );
    }
    _openKnowledgeCityRoute();
  }

  void _openKnowledgeCityRoute() {
    if (page == GalleryPage.knowledgeCity) {
      notifyListeners();
    } else {
      navigate(GalleryPage.knowledgeCity);
    }
  }

  void cancelRead() {
    if (live != null) {
      unawaited(live!.cancel());
      return;
    }
    _readTimer?.cancel();
    _readTimer = null;
    if (readState == GalleryReadState.reading) {
      readState = hasRead ? GalleryReadState.success : GalleryReadState.unread;
    }
  }

  void read({bool fail = false}) {
    if (live != null) {
      unawaited(live!.start());
      return;
    }
    if (readState == GalleryReadState.reading) return;
    cancelRead();
    readState = GalleryReadState.reading;
    record('开始模拟读取');
    notifyListeners();
    final request = generation;
    // 读卡模拟延迟属业务调度（Motion 1.0.1 §7.3 例外），不是动效时长，不进 Token。
    _readTimer = Timer(const Duration(milliseconds: 1600), () {
      if (_disposed || request != generation) return;
      _readTimer = null;
      if (fail) {
        readState = GalleryReadState.failed;
      } else {
        readState = GalleryReadState.success;
        hasRead = true;
      }
      record(fail ? '模拟读取失败' : '模拟读取完成');
      notifyListeners();
    });
  }

  void save(String name) {
    if (live != null) {
      unawaited(live!.save(name));
      return;
    }
    if (!hasRead || readState == GalleryReadState.reading) return;
    update(() {
      if (name.trim().isNotEmpty) current.name = name.trim();
      current.saved = true;
      overlay = null;
    }, '保存模拟卡片');
  }

  void rename(String name) {
    if (live != null) {
      unawaited(live!.rename(name));
      return;
    }
    if (name.trim().isEmpty) return;
    update(() {
      selectedCard.name = name.trim();
      overlay = null;
    }, '重命名模拟卡片');
  }

  void reorderSavedCards(int oldIndex, int newIndex) {
    final ordered = savedCards;
    if (oldIndex < 0 ||
        oldIndex >= ordered.length ||
        newIndex < 0 ||
        newIndex >= ordered.length) {
      return;
    }
    if (oldIndex == newIndex) return;
    ordered.insert(newIndex, ordered.removeAt(oldIndex));
    if (live != null) {
      // Keep temporarily absent cards in their manual slots. Two consecutive
      // deletions can have the same visible index, so inserting just by index
      // would reverse their order when the user undoes both.
      final ids = [for (final card in ordered) card.id];
      final visible = ids.toSet();
      var next = 0;
      _setWalletOrder([
        for (final id in _walletOrder) visible.contains(id) ? ids[next++] : id,
        ...ids.skip(next),
      ]);
      record('调整卡包顺序');
      notifyListeners();
      return;
    }
    final saved = ordered.iterator;
    update(() {
      cards = [
        for (final card in cards)
          if (card.saved) (saved..moveNext()).current else card,
      ];
    }, '调整卡包顺序');
  }

  /// Newly added cards keep their archive position until manually ranked.
  /// Their visible index is not a slot in the saved order.
  int manualWalletPosition(String id) => _walletOrder.indexOf(id);

  /// Only restore a previously assigned slot that has since disappeared.
  void restoreWalletPosition(String id, int index) {
    if (_disposed ||
        index < 0 ||
        _walletOrder.isEmpty ||
        _walletOrder.contains(id)) {
      return;
    }
    _setWalletOrder(
      [..._walletOrder]..insert(index.clamp(0, _walletOrder.length), id),
    );
    notifyListeners();
  }

  void _setWalletOrder(List<String> ids) {
    _walletOrder = List.unmodifiable(ids);
    _saveWalletOrder?.call(_walletOrder);
  }

  GalleryCardRemoval? deleteCard([GalleryCard? target]) {
    final card = target ?? selectedCard;
    if (_disposed || !cards.contains(card) || !card.saved) return null;
    final removal = GalleryCardRemoval._(card, generation);
    update(() {
      // Keep the object and its slot: undo retains the exact face, image,
      // captured labels and position, including after other rows are reordered.
      card.saved = false;
      _removedCards[card.id] = removal;
      overlay = null;
      if (page == GalleryPage.detail && selectedCardId == card.id) {
        page = GalleryPage.cards;
        _history.clear();
      }
    }, '删除模拟卡片');
    return removal;
  }

  bool restoreCard(GalleryCardRemoval removal) {
    if (_disposed ||
        removal.generation != generation ||
        !identical(_removedCards[removal.card.id], removal) ||
        !cards.contains(removal.card) ||
        removal.card.saved) {
      return false;
    }
    update(() {
      removal.card.saved = true;
      _removedCards.remove(removal.card.id);
    }, '撤销删除卡片');
    return true;
  }

  // The live adapter owns persistence and notification. Preview changes
  // update this controller, with an optional action for its local log.
  void _applySetting(
    Future<void>? write,
    VoidCallback preview, [
    String? action,
  ]) {
    if (write != null) {
      unawaited(write);
    } else if (action == null) {
      update(preview);
    } else {
      update(preview, action);
    }
  }

  void setAutoSaveEnabled(bool value) => _applySetting(
    live?.setAutoSaveEnabled(value),
    () => autoSaveEnabled = value,
    '修改自动保存',
  );

  void setIncludeOverdraft(bool value) => _applySetting(
    live?.setIncludeOverdraft(value),
    () => includeOverdraft = value,
    '修改上海透支显示',
  );

  void setIncludeOctopusOverdraft(bool value) => _applySetting(
    live?.setIncludeOctopusOverdraft(value),
    () => includeOctopusOverdraft = value,
    '修改八达通透支显示',
  );

  TftBalanceSource tftBalanceSource(TftCardKind kind) =>
      tftBalanceSources[kind] ?? kind.defaultSource;

  void setTftBalanceSource(TftCardKind kind, TftBalanceSource source) {
    if (!kind.sources.contains(source) || tftBalanceSource(kind) == source) {
      return;
    }
    _applySetting(
      _saveTftBalanceSource?.call(kind, source),
      () => tftBalanceSources[kind] = source,
      '修改${kind.label}余额显示',
    );
  }

  TftBalanceSource? tftSourceFor(GalleryCard card) {
    final balances = card.tftBalances;
    return balances == null ? null : tftBalanceSource(balances.kind);
  }

  String balanceFor(GalleryCard card) {
    if (card.tftBalances case final balances?) {
      final source = tftBalanceSource(balances.kind);
      if (source == TftBalanceSource.busPass) {
        final count = balances.remainingTrips;
        return count == null ? '当月余次未读取' : '剩余 $count 次';
      }
      final fen = source == TftBalanceSource.tu
          ? balances.tuFen
          : balances.localFen;
      return fen == null
          ? '${source.label}未读取'
          : GalleryCurrency.cny.format(fen);
    }
    if (includeOctopusOverdraft &&
        card.currency == GalleryCurrency.hkd &&
        card.applications.contains('octopus')) {
      final amount = card.octopusInclusiveBalanceMinor;
      if (amount != null) return GalleryCurrency.hkd.format(amount);
      if (!card.unknownBalance) return '含透支额度余额未读取';
    }
    return card.balance(includeOverdraft);
  }

  void setLogs(bool value) {
    if (live != null) {
      unawaited(live!.setLogs(value));
      return;
    }
    if (value) {
      logsEnabled = true;
      record('logging-enabled');
    } else {
      record('logging-disabled');
      logsEnabled = false;
    }
    notifyListeners();
  }

  /// 系统触感反馈开关。live 模式转发给持久化适配器（设置页开关同帧更新），
  /// 样例模式只改当前会话，不落盘。
  void setHaptic(bool value) => _applySetting(
    live?.setHaptic(value),
    () => hapticEnabled = value,
    '修改触感反馈',
  );

  void setMonet(bool value) =>
      _applySetting(live?.setMonet(value), () => monet = value);

  void setThemeMode(ThemeMode value) =>
      _applySetting(live?.setThemeMode(value), () => themeMode = value);

  void setManualPalette(String value) =>
      _applySetting(live?.setManualPalette(value), () => palette = value);

  void setDockedNavigation(bool value) =>
      _applySetting(live?.setDockedNavigation(value), () => docked = value);

  void export({bool all = false, bool log = false}) {
    if (log && !logsEnabled) return;
    exportTitle = log ? '日志导出预览' : '卡片记录导出预览';
    exportText = log
        ? 'TrafArch · 界面日志\n${logs.join('\n')}'
        : const JsonEncoder.withIndent('  ').convert({
            'dataSource': 'built-in-sample',
            'designVersion': '2.4.0',
            'cards': (all ? savedCards : [selectedCard])
                .map(
                  (c) => {
                    'name': c.name,
                    'number': c.pan,
                    'rawBalance': c.rawBalance,
                    'records': ledger(c),
                  },
                )
                .toList(),
          });
    showOverlay(GalleryOverlay.export);
  }

  List<GalleryRecord> ledger(GalleryCard card) =>
      liveLedgers[card.id] ??
      (card.id == 'shanghai'
          ? trips.where((t) => t['kind'] != 'event').toList()
          : data.ledger(card.id));

  List<GalleryRecord> get filteredTrips {
    if (!hasRead) return [];
    return tripPageRecords.where((t) {
      final sources = (t['sources'] as List?) ?? [t['source']];
      final matchesSource = source == '全部来源' || sources.contains(source);
      final matchesMode = mode == '全部方式' || t['mode'] == mode;
      if (source == '全部来源' && t['kind'] == 'event') return false;
      return matchesSource && matchesMode;
    }).toList();
  }

  void applyScene(GalleryScene scene) {
    _reset();
    sceneId = scene.id;
    final q = scene.query;
    page = switch (q['screen']) {
      'trips' => GalleryPage.trips,
      'expert' => GalleryPage.expert,
      'cards' => GalleryPage.cards,
      'footprints' => GalleryPage.footprints,
      'card-detail' => GalleryPage.detail,
      'settings' => GalleryPage.settings,
      'knowledge' => GalleryPage.knowledge,
      'qr' => GalleryPage.qr,
      _ => GalleryPage.home,
    };
    if (!isMainPage) {
      _history.add((
        page: page == GalleryPage.detail
            ? GalleryPage.cards
            : page == GalleryPage.knowledge
            ? GalleryPage.settings
            : GalleryPage.home,
        detailTab: 0,
      ));
    }
    hasRead = q['read'] == 1 || q['saved'] == 1;
    current.saved = q['saved'] == 1;
    if (hasRead) readState = GalleryReadState.success;
    if (q['autosave'] == 1 && hasRead) current.saved = true;
    if (q['fail'] == 1) readState = GalleryReadState.failed;
    monet = q['monet'] != 0;
    palette = q['palette'] as String? ?? 'blue';
    docked =
        q['bar'] !=
        'float'; // The exported reference scenes use dock by default.
    detailTab = q['detailTab'] as int? ?? 0;
    knowledgeTab = q['kb'] as String? ?? 'tu';
    if (q['edge'] == 'long') {
      current.name = '上海公共交通卡 交通联合纪念版';
      current.rawBalance = '1,234,567.89';
      cards[1].name = '深圳通 全国交通一卡通互联互通版';
      cards[1].rawBalance = '123,456.78';
      cards[3].rawBalance = 'HK\$1,234,567.00';
      trips[2]['sub'] = '延安东路中山东一路外滩枢纽站 → 静安寺常德路南京西路';
      footprints[0]['name'] = '人民广场（地铁 1 / 2 / 8 号线换乘枢纽）';
    } else if (q['edge'] == 'unknown') {
      current.rawBalance = '—';
      cards[2].rawBalance = '—';
    } else if (q['edge'] == 'empty') {
      trips.clear();
    }
    overlay = switch (q['modal']) {
      'face' => GalleryOverlay.face,
      _ => null,
    };
    final v = scene.variant;
    if (v == 'reading') readState = GalleryReadState.reading;
    if (v == 'logs') {
      logsEnabled = true;
      record('logging-enabled');
    }
    if (v == 'save') overlay = GalleryOverlay.save;
    if (v == 'trip') {
      overlay = GalleryOverlay.trip;
      selectedTrip = trips.first;
    }
    if (v == 'card-menu') overlay = GalleryOverlay.cardMenu;
    if (v == 'rename') overlay = GalleryOverlay.rename;
    if (v == 'delete') overlay = GalleryOverlay.delete;
    if (v == 'filter') overlay = GalleryOverlay.source;
    if (v?.startsWith('expert-') ?? false) {
      expertTab = int.parse(v!.split('-').last);
    }
    if (v == 'bank' || v == 'felica') expertKind = v!;
    if (v == 'knowledge') {
      knowledgeMetadata = true;
      knowledgeExpanded.addAll(['tu:0', 'tu:0:0']);
    }
    if (v == 'camera' || v == 'gallery' || v == 'camera-error') qr.view = v!;
    if (v == 'qr-valid' || v == 'qr-expired' || v == 'certificate') {
      qr.setSample(v == 'qr-expired' ? 'expired' : 'valid');
      if (v == 'certificate') {
        expanded.addAll([
          'qr:info',
          'qr:time',
          'qr:key',
          'qr:certificate',
          'qr:raw',
        ]);
      }
    }
    if (v == 'qr-invalid') qr.setSample('invalid');
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelRead();
    qr.removeListener(_qrChanged);
    qr.dispose();
    super.dispose();
  }
}

class GalleryQrController extends ChangeNotifier {
  GalleryQrController(this.data);
  final GalleryData data;
  String view = 'inspect';
  bool busy = false;
  bool torch = false;
  String origin = 'gallery';
  GalleryRecord? result;
  String? error;
  List<dynamic> raw = [];
  Timer? _timer;
  int _request = 0;

  void reset() {
    _request++;
    _timer?.cancel();
    view = 'inspect';
    busy = torch = false;
    result = null;
    error = null;
    raw = [];
  }

  void cancel({bool notify = true}) {
    _request++;
    _timer?.cancel();
    busy = torch = false;
    view = 'inspect';
    if (notify) notifyListeners();
  }

  void open(String target) {
    cancel(notify: false);
    view = target;
    notifyListeners();
  }

  void clear() {
    reset();
    notifyListeners();
  }

  void toggleTorch() {
    torch = !torch;
    notifyListeners();
  }

  void acquire(String sample) {
    if (busy) return;
    busy = true;
    final request = ++_request;
    origin = view == 'camera' ? 'camera' : 'gallery';
    notifyListeners();
    // 扫码获取延迟同属业务调度，不取动效 Token。
    _timer = Timer(const Duration(milliseconds: 700), () {
      if (request != _request) return;
      busy = torch = false;
      if (sample == 'no-code') {
        error = '图片中未识别到二维码，已保留上次结果';
        view = 'inspect';
      } else {
        setSample(sample);
      }
      notifyListeners();
    });
  }

  void setSample(String sample) {
    view = 'inspect';
    busy = torch = false;
    if (sample == 'invalid') {
      result = null;
      error = '二维码版本错误：应不小于 0x80，实际为 0x68';
      raw = [0x68, 0x74, 0x74, 0x70, 0x73, 0x3a, 0x2f, 0x2f];
    } else {
      result =
          data.json[sample == 'expired' ? 'qrExpired' : 'qrValid']
              as GalleryRecord;
      raw = result!['raw'] as List;
      error = null;
    }
  }

  @override
  void dispose() {
    _request++;
    _timer?.cancel();
    super.dispose();
  }
}
