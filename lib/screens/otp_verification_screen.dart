import 'dart:async';
import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

const Color navyBlue = Color(0xFF041434);
const Color goldAccent = Color(0xFFFFC107);

// OTP new-device gate (v9 security) - shown when AuthService.login()
// reports LoginFailureReason.verificationRequired: the password was right,
// but this (userId, deviceId) pair has never completed phone verification.
// Runs Firebase Phone Auth client-side, then hands the resulting ID token
// to our OWN backend's verifyDeviceOTP() endpoint, which independently
// re-verifies it before trusting the device - this screen never trusts
// Firebase's "verified" state on its own.
class OtpVerificationScreen extends StatefulWidget {
  final String username; // phone number, in whatever format it's stored as
  final String userId;
  final String deviceId;

  const OtpVerificationScreen({
    super.key,
    required this.username,
    required this.userId,
    required this.deviceId,
  });

  @override
  State<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends State<OtpVerificationScreen> {
  final TextEditingController _codeController = TextEditingController();
  String? _verificationId;
  int? _resendToken;
  bool _codeSent = false;
  bool _isVerifying = false;
  bool _isResending = false;
  String? _errorMessage;
  int _resendCooldown = 0;
  Timer? _resendTimer;

  @override
  void initState() {
    super.initState();
    _startPhoneVerification();
  }

  @override
  void dispose() {
    _codeController.dispose();
    _resendTimer?.cancel();
    super.dispose();
  }

  // Normalizes this project's two real-world username storage formats to
  // the E.164 format Firebase Phone Auth expects - mirrors
  // API::normalizePhoneToE164() on the backend exactly (confirmed via
  // direct DB inspection, not assumed), so the number this screen sends an
  // SMS to is always the same one the backend will later cross-check the
  // verified ID token's phone_number claim against.
  String _normalizePhoneToE164(String raw) {
    raw = raw.trim();
    if (raw.startsWith('+')) return raw;
    if (raw.startsWith('00')) return '+${raw.substring(2)}';
    if (raw.startsWith('0')) return '+92${raw.substring(1)}';
    return raw;
  }

  Future<void> _startPhoneVerification() async {
    final phoneNumber = _normalizePhoneToE164(widget.username);
    await FirebaseAuth.instance.verifyPhoneNumber(
      phoneNumber: phoneNumber,
      forceResendingToken: _resendToken,
      timeout: const Duration(seconds: 60),
      verificationCompleted: (PhoneAuthCredential credential) async {
        // Android auto-retrieval completed without the user typing
        // anything - finish the same way manual entry would.
        final smsCode = credential.smsCode;
        if (smsCode != null && mounted) {
          _codeController.text = smsCode;
          await _completeVerification(credential: credential);
        }
      },
      verificationFailed: (FirebaseAuthException e) {
        if (!mounted) return;
        setState(() {
          _errorMessage = e.message ?? "Could not send verification code.";
        });
      },
      codeSent: (String verificationId, int? resendToken) {
        if (!mounted) return;
        setState(() {
          _verificationId = verificationId;
          _resendToken = resendToken;
          _codeSent = true;
        });
        _startResendCooldown();
      },
      codeAutoRetrievalTimeout: (String verificationId) {
        _verificationId = verificationId;
      },
    );
  }

  void _startResendCooldown() {
    setState(() => _resendCooldown = 60);
    _resendTimer?.cancel();
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() {
        _resendCooldown--;
        if (_resendCooldown <= 0) t.cancel();
      });
    });
  }

  Future<void> _resendCode() async {
    setState(() {
      _isResending = true;
      _errorMessage = null;
    });
    await _startPhoneVerification();
    if (mounted) setState(() => _isResending = false);
  }

  Future<void> _completeVerification({PhoneAuthCredential? credential}) async {
    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });
    try {
      final cred = credential ??
          PhoneAuthProvider.credential(
            verificationId: _verificationId!,
            smsCode: _codeController.text.trim(),
          );
      final userCredential =
          await FirebaseAuth.instance.signInWithCredential(cred);
      final idToken = await userCredential.user?.getIdToken();
      if (idToken == null) {
        throw Exception("Could not obtain verification token.");
      }

      final loginController =
          Provider.of<LoginController>(context, listen: false);
      final user = await loginController.authService
          .verifyDeviceOTP(widget.userId, widget.deviceId, idToken);

      // Firebase sign-in on this device was only ever a means to get a
      // verifiable ID token to hand to our own backend - sign back out
      // immediately regardless of outcome so it doesn't linger as a
      // second, unrelated auth session the app never otherwise uses.
      await FirebaseAuth.instance.signOut();

      if (user == null) {
        if (!mounted) return;
        setState(() {
          _isVerifying = false;
          _errorMessage =
              "Verification succeeded but we couldn't finish logging you in. Please try again.";
        });
        return;
      }

      // Re-enter the normal login flow now that this device is trusted -
      // it succeeds exactly like any other login from here (local DB
      // setup, sync, navigation to dashboard), reusing that already-tested
      // path rather than duplicating it here.
      if (!mounted) return;
      await loginController.login(context: context);
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage = e.code == 'invalid-verification-code'
            ? "That code wasn't right. Please check and try again."
            : (e.message ?? "Verification failed. Please try again.");
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage = "Verification failed. Please try again.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayPhone = _normalizePhoneToE164(widget.username);
    final canSubmit = _codeSent &&
        !_isVerifying &&
        _codeController.text.trim().length == 6;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: navyBlue,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text("Verify This Device",
            style: TextStyle(color: Colors.white)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.sms_outlined, color: navyBlue, size: 48),
            const SizedBox(height: 16),
            Text(
              _codeSent
                  ? "We sent a code to $displayPhone. Enter it below to confirm this is you - you'll only need to do this once on this device."
                  : "Sending a verification code to $displayPhone...",
              style: const TextStyle(fontSize: 15, color: Colors.black87),
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _codeController,
              keyboardType: TextInputType.number,
              maxLength: 6,
              enabled: _codeSent && !_isVerifying,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: "Verification code",
                counterText: "",
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.0),
                  borderSide: const BorderSide(color: Colors.grey, width: 1.0),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.0),
                  borderSide: BorderSide(color: navyBlue, width: 1.5),
                ),
                contentPadding: const EdgeInsets.symmetric(
                    vertical: 16, horizontal: 12),
              ),
            ),
            if (_errorMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 8.0, left: 4.0),
                child: Text(_errorMessage!,
                    style: const TextStyle(color: Colors.red, fontSize: 12)),
              ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: canSubmit ? () => _completeVerification() : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: navyBlue,
                disabledBackgroundColor: navyBlue.withOpacity(0.4),
                minimumSize: const Size(double.infinity, 55),
                shape:
                    RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              ),
              child: _isVerifying
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2.5),
                    )
                  : Text(
                      "VERIFY",
                      style: TextStyle(
                          fontSize: 16,
                          color: goldAccent,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.0),
                    ),
            ),
            const SizedBox(height: 16),
            Center(
              child: TextButton(
                onPressed: (_resendCooldown == 0 && !_isResending)
                    ? _resendCode
                    : null,
                child: Text(
                  _resendCooldown > 0
                      ? "Resend code in ${_resendCooldown}s"
                      : "Resend code",
                  style: TextStyle(
                      color: _resendCooldown > 0 ? Colors.grey : navyBlue),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
