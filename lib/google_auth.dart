import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'backend_config.dart';

class NativeGoogleTokens {
  final String idToken;
  const NativeGoogleTokens(this.idToken);
}

class GoogleAuth {
  static bool get usesNativeAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static Future<void>? _nativeInitialization;

  static Future<NativeGoogleTokens?> _nativeTokens() async {
    final google = GoogleSignIn.instance;
    try {
      try {
        await (_nativeInitialization ??=
            google.initialize(serverClientId: BackendConfig.googleWebClientId));
      } catch (_) {
        _nativeInitialization = null;
        rethrow;
      }
      final account = await google.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null || idToken.isEmpty) {
        throw const AuthException(
            'Google did not return a sign-in token. Please try again.');
      }
      // Credential Manager already supplies the signed identity token. This
      // login does not call Google APIs and needs no second authorization step.
      return NativeGoogleTokens(idToken);
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) return null;
      // Do not display raw provider details that can include sensitive values.
      throw const AuthException(
          'Google sign-in is unavailable. Try again or use browser sign-in instead.');
    }
  }

  // Profile display data only. Authorization always uses the Supabase user ID.
  static Map<String, String> profileDefaults(User user,
      {String? name, String? email}) {
    final google = user.appMetadata['provider'] == 'google' ||
        (user.appMetadata['providers'] is List &&
            (user.appMetadata['providers'] as List).contains('google')) ||
        (user.identities?.any((identity) => identity.provider == 'google') ??
            false);
    if (!google) return {};
    final metadata = user.userMetadata ?? {};
    final fullName = metadata['full_name'] is String
        ? (metadata['full_name'] as String).trim()
        : metadata['name'] is String
            ? (metadata['name'] as String).trim()
            : '';
    return {
      if ((name ?? '').trim().isEmpty && fullName.isNotEmpty)
        'profileName':
            fullName.length > 50 ? fullName.substring(0, 50) : fullName,
      if ((email ?? '').trim().isEmpty && (user.email ?? '').trim().isNotEmpty)
        'profileEmail': user.email!.trim().toLowerCase(),
    };
  }

  /// Native success requires a real Supabase session; browser flow waits for Auth.
  static Future<bool> start(SupabaseClient client,
      {http.Client? settingsClient,
      Future<bool> Function()? launch,
      bool forceBrowser = false,
      Future<NativeGoogleTokens?> Function()? nativeSignIn}) async {
    final transport = settingsClient ?? http.Client();
    try {
      final response = await transport.get(
        Uri.parse('${BackendConfig.url}/auth/v1/settings'),
        headers: {'apikey': BackendConfig.publishableKey},
      ).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) {
        throw const AuthException(
            'Could not check Google sign-in. Please try again.');
      }
      final settings = jsonDecode(response.body) as Map<String, dynamic>;
      if ((settings['external'] as Map?)?['google'] != true) {
        throw const AuthException(
            'Google sign-in is not enabled yet. Enable Google in Supabase Authentication to finish setup.');
      }
      if (!forceBrowser &&
          launch == null &&
          (nativeSignIn != null || usesNativeAndroid)) {
        final tokens = await (nativeSignIn?.call() ?? _nativeTokens());
        if (tokens == null) return false;
        if (tokens.idToken.trim().isEmpty) {
          throw const AuthException(
              'Google did not return complete sign-in details. Please try again.');
        }
        final response = await client.auth.signInWithIdToken(
            provider: OAuthProvider.google, idToken: tokens.idToken);
        if (response.session == null || response.user == null) {
          throw const AuthException(
              'Google sign-in could not be completed. Please try again.');
        }
        return true;
      }
      return await (launch?.call() ??
          client.auth.signInWithOAuth(
            OAuthProvider.google,
            redirectTo: kIsWeb ? Uri.base.origin : BackendConfig.mobileCallback,
            queryParams: const {'prompt': 'select_account'},
          ));
    } finally {
      if (settingsClient == null) transport.close();
    }
  }
}
