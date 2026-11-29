import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nekodot_native/data/client.dart';
import 'package:nekodot_native/features/balance.dart';
import 'package:nekodot_native/features/local_setup.dart';
import 'package:nekodot_native/data/json.dart';
import 'package:nekodot_native/features/mcp.dart';
import 'package:nekodot_native/features/plugin_catalog.dart';
import 'package:nekodot_native/features/plugin_center.dart';
import 'package:nekodot_native/features/settings.dart';
import 'package:nekodot_native/platform/desktop.dart';
import 'package:nekodot_native/ui/design.dart';

/// The China edition's new pages in the real Windows client, on the china-qa
/// stack (the candidate Relay and Node, official Hermes, and the Alibaba
/// Cloud and ModelScope services in cn.env). Each state is one picture; each
/// check is a line in result.json. Steps that need a key cn.env does not
/// hold are recorded as skipped, never as passed.
/// Defines: RELAY_URL, QA_TOKEN, QA_NODE, QA_EVIDENCE_DIR, QA_DASHSCOPE_KEY,
/// QA_BAILIAN_WORKSPACE, QA_MODELSCOPE_TOKEN.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('China edition pages', (tester) async {
    final c = NekodotClient();
    c.account.token = const String.fromEnvironment('QA_TOKEN');
    c.prefs.language = 'zh';
    await tester.runAsync(() async {
      await c.bootstrap();
      await c.selectNode(const String.fromEnvironment('QA_NODE'));
      while (!c.online) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
    final out = Directory(
      '${const String.fromEnvironment('QA_EVIDENCE_DIR')}/china-tour',
    );
    await tester.runAsync(() => out.create(recursive: true));
    final result = <Map<String, Object?>>[];
    const key = String.fromEnvironment('QA_DASHSCOPE_KEY');
    const workspace = String.fromEnvironment('QA_BAILIAN_WORKSPACE');
    const token = String.fromEnvironment('QA_MODELSCOPE_TOKEN');

    Future<void> run(Duration time) async {
      final end = DateTime.now().add(time);
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 40));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
      }
    }

    Future<bool> until(
      String label,
      bool Function() test, {
      int seconds = 60,
    }) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!test() && DateTime.now().isBefore(end)) {
        await run(const Duration(milliseconds: 400));
      }
      final passed = test();
      result.add({'check': label, 'passed': passed});
      return passed;
    }

    void skipped(String label, String why) =>
        result.add({'check': label, 'skipped': why});

    Future<void> shot(String name) async {
      await run(const Duration(milliseconds: 900));
      final view = tester.binding.renderViews.first;
      // ignore: invalid_use_of_protected_member
      final layer = view.layer! as OffsetLayer;
      await tester.runAsync(() async {
        final ui.Image image = await layer.toImage(
          Offset.zero & tester.view.physicalSize,
        );
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${out.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    var dark = false;
    Future<void> show(Widget page, {Size size = const Size(1180, 820)}) async {
      await tester.pumpWidget(const SizedBox.shrink());
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorObservers: [nativeRoutes],
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          builder: (context, child) => WindowChrome(child: child!),
          home: page,
        ),
      );
      await run(const Duration(milliseconds: 1200));
    }

    Finder byKey(String name) => find.byKey(ValueKey(name));
    final bot = c.node.bots.firstWhere(
      (row) => row['archived'] != true,
      orElse: () => const {},
    );

    // ---------- model sources: Model Studio and nekodot hosted ----------
    await show(SourcesPage(client: c));
    await until(
      'sources show Model Studio and nekodot hosted',
      () =>
          byKey('source-bailian').evaluate().isNotEmpty &&
          byKey('source-hosted').evaluate().isNotEmpty,
    );
    await shot('1-sources');
    await tester.tap(byKey('source-bailian'));
    await run(const Duration(milliseconds: 900));
    await until(
      'Model Studio asks only for a key',
      () => byKey('source-api-key').evaluate().isNotEmpty,
    );
    await shot('2-bailian-key');
    if (key.isEmpty) {
      skipped('Model Studio lists its models', 'no DASHSCOPE_API_KEY');
    } else {
      await tester.enterText(byKey('source-api-key'), key);
      await tester.tap(byKey('source-save'));
      await until(
        'Model Studio lists its models',
        () => find.textContaining('qwen').evaluate().isNotEmpty,
        seconds: 60,
      );
      await shot('3-bailian-models');
    }

    // ---------- adding MCP servers from the markets ----------
    if (bot.isEmpty) {
      skipped('MCP markets', 'no Dot on this computer');
    } else {
      await show(McpAddPage(client: c, bot: bot));
      await until(
        'Model Studio market asks for what it needs',
        () =>
            byKey('mcp-market-source').evaluate().isNotEmpty ||
            byKey('mcp-market-setup').evaluate().isNotEmpty ||
            byKey('mcp-market-search').evaluate().isNotEmpty,
      );
      await shot('4-mcp-bailian');
      if (key.isNotEmpty && workspace.isNotEmpty) {
        if (byKey('mcp-market-setup').evaluate().isNotEmpty) {
          await tester.enterText(byKey('mcp-market-setup'), workspace);
          await tester.tap(byKey('mcp-market-setup-save'));
        }
        await until(
          'Model Studio lists its MCP services',
          () => find
              .byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith(
                      'mcp-market-add-',
                    ),
              )
              .evaluate()
              .isNotEmpty,
          seconds: 60,
        );
        await shot('5-mcp-bailian-list');
      } else {
        skipped('Model Studio lists its MCP services', 'no key or workspace');
      }
      await tester.tap(find.text('魔搭'));
      await run(const Duration(milliseconds: 900));
      await until(
        'ModelScope market asks for a token or lists servers',
        () =>
            byKey('mcp-market-setup').evaluate().isNotEmpty ||
            byKey('mcp-market-search').evaluate().isNotEmpty,
      );
      await shot('6-mcp-modelscope');
      if (token.isNotEmpty) {
        if (byKey('mcp-market-setup').evaluate().isNotEmpty) {
          await tester.enterText(byKey('mcp-market-setup'), token);
          await tester.tap(byKey('mcp-market-setup-save'));
        }
        await until(
          'ModelScope lists hosted servers',
          () => byKey('mcp-market-search').evaluate().isNotEmpty,
          seconds: 60,
        );
        await shot('7-mcp-modelscope-list');
      } else {
        skipped('ModelScope lists hosted servers', 'no MODELSCOPE_API_TOKEN');
      }
    }

    // ---------- the balance ----------
    await show(BalancePage(client: c));
    await until(
      'balance shows the amount and top-ups',
      () =>
          byKey('balance-amount').evaluate().isNotEmpty &&
          byKey('balance-topup-10').evaluate().isNotEmpty,
    );
    await shot('8-balance');
    dark = true;
    await show(BalancePage(client: c), size: const Size(520, 820));
    await shot('9-balance-narrow-dark');
    dark = false;

    // ---------- a computer in a cloud sandbox ----------
    await show(RunLocationPage(client: c));
    await until(
      'adding a computer offers a cloud sandbox with no foreign provider',
      () =>
          byKey('run-sandbox').evaluate().isNotEmpty &&
          find.textContaining('Daytona').evaluate().isEmpty &&
          find.textContaining('Vercel').evaluate().isEmpty,
    );
    await shot('10-run-location');
    await tester.tap(byKey('run-sandbox'));
    await run(const Duration(milliseconds: 900));
    await until(
      'a hosted sandbox asks for nothing',
      () =>
          byKey('sandbox-create').evaluate().isNotEmpty &&
          byKey('sandbox-aliyun-key').evaluate().isEmpty,
    );
    await shot('11-sandbox-hosted');
    await tester.tap(find.text('我的阿里云'));
    await run(const Duration(milliseconds: 600));
    await until(
      'an own-account sandbox asks for key and region',
      () =>
          byKey('sandbox-aliyun-key').evaluate().isNotEmpty &&
          byKey('sandbox-region').evaluate().isNotEmpty,
    );
    await shot('12-sandbox-aliyun');

    // ---------- connectors: apps' own official MCP servers ----------
    if (bot.isEmpty) {
      skipped('apps connect through official MCP', 'no Dot on this computer');
    } else {
      Future<Json?> amap() async {
        final list = await tester.runAsync(
          () => c.rpc('mcp.list', {'botId': bot['botId']}),
        );
        return objects(list?['servers'])
            .where((s) => s['name'] == 'app-amap')
            .firstOrNull;
      }

      await show(PluginCenterPage(client: c, kind: 'connectors'));
      await until(
        'connectors list the official apps',
        () =>
            byKey('app-dingtalk').evaluate().isNotEmpty &&
            byKey('app-tencent-docs').evaluate().isNotEmpty,
      );
      await shot('13-apps');
      await tester.tap(byKey('app-amap'));
      await run(const Duration(milliseconds: 900));
      await until(
        'an app asks for its key and the Dots',
        () =>
            byKey('app-credential').evaluate().isNotEmpty &&
            byKey('app-bot-${bot['botId']}').evaluate().isNotEmpty,
      );
      await shot('14-app-amap');
      // A stand-in key: Hermes stores the server; Amap itself is not called.
      await tester.enterText(byKey('app-credential'), 'nekodot-qa-key');
      await tester.tap(byKey('app-connect'));
      Json? server;
      for (var i = 0; i < 60 && server == null; i++) {
        await run(const Duration(milliseconds: 500));
        server = await amap();
      }
      result.add({
        'check': 'connecting adds app-amap to the Dot',
        'passed': server != null,
      });
      result.add({
        'check': 'the key is not in the MCP config',
        // The stand-in key is not a secret; the address shows what Hermes keeps.
        'url': '${server?['url']}',
        'passed':
            server != null && '${server['url']}' == 'https://mcp.amap.com',
      });
      await run(const Duration(milliseconds: 1200));
      await shot('15-apps-connected');
      await tester.tap(byKey('app-amap'));
      await run(const Duration(milliseconds: 900));
      await shot('16-app-amap-connected');
      await tester.tap(byKey('app-disconnect'));
      var gone = false;
      for (var i = 0; i < 60 && !gone; i++) {
        await run(const Duration(milliseconds: 500));
        gone = await amap() == null;
      }
      result.add({'check': 'disconnecting removes it', 'passed': gone});
    }

    // ---------- Skills and plugins share the catalog with connectors ----------
    for (final (index, kind) in [(17, 'skills'), (18, 'plugins')]) {
      final opened = DateTime.now();
      await show(PluginCenterPage(client: c, kind: kind));
      await until(
        '$kind list their entries',
        () => find.byType(PluginTile).evaluate().isNotEmpty,
        seconds: 180,
      );
      result.last['seconds'] = DateTime.now().difference(opened).inSeconds;
      await shot('$index-$kind');
    }

    tester.view.reset();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => File('${out.path}/result.json')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(result)),
    );
    // ignore: avoid_print
    print('TOUR ${jsonEncode(result)}');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
