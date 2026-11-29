import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../account.dart';
import 'host.dart';

/// A request to a sandbox's control plane: create, look up, resume, delete.
typedef SandboxControl = Future<dynamic> Function(
  String method,
  String path, [
  Object? body,
]);

/// Alibaba Cloud Agent Sandbox through its E2B-compatible API
/// (https://help.aliyun.com/zh/agent-sandbox/). The sandbox runs the
/// code-interpreter-v1 template, which sets its size; commands run as root
/// through the sandbox's envd, over the Connect protocol the E2B SDK speaks.
/// One active run lasts at most 24 hours, after which the sandbox pauses;
/// pausing needs pause and resume to be enabled for the Alibaba Cloud account.
///
/// The control plane is Agent Sandbox's own API with the user's key, or, for a
/// sandbox in nekodot's account paid from the balance, the Relay.
class AliyunSandboxHost implements SandboxHost {
  static const regions = [
    'cn-hangzhou',
    'cn-shanghai',
    'cn-beijing',
    'cn-shenzhen',
    'cn-hongkong',
  ];
  static const template = 'code-interpreter-v1';

  /// The longest a sandbox may stay active at a time, in seconds.
  static const activeSeconds = 86400;
  static const _envdPort = 49983;

  @override
  final String provider;
  final SandboxControl _call;

  /// Where envd answers when the control plane does not say: the region's.
  final String? _domain;
  final http.Client transport;
  final Duration poll;
  final _envd = <String, _Envd>{};
  AliyunSandboxHost._(
    this.provider,
    this._call,
    this._domain,
    this.transport,
    this.poll,
  );

  /// In the user's own Agent Sandbox account, with its API key.
  factory AliyunSandboxHost({
    required String apiKey,
    required String region,
    http.Client? transport,
    required Duration poll,
  }) {
    final client = transport ?? http.Client();
    final api = Uri.parse('https://api.$region.sandbox.aliyuncs.com/');
    return AliyunSandboxHost._(
      'aliyun',
      (method, path, [body]) => providerRequest(
        client,
        method,
        api.resolve(path),
        {'X-API-Key': apiKey},
        body,
      ),
      '$region.sandbox.aliyuncs.com',
      client,
      poll,
    );
  }

  /// In nekodot's account, paid from the balance: the Relay creates, resumes
  /// and deletes it, and says where its envd answers.
  factory AliyunSandboxHost.hosted(
    AccountSession account, {
    http.Client? transport,
    required Duration poll,
  }) => AliyunSandboxHost._(
    'hosted',
    (method, path, [body]) async {
      try {
        return await account.request(
          '/hosted/$path',
          method: method,
          body: body as Map<String, dynamic>?,
        );
      } on RelayError catch (error) {
        throw SandboxError(error.message, error.status);
      }
    },
    null,
    transport ?? http.Client(),
    poll,
  );

  /// The size comes from the template.
  @override
  Future<String> create(String name, SandboxSize size) async {
    final sandbox = await _call('POST', 'sandboxes', {
      'templateID': template,
      'timeout': activeSeconds,
      // A Dot lives here: at the end of an active run it pauses, and
      // waking it resumes where it was.
      'autoPause': true,
      'secure': true,
      'metadata': {'app': 'nekodot', 'name': name},
    }) as Map;
    final id = '${sandbox['sandboxID']}';
    _remember(id, sandbox);
    await _until(id, const Duration(minutes: 5));
    return id;
  }

  Future<Map> _sandbox(String id) async =>
      await _call('GET', 'sandboxes/$id') as Map;

  @override
  Future<SandboxState> state(String id) async {
    try {
      return switch ('${(await _sandbox(id))['state']}') {
        'running' => SandboxState.running,
        'paused' => SandboxState.stopped,
        _ => SandboxState.starting,
      };
    } on SandboxError catch (error) {
      if (error.status == 404) return SandboxState.gone;
      rethrow;
    }
  }

  Future<void> _until(String id, Duration limit) async {
    final end = DateTime.now().add(limit);
    while (true) {
      switch (await state(id)) {
        case SandboxState.running:
          return;
        case SandboxState.gone:
          throw SandboxError('The sandbox no longer exists', 404);
        case _:
          break;
      }
      if (DateTime.now().isAfter(end)) {
        throw SandboxError('The sandbox did not start in time');
      }
      await Future<void>.delayed(poll);
    }
  }

  @override
  Future<void> wake(String id) async {
    if (await state(id) == SandboxState.stopped) {
      _remember(
        id,
        await _call('POST', 'sandboxes/$id/connect', {'timeout': activeSeconds})
            as Map,
      );
    }
    await _until(id, const Duration(minutes: 5));
  }

  void _remember(String id, Map sandbox) {
    final domain = sandbox['domain'] ?? _domain!;
    _envd[id] = _Envd(
      Uri.parse('https://$_envdPort-$id.$domain/'),
      sandbox['envdAccessToken'] as String?,
    );
  }

  Future<_Envd> _envdFor(String id) async {
    if (!_envd.containsKey(id)) _remember(id, await _sandbox(id));
    return _envd[id]!;
  }

  @override
  Future<CommandResult> exec(String id, String script) =>
      _process(id, script, const Duration(minutes: 2));

  @override
  Future<void> launch(String id, String script) async {
    final started = await _process(
      id,
      'setsid nohup bash -c ${shellQuote(script)} '
      '> /dev/null 2>&1 < /dev/null &',
      const Duration(seconds: 30),
    );
    if (started.exitCode != 0) throw SandboxError(started.output.trim());
  }

  @override
  Future<void> delete(String id) async {
    try {
      await _call('DELETE', 'sandboxes/$id');
    } on SandboxError catch (error) {
      if (error.status != 404) rethrow;
    }
    _envd.remove(id);
  }

  /// Runs [script] with bash as root through envd's process service and
  /// reads what it printed until it ends.
  Future<CommandResult> _process(
    String id,
    String script,
    Duration limit,
  ) async {
    final envd = await _envdFor(id);
    final request =
        http.Request('POST', envd.url.resolve('process.Process/Start'))
          ..headers.addAll({
            'Content-Type': 'application/connect+json',
            'Connect-Protocol-Version': '1',
            'Authorization': 'Basic ${base64Encode(utf8.encode('root:'))}',
            'X-Access-Token': ?envd.token,
          })
          ..bodyBytes = connectFrame({
            'process': {
              'cmd': '/bin/bash',
              'args': ['-l', '-c', script],
            },
          });
    final response = await transport
        .send(request)
        .timeout(const Duration(seconds: 60));
    final body = await response.stream.toBytes().timeout(limit);
    if (response.statusCode >= 400) {
      throw SandboxError(_connectError(body), response.statusCode);
    }
    return processResult(body);
  }
}

class _Envd {
  final Uri url;
  final String? token;
  const _Envd(this.url, this.token);
}

/// One message of a Connect stream: a flag byte, its length, then its JSON.
Uint8List connectFrame(Object message, {bool end = false}) {
  final json = utf8.encode(jsonEncode(message));
  return (BytesBuilder(copy: false)
        ..addByte(end ? 2 : 0)
        ..add((ByteData(4)..setUint32(0, json.length)).buffer.asUint8List())
        ..add(json))
      .toBytes();
}

/// What a process printed and how it ended, from envd's stream of events:
/// start, data (stdout and stderr in base64) and end. Proto3 JSON leaves an
/// exit code of 0 out.
CommandResult processResult(Uint8List body) {
  final output = BytesBuilder(copy: false);
  var exitCode = 0;
  var at = 0;
  while (at + 5 <= body.length) {
    final flags = body[at];
    final length = ByteData.sublistView(body, at + 1, at + 5).getUint32(0);
    final message = jsonDecode(
      utf8.decode(body.sublist(at + 5, at + 5 + length)),
    );
    at += 5 + length;
    if (flags & 2 != 0) {
      final error = (message as Map)['error'];
      if (error is Map) {
        throw SandboxError('${error['message'] ?? error['code']}');
      }
      continue;
    }
    final event = (message as Map)['event'] as Map? ?? const {};
    final data = event['data'] as Map?;
    for (final stream in const ['stdout', 'stderr']) {
      final chunk = data?[stream];
      if (chunk is String) output.add(base64Decode(chunk));
    }
    final end = event['end'] as Map?;
    if (end != null) exitCode = (end['exitCode'] as num?)?.toInt() ?? 0;
  }
  return CommandResult(
    exitCode,
    utf8.decode(output.toBytes(), allowMalformed: true),
  );
}

String _connectError(Uint8List body) {
  try {
    final error = jsonDecode(utf8.decode(body));
    if (error is Map && error['message'] is String) {
      return error['message'] as String;
    }
  } on FormatException {
    // Not JSON: the status says enough.
  }
  return 'The sandbox refused the command';
}
