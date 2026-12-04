import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/data/supabase_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _staffId = 'ba140000-0000-4000-8000-000000000019';

void main() {
  for (final legacy in [true, false]) {
    test(
      legacy
          ? 'a 39-migration shop keeps its existing administrator access'
          : 'an upgraded inactive staff identity has no legacy admin fallback',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var legacyCalls = 0;
        final expiration = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
        final user = {
          'id': _staffId,
          'email': 'fixture@example.invalid',
          'aud': 'authenticated',
          'role': 'authenticated',
          'created_at': '2026-01-01T00:00:00Z',
        };
        final claims = _base64({'sub': _staffId, 'exp': expiration});
        final token = '${_base64({'alg': 'HS256'})}.$claims.fixture';
        server.listen((request) async {
          await request.drain<void>();
          final response = request.response
            ..headers.contentType = ContentType.json;
          switch (request.uri.path) {
            case '/auth/v1/token':
              response.write(
                jsonEncode({
                  'access_token': token,
                  'refresh_token': 'fixture',
                  'expires_in': 3600,
                  'token_type': 'bearer',
                  'user': user,
                }),
              );
            case '/rest/v1/rpc/staff_access':
              if (legacy) {
                response.statusCode = HttpStatus.notFound;
                response.write(
                  jsonEncode({
                    'code': 'PGRST202',
                    'message': 'Missing function',
                  }),
                );
              } else {
                response.write('null');
              }
            case '/rest/v1/rpc/is_admin':
              legacyCalls++;
              response.write('true');
            case '/rest/v1/profiles':
              response.write('{"name":"Fixture staff"}');
            case '/rest/v1/rpc/record_staff_login':
              response.write('false');
            default:
              response.statusCode = HttpStatus.notFound;
              response.write('{"message":"Unexpected fixture request"}');
          }
          await response.close();
        });
        final client = SupabaseClient(
          'http://127.0.0.1:${server.port}',
          'fixture',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        );
        addTearDown(client.dispose);
        final repository = SupabaseBakeryRepository(client);
        final signedIn = repository.watchUser().firstWhere(
          (user) => user != null,
        );
        await repository.signIn('fixture@example.invalid', 'fixture-only');
        final userResult = (await signedIn.timeout(
          const Duration(seconds: 10),
        ))!;
        expect(userResult.isStaff, legacy);
        expect(userResult.can('counter'), legacy);
        expect(userResult.staffRole, isNull);
        expect(legacyCalls > 0, legacy);
      },
    );
  }
}

String _base64(Map<String, Object> value) =>
    base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
