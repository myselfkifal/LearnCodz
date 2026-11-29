import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'backend_config.dart';

String get emailAuthRedirect => kIsWeb
    ? Uri.base.replace(query: '', fragment: '').toString()
    : BackendConfig.mobileCallback;

bool validAuthEmail(String value) =>
    RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value.trim());

/// Recovery state contains no secrets; it prevents opening the dashboard before
/// password recovery finishes, including after restarting the app.
class EmailAuth extends ChangeNotifier {
  final GoTrueClient auth;
  final SharedPreferences prefs;
  late final StreamSubscription<AuthState> subscription;
  String? recoveryUser;
  final Map<String, DateTime> _sent = {};
  EmailAuth(this.auth, this.prefs) {
    final pending = prefs.getString('auth.recoveryUser');
    if (pending == auth.currentUser?.id) recoveryUser = pending;
    subscription = auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.passwordRecovery &&
          state.session != null) {
        recoveryUser = state.session!.user.id;
        unawaited(prefs.setString('auth.recoveryUser', recoveryUser!));
        notifyListeners();
      } else if (state.event == AuthChangeEvent.signedOut) {
        recoveryUser = null;
        unawaited(prefs.remove('auth.recoveryUser'));
        notifyListeners();
      }
    }, onError: (_) {});
  }
  bool get recovering =>
      recoveryUser != null && recoveryUser == auth.currentUser?.id;
  int remaining(String email, bool reset) {
    final sent = _sent['$reset:${email.trim().toLowerCase()}'];
    if (sent == null) return 0;
    return (60 - DateTime.now().difference(sent).inSeconds).clamp(0, 60);
  }

  Future<void> send(String email, {required bool reset}) async {
    final address = email.trim();
    if (!validAuthEmail(address)) {
      throw const AuthException('Enter a valid email.');
    }
    if (remaining(address, reset) > 0) {
      throw const AuthException(
          'Please wait a minute before requesting another email.');
    }
    // Reserve before the request so parallel taps cannot bypass the cooldown.
    _sent['$reset:${address.toLowerCase()}'] = DateTime.now();
    if (reset) {
      await auth.resetPasswordForEmail(address, redirectTo: emailAuthRedirect);
    } else {
      await auth.resend(
          type: OtpType.signup,
          email: address,
          emailRedirectTo: emailAuthRedirect);
    }
  }

  Future<void> savePassword(String password) async {
    if (!recovering) {
      throw const AuthException('Open a new password reset email to continue.');
    }
    if (password.length < 8) {
      throw const AuthException('Use at least 8 characters.');
    }
    await auth.updateUser(UserAttributes(password: password));
    await prefs.remove('auth.recoveryUser');
    recoveryUser = null;
    notifyListeners();
  }

  Future<void> cancelRecovery() => auth.signOut(scope: SignOutScope.local);
  @override
  void dispose() {
    unawaited(subscription.cancel());
    super.dispose();
  }
}

String emailAuthError(Object error) {
  if (error is AuthException) {
    if (error.statusCode == '429' ||
        error.code == 'over_email_send_rate_limit') {
      return 'Too many email requests. Please wait a few minutes and try again.';
    }
    return error.message;
  }
  return 'Could not connect. Check your internet and try again.';
}

class AuthEmailRequest extends StatefulWidget {
  final EmailAuth service;
  final bool reset;
  final String initialEmail;
  final VoidCallback onBack;
  const AuthEmailRequest(
      {super.key,
      required this.service,
      required this.reset,
      required this.initialEmail,
      required this.onBack});
  @override
  State<AuthEmailRequest> createState() => _AuthEmailRequestState();
}

class _AuthEmailRequestState extends State<AuthEmailRequest> {
  late final email = TextEditingController(text: widget.initialEmail);
  final form = GlobalKey<FormState>();
  Timer? timer;
  bool busy = false;
  String? message;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    email.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await widget.service.send(email.text, reset: widget.reset);
      if (mounted) {
        setState(() => message = widget.reset
            ? 'If this email has an eligible account, a reset email has been requested. Open the newest link on this device. Check your Inbox, Spam or Junk folder.'
            : 'If this account is awaiting confirmation, a confirmation email has been requested. Check your Inbox, Spam or Junk folder, then open the newest link.');
      }
    } catch (error) {
      if (mounted) setState(() => message = emailAuthError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wait = widget.service.remaining(email.text, widget.reset);
    return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !busy) widget.onBack();
        },
        child: Scaffold(
            appBar: AppBar(
                leading: IconButton(
                    onPressed: busy ? null : widget.onBack,
                    icon: const Icon(Icons.arrow_back)),
                title: Text(
                    widget.reset ? 'Forgot password' : 'Confirm your email')),
            body: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Form(
                        key: form,
                        child: ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.all(28),
                            children: [
                              Text(
                                  widget.reset
                                      ? 'Reset your LearnCodz password'
                                      : 'Resend confirmation email',
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall),
                              const SizedBox(height: 16),
                              const Text(
                                  'Enter the email you used to create your account.'),
                              const SizedBox(height: 20),
                              TextFormField(
                                  controller: email,
                                  enabled: !busy,
                                  onChanged: (_) => setState(() {}),
                                  keyboardType: TextInputType.emailAddress,
                                  autofillHints: const [AutofillHints.email],
                                  decoration:
                                      const InputDecoration(labelText: 'Email'),
                                  validator: (v) => validAuthEmail(v ?? '')
                                      ? null
                                      : 'Enter a valid email.'),
                              const SizedBox(height: 20),
                              FilledButton(
                                  onPressed: busy || wait > 0 ? null : send,
                                  child: Text(busy
                                      ? 'Requesting...'
                                      : wait > 0
                                          ? 'Try again in ${wait}s'
                                          : widget.reset
                                              ? 'Send reset email'
                                              : 'Resend confirmation email')),
                              if (message != null)
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 20),
                                    child: Semantics(
                                        liveRegion: true,
                                        child: Text(message!))),
                              if (widget.reset)
                                const Text(
                                    'Signed up with Google? You can continue with Google. This does not reset your Gmail password.'),
                              const SizedBox(height: 12),
                              const Text(
                                  'Email can take a few minutes. Check your Spam or Junk folder too.'),
                            ]))))));
  }
}

class RecoveryPasswordPage extends StatefulWidget {
  final EmailAuth service;
  final Future<void> Function() onSaved;
  const RecoveryPasswordPage(
      {super.key, required this.service, required this.onSaved});
  @override
  State<RecoveryPasswordPage> createState() => _RecoveryPasswordPageState();
}

class _RecoveryPasswordPageState extends State<RecoveryPasswordPage> {
  final password = TextEditingController(), confirm = TextEditingController();
  final form = GlobalKey<FormState>();
  bool busy = false, hidden = true;
  String? message;
  @override
  void dispose() {
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await widget.service.savePassword(password.text);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Password updated.')));
      }
      await widget.onSaved();
    } catch (error) {
      if (mounted) setState(() => message = emailAuthError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> cancel() async {
    setState(() => busy = true);
    try {
      await widget.service.cancelRecovery();
    } catch (error) {
      if (mounted) setState(() => message = emailAuthError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: false,
      child: Scaffold(
          appBar: AppBar(
              title: const Text('Set new password'),
              automaticallyImplyLeading: false),
          body: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Form(
                      key: form,
                      child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.all(28),
                          children: [
                            const Text(
                                'Choose a new password for your LearnCodz account.'),
                            const SizedBox(height: 20),
                            TextFormField(
                                controller: password,
                                enabled: !busy,
                                obscureText: hidden,
                                autofillHints: const [
                                  AutofillHints.newPassword
                                ],
                                decoration: InputDecoration(
                                    labelText: 'New password',
                                    suffixIcon: IconButton(
                                        onPressed: () =>
                                            setState(() => hidden = !hidden),
                                        icon: Icon(hidden
                                            ? Icons.visibility
                                            : Icons.visibility_off))),
                                validator: (v) => (v ?? '').length < 8
                                    ? 'Use at least 8 characters.'
                                    : null),
                            const SizedBox(height: 16),
                            TextFormField(
                                controller: confirm,
                                enabled: !busy,
                                obscureText: hidden,
                                autofillHints: const [
                                  AutofillHints.newPassword
                                ],
                                decoration: const InputDecoration(
                                    labelText: 'Confirm new password'),
                                validator: (v) => v == password.text
                                    ? null
                                    : 'Passwords do not match.'),
                            const SizedBox(height: 20),
                            FilledButton(
                                onPressed: busy ? null : save,
                                child:
                                    Text(busy ? 'Saving...' : 'Save password')),
                            TextButton(
                                onPressed: busy ? null : cancel,
                                child: const Text('Cancel and sign out')),
                            if (message != null) Text(message!),
                          ]))))));
}
