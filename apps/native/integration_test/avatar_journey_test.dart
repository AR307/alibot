import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:image/image.dart' as img;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import 'package:nekodot_native/data/client.dart';
import 'package:nekodot_native/data/account.dart';
import 'package:nekodot_native/data/avatars.dart';
import 'package:nekodot_native/data/json.dart';
import 'package:nekodot_native/features/bot_editor.dart';
import 'package:nekodot_native/features/bot_details.dart';
import 'package:nekodot_native/features/avatar_crop.dart';
import 'package:nekodot_native/features/home.dart';
import 'package:nekodot_native/features/chat.dart';
import 'package:nekodot_native/features/flowchart.dart';
import 'package:nekodot_native/features/statistics.dart';
import 'package:nekodot_native/features/recycle_bin.dart';
import 'package:nekodot_native/platform/desktop.dart';
import 'package:nekodot_native/ui/avatar_image.dart';
import 'package:nekodot_native/ui/design.dart';

import 'local_desktop_journey_test.dart' show MemoryVault;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native file picker crop upload and account avatar journey', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'notification-requested': true});
    final phone = Platform.isAndroid;
    final c = NekodotClient(vault: MemoryVault());
    addTearDown(c.dispose);
    final evidence = <String, Object?>{'platform': Platform.operatingSystem};
    Future<void> frames([int ms = 250]) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 40));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
      }
    }

    Future<void> until(
      bool Function() ready,
      String name, {
      int seconds = 120,
    }) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!ready() && DateTime.now().isBefore(end)) {
        await frames();
      }
      expect(ready(), true, reason: name);
      evidence[name] = true;
      debugPrint('AVATAR verified $name');
    }

    Future<void> store(
      String name,
      List<int> bytes,
    ) => tester.runAsync(() async {
      if (!phone) {
        await File(
          '${const String.fromEnvironment('QA_EVIDENCE_DIR')}/avatar-$name',
        ).writeAsBytes(bytes);
      } else {
        final http = HttpClient();
        final req = await http.postUrl(
          Uri.parse(
            '${const String.fromEnvironment('QA_CONTROL')}/ui-evidence/avatar-$name',
          ),
        );
        req.add(bytes);
        expect((await req.close()).statusCode, 200);
        http.close();
      }
    });
    Future<void> shot(String name) async {
      await frames();
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await store('$name.png', bytes!.buffer.asUint8List());
      image.dispose();
    }

    Future<void> mount(Widget page, {bool dark = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: appTheme(
            dark ? Brightness.dark : Brightness.light,
            glass: phone,
          ),
          builder: (context, child) => AvatarScope(
            store: c.avatars,
            owner: c.avatars.owner,
            zh: c.zh,
            child: child!,
          ),
          home: page,
        ),
      );
      await frames();
    }

    Future<void> tap(Finder finder) async {
      if (finder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          finder,
          220,
          scrollable: find
              .descendant(
                of: find.byType(BotEditor),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Scrollable &&
                      widget.axisDirection == AxisDirection.down,
                ),
              )
              .first,
        );
      }
      await tester.ensureVisible(finder.first);
      await frames();
      await tester.tap(finder.hitTestable().first);
      await frames();
    }

    await tester.runAsync(() async {
      if (!phone) {
        await Directory(const String.fromEnvironment('QA_EVIDENCE_DIR'))
            .create(recursive: true);
        await DesktopHost.initialize();
        await windowManager.setTitle('nekodot Avatar QA');
        await windowManager.setSize(const Size(1100, 820));
      }
      final login = await c.account.request(
        '/auth/login',
        method: 'POST',
        body: {
          'email': const String.fromEnvironment('QA_EMAIL'),
          'password': const String.fromEnvironment('QA_PASSWORD'),
        },
      );
      c.account.token = login['token'] as String;
      await c.prefs.load();
      await c.bootstrap();
      await c.selectNode(const String.fromEnvironment('QA_NODE'));
    });
    await until(
      () => c.online && c.node.bots.isNotEmpty,
      'real Node connected',
    );
    final bot = c.node.bots.first;
    final original = Map<String, dynamic>.from(bot['avatar']);
    if (const bool.fromEnvironment('QA_AVATAR_COVERAGE')) {
      final created = c.node.bots.lastWhere(
        (b) =>
            '${b['displayName']}'.startsWith('Avatar QA ') &&
            b['avatar']['imageId'] != null,
      );
      final avatarId = created['avatar']['imageId'] as String;
      final dm =
          c.node.conversations.firstWhere(
                (v) => v['botId'] == created['botId'],
              )['conversationId']
              as String;
      final response = await tester.runAsync(
        () => c.account.transport.get(
          c.account.url('/api/avatars/$avatarId'),
          headers: {'Authorization': 'Bearer ${c.account.token}'},
        ),
      );
      expect(response!.statusCode, 200);
      expect(
        await tester.runAsync(() => c.avatars.read(avatarId)),
        response.bodyBytes,
      );
      evidence['existing cross-device image bytes match Relay'] = true;
      evidence['imageId'] = avatarId;
      await mount(
        ChatPage(client: c, conversationId: dm, reserveControls: false),
      );
      await frames(1600);
      expect(find.byType(AvatarImage), findsWidgets);
      await shot('coverage-chat');
      await mount(BotDetails(client: c, bot: created));
      await frames(1600);
      expect(find.byType(AvatarImage), findsWidgets);
      await shot('coverage-details');
      await mount(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 340,
              child: FlowchartPanel(
                client: c,
                conversationId: dm,
                onClose: () {},
                onMessage: (_) async {},
              ),
            ),
          ),
        ),
      );
      await frames(1600);
      expect(find.byType(AvatarImage), findsWidgets);
      await shot('coverage-flow');
      await tester.runAsync(
        () => c.account.request('/usage/refresh', method: 'POST', body: {}),
      );
      final summary = await tester.runAsync(
        () => c.statistics({
          'from': null,
          'to': DateTime.now().toIso8601String().substring(0, 10),
          'timezone': 'Asia/Kuala_Lumpur',
        }),
      );
      final row = objects(summary!['conversations'])
          .firstWhere((r) => r['entity']['id'] == created['botId']);
      expect(row['entity']['avatars'][0]['imageId'], avatarId);
      evidence['real usage retains avatar reference'] = true;
      await mount(StatisticsPage(client: c));
      final target = find.byKey(
        ValueKey('usage-row-${c.selectedNodeId}-${created['botId']}'),
      );
      await frames(1800);
      await tester.scrollUntilVisible(
        target,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await frames(600);
      expect(
        find.descendant(of: target, matching: find.byType(AvatarImage)),
        findsOneWidget,
      );
      await shot('coverage-statistics');
      final offline =
          AccountSession(
              server: c.account.origin.toString(),
              transport: http.Client()..close(),
            )
            ..token = c.account.token
            ..me = c.account.me;
      final disk = AvatarStore(offline);
      await mount(
        AvatarScope(
          store: disk,
          owner: disk.owner,
          zh: c.zh,
          child: Scaffold(body: Center(child: CatAvatar.of(created, size: 96))),
        ),
      );
      await frames(800);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(
        await tester.runAsync(() => disk.read(avatarId)),
        response.bodyBytes,
      );
      await shot('coverage-offline');
      evidence['reopened client disk image displayed offline'] = true;
      await mount(
        Scaffold(
          body: Center(child: CatAvatar(imageId: uid(), size: 96)),
        ),
      );
      await until(
        () => find.byIcon(Icons.broken_image_outlined).evaluate().isNotEmpty,
        'missing image shows explicit error',
      );
      await shot('coverage-missing');
      await store('coverage-result.json', utf8.encode(jsonEncode(evidence)));
      expect(tester.takeException(), null);
      return;
    }
    final photo = img.Image(width: 900, height: 600, numChannels: 4);
    img.fill(photo, color: img.ColorRgba8(232, 217, 190, 255));
    img.fillCircle(
      photo,
      x: 450,
      y: 300,
      radius: 220,
      color: img.ColorRgba8(51, 113, 162, 255),
    );
    img.fillCircle(
      photo,
      x: 385,
      y: 265,
      radius: 30,
      color: img.ColorRgba8(255, 255, 255, 255),
    );
    img.fillCircle(
      photo,
      x: 515,
      y: 265,
      radius: 30,
      color: img.ColorRgba8(255, 255, 255, 255),
    );
    final fixture = img.encodePng(photo);
    if (!phone) await store('source.png', fixture);
    Future<void> editor({
      bool create = false,
      Json? target,
      bool dark = false,
    }) async {
      await mount(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                key: const ValueKey('open-editor'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => BotEditor(
                      client: c,
                      existing: create
                          ? null
                          : target ??
                                c.node.bots.firstWhere(
                                  (b) => b['botId'] == bot['botId'],
                                ),
                    ),
                  ),
                ),
                child: const Text('Edit'),
              ),
            ),
          ),
        ),
        dark: dark,
      );
      await tap(find.byKey(const ValueKey('open-editor')));
    }

    // Native chooser is exercised separately; this opt-in repeats the remaining
    // real client/Relay/Node journey without needing desktop foreground access.
    if (const bool.fromEnvironment('QA_AVATAR_FIXTURE')) {
      final native = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _FixturePicker(fixture);
      addTearDown(() => FilePickerPlatform.instance = native);
      evidence['picker fixture used'] = true;
    }
    if (const bool.fromEnvironment('QA_AVATAR_REVIEW')) {
      // This is the one isolated fixture explicitly authorized for move/restore.
      final target = c.node.bots.singleWhere(
        (b) => b['displayName'] == 'Avatar QA 1795611367419',
      );
      final targetId = target['botId'] as String;
      final imageId = target['avatar']['imageId'] as String;
      final originalImage = await tester.runAsync(
        () => c.avatars.read(imageId),
      );
      final dm =
          c.node.conversations.singleWhere(
                (v) => v['botId'] == targetId,
              )['conversationId']
              as String;
      final history = await tester.runAsync(
        () => c.rpc('messages.list', {'conversationId': dm, 'limit': 50}),
      );
      final messageIds = objects(history!['messages'])
          .map((m) => m['messageId'])
          .toSet();
      for (final zh in [true, false]) {
        await tester.runAsync(() => c.prefs.update(locale: zh ? 'zh' : 'en'));
        await editor(target: target, dark: !zh);
        final upload = find.byKey(const ValueKey('avatar-upload'));
        final last = find.byKey(ValueKey('avatar-shape-${avatarShapes.last}'));
        await tester.ensureVisible(upload);
        await frames(500);
        expect(
          tester.getCenter(upload).dy,
          closeTo(tester.getCenter(last).dy, .1),
        );
        expect(
          tester.getCenter(upload).dx,
          greaterThan(tester.getCenter(last).dx),
        );
        expect(
          tester.getSize(upload).height,
          greaterThanOrEqualTo(phone ? 48 : 44),
        );
        expect(
          find.text(c.tr(AvatarCopy.upload.$1, AvatarCopy.upload.$2)),
          findsNothing,
        );
        final button = tester.widget<IconButton>(upload);
        expect(button.tooltip, zh ? '上传头像' : 'Upload avatar');
        expect(button.style!.backgroundColor!.resolve({}), Colors.transparent);
        await shot(zh ? 'review-picker-zh' : 'review-picker-en-dark');
        await tap(upload);
        await until(
          () => find.byType(AvatarCrop).evaluate().isNotEmpty,
          'review crop ${zh ? 'zh' : 'en'} opened',
        );
        expect(find.text(zh ? '裁剪头像' : 'Crop avatar'), findsOneWidget);
        await shot(zh ? 'review-crop-zh' : 'review-crop-en-dark');
        await tap(find.byTooltip(c.tr('取消', 'Cancel')));
        await tester.pageBack();
        await frames();
      }
      evidence['transparent dashed plus inline last'] = true;
      evidence['approved Chinese and English copy'] = true;
      await tester.runAsync(() => c.prefs.update(locale: 'zh'));
      await editor(target: target);
      await tap(find.widgetWithText(TextButton, '删除'));
      await tap(find.widgetWithText(FilledButton, '删除'));
      await until(
        () => find.text('已将该 dot 和相关文件移动到回收站').evaluate().isNotEmpty,
        'authorized Dot recycled',
      );
      await shot('review-recycle-popup');
      await tap(find.text('关闭'));
      final recycled = await tester.runAsync(() => c.rpc('recycle.list', {}));
      final entry = objects(recycled!['entries'])
          .singleWhere((e) => e['bot']['botId'] == targetId);
      expect(entry['bot']['avatar']['imageId'], imageId);
      expect(
        (entry['messageCount'] as num).toInt(),
        greaterThanOrEqualTo(messageIds.length),
      );
      await mount(RecycleBinPage(client: c));
      final row = find.byKey(ValueKey('recycle-$targetId'));
      await until(() => row.evaluate().isNotEmpty, 'recycled image listed');
      await tap(row);
      expect(
        find.descendant(of: row, matching: find.byType(AvatarImage)),
        findsOneWidget,
      );
      await shot('review-recycle-image');
      await tap(find.byKey(ValueKey('restore-$targetId')));
      await until(
        () => c.node.bots.any(
          (b) => b['botId'] == targetId && b['archived'] != true,
        ),
        'authorized Dot restored',
      );
      await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
      final restored = c.node.bots.singleWhere((b) => b['botId'] == targetId);
      expect(restored['avatar']['imageId'], imageId);
      expect(
        await tester.runAsync(() => c.avatars.read(imageId)),
        originalImage,
      );
      final remoteImage = await tester.runAsync(
        () => c.account.transport.get(
          c.account.url('/api/avatars/$imageId'),
          headers: {'Authorization': 'Bearer ${c.account.token}'},
        ),
      );
      expect(remoteImage!.statusCode, 200);
      expect(remoteImage.bodyBytes, originalImage);
      final after = await tester.runAsync(
        () => c.rpc('messages.list', {'conversationId': dm, 'limit': 50}),
      );
      expect(
        objects(after!['messages']).map((m) => m['messageId']).toSet(),
        messageIds,
      );
      await mount(
        ChatPage(client: c, conversationId: dm, reserveControls: false),
      );
      await frames(1000);
      await shot('review-restored-chat');
      evidence['restored image and history unchanged'] = true;
      evidence['restored Relay PNG unchanged'] = true;
      await store('review-result.json', utf8.encode(jsonEncode(evidence)));
      expect(tester.takeException(), null);
      return;
    }
    await editor();
    await tap(find.byKey(const ValueKey('avatar-upload')));
    debugPrint('AVATAR waiting for native picker: avatar-source.png');
    await until(
      () => find.byType(AvatarCrop).evaluate().isNotEmpty,
      const bool.fromEnvironment('QA_AVATAR_FIXTURE')
          ? 'fixture picker selected'
          : 'native picker selected',
      seconds: 240,
    );
    await shot('crop-before');
    final viewer = find.byKey(const ValueKey('avatar-crop-view'));
    final transform = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!;
    if (!phone) {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(viewer));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          kind: PointerDeviceKind.mouse,
          viewId: tester.view.viewId,
          position: tester.getCenter(viewer),
          scrollDelta: const Offset(0, -100),
        ),
      );
      await frames();
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
      evidence['desktop wheel zoom'] = true;
      await mouse.removePointer();
    } else {
      final center = tester.getCenter(viewer);
      final a = await tester.startGesture(
        center - const Offset(30, 0),
        pointer: 1,
      );
      final b = await tester.startGesture(
        center + const Offset(30, 0),
        pointer: 2,
      );
      await a.moveBy(const Offset(-25, 0));
      await b.moveBy(const Offset(25, 0));
      await frames();
      await a.up();
      await b.up();
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
      evidence['mobile pinch zoom'] = true;
    }
    final before = transform.value.clone();
    await tester.drag(viewer, const Offset(35, 20));
    await frames();
    expect(transform.value, isNot(before));
    final slider = find.byKey(const ValueKey('avatar-zoom'));
    await tester.tapAt(
      tester.getTopLeft(slider) +
          Offset(tester.getSize(slider).width * .25, 24),
    );
    await frames();
    await shot('crop-zoom');
    await tap(find.byKey(const ValueKey('avatar-crop-save')));
    await until(
      () => find.byType(AvatarCrop).evaluate().isEmpty,
      'crop completed',
    );
    expect(
      c.node.bots.firstWhere((b) => b['botId'] == bot['botId'])['avatar'],
      original,
    );
    expect(find.byType(AvatarImage), findsWidgets);
    await shot('editor-preview');
    await tap(find.byKey(const ValueKey('bot-save')));
    await until(() => find.byType(BotEditor).evaluate().isEmpty, 'bot saved');
    await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
    final updated = c.node.bots.firstWhere((b) => b['botId'] == bot['botId']);
    final id = updated['avatar']['imageId'] as String;
    final saved = await tester.runAsync(() => c.avatars.read(id));
    final decoded = img.decodePng(saved!)!;
    expect((decoded.width, decoded.height), (512, 512));
    await store('saved.png', saved);
    evidence['512 PNG saved'] = true;
    evidence['imageId'] = id;
    final second = NekodotClient(vault: MemoryVault());
    addTearDown(second.dispose);
    await tester.runAsync(() async {
      second.account.token = c.account.token;
      await second.bootstrap();
      await second.selectNode(c.selectedNodeId!);
    });
    await until(
      () => second.node.bots.any((b) => b['avatar']['imageId'] == id),
      'second client sees image reference',
    );
    expect(await tester.runAsync(() => second.avatars.read(id)), saved);
    await mount(
      Scaffold(
        body: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CatAvatar.of(updated, size: 88, working: true, twitch: true),
              const SizedBox(width: 24),
              GroupAvatar(
                size: 88,
                avatars: [
                  object(updated['avatar']),
                  {'shape': 'bear', 'color': '#E8603C'},
                ],
              ),
            ],
          ),
        ),
      ),
      dark: true,
    );
    await frames(1200);
    await shot('dark-group');
    await mount(HomePage(client: c));
    await frames(1200);
    await shot('home');
    await editor();
    await tap(find.byTooltip(c.tr('熊', 'Bear')));
    await frames(700);
    expect(find.byType(AvatarImage), findsNothing);
    await shot('builtin-preview');
    await tap(find.byKey(const ValueKey('bot-save')));
    await until(
      () => find.byType(BotEditor).evaluate().isEmpty,
      'builtin saved',
    );
    await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
    expect(
      c.node.bots.firstWhere(
        (b) => b['botId'] == bot['botId'],
      )['avatar']['imageId'],
      null,
    );
    expect(await tester.runAsync(() => c.avatars.read(id)), saved);
    // Leave the isolated Dot on the image for cross-device visual inspection.
    await tester.runAsync(
      () => c.rpc('bots.update', {
        'botId': bot['botId'],
        'avatar': updated['avatar'],
      }),
    );
    if (const bool.fromEnvironment('QA_AVATAR_EXTENDED')) {
      await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
      final native = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _FixturePicker(fixture);
      addTearDown(() => FilePickerPlatform.instance = native);
      await editor();
      await tap(find.byKey(const ValueKey('avatar-upload')));
      await until(
        () => find.byType(AvatarCrop).evaluate().isNotEmpty,
        'cancel crop opened',
      );
      await tap(find.byTooltip(c.tr('取消', 'Cancel')));
      expect(
        tester.widget<AvatarImage>(find.byType(AvatarImage).first).imageId,
        id,
      );
      evidence['cancel crop preserves avatar'] = true;
      await tap(find.byKey(const ValueKey('avatar-upload')));
      await until(
        () => find.byType(AvatarCrop).evaluate().isNotEmpty,
        'replacement crop opened',
      );
      await tap(find.byKey(const ValueKey('avatar-crop-save')));
      await until(
        () => find.byType(AvatarCrop).evaluate().isEmpty,
        'replacement draft ready',
      );
      final draftId = tester
          .widget<AvatarImage>(find.byType(AvatarImage).first)
          .imageId;
      expect(draftId, isNot(id));
      final token = c.account.token;
      c.account.token = 'avatar-qa-invalid-session';
      await tap(find.byKey(const ValueKey('bot-save')));
      await until(
        () => tester
            .widgetList<ErrorNotice>(find.byType(ErrorNotice))
            .any(
              (notice) =>
                  notice.text ==
                  c.tr(AvatarCopy.saveError.$1, AvatarCopy.saveError.$2),
            ),
        'real rejected upload shown',
      );
      c.account.token = token;
      expect(
        tester.widget<AvatarImage>(find.byType(AvatarImage).first).imageId,
        draftId,
      );
      expect(
        c.node.bots.firstWhere(
          (b) => b['botId'] == bot['botId'],
        )['avatar']['imageId'],
        id,
      );
      await shot('upload-error');
      await tap(find.byKey(const ValueKey('bot-save')));
      await until(
        () => find.byType(BotEditor).evaluate().isEmpty,
        'upload retry saved',
      );
      await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
      expect(
        c.node.bots.firstWhere(
          (b) => b['botId'] == bot['botId'],
        )['avatar']['imageId'],
        draftId,
      );
      evidence['retry retains same resource id'] = true;

      final closedTransport = http.Client()..close();
      final offline =
          AccountSession(
              server: c.account.origin.toString(),
              transport: closedTransport,
            )
            ..token = token
            ..me = c.account.me;
      expect(await tester.runAsync(() => AvatarStore(offline).read(id)), saved);
      evidence['fresh store reads disk cache without network'] = true;
      await editor();
      await tap(find.byTooltip(c.tr('熊', 'Bear')));
      await tester.pageBack();
      await frames(500);
      expect(
        c.node.bots.firstWhere(
          (b) => b['botId'] == bot['botId'],
        )['avatar']['imageId'],
        draftId,
      );
      evidence['cancel editor preserves avatar'] = true;

      await editor(create: true);
      await tap(find.byKey(const ValueKey('avatar-upload')));
      await until(
        () => find.byType(AvatarCrop).evaluate().isNotEmpty,
        'new Dot crop opened',
      );
      await tap(find.byKey(const ValueKey('avatar-crop-save')));
      await until(
        () => find.byType(AvatarCrop).evaluate().isEmpty,
        'new Dot crop ready',
      );
      final newName = 'Avatar QA ${DateTime.now().millisecondsSinceEpoch}';
      await tap(find.byKey(const ValueKey('bot-name')));
      await tester.enterText(find.byKey(const ValueKey('bot-name')), newName);
      await until(
        () =>
            find.byKey(const ValueKey('model-choice')).evaluate().isNotEmpty &&
            tester
                    .widget<OutlinedButton>(
                      find.byKey(const ValueKey('model-choice')),
                    )
                    .onPressed !=
                null,
        'new Dot models loaded',
      );
      await tap(find.byKey(const ValueKey('model-choice')));
      await tester.enterText(
        find.byKey(const ValueKey('model-search')),
        '${bot['model']}',
      );
      await frames(400);
      await shot('model-picker');
      await tap(find.byKey(ValueKey('model-option-${bot['model']}')));
      await tap(find.byKey(const ValueKey('bot-save')));
      await until(
        () => find.byType(BotEditor).evaluate().isEmpty,
        'new image Dot saved',
        seconds: 240,
      );
      await tester.runAsync(() => c.synchronize(c.selectedNodeId!));
      final created = c.node.bots.firstWhere(
        (b) => b['displayName'] == newName,
      );
      expect(created['avatar']['imageId'], isA<String>());
      final dm =
          c.node.conversations.firstWhere(
                (v) => v['botId'] == created['botId'],
              )['conversationId']
              as String;
      await mount(
        ChatPage(client: c, conversationId: dm, reserveControls: false),
      );
      await tester.runAsync(
        () => c.rpc('messages.send', {
          'conversationId': dm,
          'clientMsgId': uid(),
          'text': 'Reply with AVATAR_LIVE_OK only. Do not run tools or modify files.',
        }),
      );
      await until(
        () =>
            c.node.messages[dm]?.any(
              (m) =>
                  '${m.content['text'] ?? ''}'.contains('AVATAR_LIVE_OK') &&
                  m.isUnreadReply,
            ) ??
            false,
        'real model replied',
        seconds: 240,
      );
      await frames(1000);
      await shot('live-chat');
      await mount(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 340,
              child: FlowchartPanel(
                client: c,
                conversationId: dm,
                onClose: () {},
                onMessage: (_) async {},
              ),
            ),
          ),
        ),
      );
      await frames(1800);
      expect(find.byType(AvatarImage), findsWidgets);
      await shot('flow');
      await tester.runAsync(
        () => c.account.request('/usage/refresh', method: 'POST', body: {}),
      );
      await mount(StatisticsPage(client: c));
      await frames(1800);
      await shot('statistics');
      evidence['real chat flow and statistics rendered'] = true;
    }
    await store('result.json', utf8.encode(jsonEncode(evidence)));
    expect(tester.takeException(), null);
  });
}

class _FixturePicker extends FilePickerPlatform {
  final Uint8List bytes;
  _FixturePicker(this.bytes);
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _FixtureFile(bytes);
}

final class _FixtureFile extends PlatformFile {
  final Uint8List bytes;
  _FixtureFile(this.bytes);
  @override
  String get name => 'avatar-source.png';
  @override
  Uri get uri => Uri.parse('file:///avatar-source.png');
  @override
  int lengthSync() => bytes.length;
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<Uint8List> readAsBytes() async => bytes;
  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
