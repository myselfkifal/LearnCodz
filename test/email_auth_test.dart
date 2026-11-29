import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:quizquest/email_auth.dart';
import 'package:quizquest/backend_config.dart';
import 'package:quizquest/cloud_progress.dart';

const userId = '11111111-1111-4111-8111-111111111111';
Map<String, dynamic> user() => {
      'id': userId,
      'aud': 'authenticated',
      'email': 'coder@example.com',
      'app_metadata': {},
      'user_metadata': {},
      'created_at': '2026-01-01T00:00:00Z'
    };
Map<String, dynamic> session() {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'sub': userId, 'exp': 4102444800})))
      .replaceAll('=', '');
  return {
    'access_token': 'eyJhbGciOiJIUzI1NiJ9.$payload.signature',
    'refresh_token': 'test-refresh',
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': 4102444800,
    'user': user()
  };
}

class TestStorage extends GotrueAsyncStorage {
  final values = <String, String>{};
  @override
  Future<String?> getItem({required String key}) async => values[key];
  @override
  Future<void> setItem({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async {
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('Reset and resend use correct endpoints, redirects and cooldown',
      () async {
    final requests = <http.Request>[];
    final client = SupabaseClient('https://example.supabase.co', 'public',
        authOptions: AuthClientOptions(
            autoRefreshToken: false,
            pkceAsyncStorage: TestStorage()), httpClient: MockClient((r) async {
      requests.add(r);
      return http.Response('{}', 200,
          request: r, headers: {'content-type': 'application/json'});
    }));
    final service = EmailAuth(client.auth, prefs);
    addTearDown(() async {
      service.dispose();
      await client.dispose();
    });
    await service.send(' coder@example.com ', reset: true);
    expect(requests.single.url.path, '/auth/v1/recover');
    expect(requests.single.url.queryParameters['redirect_to'],
        BackendConfig.mobileCallback);
    expect(jsonDecode(requests.single.body)['email'], 'coder@example.com');
    await expectLater(service.send('CODER@example.com', reset: true),
        throwsA(isA<AuthException>()));
    expect(requests.length, 1);
    await service.send('coder@example.com', reset: false);
    expect(requests.last.url.path, '/auth/v1/resend');
    expect(jsonDecode(requests.last.body)['type'], 'signup');
    expect(requests.last.url.queryParameters['redirect_to'],
        BackendConfig.mobileCallback);
    await expectLater(
        service.send('invalid', reset: true), throwsA(isA<AuthException>()));
    expect(requests.length, 2);
  });

  test('Recovery replay, persistence, failed update and successful save',
      () async {
    var fail = true;
    var passwordWrites = 0;
    final client = SupabaseClient('https://example.supabase.co', 'public',
        authOptions: AuthClientOptions(
            autoRefreshToken: false,
            pkceAsyncStorage: TestStorage()), httpClient: MockClient((r) async {
      if (r.url.path.endsWith('/verify')) {
        return http.Response(jsonEncode(session()), 200,
            request: r, headers: {'content-type': 'application/json'});
      }
      if (r.method == 'PUT') {
        passwordWrites++;
        expect(jsonDecode(r.body)['password'], 'new-password-123');
        return http.Response(
            fail ? '{"msg":"Update failed"}' : jsonEncode({'user': user()}),
            fail ? 400 : 200,
            request: r,
            headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 200,
          request: r, headers: {'content-type': 'application/json'});
    }));
    addTearDown(client.dispose);
    // Simulates the SDK completing a cold-start recovery link before widgets mount.
    await client.auth.verifyOTP(
        email: 'coder@example.com', token: '123456', type: OtpType.recovery);
    final service = EmailAuth(client.auth, prefs);
    await Future<void>.delayed(Duration.zero);
    expect(service.recovering, true);
    expect(prefs.getString('auth.recoveryUser'), userId);
    await expectLater(
        service.savePassword('short'), throwsA(isA<AuthException>()));
    expect(passwordWrites, 0);
    await expectLater(service.savePassword('new-password-123'),
        throwsA(isA<AuthException>()));
    expect(service.recovering, true);
    service.dispose();
    final restarted = EmailAuth(client.auth, prefs);
    await Future<void>.delayed(Duration.zero);
    expect(restarted.recovering, true);
    fail = false;
    await restarted.savePassword('new-password-123');
    expect(restarted.recovering, false);
    expect(prefs.containsKey('auth.recoveryUser'), false);
    await expectLater(restarted.savePassword('new-password-123'),
        throwsA(isA<AuthException>()));
    restarted.dispose();
  });

  testWidgets('Recovery gate blocks dashboard and rejects mismatched passwords',
      (tester) async {
    var backupReads = 0;
    final client = (await tester.runAsync(() async {
      final c = SupabaseClient('https://example.supabase.co', 'public',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((r) async {
        if (r.url.path.contains('/rest/')) backupReads++;
        return http.Response(jsonEncode(session()), 200,
            request: r, headers: {'content-type': 'application/json'});
      }));
      await c.auth.verifyOTP(
          email: 'coder@example.com', token: '123456', type: OtpType.recovery);
      return c;
    }))!;
    final cloud = CloudProgress(prefs, client);
    CloudProgress.instance = cloud;
    await tester.pumpWidget(
        MaterialApp(home: CloudGate(child: () => const Text('Dashboard'))));
    await tester.pumpAndSettle();
    expect(find.text('Set new password'), findsOneWidget);
    expect(find.text('Dashboard'), findsNothing);
    expect(backupReads, 0);
    await tester.enterText(find.byType(TextFormField).first, 'long-password');
    await tester.enterText(
        find.byType(TextFormField).last, 'different-password');
    await tester.tap(find.text('Save password'));
    await tester.pump();
    expect(find.text('Passwords do not match.'), findsOneWidget);
    await tester.runAsync(cloud.emailAuth.cancelRecovery);
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(client.auth.currentSession, null);
    expect(prefs.containsKey('auth.recoveryUser'), false);
    await tester.pumpWidget(const SizedBox());
    cloud.dispose();
    CloudProgress.instance = null;
    await tester.runAsync(client.dispose);
  });

  testWidgets('Request form needs only email and explains Spam or Junk',
      (tester) async {
    final client = (await tester.runAsync(() async => SupabaseClient(
        'https://example.supabase.co', 'public',
        authOptions: AuthClientOptions(
            autoRefreshToken: false, pkceAsyncStorage: TestStorage()),
        httpClient: MockClient((r) async => http.Response('{}', 200,
            request: r, headers: {'content-type': 'application/json'})))))!;
    final service = EmailAuth(client.auth, prefs);
    addTearDown(() async {
      service.dispose();
      await tester.runAsync(client.dispose);
    });
    await tester.pumpWidget(MaterialApp(
        home: AuthEmailRequest(
            service: service, reset: true, initialEmail: '', onBack: () {})));
    await tester.tap(find.text('Send reset email'));
    await tester.pump();
    expect(find.text('Enter a valid email.'), findsOneWidget);
    expect(find.byType(TextFormField), findsOneWidget);
    expect(find.textContaining('Spam or Junk'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'coder@example.com');
    await tester.runAsync(() async {
      await tester.tap(find.text('Send reset email'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.textContaining('If this email has an eligible account'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
