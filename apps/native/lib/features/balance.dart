import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/client.dart';
import '../data/json.dart';
import '../ui/design.dart';
import 'source_models.dart';
import 'time_labels.dart';

const _alipay = MethodChannel('app.nekodot/alipay');

/// The account's prepaid balance: topped up with Alipay, spent on hosted
/// models, web search and sandboxes.
class BalancePage extends StatefulWidget {
  final NekodotClient client;
  const BalancePage({super.key, required this.client});
  @override
  State<BalancePage> createState() => _BalancePageState();
}

class _BalancePageState extends State<BalancePage> {
  Json? data;
  String error = '';
  int? paying;
  bool stopped = false;
  NekodotClient get c => widget.client;
  String get failed => c.tr('请求失败，请重试', 'Request failed. Try again.');

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    stopped = true;
    super.dispose();
  }

  Future<void> load() async {
    try {
      final result = await c.account.request('/billing');
      if (mounted) setState(() => data = result);
    } catch (_) {
      if (mounted) setState(() => error = failed);
    }
  }

  /// Desktop: Alipay's cashier with its QR code in the browser. Android: the
  /// Alipay app. Either way the Relay says when the payment has arrived.
  Future<void> topUp(int amount) async {
    setState(() {
      paying = amount;
      error = '';
    });
    try {
      final app = Platform.isAndroid;
      final order = await c.account.request(
        '/billing/orders',
        method: 'POST',
        body: {'amount': amount, 'channel': app ? 'app' : 'page'},
      );
      if (app) {
        await _alipay.invokeMethod<String>('pay', '${order['pay']}');
      } else {
        await launchUrl(
          Uri.parse('${order['pay']}'),
          mode: LaunchMode.externalApplication,
        );
      }
      final end = DateTime.now().add(const Duration(minutes: 16));
      while (!stopped && DateTime.now().isBefore(end)) {
        final state = await c.account.request(
          '/billing/orders/${order['orderId']}',
        );
        if (state['status'] != 'pending') break;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      await load();
    } catch (_) {
      if (mounted) setState(() => error = failed);
    } finally {
      if (mounted) setState(() => paying = null);
    }
  }

  String yuan(num units, {bool sign = false}) {
    final value = units / (data?['unitsPerYuan'] as num? ?? 100000);
    final text = value.abs() >= .01 || value == 0
        ? value.abs().toStringAsFixed(2)
        : value.abs().toStringAsFixed(4);
    return '${sign ? (value < 0 ? '−' : '+') : (value < 0 ? '−' : '')}¥$text';
  }

  String kind(String name) => switch (name) {
    'topup' => c.tr('充值', 'Top-up'),
    'model' => c.tr('模型', 'Model'),
    'search' => c.tr('联网搜索', 'Web search'),
    'sandbox' => c.tr('沙箱', 'Sandbox'),
    _ => name,
  };

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final loaded = data;
    return AppPage(
      title: c.tr('余额', 'Balance'),
      body: PageList(
        children: [
          if (loaded == null)
            error.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : const SizedBox.shrink()
          else ...[
            Text(
              yuan(loaded['balance'] as num),
              key: const ValueKey('balance-amount'),
              style: text.headlineLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 24),
            SectionLabel(c.tr('充值', 'Top up')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final amount in (loaded['topups'] as List).cast<num>())
                  OutlinedButton(
                    key: ValueKey('balance-topup-$amount'),
                    onPressed: paying == null
                        ? () => topUp(amount.toInt())
                        : null,
                    child: paying == amount
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text('¥$amount'),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            if (objects(loaded['entries']).isNotEmpty) ...[
              SectionLabel(c.tr('明细', 'History')),
              PanelGroup(
                children: [
                  for (final entry in objects(loaded['entries']))
                    ListTile(
                      title: Text(kind('${entry['kind']}')),
                      subtitle: Text(
                        [
                          rowTime(
                            c,
                            DateTime.fromMillisecondsSinceEpoch(
                              (entry['at'] as num).toInt(),
                            ),
                          ),
                          if ((entry['detail'] as Map?)?['model'] != null)
                            '${(entry['detail'] as Map)['model']}',
                        ].join('  '),
                      ),
                      trailing: Text(
                        yuan(entry['amount'] as num, sign: true),
                        style: text.bodyMedium,
                      ),
                    ),
                ],
              ),
            ],
          ],
          ErrorNotice(error),
        ],
      ),
    );
  }
}

/// nekodot's hosted Model Studio: models paid from the account's balance,
/// with a key the Relay makes for this computer only.
class HostedSourcePage extends StatefulWidget {
  final NekodotClient client;
  final Json? source;
  const HostedSourcePage({super.key, required this.client, this.source});
  @override
  State<HostedSourcePage> createState() => _HostedSourcePageState();
}

class _HostedSourcePageState extends State<HostedSourcePage> {
  late String? savedId = widget.source?['sourceId'] as String?;
  String error = '';
  NekodotClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    if (savedId == null) setUp();
  }

  Future<void> setUp() async {
    try {
      final key = await c.account.request(
        '/billing/hosted-token',
        method: 'POST',
        body: {'nodeId': c.selectedNodeId},
      );
      final saved = await c.rpc('providers.set', {
        'kind': 'custom',
        'name': 'nekodot',
        'baseUrl': c.account.origin.resolve(hostedPath).toString(),
        'apiMode': 'chat_completions',
        'apiKey': key['token'],
      });
      if (mounted) setState(() => savedId = saved['sourceId'] as String);
    } catch (_) {
      if (mounted) {
        setState(() => error = c.tr('请求失败，请重试', 'Request failed. Try again.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
    title: c.tr('nekodot 托管', 'nekodot hosted'),
    body: PageList(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('hosted-balance'),
            onPressed: () => pushPage(context, BalancePage(client: c)),
            child: Text(c.tr('余额', 'Balance')),
          ),
        ),
        if (savedId == null && error.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        ErrorNotice(error),
        if (savedId != null) SourceModels(client: c, sourceId: savedId!),
      ],
    ),
  );
}

/// Where hosted Model Studio answers on the Relay.
const hostedPath = '/api/hosted/v1';
