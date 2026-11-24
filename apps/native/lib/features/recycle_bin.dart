import 'package:flutter/material.dart';

import '../data/client.dart';
import '../data/json.dart';
import '../ui/design.dart';

class RecycleBinPage extends StatefulWidget {
  final NekodotClient client;
  const RecycleBinPage({super.key, required this.client});
  @override
  State<RecycleBinPage> createState() => _RecycleBinPageState();
}

class _RecycleBinPageState extends State<RecycleBinPage> {
  NekodotClient get c => widget.client;
  String? restoring;
  String error = '';
  @override
  Widget build(BuildContext context) => AppPage(
    title: c.tr('回收站', 'Recycle Bin'),
    body: AsyncPane(
      load: () => c.rpc('recycle.list', {}),
      builder: (context, data, reload) {
        final entries = objects(data['entries']);
        return PageList(
          children: [
            Row(
              children: [
                const Spacer(),
                IconButton(
                  tooltip: c.tr('刷新', 'Refresh'),
                  onPressed: reload,
                  icon: const Icon(Symbols.refresh),
                ),
              ],
            ),
            ErrorNotice(error),
            for (final entry in entries) ...[
              const SizedBox(height: 12),
              Builder(
                builder: (context) {
                  final bot = object(entry['bot']);
                  final id = '${bot['botId']}';
                  final days =
                      (DateTime.parse('${entry['expiresAt']}')
                                  .difference(DateTime.now())
                                  .inSeconds /
                              86400)
                          .ceil()
                          .clamp(0, 30);
                  return PanelGroup(
                    children: [
                      ExpansionTile(
                        key: ValueKey('recycle-$id'),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: CatAvatar.of(bot, size: 36),
                        title: Text('${bot['displayName']}'),
                        subtitle: Text(
                          c.tr('$days 天后删除', 'Deleted in $days days'),
                        ),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          12,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.tr(
                              '${entry['messageCount']} 条消息',
                              '${entry['messageCount']} messages',
                            ),
                          ),
                          for (final file in objects(entry['files']))
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Symbols.description),
                              title: Text('${file['name']}'),
                            ),
                          for (final routine in objects(entry['routines']))
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Symbols.schedule),
                              title: Text('${routine['name']}'),
                            ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              key: ValueKey('restore-$id'),
                              onPressed: restoring != null
                                  ? null
                                  : () async {
                                      setState(() {
                                        restoring = id;
                                        error = '';
                                      });
                                      try {
                                        await c.rpc('recycle.restore', {
                                          'botId': id,
                                        });
                                        if (mounted) reload();
                                      } catch (e) {
                                        if (mounted) {
                                          setState(() => error = '$e');
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(() => restoring = null);
                                        }
                                      }
                                    },
                              child: restoring == id
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(c.tr('恢复', 'Restore')),
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ],
          ],
        );
      },
    ),
  );
}
