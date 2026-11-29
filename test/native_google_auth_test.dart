import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quizquest/google_auth.dart';
import 'package:quizquest/backend_config.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const tokens = NativeGoogleTokens('google-id-token');
  const uid = '11111111-1111-4111-8111-111111111111';
  SupabaseClient backend(Future<http.Response> Function(http.Request) handle) {
    final client = SupabaseClient('https://example.supabase.co', 'public-test',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient(handle));
    addTearDown(client.dispose);
    return client;
  }

  MockClient settings() {
    final client = MockClient((r) async =>
        http.Response('{"external":{"google":true}}', 200, request: r));
    addTearDown(client.close);
    return client;
  }

  test('Native Google exchanges tokens for the existing Supabase user',
      () async {
    var requests = 0;
    final client = backend((r) async {
      requests++;
      expect(r.url.path, '/auth/v1/token');
      expect(r.url.queryParameters['grant_type'], 'id_token');
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['provider'], 'google');
      expect(body['id_token'], tokens.idToken);
      expect(body['access_token'], isNull);
      return http.Response(
          jsonEncode({
            'access_token': 'test-supabase-access',
            'refresh_token': 'test-supabase-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': uid,
              'aud': 'authenticated',
              'email': 'coder@example.test',
              'app_metadata': {'provider': 'google'},
              'user_metadata': {'full_name': 'Returning Coder'},
              'created_at': '2026-01-01T00:00:00Z'
            }
          }),
          200,
          request: r,
          headers: {'content-type': 'application/json'});
    });
    expect(
        await GoogleAuth.start(client,
            settingsClient: settings(), nativeSignIn: () async => tokens),
        true);
    expect(requests, 1);
    expect(client.auth.currentUser?.id, uid);
    expect(GoogleAuth.profileDefaults(client.auth.currentUser!)['profileName'],
        'Returning Coder');
  });
  test('Real native SDK path uses ID token without Google API authorization',
      () async {
    final previous = GoogleSignInPlatform.instance;
    final platform = IdentityOnlyPlatform();
    GoogleSignInPlatform.instance = platform;
    addTearDown(() => GoogleSignInPlatform.instance = previous);
    final client = backend((r) async {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['id_token'], 'credential-manager-id-token');
      expect(body['access_token'], isNull);
      return http.Response(
          jsonEncode({
            'access_token': 'supabase-access',
            'refresh_token': 'supabase-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': uid,
              'aud': 'authenticated',
              'email': 'coder@example.test',
              'app_metadata': {'provider': 'google'},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z'
            }
          }),
          200,
          request: r,
          headers: {'content-type': 'application/json'});
    });
    expect(await GoogleAuth.start(client, settingsClient: settings()), true);
    expect(platform.calls, ['initialize', 'authenticate']);
    expect(client.auth.currentUser?.id, uid);
  });
  test('Cancelled native sign-in makes no token request or fake session',
      () async {
    final client =
        backend((r) async => throw StateError('Must not request auth'));
    expect(
        await GoogleAuth.start(client,
            settingsClient: settings(), nativeSignIn: () async => null),
        false);
    expect(client.auth.currentSession, isNull);
  });
  test('Incomplete native tokens cannot authenticate', () async {
    final client =
        backend((r) async => throw StateError('Must not request auth'));
    await expectLater(
        GoogleAuth.start(client,
            settingsClient: settings(),
            nativeSignIn: () async => const NativeGoogleTokens('')),
        throwsA(isA<AuthException>()));
    expect(client.auth.currentSession, isNull);
  });
  test('Rejected native token does not report success or create a session',
      () async {
    final client = backend((r) async => http.Response(
        '{"msg":"Invalid Google token"}', 400,
        request: r, headers: {'content-type': 'application/json'}));
    await expectLater(
        GoogleAuth.start(client,
            settingsClient: settings(), nativeSignIn: () async => tokens),
        throwsA(isA<AuthException>()));
    expect(client.auth.currentSession, isNull);
  });
  test('Browser fallback never invokes native authentication', () async {
    final client =
        backend((r) async => throw StateError('Must not request auth'));
    var launched = false;
    expect(
        await GoogleAuth.start(client,
            settingsClient: settings(),
            forceBrowser: true,
            launch: () async {
              launched = true;
              return true;
            },
            nativeSignIn: () async => throw StateError('Must not open native')),
        true);
    expect(launched, true);
    expect(client.auth.currentSession, isNull);
  });
}

// Unexpected permission, authorization and sign-out calls fail this regression.
class IdentityOnlyPlatform extends GoogleSignInPlatform {
  final calls = <String>[];
  @override
  Future<void> init(InitParameters params) async {
    expect(params.serverClientId, BackendConfig.googleWebClientId);
    calls.add('initialize');
  }

  @override
  Stream<AuthenticationEvent>? get authenticationEvents => null;
  @override
  Future<AuthenticationResults> authenticate(
      AuthenticateParameters params) async {
    expect(params.scopeHint, isEmpty);
    calls.add('authenticate');
    return const AuthenticationResults(
        user: GoogleSignInUserData(
            id: 'google-subject', email: 'coder@example.test'),
        authenticationTokens:
            AuthenticationTokenData(idToken: 'credential-manager-id-token'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected Google API call: ${invocation.memberName}');
}
