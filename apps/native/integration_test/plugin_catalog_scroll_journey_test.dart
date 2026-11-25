import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import 'package:nekodot_native/data/client.dart';
import 'package:nekodot_native/data/json.dart';
import 'package:nekodot_native/features/plugin_catalog.dart';
import 'package:nekodot_native/features/plugin_center.dart';
import 'package:nekodot_native/platform/desktop.dart';
import 'package:nekodot_native/ui/design.dart';

import 'local_desktop_journey_test.dart' show MemoryVault;

// Observe actual isolated Relay/Composio traffic, never substitute catalog data.
class CatalogTraffic extends http.BaseClient {
  final inner = http.Client();
  final pages = <Json>[];
  bool offline = false;
  int failed = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!request.url.path.endsWith('/connectors/catalog')) {
      return inner.send(request);
    }
    if (offline) {
      failed++;
      throw const SocketException('QA network disconnected');
    }
    final input = object(jsonDecode((request as http.Request).body));
    final response = await inner.send(request);
    final bytes = await response.stream.toBytes();
    final body = object(jsonDecode(utf8.decode(bytes)));
    pages.add({
      'next': input['cursor'] != null,
      'query': input['query'],
      'category': input['category'],
      'status': response.statusCode,
      'count': objects(body['services']).length,
      'more': body['cursor'] != null,
    });
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      headers: response.headers,
    );
  }

  @override
  void close() => inner.close();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets('real catalog wheel paging, top action and shared filters', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'language': 'zh',
      'theme': 'light',
    });
    final traffic = CatalogTraffic();
    final c = NekodotClient(vault: MemoryVault(), transport: traffic);
    addTearDown(c.dispose);
    final phone = Platform.isAndroid;
    final result = <String, Object?>{'platform': Platform.operatingSystem};
    Future<void> frames([int milliseconds = 200]) async {
      final end = DateTime.now().add(Duration(milliseconds: milliseconds));
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 40));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
      }
    }

    Future<void> until(bool Function() ready, String label) async {
      final end = DateTime.now().add(const Duration(seconds: 150));
      while (!ready() && DateTime.now().isBefore(end)) {
        await frames();
      }
      expect(ready(), isTrue, reason: label);
      expect(tester.takeException(), isNull);
      result[label] = true;
      debugPrint('CATALOG_SCROLL verified $label');
    }

    Future<void> evidence(
      String name,
      List<int> bytes,
    ) => tester.runAsync(() async {
      if (!phone) {
        await File(
          '${const String.fromEnvironment('QA_EVIDENCE_DIR')}/catalog-$name',
        ).writeAsBytes(bytes);
      } else {
        final http = HttpClient();
        final request = await http.postUrl(
          Uri.parse(
            '${const String.fromEnvironment('QA_CONTROL')}/ui-evidence/catalog-$name',
          ),
        );
        request.add(bytes);
        final response = await request.close();
        expect(response.statusCode, 200);
        await response.drain<void>();
        http.close();
      }
    });
    Future<void> shot(String name) async {
      await frames();
      final image =
          await (tester.binding.renderViews.first.debugLayer! as OffsetLayer)
              .toImage(Offset.zero & tester.view.physicalSize);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await evidence('$name.png', bytes!.buffer.asUint8List());
      image.dispose();
    }

    await tester.runAsync(() async {
      if (!phone) {
        await DesktopHost.initialize();
        await windowManager.setTitle('nekodot Catalog Scroll QA');
        await windowManager.setSize(const Size(1120, 820));
      }
      final login = await c.account.request(
        '/auth/login',
        method: 'POST',
        body: {
          'email': const String.fromEnvironment('QA_EMAIL'),
          'password': const String.fromEnvironment('QA_PASSWORD'),
        },
      );
      c.account.token = '${login['token']}';
      await c.prefs.load();
      await c.bootstrap();
      await c.selectNode(const String.fromEnvironment('QA_NODE'));
    });
    await until(() => c.online, 'real Node connected');
    var dark = false, scale = 1.0;
    Widget app() => MaterialApp(
      navigatorObservers: [nativeRoutes],
      debugShowCheckedModeBanner: false,
      theme: appTheme(dark ? Brightness.dark : Brightness.light, glass: phone),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: scale > 1,
        ),
        child: child!,
      ),
      home: PluginCenterPage(client: c, kind: 'connectors'),
    );
    await tester.pumpWidget(app());
    Finder catalogFinder() => find.byType(PluginCatalog).first;
    PluginCatalog catalog() => tester.widget<PluginCatalog>(catalogFinder());
    Finder list() => find.descendant(
      of: catalogFinder(),
      matching: find.byType(CustomScrollView),
    );
    Future<void> loaded() => until(() => !catalog().loading, 'catalog loaded');
    Future<void> down() async {
      if (phone) {
        await tester.drag(list(), const Offset(0, -420));
      } else {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(list()),
            scrollDelta: const Offset(0, 480),
            kind: PointerDeviceKind.mouse,
          ),
        );
      }
      await frames(100);
    }

    Future<void> top() async {
      await tester.tap(find.byKey(const ValueKey('plugin-catalog-top')));
      await frames(350);
      expect(catalog().scroll.offset, 0);
    }

    Future<void> tab(String kind) async {
      var item = find.byKey(ValueKey('plugin-kind-$kind'));
      if (item.evaluate().isEmpty) {
        await tester.tap(find.byKey(const ValueKey('plugin-kind-menu')));
        await frames();
      }
      await tester.tap(item);
      await frames();
      await loaded();
    }

    await loaded();
    expect(traffic.pages.last['more'], true);
    expect(catalog().filters, isA<PluginCatalogFilters>());
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    final firstCount = catalog().count;
    result['first page count'] = firstCount;
    await shot('connectors-light');
    for (var i = 0; i < 30 && traffic.pages.length < 2; i++) {
      await down();
    }
    await until(
      () => catalog().count > firstCount,
      'scroll automatically loads next page',
    );
    expect(traffic.pages[1]['next'], true);
    expect(catalog().scroll.offset, greaterThan(0));
    result['second page count'] = catalog().count;
    await shot('auto-loaded');
    await top();
    result['back to top'] = true;

    // A real transport disconnect must retain the existing results and permit retry.
    final beforeFailure = catalog().count;
    traffic.offline = true;
    for (var i = 0; i < 40 && traffic.failed == 0; i++) {
      await down();
    }
    await until(
      () => find.text('重试').evaluate().isNotEmpty,
      'paging failure exposes retry',
    );
    expect(catalog().count, beforeFailure);
    await shot('retry-keeps-results');
    traffic.offline = false;
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await until(
      () => catalog().count > beforeFailure,
      'retry appends real results',
    );
    await top();
    await tester.tap(find.text('已连接'));
    await frames();
    final connected = await tester.runAsync(
      () => c.account.request('/connectors/connections'),
    );
    final ids = objects(connected?['connections'])
        .where((r) => r['status'] == 'active')
        .map((r) => r['service']['serviceId'])
        .toSet();
    expect(catalog().count, ids.length);
    result['connected filter exact'] = true;
    await shot('connected-filter');
    await tester.tap(
      find.descendant(
        of: find.byType(Segment<bool>),
        matching: find.text('全部'),
      ),
    );
    await frames();
    await loaded();
    await tester.tap(find.byKey(const ValueKey('connector-category-menu')));
    await frames();
    await shot('connector-category-menu');
    await tester.tap(
      find.byKey(const ValueKey('connector-category-developer-tools')),
    );
    await frames();
    await loaded();
    expect(traffic.pages.last['category'], 'developer-tools');
    await shot('connector-category');
    result['category reaches real provider'] = true;

    await tab('skills');
    expect(catalog().filters, isA<PluginCatalogFilters>());
    expect(catalog().count, greaterThan(0));
    await shot('skills-shared-filters');
    await down();
    if (catalog().scroll.offset > 240) await top();
    await tab('plugins');
    expect(catalog().filters, isA<PluginCatalogFilters>());
    await shot('plugins-shared-filters');
    await tab('connectors');
    await tester.runAsync(
      () => c.prefs.update(locale: 'en', appearance: 'dark'),
    );
    if (!phone) {
      await tester.runAsync(() => windowManager.setSize(const Size(520, 820)));
    }
    dark = true;
    scale = 1.4;
    await tester.pumpWidget(app());
    await frames();
    await shot('dark-english-narrow');
    await down();
    await top();
    result['narrow dark large text reduced motion'] = true;
    await evidence(
      'result.json',
      utf8.encode(
        const JsonEncoder.withIndent('  ')
            .convert({...result, 'pages': traffic.pages}),
      ),
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 12)));
}
