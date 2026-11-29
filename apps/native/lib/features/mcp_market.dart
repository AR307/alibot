import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/client.dart';
import '../data/json.dart';
import '../ui/design.dart';
import 'settings.dart';

/// MCP servers added to a Dot in one step: Model Studio's MCP services with
/// the key of the Model Studio source, or ModelScope's hosted servers with the
/// user's ModelScope token. Keys stay on the computer.
class McpMarketView extends StatefulWidget {
  final NekodotClient client;
  final Json bot;

  /// `bailian` or `modelscope`.
  final String market;
  const McpMarketView({
    super.key,
    required this.client,
    required this.bot,
    required this.market,
  });
  @override
  State<McpMarketView> createState() => _McpMarketViewState();
}

class _McpMarketViewState extends State<McpMarketView> {
  final query = TextEditingController(), value = TextEditingController();
  Json? data;
  String error = '';
  String? adding;
  bool busy = false;
  NekodotClient get c => widget.client;
  String get failed => c.tr('请求失败，请重试', 'Request failed. Try again.');

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    query.dispose();
    value.dispose();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final result = await c.rpc('mcp.market.list', {
        'market': widget.market,
        'query': query.text.trim(),
      });
      if (mounted) setState(() => data = result);
    } catch (_) {
      if (mounted) setState(() => error = failed);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> configure() async {
    if (value.text.trim().isEmpty) return;
    setState(() => busy = true);
    try {
      await c.rpc('mcp.market.configure', {
        'market': widget.market,
        'value': value.text.trim(),
      });
      value.clear();
      await load();
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = failed;
        });
      }
    }
  }

  Future<void> add(Json server) async {
    final id = '${server['id']}';
    setState(() {
      adding = id;
      error = '';
    });
    try {
      final detail = await c.rpc('mcp.market.detail', {
        'market': widget.market,
        'id': id,
      });
      final fields = objects(detail['env']);
      Map<String, String>? env;
      if (fields.isNotEmpty) {
        if (!mounted) return;
        env = await askEnv(server, fields);
        if (env == null) return;
      }
      await c.rpc('mcp.market.add', {
        'botId': widget.bot['botId'],
        'market': widget.market,
        'id': id,
        'env': ?env,
      });
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => error = failed);
    } finally {
      if (mounted) setState(() => adding = null);
    }
  }

  /// The values a hosted server needs, such as its own service's API key.
  Future<Map<String, String>?> askEnv(Json server, List<Json> fields) async {
    final controllers = {
      for (final field in fields) '${field['key']}': TextEditingController(),
    };
    final form = GlobalKey<FormState>();
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('${server['name']}'),
        content: SizedBox(
          width: 360,
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final field in fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      key: ValueKey('mcp-market-env-${field['key']}'),
                      controller: controllers['${field['key']}'],
                      obscureText: RegExp(
                        'KEY|TOKEN|SECRET|PASSWORD',
                        caseSensitive: false,
                      ).hasMatch('${field['key']}'),
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: '${field['key']}',
                        helperText: '${field['description']}'.isEmpty
                            ? null
                            : '${field['description']}',
                        helperMaxLines: 3,
                      ),
                      validator: (v) =>
                          field['required'] == true && v!.trim().isEmpty
                          ? '${field['key']}'
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(c.tr('取消', 'Cancel')),
          ),
          TextButton(
            key: const ValueKey('mcp-market-env-save'),
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(context, true);
            },
            child: Text(c.tr('添加', 'Add')),
          ),
        ],
      ),
    );
    final values = {
      for (final entry in controllers.entries)
        if (entry.value.text.trim().isNotEmpty)
          entry.key: entry.value.text.trim(),
    };
    await Future<void>.delayed(const Duration(milliseconds: 250));
    for (final controller in controllers.values) {
      controller.dispose();
    }
    return saved == true ? values : null;
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final setup = data?['setup'] as String?;
    final servers = objects(data?['servers']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (setup == 'source')
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonal(
              key: const ValueKey('mcp-market-source'),
              onPressed: () async {
                await pushPage(
                  context,
                  CustomSourcePage(client: c, bailian: true),
                );
                await load();
              },
              child: Text(c.tr('添加阿里云百炼', 'Add Model Studio')),
            ),
          )
        else if (setup == 'workspace' || setup == 'token') ...[
          LabeledField(
            label: setup == 'workspace'
                ? c.tr('业务空间 ID', 'Workspace ID')
                : c.tr('魔搭访问令牌', 'ModelScope access token'),
            child: TextField(
              key: const ValueKey('mcp-market-setup'),
              controller: value,
              enabled: !busy,
              obscureText: setup == 'token',
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => configure(),
            ),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              key: const ValueKey('mcp-market-setup-save'),
              onPressed: busy ? null : configure,
              child: Text(c.tr('保存', 'Save')),
            ),
          ),
        ] else if (data != null) ...[
          TextField(
            key: const ValueKey('mcp-market-search'),
            controller: query,
            decoration: InputDecoration(
              prefixIcon: const Icon(Symbols.search, size: 20),
              hintText: c.tr('搜索', 'Search'),
            ),
            onSubmitted: (_) => load(),
          ),
          const SizedBox(height: 12),
          PanelGroup(
            children: [
              for (final server in servers)
                ListTile(
                  key: ValueKey('mcp-market-${server['id']}'),
                  title: Text('${server['name']}'),
                  subtitle: '${server['description']}'.isEmpty
                      ? null
                      : Text(
                          '${server['description']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: adding == server['id']
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : server['ready'] == true
                      ? TextButton(
                          key: ValueKey('mcp-market-add-${server['id']}'),
                          onPressed: adding == null ? () => add(server) : null,
                          child: Text(c.tr('添加', 'Add')),
                        )
                      : TextButton(
                          onPressed: server['page'] == null
                              ? null
                              : () => launchUrl(
                                  Uri.parse('${server['page']}'),
                                  mode: LaunchMode.externalApplication,
                                ),
                          child: Text(c.tr('开通', 'Enable')),
                        ),
                ),
            ],
          ),
          if (servers.isEmpty && !busy)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(c.tr('没有结果', 'No results'), style: text.bodySmall),
            ),
        ],
        if (busy && data == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        ErrorNotice(error),
      ],
    );
  }
}
