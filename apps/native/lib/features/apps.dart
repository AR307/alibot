import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/client.dart';
import '../data/json.dart';
import '../ui/design.dart';
import 'plugin_catalog.dart';

/// Apps a Dot can work in through the app's own official MCP server, each
/// with the user's own key or personal address.
class AppsBody extends StatefulWidget {
  final NekodotClient client;
  const AppsBody({super.key, required this.client});
  @override
  State<AppsBody> createState() => _AppsBodyState();
}

class _AppsBodyState extends State<AppsBody> {
  final scroll = ScrollController(), search = TextEditingController();
  String query = '';
  Future<Json>? apps;
  NekodotClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    apps = c.rpc('apps.list');
  }

  @override
  void dispose() {
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: apps,
    builder: (context, snapshot) {
      final rows = objects(snapshot.data?['apps'])
          .where(
            (app) =>
                '${app['name']} ${app['nameEn']}'.toLowerCase().contains(query),
          )
          .toList();
      return PluginCatalog(
        scroll: scroll,
        backToTopLabel: c.tr('回到顶部', 'Back to top'),
        loading: snapshot.connectionState != ConnectionState.done,
        count: rows.length,
        search: TextField(
          key: const ValueKey('apps-search'),
          controller: search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Symbols.search, size: 20),
            hintText: c.tr('搜索', 'Search'),
          ),
          onChanged: (value) => setState(() => query = value.toLowerCase()),
        ),
        actions: [
          IconAction(
            icon: Symbols.refresh,
            tooltip: c.tr('刷新', 'Refresh'),
            onPressed: () => setState(() {
              apps = c.rpc('apps.list');
            }),
          ),
        ],
        notice: snapshot.hasError
            ? ErrorNotice(c.tr('请求失败，请重试', 'Request failed. Try again.'))
            : null,
        itemBuilder: (index, wide) {
          final app = rows[index];
          final connected = (app['botIds'] as List).length;
          return PluginTile(
            key: ValueKey('app-${app['appId']}'),
            wide: wide,
            icon: const Icon(Symbols.link),
            name: c.tr('${app['name']}', '${app['nameEn']}'),
            description: '',
            status: Text(
              connected == 0
                  ? c.tr('未连接', 'Not connected')
                  : c.tr('已连接 $connected 个 Dot', 'Connected to $connected'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            onTap: () async {
              await pushPage(context, AppConnectPage(client: c, app: app));
              if (!mounted) return;
              setState(() {
                apps = c.rpc('apps.list');
              });
            },
          );
        },
      );
    },
  );
}

/// One app: where to get its key, the key, and the Dots that get it.
class AppConnectPage extends StatefulWidget {
  final NekodotClient client;
  final Json app;
  const AppConnectPage({super.key, required this.client, required this.app});
  @override
  State<AppConnectPage> createState() => _AppConnectPageState();
}

class _AppConnectPageState extends State<AppConnectPage> {
  final credential = TextEditingController();
  late final connected = <String>{
    for (final id in widget.app['botIds'] as List) '$id',
  };
  late final chosen = <String>{
    for (final bot in c.node.bots.where((b) => b['archived'] != true))
      '${bot['botId']}',
  };
  String error = '';
  bool busy = false;
  NekodotClient get c => widget.client;
  bool get url => widget.app['credential'] == 'url';

  @override
  void dispose() {
    credential.dispose();
    super.dispose();
  }

  Future<void> act(String method, Set<String> bots) async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await c.rpc(method, {
        'appId': widget.app['appId'],
        if (method == 'apps.connect') 'credential': credential.text.trim(),
        'botIds': bots.toList(),
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bots = c.node.bots.where((b) => b['archived'] != true).toList();
    return AppPage(
      title: c.tr('${widget.app['name']}', '${widget.app['nameEn']}'),
      body: PageList(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('app-setup'),
              onPressed: () => launchUrl(
                Uri.parse('${widget.app['setupUrl']}'),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Symbols.open_in_new, size: 18),
              label: Text(c.tr('获取密钥', 'Get the key')),
            ),
          ),
          const SizedBox(height: 12),
          LabeledField(
            label: url ? c.tr('MCP 地址', 'MCP URL') : c.tr('密钥', 'Key'),
            child: TextField(
              key: const ValueKey('app-credential'),
              controller: credential,
              enabled: !busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: url ? TextInputType.url : TextInputType.text,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final bot in bots)
                FilterChip(
                  key: ValueKey('app-bot-${bot['botId']}'),
                  avatar: CatAvatar.of(bot, size: 20),
                  label: Text('${bot['displayName']}'),
                  selected: chosen.contains('${bot['botId']}'),
                  onSelected: busy
                      ? null
                      : (on) => setState(
                          () => on
                              ? chosen.add('${bot['botId']}')
                              : chosen.remove('${bot['botId']}'),
                        ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              FilledButton(
                key: const ValueKey('app-connect'),
                onPressed: busy || chosen.isEmpty
                    ? null
                    : () {
                        if (credential.text.trim().isEmpty) {
                          setState(
                            () => error = url
                                ? c.tr('MCP 地址', 'MCP URL')
                                : c.tr('密钥', 'Key'),
                          );
                          return;
                        }
                        act('apps.connect', chosen);
                      },
                child: Text(c.tr('连接', 'Connect')),
              ),
              if (connected.isNotEmpty) ...[
                const SizedBox(width: 12),
                TextButton(
                  key: const ValueKey('app-disconnect'),
                  onPressed: busy
                      ? null
                      : () => act('apps.disconnect', connected),
                  child: Text(c.tr('断开', 'Disconnect')),
                ),
              ],
            ],
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          ErrorNotice(error),
        ],
      ),
    );
  }
}
