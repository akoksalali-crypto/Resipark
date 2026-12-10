import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:resipark/core/config.dart';
import 'package:resipark/core/theme.dart';
import 'package:resipark/models/models.dart';
import 'package:resipark/screens/admin/blocks_pools_panel.dart';
import 'package:resipark/screens/analytics_screen.dart';
import 'package:resipark/screens/residence/residence_residents_panel.dart';
import 'package:resipark/screens/residence/residence_screen.dart';
import 'package:resipark/state/parking_provider.dart';
import 'package:resipark/widgets/checkout_panel.dart';

class _TestResiparkProvider extends ParkingProvider {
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
}
