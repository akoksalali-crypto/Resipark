import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:resipark/core/api_client.dart';
import 'package:resipark/core/config.dart';
import 'package:resipark/core/formatters.dart';
import 'package:resipark/core/theme.dart';
import 'package:resipark/models/models.dart';
import 'package:resipark/screens/admin/blocks_pools_panel.dart';
import 'package:resipark/screens/admin/camera_wizard_dialog.dart';
import 'package:resipark/screens/analytics_screen.dart';
import 'package:resipark/screens/residence/residence_residents_panel.dart';
import 'package:resipark/screens/residence/residence_screen.dart';
import 'package:resipark/state/parking_provider.dart';
import 'package:resipark/widgets/checkout_panel.dart';
import 'package:resipark/widgets/plate_badge.dart';
import 'package:resipark/widgets/vehicle_360_panel.dart';

class _StubApiClient extends ApiClient {
  final Map<String, dynamic> responses;
  _StubApiClient(this.responses);

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    return responses[path] ?? [];
  }
}

class _TestResiparkProvider extends ParkingProvider {
  final ApiClient? overrideApi;
  _TestResiparkProvider({this.overrideApi});

  @override
  ApiClient get api => overrideApi ?? super.api;

  @override
  Future<void> unlockAdmin(String pin) async {
    api.adminToken = 'test-token';
    adminIsMaster = true;
    notifyListeners();
  }

  @override
  Future<void> fetchAnalyticsSummary({DateTime? startDate, DateTime? endDate}) async {}
}

void main() {
  test('Resipark defaults to port 8001 and warm_residence theme', () {
    expect(AppConfig.apiBase, 'http://127.0.0.1:8001');
    final warmRes = AppTheme.byId('warm_residence');
    expect(warmRes.id, 'warm_residence');
    expect(warmRes.isDark, isFalse);
    final warmNight = AppTheme.byId('warm_night');
    expect(warmNight.id, 'warm_night');
    expect(warmNight.isDark, isTrue);
  });

  testWidgets('ResidenceScreen renders warm UI, quick guest dialog, and day/night switch', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _TestResiparkProvider();
    addTearDown(provider.dispose);
    provider.themeId = 'warm_residence';
    provider.autoDayNight = false;
    AppColors.apply(provider.activeTheme);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: Builder(
          builder: (ctx) {
            final p = ctx.watch<ParkingProvider>();
            AppColors.apply(p.activeTheme);
            return MaterialApp(
              theme: AppTheme.build(p.activeTheme),
              home: const ResidenceScreen(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Resipark Site'), findsOneWidget);
    expect(find.text('Site & Rezidans Yönetimi'), findsOneWidget);
    expect(find.text('Bloklar & Daireler'), findsOneWidget);
    expect(find.text('Site Sakinleri'), findsOneWidget);
    expect(find.text('Misafir Girişi'), findsOneWidget);
    expect(find.text('+ Misafir Tanımla'), findsOneWidget);
    expect(find.text('Finans & Raporlar'), findsNothing);

    await tester.tap(find.text('+ Misafir Tanımla'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Hızlı Misafir Araç Tanımla'), findsOneWidget);
    await tester.tap(find.text('İptal'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sıcak Gece'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(provider.activeTheme.id, 'warm_night');
    expect(find.text('Sıcak Gündüz'), findsOneWidget);
  });

  testWidgets('ResidenceResidentsPanel, BlocksPoolsPanel, CheckoutPanel, and AnalyticsScreen fit Site workflow',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _TestResiparkProvider();
    addTearDown(provider.dispose);
    AppColors.apply(provider.activeTheme);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(body: ResidenceResidentsPanel(onClose: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Daire Plakaları & Site Sakinleri'), findsOneWidget);
    expect(find.text('Ücretsiz Hizmet Hakları'), findsNothing);
    expect(find.text('+1 Ay Uzat'), findsNothing);
    expect(find.text('Makbuz'), findsNothing);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 480,
                height: 700,
                child: BlocksPoolsPanel(onClose: () {}),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Blok & Daire Yönetimi'), findsOneWidget);
    expect(find.byIcon(Icons.open_in_full), findsOneWidget);

    await tester.tap(find.byIcon(Icons.open_in_full));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.close_fullscreen), findsOneWidget);
    expect(find.byKey(const Key('blocks_pools_split_divider')), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_fullscreen));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.close_fullscreen), findsNothing);

    provider.currentExit = ExitPreview(
      sessionId: 12,
      plate: '34RES12',
      entryTime: DateTime(2026, 12, 8, 9, 0),
      exitTime: DateTime(2026, 12, 8, 10, 0),
      exitTimeRaw: '2026-12-08T10:00:00',
      durationMinutes: 60,
      durationText: '1 sa 0 dk',
      parkingFee: 0.0,
      serviceFee: 0.0,
      fee: 0.0,
      breakdownText: 'Site Sakini — Ücretsiz',
      isSubscriber: true,
      inGrace: false,
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: const Scaffold(body: CheckoutPanel()),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('AKTİF ÇIKIŞ & BARİYER KONTROLÜ'), findsOneWidget);
    expect(find.text('NAKİT TAHSİL ET\n& BARİYERİ AÇ'), findsNothing);

    provider.analyticsData = {
      'kpis': {
        'total_revenue': 0.0,
        'avg_ticket_value': 0.0,
        'peak_hour_label': '18:00',
        'peak_occupancy': 15,
        'peak_occupancy_rate_pct': 15.0,
        'peak_occupancy_delta_pct': 0.0,
        'services_share_pct': 0.0,
        'services_total': 0.0,
      },
      'hourly': {
        'capacity': 100,
        'hours': [
          {'hour': 18, 'label': '18:00', 'avg_occupancy': 10.0, 'peak_occupancy': 15, 'entries_total': 20, 'exits_total': 18},
        ],
        'weekday_vs_weekend': {
          'weekday_avg_occupancy': 9.0,
          'weekday_occupancy_rate_pct': 9.0,
          'weekday_peak_occupancy': 15,
          'weekend_avg_occupancy': 7.0,
          'weekend_occupancy_rate_pct': 7.0,
          'weekend_peak_occupancy': 12,
        },
      },
      'tariffs': {},
      'shifts': {},
    };
    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(body: AnalyticsScreen(onClose: () {})),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Araç Trafiği & Saatlik Doluluk Özeti'), findsOneWidget);
    expect(find.text('TOPLAM CİRO'), findsNothing);
  });

  test('ActiveSession parses rear and side evidence image paths', () {
    final s = ActiveSession.fromJson({
      'id': 42,
      'plate_number': '34ABC123',
      'plate_display': '34 ABC 123',
      'entry_time': '2026-01-10T10:00:00',
      'duration_minutes': 12,
      'duration_text': '12 dk',
      'entry_image_path': '2026-01-10/entry/a.jpg',
      'entry_rear_image_path': '2026-01-10/entry_rear/b.jpg',
      'entry_left_image_path': '2026-01-10/entry_left/c.jpg',
      'entry_right_image_path': '2026-01-10/entry_right/d.jpg',
    });
    expect(s.entryRearImage, '2026-01-10/entry_rear/b.jpg');
    expect(s.entryLeftImage, '2026-01-10/entry_left/c.jpg');
    expect(s.entryRightImage, '2026-01-10/entry_right/d.jpg');
  });

  testWidgets('CameraWizardDialog and Vehicle360Panel render cleanly', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _TestResiparkProvider();
    addTearDown(provider.dispose);
    AppColors.apply(provider.activeTheme);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(
            body: CameraWizardDialog(
              initialEntryUrl: 'rtsp://admin:pass@192.168.1.50:554/stream1',
              initialExitUrl: '',
              onCancel: () {},
              onApply: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Akıllı Kamera & NVR Kurulum Sihirbazı'), findsOneWidget);
    expect(find.text('Kameraları Bul'), findsOneWidget);
    await tester.tap(find.text('Gelişmiş Seçenekler'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Marka / Protokol'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(body: Vehicle360Panel(onClose: () {})),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('360° Araç Görüş & Delil İnceleme'), findsOneWidget);
  });

  testWidgets('Wide screen shows active vehicles and recent events side by side; compact uses toggle',
      (tester) async {
    final provider = _TestResiparkProvider();
    addTearDown(provider.dispose);
    provider.themeId = 'warm_residence';
    provider.autoDayNight = false;
    AppColors.apply(provider.activeTheme);

    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: const ResidenceScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('İçerideki Araçlar (0)'), findsOneWidget);
    expect(find.text('Son Bariyer Hareketleri'), findsOneWidget);

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Son Hareketler'), findsOneWidget);
    expect(find.text('Son Bariyer Hareketleri'), findsNothing);
  });

  testWidgets('PlateBadge distinguishes Turkish and foreign plates and BlocksPoolsPanel renders defined unit plates',
      (tester) async {
    expect(isTurkishPlate('34ABC123'), isTrue);
    expect(isTurkishPlate('34 ABC 123'), isTrue);
    expect(isTurkishPlate('MAB1234'), isFalse);
    expect(isTurkishPlate('CB4521KT'), isFalse);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              PlateBadge(plate: '34ABC123'),
              PlateBadge(plate: 'MAB1234'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('TR'), findsOneWidget);
    expect(find.text('INT'), findsOneWidget);

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stubApi = _StubApiClient({
      '/api/blocks': [
        {
          'id': 1,
          'name': 'A Blok',
          'block_type': 'RESIDENCE',
          'unit_count': 2,
          'active_count': 0,
          'total_quota': 2,
          'default_quota': 2,
        }
      ],
      '/api/groups': [
        {
          'id': 10,
          'name': 'A Blok - Daire 1',
          'unit_no': '1',
          'block_id': 1,
          'block_name': 'A Blok',
          'group_type': 'RESIDENCE_UNIT',
          'is_active': true,
          'max_concurrent_vehicles': 2,
          'overflow_policy': 'BLOCK_ENTRY',
          'active_count': 0,
          'active_plates': [],
          'member_count': 1,
          'members': [
            {
              'id': 100,
              'plate_number': '34ABC123',
              'plate_display': '34 ABC 123',
              'owner_name': 'Ali Veli',
              'is_active': true,
              'is_foreign_plate': false,
              'extra_plates': [
                {
                  'id': 101,
                  'plate_number': 'MAB1234',
                  'plate_display': 'MAB1234',
                  'plate_type': 'SECONDARY',
                  'is_active': true,
                  'is_foreign_plate': true,
                }
              ],
            }
          ],
        },
        {
          'id': 11,
          'name': 'A Blok - Daire 2',
          'unit_no': '2',
          'block_id': 1,
          'block_name': 'A Blok',
          'group_type': 'RESIDENCE_UNIT',
          'is_active': true,
          'max_concurrent_vehicles': 0,
          'overflow_policy': 'BLOCK_ENTRY',
          'active_count': 0,
          'active_plates': [],
          'member_count': 0,
          'members': [],
        }
      ],
    });
    final provider = _TestResiparkProvider(overrideApi: stubApi);
    addTearDown(provider.dispose);
    AppColors.apply(provider.activeTheme);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: Scaffold(body: BlocksPoolsPanel(onClose: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Tanımlı Plakalar:'), findsNWidgets(2));
    expect(find.text('34 ABC 123'), findsOneWidget);
    expect(find.text('MAB1234'), findsOneWidget);
    expect(find.text('İçeride: 0 / 0'), findsOneWidget);

    await tester.tap(find.byTooltip('Bloğu Düzenle').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Mevcut dairelere de uygula (2 birim)'), findsOneWidget);
    final switchTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Mevcut dairelere de uygula (2 birim)'),
    );
    expect(switchTile.value, isTrue);
    await tester.tap(find.text('İptal'));
    await tester.pumpAndSettle();
  });

  testWidgets('ActiveSession parses visit unit and ResidenceScreen shows optional unit field and badge',
      (tester) async {
    final parsed = ActiveSession.fromJson({
      'id': 77,
      'plate_number': '34UNR101',
      'entry_time': '2026-01-10T10:00:00',
      'elapsed_minutes': 5,
      'estimated_fee': 0,
      'is_subscriber': false,
      'visit_group_id': 12,
      'visit_unit_label': 'A Blok - Daire 5',
    });
    expect(parsed.visitGroupId, 12);
    expect(parsed.visitUnitLabel, 'A Blok - Daire 5');

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _TestResiparkProvider();
    addTearDown(provider.dispose);
    provider.themeId = 'warm_residence';
    provider.autoDayNight = false;
    provider.activeSessions = [parsed];
    AppColors.apply(provider.activeTheme);

    await tester.pumpWidget(
      ChangeNotifierProvider<ParkingProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.build(provider.activeTheme),
          home: const ResidenceScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Kayıtsız • A Blok - Daire 5'), findsOneWidget);

    await tester.tap(find.text('Giriş Bariyeri Aç'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Giriş Bariyerini Aç'), findsOneWidget);
    expect(find.text('Gidilecek Birim / Daire (Opsiyonel)'), findsOneWidget);
    await tester.tap(find.text('Vazgeç'));
    await tester.pumpAndSettle();
  });
}
