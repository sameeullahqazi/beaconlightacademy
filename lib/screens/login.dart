import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:bla_flutter_app/services/auth_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  // UI State Variables
  bool _isPasswordVisible = false;
  String? _errorMessage;
  // ✅ NEW (2026-12-07): the real technical cause for a networkError, kept
  // separate from _errorMessage itself so the inline text stays plain -
  // shown only via an optional "Copy Error Details" link, matching the
  // same approach the download-failure dialog uses (Samee's call: even
  // though this detail isn't sensitive, keep the user-facing text short).
  String? _errorDetail;
  bool _isLoading = false;
  // Created once rather than per-build/per-error so there's always exactly
  // one to dispose - its onTap reads _errorDetail live at tap time, so it
  // doesn't need recreating whenever that value changes.
  late final TapGestureRecognizer _copyDetailsRecognizer =
      TapGestureRecognizer()
        ..onTap = () {
          if (_errorDetail != null) {
            Clipboard.setData(ClipboardData(text: _errorDetail!));
          }
        };

  // ✅ NEW (2026-12-04): staff reports of login-time crashes had no way to
  // tell us which build they were even on - visible here, on the one
  // screen reachable without a successful login, so a screenshot alone is
  // enough to identify the version regardless of where in the flow it fails.
  String _versionLabel = "";

  // ✅ NEW COLOR THEME (From Mockup)
  final Color navyBlue = const Color(0xFF041434);
  final Color goldAccent = const Color(0xFFFFC107);

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) {
        setState(() => _versionLabel = "v${info.version}+${info.buildNumber}");
      }
    });
    // ✅ Surface a reason for landing here when tryAutoLogin() silently
    // failed due to secure storage losing a previously-cached password -
    // see the comment on pendingAutoLoginFailureMessage itself. Read it
    // once and clear it immediately so it never shows again on a later,
    // ordinary logout.
    final loginController =
        Provider.of<LoginController>(context, listen: false);
    final pendingMessage = loginController.pendingAutoLoginFailureMessage;
    if (pendingMessage != null) {
      loginController.pendingAutoLoginFailureMessage = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _errorMessage = pendingMessage);
      });
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _copyDetailsRecognizer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loginController = Provider.of<LoginController>(context);

    return Scaffold(
      appBar: null,
      backgroundColor: Colors.white,
      body: Column(
        children: [
          // ✅ FIX 1: New Navy Header with Gold Border & Larger Logo
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: navyBlue,
              border: Border(
                bottom: BorderSide(color: goldAccent, width: 4.0),
              ),
            ),
            padding: const EdgeInsets.only(
                top: 60, bottom: 20), // Added top padding for notch/status bar
            child: Center(
              child: Image.asset(
                'assets/images/logo.png',
                color: Colors.white,
                height: 160, // 🚀 Significantly larger logo size
              ),
            ),
          ),

          // Scrollable login form
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 30),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ✅ Title styling matching mockup
                  Text(
                    "LOG IN",
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      color: navyBlue,
                      letterSpacing: 1.0,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: 45,
                    height: 3,
                    color: goldAccent, // 🚀 Gold underline beneath 'LOG'
                  ),
                  const SizedBox(height: 30),

                  // Username Field
                  TextField(
                    controller: _usernameController,
                    onChanged: (_) => setState(() {
                      _errorMessage = null;
                      _errorDetail = null;
                    }),
                    decoration: InputDecoration(
                      labelText: "Username",
                      helperText:
                          "Enter your username", // ✅ FIX 2: Helper text below field
                      helperStyle:
                          const TextStyle(color: Colors.grey, fontSize: 12),
                      prefixIcon: Icon(Icons.person, color: navyBlue),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6.0),
                        borderSide:
                            const BorderSide(color: Colors.grey, width: 1.0),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6.0),
                        borderSide: BorderSide(color: navyBlue, width: 1.5),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          vertical: 16, horizontal: 12),
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Password Field
                  TextField(
                    controller: _passwordController,
                    obscureText: !_isPasswordVisible,
                    onChanged: (_) => setState(() {
                      _errorMessage = null;
                      _errorDetail = null;
                    }),
                    decoration: InputDecoration(
                      labelText: "Password",
                      helperText:
                          "Enter your password", // ✅ FIX 2: Helper text below field
                      helperStyle:
                          const TextStyle(color: Colors.grey, fontSize: 12),
                      prefixIcon: Icon(Icons.lock, color: navyBlue),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _isPasswordVisible
                              ? Icons.visibility
                              : Icons.visibility_off,
                          color: navyBlue.withOpacity(0.8),
                        ),
                        onPressed: () {
                          setState(() {
                            _isPasswordVisible = !_isPasswordVisible;
                          });
                        },
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6.0),
                        borderSide: BorderSide(
                            color: _errorMessage != null
                                ? Colors.red
                                : Colors.grey,
                            width: 1.0),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6.0),
                        borderSide: BorderSide(
                            color:
                                _errorMessage != null ? Colors.red : navyBlue,
                            width: 1.5),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          vertical: 16, horizontal: 12),
                    ),
                  ),

                  // INLINE ERROR MESSAGE
                  if (_errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8.0, left: 4.0),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: _errorMessage!),
                            if (_errorDetail != null) ...[
                              const TextSpan(text: "  "),
                              TextSpan(
                                text: "Copy Error Details",
                                style: const TextStyle(
                                  decoration: TextDecoration.underline,
                                ),
                                recognizer: _copyDetailsRecognizer,
                              ),
                            ],
                          ],
                        ),
                        style: const TextStyle(
                          color: Colors.red,
                          fontSize: 12,
                        ),
                      ),
                    ),

                  const SizedBox(height: 40),

                  // Login Button
                  ElevatedButton(
                    onPressed: _isLoading
                        ? null
                        : () async {
                            // 1. Validate Input
                            loginController.username =
                                _usernameController.text.trim();
                            loginController.password =
                                _passwordController.text.trim();

                            if (loginController.username.isEmpty ||
                                loginController.password.isEmpty) {
                              setState(() {
                                _errorMessage =
                                    "Please enter username and password";
                                _errorDetail = null;
                              });
                              return;
                            }

                            // 2. Start Loading
                            setState(() {
                              _errorMessage = null;
                              _errorDetail = null;
                              _isLoading = true;
                            });

                            // 3. Perform Login
                            await loginController.login(context: context);

                            // 4. Handle Failure
                            // ✅ FIX (2026-12-04): _isLoading used to only
                            // reset inside the getUser==null branch - but a
                            // login that succeeds and then fails during the
                            // data-download phase (e.g. the "Initialization
                            // failed" dialog) leaves getUser non-null, so
                            // this never ran and the button stayed frozen
                            // on its spinner forever, with no way to retry.
                            // Confirmed live. Always reset it; only the
                            // generic credentials message is conditional,
                            // since a download failure already shows its
                            // own specific dialog.
                            if (mounted) {
                              setState(() {
                                _isLoading = false;
                                if (loginController.getUser == null) {
                                  // ✅ FIX (2026-12-07): this used to show
                                  // the same "Invalid credentials, missing
                                  // students, or inactive user" text for
                                  // EVERY failure reason, including a
                                  // networkError - confirmed live, a staff
                                  // member's login failed on her device
                                  // alone (same credentials worked fine on
                                  // 3 other phones) and this message wrongly
                                  // pointed at her password/account instead
                                  // of the real cause. Now shows what
                                  // actually happened; the real technical
                                  // detail is kept out of the inline text
                                  // itself and only offered via the "Copy
                                  // Error Details" link below (Samee's
                                  // call) - see auth_service.dart's
                                  // lastLoginErrorDetail for why it's safe
                                  // to show at all (redacted of the
                                  // password the request URL carries).
                                  final reason =
                                      loginController.authService.lastLoginFailureReason;
                                  if (reason == LoginFailureReason.networkError) {
                                    _errorMessage =
                                        "We couldn't reach the server. Please check your internet connection and try again.";
                                    _errorDetail = loginController
                                        .authService.lastLoginErrorDetail;
                                  } else {
                                    _errorMessage =
                                        "Invalid credentials, missing students, or inactive user. Please check your details and try again.";
                                    _errorDetail = null;
                                  }
                                }
                              });
                            }
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: navyBlue, // 🚀 Mockup Navy Button
                      disabledBackgroundColor: navyBlue.withOpacity(0.6),
                      minimumSize: const Size(double.infinity, 55),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2.5,
                            ),
                          )
                        : Text(
                            "LOG IN",
                            style: TextStyle(
                              fontSize: 16,
                              color: goldAccent, // 🚀 Mockup Gold Text
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.0,
                            ),
                          ),
                  ),

                  const SizedBox(height: 40),

                  // ✅ FIX 3: Secure Login Visual Indicator
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        color: goldAccent,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        "Secure login to ensure your data is protected",
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.black87,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),

          if (_versionLabel.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                _versionLabel,
                style: const TextStyle(fontSize: 11, color: Colors.black38),
              ),
            ),

          // ✅ Mockup Bottom Border styling
          Container(
            height: 20,
            decoration: BoxDecoration(
              color: navyBlue,
              border: Border(
                top: BorderSide(color: goldAccent, width: 3.0),
              ),
            ),
          )
        ],
      ),
    );
  }
}
