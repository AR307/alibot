import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import 'package:nekodot_native/data/client.dart';
import 'package:nekodot_native/data/chat_models.dart';
import 'package:nekodot_native/data/json.dart';
import 'package:nekodot_native/features/chat_composer.dart';
import 'package:nekodot_native/features/chat_message.dart';
import 'package:nekodot_native/features/bot_editor.dart';
import 'package:nekodot_native/features/home.dart';
import 'package:nekodot_native/features/recycle_bin.dart';
import 'package:nekodot_native/platform/desktop.dart';
import 'package:nekodot_native/ui/design.dart';
import 'package:nekodot_native/ui/message_code_block.dart';
import 'package:nekodot_native/ui/message_markdown.dart';

import 'local_desktop_journey_test.dart' show MemoryVault;

// Actual Flutter widgets, real loopback Relay/Node/Hermes, real model and OS clipboard.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('chat input, finished unread, fenced blocks and recycle restore', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'notification-requested': true});
    final c = NekodotClient(vault: MemoryVault());
    addTearDown(c.dispose);
    final phone = Platform.isAndroid;
    final results = <String, Object?>{'platform': Platform.operatingSystem};
    late Directory out;
    Future<void> frames([int ms = 200]) async {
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
      String label, {
      int seconds = 120,
    }) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!ready() && DateTime.now().isBefore(end)) {
        await frames();
      }
      expect(ready(), isTrue, reason: label);
      results[label] = true;
      debugPrint('CHAT_INTERACTION verified $label');
    }

    Future<void> mount(Widget page) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          navigatorObservers: [nativeRoutes],
          theme: appTheme(
            c.prefs.theme == 'dark' ? Brightness.dark : Brightness.light,
            glass: phone,
          ),
          home: page,
        ),
      );
      await frames(500);
    }

    Future<void> tap(Finder finder) async {
      await until(() => finder.evaluate().isNotEmpty, 'target available');
      await tester.ensureVisible(finder.first);
      await frames();
      await tester.tap(finder.hitTestable().first);
      await frames();
    }

    Future<void> evidence(String name, List<int> data) async {
      await tester.runAsync(() async {
        if (!phone) {
          await File('${out.path}/$name').writeAsBytes(data);
          return;
        }
        final http = HttpClient();
        try {
          final request = await http.postUrl(
            Uri.parse(
              '${const String.fromEnvironment('QA_CONTROL')}/ui-evidence/$name',
            ),
          );
          request.add(data);
          final response = await request.close();
          expect(response.statusCode, 200);
          await response.drain<void>();
        } finally {
          http.close();
        }
      });
    }

    Future<void> shot(String name) async {
      await frames();
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await evidence('$name.png', bytes!.buffer.asUint8List());
      image.dispose();
    }

    await tester.runAsync(() async {
      if (!phone) {
        out = Directory(const String.fromEnvironment('QA_EVIDENCE_DIR'));
        await out.create(recursive: true);
        await DesktopHost.initialize();
        await windowManager.setTitle('nekodot Chat Interaction QA');
        await windowManager.setSize(const Size(1180, 820));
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
    await until(
      () => c.online && c.node.bots.isNotEmpty,
      'real Node connected',
    );
    final code = List.generate(
      70,
      (i) => 'line $i: ${List.filled(24, 'value').join(' ')}',
    ).join('\n');
    await mount(
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: MessageMarkdown(data: '```text\n$code\n```'),
        ),
      ),
    );
    if (!phone) {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      await frames();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      await mouse.moveTo(tester.getCenter(find.byType(MessageCodeBlock)));
      await frames();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        1,
      );
      await tap(find.byKey(const ValueKey('code-copy')));
      final copied = await tester.runAsync(
        () => Clipboard.getData(Clipboard.kTextPlain),
      );
      expect(copied?.text, '$code\n');
      await shot('code-copy-hover');
      await mouse.moveTo(const Offset(1, 1));
      await frames();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      await mouse.removePointer();
    }
    final bars = tester.widgetList<Scrollbar>(find.byType(Scrollbar)).toList();
    expect(bars.length, 2);
    await shot('code-before-scroll');
    for (final bar in bars) {
      expect(bar.controller!.position.maxScrollExtent, greaterThan(0));
      final rect = tester.getRect(find.byWidget(bar));
      final vertical = bar.controller!.position.axis == Axis.vertical;
      final thumb = vertical
          ? Offset(rect.right - 4, rect.top + 16)
          : Offset(rect.left + 16, rect.bottom - 4);
      final delta = vertical ? const Offset(0, 100) : const Offset(100, 0);
      if (phone) {
        final finger = await tester.startGesture(thumb);
        await finger.moveBy(delta / 2);
        await tester.pump(const Duration(milliseconds: 16));
        await finger.moveBy(delta / 2);
        await finger.up();
      } else {
        await tester.dragFrom(thumb, delta);
      }
      await frames();
      expect(
        bar.controller!.offset,
        greaterThan(0),
        reason: 'drag ${vertical ? 'vertical' : 'horizontal'} thumb',
      );
    }
    await shot('code-scrollbars');
    results['bounded code block two scroll axes'] = true;
    const dm = String.fromEnvironment('QA_CONVERSATION');
    const other = String.fromEnvironment('QA_SECOND_CONVERSATION');
    final recycled = await tester.runAsync(() => c.rpc('recycle.list', {}));
    for (final entry in objects(recycled?['entries'])) {
      if (entry['bot']['botId'] ==
          c.node.conversations.firstWhere(
            (v) => v['conversationId'] == other,
          )['botId']) {
        await tester.runAsync(
          () => c.rpc('recycle.restore', {'botId': entry['bot']['botId']}),
        );
      }
    }
    await mount(HomePage(client: c));
    await tap(find.byKey(const ValueKey('conversation-$dm')));
    final input = find.byKey(const ValueKey('chat-input'));
    await until(() => input.evaluate().isNotEmpty, 'composer visible');
    final state = tester.state<ChatComposerState>(find.byType(ChatComposer));
    await tester.tap(input);
    state.input.value = const TextEditingValue(
      text: 'first second',
      selection: TextSelection.collapsed(offset: 5),
    );
    await frames();
    if (!phone) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(state.input.text, 'first\n second');
      results['desktop Ctrl+Enter newline'] = true;
    } else {
      expect(
        tester.widget<TextField>(input).textInputAction,
        TextInputAction.newline,
      );
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'first\n second',
          selection: TextSelection.collapsed(offset: 13),
        ),
      );
      await frames();
      expect(state.input.text, 'first\n second');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      expect(state.input.text, 'first\n second');
      results['mobile Enter retains multiline draft'] = true;
    }
    state.field.unfocus();
    await frames();
    final draft = state.input.text;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(state.input.text, draft);
    results['unfocused keys leave draft unchanged'] = true;
    await tester.tap(input);
    state.input.value = const TextEditingValue(
      text: '拼音',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    if (!phone) await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(state.input.text, '拼音');
    results['IME composition not sent'] = true;
    state.input.clear();
    if (!phone) {
      await tester.runAsync(
        () => Clipboard.setData(const ClipboardData(text: '普通文本粘贴')),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await until(
        () => state.input.text == '普通文本粘贴',
        'ordinary text paste retained',
      );
      state.input.clear();
    }
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 320, 160),
      Paint()..color = Colors.green,
    );
    final painter = TextPainter(
      text: const TextSpan(
        text: 'PASTE 37',
        style: TextStyle(color: Colors.white, fontSize: 42),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, const Offset(30, 50));
    final picture = recorder.endRecording();
    final image = await picture.toImage(320, 160);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    image.dispose();
    picture.dispose();
    if (!phone) {
      await tester.runAsync(() => Pasteboard.writeImage(bytes));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    } else {
      // Android IME rich-content path; actual clipboard paste is separately manual.
      tester
          .widget<TextField>(input)
          .contentInsertionConfiguration!
          .onContentInserted(
            KeyboardInsertedContent(
              mimeType: 'image/png',
              uri: 'content://qa/paste.png',
              data: bytes,
            ),
          );
    }
    await until(
      () => state.attached.isNotEmpty && !state.uploading,
      'pasted image uploaded',
    );
    state.input.text = 'Read the text and background color in this image. Reply briefly in Chinese. Do not use tools.';
    final before = c.node.messages[dm]?.length ?? 0;
    if (phone) {
      await tap(find.byTooltip('发送'));
    } else {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    }
    await until(() => state.input.text.isEmpty, 'send behavior accepted');
    await until(
      () =>
          (c.node.messages[dm]
              ?.skip(before)
              .any(
                (m) =>
                    m.author.type == 'bot' &&
                    m.kind == 'text' &&
                    m.status == 'done' &&
                    '${m.content['text']}'.contains('37'),
              ) ??
          false),
      'real model recognized pasted image',
      seconds: 240,
    );
    await until(
      () => (c.node.activities[dm]?.state ?? 'idle') == 'idle',
      'image task completed',
    );
    debugPrint(
      'CHAT_INTERACTION reading visible=${c.visibleConversation} '
      'expected=$dm active=${c.connection.active} '
      'focused=${DesktopHost.focused.value} '
      'lifecycle=${tester.binding.lifecycleState} '
      'viewed=${c.reading.position(c.selectedNodeId!, dm)} '
      'incoming=${c.incomingSequence(dm)}',
    );
    expect(c.hasUnread(dm), isFalse);
    await shot('active-chat-no-unread');
    results['visible chat has no unread'] = true;
    await tester.runAsync(
      () => c.rpc('messages.send', {
        'conversationId': other,
        'clientMsgId': uid(),
        'text': 'Run a terminal command that waits 5 seconds, then reply with CHAT_UNREAD_FINISHED. Do not modify files.',
      }),
    );
    await until(
      () => (c.node.activities[other]?.state ?? 'idle') != 'idle',
      'away Dot started',
    );
    expect(c.hasUnread(other), isFalse);
    await until(
      () =>
          (c.node.activities[other]?.state ?? 'idle') == 'idle' &&
          c.hasUnread(other),
      'away completed Dot becomes unread',
      seconds: 240,
    );
    if (phone) {
      await tester.pageBack();
      await frames(500);
    } else {
      await mount(HomePage(client: c));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 2));
      for (var i = 0; i < 5; i++) {
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('conversation-$dm'))),
        );
        await frames(60);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('conversation-$other'))),
        );
        await frames(60);
      }
      await shot('sidebar-hover');
      await mouse.removePointer();
    }
    await tap(find.byKey(const ValueKey('conversation-$other')));
    await until(() => !c.hasUnread(other), 'opening Dot clears unread');
    // Reproduce the user's native review notice in the actual message widget.
    final review = ChatMessage.fromJson({
      'messageId': 'native-review:qa',
      'conversationId': other,
      'kind': 'system',
      'status': 'done',
      'seq': 1,
      'author': {'type': 'system'},
      'createdAt': DateTime.now().toIso8601String(),
      'content': {'text': "💾 Self-improvement review: Skill 'xurl' patched"},
    });
    Widget reviewPage() => Scaffold(
      body: Center(
        child: SizedBox(
          width: 350,
          child: MessageTile(client: c, message: review, onRetry: (_) {}),
        ),
      ),
    );
    await mount(reviewPage());
    expect(find.text('已更新技能「xurl」'), findsOneWidget);
    await shot('learning-review-zh');
    await tester.runAsync(
      () => c.prefs.update(locale: 'en', appearance: 'dark'),
    );
    await mount(reviewPage());
    expect(find.text('Updated skill “xurl”'), findsOneWidget);
    await shot('learning-review-en-dark');
    await tester.runAsync(
      () => c.prefs.update(locale: 'zh', appearance: 'light'),
    );
    results['learning notice localized'] = true;
    final bot = c.node.bots.firstWhere(
      (b) =>
          b['botId'] ==
          c.node.conversations.firstWhere(
            (v) => v['conversationId'] == other,
          )['botId'],
    );
    final botId = '${bot['botId']}';
    await mount(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BotEditor(client: c, existing: bot),
              ),
            ),
            child: const Text('Open editor'),
          ),
        ),
      ),
    );
    await tap(find.text('Open editor'));
    await until(
      () => find.text('删除').evaluate().isNotEmpty,
      'delete action visible',
    );
    await tap(find.text('删除'));
    await tap(find.widgetWithText(FilledButton, '删除'));
    await until(
      () => find.text('已将该 dot 和相关文件移动到回收站').evaluate().isNotEmpty,
      'recycle popup shown',
    );
    await shot('recycle-popup');
    await tap(find.text('关闭'));
    await mount(RecycleBinPage(client: c));
    await until(
      () => find.byKey(ValueKey('recycle-$botId')).evaluate().isNotEmpty,
      'deleted Dot listed in Recycle Bin',
    );
    await tap(find.byKey(ValueKey('recycle-$botId')));
    await shot('recycle-data');
    await tap(find.byKey(ValueKey('restore-$botId')));
    await until(
      () =>
          c.node.bots.any((b) => b['botId'] == botId && b['archived'] != true),
      'Dot restored',
    );
    final restored = await tester.runAsync(
      () => c.rpc('messages.list', {'conversationId': other, 'limit': 20}),
    );
    expect('${restored!['messages']}', contains('CHAT_UNREAD_FINISHED'));
    results['restored chat history retained'] = true;
    await evidence(
      'result.json',
      utf8.encode(const JsonEncoder.withIndent('  ').convert(results)),
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 15)));
}
