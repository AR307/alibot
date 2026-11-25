import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'account.dart';
import 'local_content.dart';

class AvatarStore {
  final AccountSession account;
  final _loads = <String, Future<Uint8List>>{};
  AvatarStore(this.account);

  String get owner => account.me?['user']?['userId'] as String? ?? '';

  Future<File> _file(String user, String imageId) async {
    final content = await LocalContent.open(account.origin.toString(), user);
    return content.file('avatars/$imageId.png');
  }

  Future<void> upload(String imageId, Uint8List bytes) async {
    final user = owner, token = account.token;
    if (user.isEmpty || token == null) throw StateError('No account');
    final response = await account.transport
        .put(
          account.url('/api/avatars/$imageId'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'image/png',
          },
          body: bytes,
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw RelayError('HTTP ${response.statusCode}');
    }
    final target = await _file(user, imageId);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
    _loads['$user/$imageId'] = Future.value(bytes);
  }

  Future<Uint8List> read(String imageId) {
    final user = owner, token = account.token;
    if (user.isEmpty || token == null) {
      return Future.error(StateError('No account'));
    }
    final key = '$user/$imageId';
    return _loads.putIfAbsent(key, () async {
      try {
        final target = await _file(user, imageId);
        if (await target.exists()) return await target.readAsBytes();
        final request = http.Request(
          'GET',
          account.url('/api/avatars/$imageId'),
        )..headers['Authorization'] = 'Bearer $token';
        final response = await account.transport
            .send(request)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          throw RelayError('HTTP ${response.statusCode}');
        }
        await target.parent.create(recursive: true);
        await target.writeAsBytes(response.bodyBytes);
        return response.bodyBytes;
      } catch (_) {
        _loads.remove(key);
        rethrow;
      }
    });
  }
}
