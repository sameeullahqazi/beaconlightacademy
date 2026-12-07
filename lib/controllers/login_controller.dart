import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bla_flutter_app/constants/storage_strings.dart';
import 'package:bla_flutter_app/db/sqlite.dart';
import 'package:bla_flutter_app/models/data_fetches_model.dart';
import 'package:bla_flutter_app/models/user_model.dart';
import 'package:bla_flutter_app/services/data_sync_service.dart';
import 'package:bla_flutter_app/services/sercure_storage_service.dart';
import 'package:bla_flutter_app/utils/helpers.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/repositories/data_repository.dart';
import '../services/auth_service.dart';
import '../constants/table_names_strings.dart';
import '../models/posi_api_queue_model.dart';
import '../constants/api_strings.dart';
import 'package:bla_flutter_app/services/push_notification_service.dart';
import 'package:bla_flutter_app/screens/otp_verification_screen.dart';

class LoginController with ChangeNotifier {
  String username = "";
  String password = "";
  SQLiteDB? _sqLiteDB;
  UserModel? _user;
  StreamSubscription<SyncState>? syncStateStreamSubs;

  final AuthService _authService;

  // 1. Nullable Repository
  DataRepository? _dataRepository;

  SyncState lastSyncState = SyncState.synced;
  bool _isSyncCooldown = false;
  bool get isSyncCooldown => _isSyncCooldown; // Getter for UI

  // ✅ Set by tryAutoLogin() specifically when secure storage had a cached
  // user profile but was then missing the password for it - a genuine
  // "something went wrong" case, unlike a plain "nothing stored" first
  // launch, which is expected and shouldn't alarm anyone. LoginScreen reads
  // and clears this once on initState() so it only ever shows once.
  String? pendingAutoLoginFailureMessage;

  AuthService get authService => _authService;

  // LoginController Constructor
  LoginController(this._authService) {
    // Constructor body
  }

  // 2. Getter returns nullable
  DataRepository? getDataRepository() {
    return _dataRepository;
  }

  SQLiteDB? get getDB => _sqLiteDB;

  UserModel? get getUser => _user;

  String _language = "en";
  String get language => _language;
  set language(String pLanguage) {
    if (pLanguage == "Spanish") {
      _language = "es";
    } else {
      _language = "en";
    }
    notifyListeners();
  }

  Future<void> login({
    String? topUsername,
    bool? bSwitchAccount,
    var userSwitchedCallback,
    bool? bForceVIPLogin,
    BuildContext? context,
  }) async {
    bool dbExists = await checkDBExists(username);

    if (!dbExists) {
      // --- FIRST LOGIN FLOW ---
      var isInternetAvailable = await checkInternetAvailability();

      if (isInternetAvailable) {
        bool loginSuccess = await _serverLogin(
          username,
          password,
          bForceVIPLogin: bForceVIPLogin,
          context: context,
        );

        if (loginSuccess) {
          await SecureStorageService.instance.write(
              key: StorageStringsConstants.userDataKey,
              value: jsonEncode(_user!.toMap()));

          if (topUsername != null) {
            await SecureStorageService.instance.write(
                key: StorageStringsConstants.topUserDataKey,
                value: jsonEncode(_user!.toMap()));
          }

          // Create DB and Init Repo
          await createDB(username);

          // Show Progress Dialog
          Get.dialog(
            barrierDismissible: false,
            PopScope(
              canPop: false,
              child: Dialog(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                elevation: 0,
                backgroundColor: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.all(24),
                  constraints: const BoxConstraints(maxWidth: 400),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.1),
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: const Color.fromARGB(255, 1, 30, 124)
                              .withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.cloud_sync_rounded,
                          size: 32,
                          color: Color.fromARGB(255, 1, 30, 124),
                        ),
                      ),
                      const SizedBox(height: 24),
                      const Text(
                        "Setting Up Profile",
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        "Please wait while we fetch your data...",
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, color: Colors.grey[600]),
                      ),
                      const SizedBox(height: 30),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: const LinearProgressIndicator(
                          minHeight: 6,
                          color: Color.fromARGB(255, 1, 30, 124),
                          backgroundColor: Color.fromARGB(255, 124, 145, 212),
                        ),
                      ),
                      const SizedBox(height: 16),
                      StreamBuilder<String>(
                        // Fix: Use bang operator (!) or null check
                        stream: _dataRepository
                            ?.downloadingStatusStreamController?.stream,
                        builder: (context, snapshot) {
                          return AnimatedSwitcher(
                            duration: const Duration(milliseconds: 300),
                            child: Text(
                              snapshot.data ?? "Initializing...",
                              key: ValueKey<String>(snapshot.data ?? ""),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color.fromARGB(255, 1, 30, 124),
                              ),
                              textAlign: TextAlign.center,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          // Samee - 01/18/2026: We don't need to keep pinging the server here anymore
          // _authService.startKeepUserLoggedInScheduler();

          var dbSuccess = await _sqLiteDB!.open();

          if (dbSuccess) {
            // ✅ Tell the app (and DashboardController) the DB is ready -
            // moved here (2026-10-08) from createDB(), which fired this
            // right after constructing the SQLiteDB object but before
            // open() above had actually run, so DashboardController's
            // eager refreshCounts() raced the real database open.
            notifyListeners();

            await SecureStorageService.instance
                .write(key: username, value: password);

            if (_user != null) {
              // Fix: Use bang operator (!)
              await _dataRepository!
                  .saveDataToLocal(TableNames.users, _user!.toSQLLiteMap());
              // print("✅ Saved user ${_user!.username} to local SQLite users table");
            }

            bool isDataDownloaded = await downloadUserData(
              isEmployee: false,
              bForceVIPLogin: bForceVIPLogin,
              bSwitchAccount: bSwitchAccount,
              context: context,
            );

            if (isDataDownloaded) {
              setSyncingStateListener();
              Get.back(); // Close Dialog
              initControllers();

              // ✅ FIX: fire-and-forget, not awaited - see the other
              // _syncFCMToken() call sites in this file for why.
              _syncFCMToken();
              // ✅ FIX: see the comment on the tryAutoLogin() call site for
              // why this is called deterministically here too.
              await PushNotificationService.instance
                  .processPendingBackgroundPayloads();
              // print("First Login Success: Navigating to Dashboard");
              Get.offNamed('/dashboard');
            } else {
              Get.back();
              // ✅ FIX (2026-12-04): surface the real underlying reason
              // (which entity failed and why) instead of always showing
              // this same generic text - staff reports of this exact
              // dialog gave no way to tell where in the sync it actually
              // failed. Falls back to the old generic text if somehow
              // nothing was captured.
              final reason = _dataRepository?.lastDownloadError;
              // ✅ FIX (2026-12-04): close the connection this attempt just
              // opened before deleting the file, and actually await the
              // delete - this call used to be both unawaited and run
              // against a still-open connection, so it silently failed to
              // clean up. Confirmed live: a failed first-time sync left a
              // genuinely orphaned, partially-populated DB behind (e.g.
              // thousands of diary rows but zero correspondences/contacts/
              // classes, and no sync-cursor rows at all). The next login
              // attempt then saw dbExists=true for that leftover file and
              // silently took the returning-user path straight to the
              // dashboard with that gap, instead of a clean, visible retry.
              await _sqLiteDB?.close();
              await SQLiteDB.deleteDatabase(username);
              _showErrorDialog(
                "Initialization failed",
                "We couldn't finish setting up your account. Please check "
                    "your internet connection and try again.",
                details: reason,
              );
            }
          } else {
            Get.back();
            _showErrorDialog(
                "Database Error", "Could not create local database.");
          }
        } else if (_authService.lastLoginFailureReason ==
            LoginFailureReason.verificationRequired) {
          // OTP new-device gate: password was correct, this device just
          // isn't trusted yet - send the user to verify via Firebase Phone
          // Auth instead of showing a misleading "invalid credentials"
          // error. Re-entering login() after verification succeeds takes
          // this exact same first-login-flow branch again, now succeeding
          // normally since the device will be trusted by then. GetX
          // navigation (Get.to) doesn't need a BuildContext, same as the
          // Get.dialog()/Get.offNamed() calls already used throughout this
          // method.
          await Get.to(() => OtpVerificationScreen(
                username: username,
                userId: _authService.pendingVerificationUserId!,
                deviceId: _authService.pendingVerificationDeviceId!,
              ));
        } else {
          // Invalid credentials - createDB() was never reached on this
          // attempt (only happens inside the loginSuccess branch above),
          // so there's no live connection to close first, but still worth
          // awaiting for consistency with the fix above.
          await SQLiteDB.deleteDatabase(username);
        }
      } else {
        // ✅ FIX (2026-12-07): removed the dialog here too (Samee's call,
        // same reasoning as the returning-user flow above) - but this path
        // never calls _serverLogin(), so lastLoginFailureReason/
        // lastLoginErrorDetail would otherwise be left stale from whatever
        // the previous login attempt set (or LoginFailureReason.none on a
        // fresh app session), and login.dart's inline message picks its
        // text based on exactly that value. Set explicitly here so the
        // inline message is correct regardless of prior state.
        _authService.lastLoginFailureReason = LoginFailureReason.networkError;
        _authService.lastLoginErrorDetail =
            "No internet connection detected on this device.";
      }
    } else {
      // --- RETURNING USER FLOW ---
      String? storedPwd =
          await SecureStorageService.instance.read(key: username);
      bool checkPassword = storedPwd != null && storedPwd == password;
      bool haveFreshUser = false;
      // print("DB exists for $username. Stored password ${storedPwd != null ? "found to be $storedPwd" : "not found"}. Password match: $checkPassword");

      // ✅ FIX (2026-11-29): a missing or mismatched cached password used to
      // be treated as "something went wrong, wipe local data" immediately -
      // but no cached password is now the NORMAL state right after an
      // ordinary Logout, which deliberately clears just the cached password
      // (see logoutOrExit()) so it doesn't sit in secure storage forever on
      // a shared device, while deliberately leaving the local database alone
      // (that's what Reset App Data is for, not Logout). So verify whatever
      // was just typed against the server instead of assuming corruption -
      // only a password the server actually rejects is a real error now,
      // and this branch never touches the local DB.
      if (!checkPassword && password.isNotEmpty) {
        haveFreshUser = await _serverLogin(username, password);
        checkPassword = haveFreshUser;
        if (checkPassword) storedPwd = password;
      }

      if (!checkPassword) {
        // ✅ FIX (2026-12-07): used to also show a dialog here (Connection
        // Error/Invalid Credentials) - Samee's call, that's redundant now
        // that login.dart's own inline red error text (driven by the same
        // getUser==null check after this method returns) already shows the
        // equivalent message with a "Copy Error Details" link. Leaving this
        // branch empty just lets checkPassword stay false and falls
        // through to that inline handling instead of popping a second,
        // duplicate alert on top of it.
      } else {
        await createDB(username);
        var dbSuccess = await _sqLiteDB!.open();

        if (dbSuccess) {
          // ✅ One-time cleanup (2026-11-13): removes any duplicate diary
          // rows left over from before the id-alignment fix (see
          // DataRepository.dedupeDuplicateDiaries() for the full reasoning).
          // Guarded per-username so it only ever runs once per device per
          // account, not on every login. Fire-and-forget - it's a fast,
          // local-only SQLite operation, no reason to block login on it.
          () async {
            final prefs = await SharedPreferences.getInstance();
            final dedupeKey = 'dedupe_diaries_v1_$username';
            if (prefs.getBool(dedupeKey) != true) {
              final deleted = await _dataRepository!.dedupeDuplicateDiaries();
              print(
                  "dedupeDuplicateDiaries(): removed $deleted stale duplicate diary row(s) for $username");
              await prefs.setBool(dedupeKey, true);
            }
          }();

          // Re-cache the password now that it's confirmed - a harmless
          // rewrite on the fast local-match path (already cached), and the
          // only place it gets cached again on the fresh server-verified
          // path above (e.g. right after a Logout).
          await SecureStorageService.instance
              .write(key: username, value: storedPwd!);

          // Fix: Use bang operator (!)
          DataSyncService.instance.startSyncScheduler(
              _dataRepository!, _sqLiteDB!, _authService, username, storedPwd);
          setSyncingStateListener();

          initControllers();

          // Prefer a fresh profile from the server (picks up class
          // transfers, fee-defaulter status, etc.) so the topic healer
          // below has current data; fall back to the local cache offline.
          // Skip the extra round-trip if the server check above already
          // got us a fresh profile.
          if (!haveFreshUser) {
            haveFreshUser = await _serverLogin(username, storedPwd);
          }
          if (haveFreshUser && _user != null) {
            await _dataRepository!
                .saveDataToLocal(TableNames.users, _user!.toSQLLiteMap());
            await SecureStorageService.instance.write(
                key: StorageStringsConstants.userDataKey,
                value: jsonEncode(_user!.toMap()));

            _syncFCMToken();
            // ✅ FIX: see the comment on the tryAutoLogin() call site for
            // why this is called deterministically here too.
            await PushNotificationService.instance
                .processPendingBackgroundPayloads();
            // print("Returning Login Success (fresh): Navigating to Dashboard");
            Get.offNamed('/dashboard');
          } else if (_authService.lastLoginFailureReason ==
              LoginFailureReason.verificationRequired) {
            // OTP new-device gate: this device's trust was revoked (e.g. by
            // an admin) since the last successful login here - don't
            // silently fall back to the stale local cache below as if this
            // were just a network blip; the user genuinely needs to
            // re-verify.
            await Get.to(() => OtpVerificationScreen(
                  username: username,
                  userId: _authService.pendingVerificationUserId!,
                  deviceId: _authService.pendingVerificationDeviceId!,
                ));
          } else {
            // print("Server unreachable. Falling back to local cache...");
            var strUserData = await _dataRepository!.getUsers(userName: username);
            if (strUserData.isNotEmpty) {
              _user = UserModel.fromSQLiteMap(strUserData.toList().first);
              await SecureStorageService.instance.write(
                  key: StorageStringsConstants.userDataKey,
                  value: jsonEncode(_user!.toMap()));

              _syncFCMToken();
              // ✅ FIX: see the comment on the tryAutoLogin() call site for
              // why this is called deterministically here too.
              await PushNotificationService.instance
                  .processPendingBackgroundPayloads();
              // print("Returning Login Success (cached): Navigating to Dashboard");
              Get.offNamed('/dashboard');
            } else {
              print("Returning login failed: no fresh or cached user data.");
              _showErrorDialog("Login Error",
                  "Unable to load your profile. Please check your connection and try again.");
            }
          }
        } else {
          _showErrorDialog(
              "Database Error", "Error initializing local database.");
        }
      }
    }
  }

  // ✅ FIX (2026-12-04): `details`, when provided, is the real technical
  // cause (e.g. which entity failed and the underlying exception) - too
  // noisy to show as the dialog's main text (confirmed live: a raw
  // ClientException/URI is an unreadable wall of text to a non-technical
  // user), but still worth making available on request so a user can
  // actually share something useful when reporting a problem, instead of
  // requiring physical device access to pull logs.
  void _showErrorDialog(String title, String content, {String? details}) {
    Get.defaultDialog(
      title: title,
      middleText: content,
      confirm: ElevatedButton(
        onPressed: () => Get.back(),
        child: const Text("OK"),
      ),
      cancel: details == null
          ? null
          : TextButton(
              onPressed: () {
                // ✅ FIX (2026-12-04): was also calling Get.snackbar() here
                // for an in-app "Copied" confirmation - that left GetX's
                // SnackbarController in a broken state (confirmed live:
                // LateInitializationError on its internal _controller),
                // which then poisoned every later Get.back() call app-wide
                // (Get.back() always tries to close any current snackbar
                // first) - including this same dialog's own OK button,
                // which stopped responding entirely. The OS already shows
                // its own "copied to clipboard" toast natively on modern
                // Android, so this was redundant as well as broken.
                Clipboard.setData(ClipboardData(text: details));
              },
              child: const Text("Copy Error Details"),
            ),
    );
  }

  Future<bool> checkDBExists(String dbName) async =>
      await SQLiteDB.databaseExists(dbName);

  Future<String> deleteDBFileIfExists(String dbName) async =>
      await SQLiteDB.deleteDBFileIfExists(dbName);

  Future<bool> _serverLogin(String username, String password,
      {bool? bForceVIPLogin, BuildContext? context}) async {
    // OTP new-device gate: every real interactive login identifies itself
    // as the mobile app so the backend can apply the device-trust check -
    // see auth_service.dart's login() comment for why this is safe to send
    // unconditionally (the Vue app/admin panel simply never call this).
    final deviceId = await _getOrCreatePersistentDeviceId();
    _user = await _authService.login(username, password, deviceId: deviceId);
    bool isLoggedIn = _user != null ? true : false;
    // Phase 2 (v9 security): persisted per-username, same pattern as the
    // cached password below it - every real login (first-time and
    // returning-user) funnels through this one method.
    if (isLoggedIn && _authService.refreshToken != null) {
      await SecureStorageService.instance.write(
        key: StorageStringsConstants.refreshTokenKey(username),
        value: _authService.refreshToken!,
      );
    }
    return isLoggedIn;
  }

  initControllers() {}

  Future<void> createDB(String dbName) async {
    // ✅ FIX (2026-11-25): always close any existing connection first,
    // regardless of caller. This used to be conditional on a `bClose`
    // param (true only when `topUsername != null`, i.e. an explicit
    // account-switch) - but a normal interactive login (login.dart's
    // button handler) never passes topUsername at all, so a *retry* after
    // a failed first attempt in the same app session (e.g. the
    // "Credentials not found" flow, which constructs _sqLiteDB via its own
    // code path before this) skipped closing it. The abandoned-but-never-
    // closed connection could then interact badly with sqflite's own
    // per-path connection handling once the file was deleted and reopened
    // moments later - confirmed live, a fresh "successful" login's file
    // descriptors pointed at an already-unlinked inode. _sqLiteDB?.close()
    // is a safe no-op when there's genuinely nothing open yet (e.g.
    // tryAutoLogin() on a cold start), so there's no cost to always doing
    // it.
    await _sqLiteDB?.close();
    _sqLiteDB = SQLiteDB(dbName);

    // Initialize repository
    _dataRepository = DataRepository(_sqLiteDB!);

    // Fix: Use bang operator (!) because we just assigned it
    _dataRepository!.downloadingStatusStreamController ??=
        StreamController<String>()..add("Initializing..");
  }

  setSyncingStateListener() {
    syncStateStreamSubs =
        DataSyncService.instance.stateStream.listen((syncState) {
      if (syncState.name != lastSyncState.name &&
          syncState == SyncState.syncing) {
        final currentRoute = Get.currentRoute;
        if (currentRoute.contains('/ColorDetail')) {
          return;
        }

        // ✅ REMOVED (2026-10-10): the try/catch fix from 2026-10-08 (around
        // the same "No Overlay widget found" issue this listener can hit
        // before navigation to /dashboard completes) turned out to be
        // insufficient, same as the equivalent fix in
        // push_notification_service.dart - Get.snackbar() only *queues*
        // the job, the actual Overlay-dependent work happens later inside
        // GetX's own queue processing, outside this try/catch's scope.
        // Confirmed via a real freeze today (2026-10-10) on the same bug
        // class elsewhere. Removing this cosmetic "syncing..." toast
        // entirely rather than relying on timing luck - sync still runs
        // and completes normally without it.
      }
      lastSyncState = syncState;
    });
  }

  Future<bool> downloadUserData({
    required bool isEmployee,
    bool? bForceVIPLogin,
    bool? bSwitchAccount,
    BuildContext? context,
  }) async {
    // Fix: Use bang operator (!)
    return (await _dataRepository!.downloadAllData(
      isEmployee: isEmployee,
      cookies: _authService.cookieValue,
      init: true,
      bForceVIPLogin: bForceVIPLogin,
      bSwitchAccount: bSwitchAccount,
      context: context,
      userId: _authService.userId,
      accessToken: _authService.accessToken,
    ));
  }

  Map<String, String> getAuthHeaderForImages() {
    return _authService.getAuthHeader();
  }

  refreshCookies() async {
    await _authService.login(username, password);
  }

  getCookies() {
    return _authService.cookieValue;
  }

  void logoutOrExit() async {
    try {
      // ✅ 1. Get the current token before deleting it
      String? token = await FirebaseMessaging.instance.getToken();
      // print("logoutOrExit(): Current FCM token: $token");

      if (token != null) {
        // ✅ 2. Tell YOUR backend to delete this token from `user_fcm_tokens`
        // Note: Implement this API call in your AuthService or DataRepository
        await _dataRepository!.removeDeviceTokenFromServer(
          fcmToken: token,
          userId: _user!.id,
          authService: _authService,
        );
      }

      // ✅ 3. Burn the Firebase Token locally (This auto-drops topic subscriptions on Google's end!)
      await FirebaseMessaging.instance.deleteToken();
    } catch (e) {
      print("Error deleting FCM token: $e");
    }

    // 4. Proceed with normal logout cleanup
    // ✅ FIX (2026-11-29): this used to only remove the "who to auto-login
    // as" pointer (userDataKey), leaving this account's cached password and
    // refresh token in secure storage forever - confirmed live, both
    // persisted indefinitely across normal logout/login cycles for
    // different accounts on the same device. Logout is deliberately NOT
    // touching the local database here (that's Reset App Data's job, in
    // settings.dart) - only the credentials that let this account's session
    // be silently resumed.
    if (username.isNotEmpty) {
      await SecureStorageService.instance.delete(key: username);
      await SecureStorageService.instance
          .delete(key: StorageStringsConstants.refreshTokenKey(username));
    }
    _user = null;
    await _sqLiteDB?.close();
    syncStateStreamSubs?.cancel();
    DataSyncService.instance.dispose();
    removeLoggedInUser();
    removeLoggedInTopUser();
  }

  Future<UserModel?> getUserDetailsByTopLoggedInUser() async {
    UserModel? user;
    var topLoggedInUser = await getLoggedInTopUser();
    // Fix: Use bang operator (!)
    var strUserData =
        await _dataRepository!.getUsers(userName: topLoggedInUser.username);

    if (strUserData.isNotEmpty) {
      user = UserModel.fromSQLiteMap(strUserData.toList().first);
    }
    return user;
  }

  Future<bool> saveSettings(UserModel user) async {
    Map<String, dynamic> userMap = Map<String, dynamic>();
    var userId = user.id;
    userMap = {
      'firstName': user.firstname,
      'lastName': user.lastname,
      'emailAddress': user.email,
    };

    // Fix: Use bang operator (!)
    await _dataRepository!.updateDataToLocal(
        TableNames.users, userMap, "id=?", [userId.toString()]);

    userMap.remove("bLocal");
    userMap["id"] = userId;
    userMap["username"] = user.username;
    userMap["role"] = user.role;

    var request =
        "${APIStrings.postUser}${PostAPIQueueModel.requestSeparator}${jsonEncode(user.toMap())}";

    // Fix: Use bang operator (!)
    var postQueueItem = _dataRepository!.composeQueueItem(
        entityName: PostAPIEntityNames.user,
        action: PostAPIActions.saveUser,
        request: request,
        localEntityId: int.parse(userId),
        serverEntityId: null,
        bCompleted: false);

    // Fix: Use bang operator (!)
    await _dataRepository!
        .saveDataToLocal(TableNames.postApiQueue, postQueueItem.toMap());

    return true;
  }

  _setState() {
    notifyListeners();
  }

  Future<UserModel?> getUserByUsername(String username) async {
    UserModel? user;
    // Fix: Use bang operator (!)
    var strUserData = await _dataRepository!.getUsers(
      userName: username,
    );
    if (strUserData.isNotEmpty) {
      user = UserModel.fromSQLiteMap(strUserData.toList().first);
    }
    return user;
  }

  updateUserDataFetchDownloadStatus(bool bEmployee) {
    // Fix: Use bang operator (!) or safe call
    _dataRepository?.rawQuery(
        "update ${TableNames.userDataFetchDownloads} set status = 1 where status = 0");
  }

  runDataSync({int? postAPIQueueId, Function? callback}) async {
    // Fix: Use bang operator (!)
    await DataSyncService.instance.startSyncScheduler(
      _dataRepository!,
      _sqLiteDB!,
      _authService,
      username,
      password,
      postAPIQueueId: postAPIQueueId,
      callback: callback,
    );
  }

  // --- ADD THIS TO LoginController ---

  Future<void> manualSync(BuildContext context,
      {Set<FetchAction>? onlyEntities}) async {
    if (_isSyncCooldown) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text("Please wait 1 minute before refreshing again."),
            duration: Duration(seconds: 2)),
      );
      return;
    }

    if (_user == null) return;

    _isSyncCooldown = true;
    notifyListeners();
    Timer(const Duration(seconds: 60), () {
      _isSyncCooldown = false;
      notifyListeners();
    });

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text("Syncing data with server..."),
          duration: Duration(seconds: 2)),
    );

    try {
      String? pwd = password;
      if (pwd.isEmpty) {
        pwd = await SecureStorageService.instance.read(key: _user!.username!);
      }
      if (pwd == null) throw Exception("Credentials not found");

      // ==========================================
      // ✅ NEW: SILENTLY REFRESH THE USER PROFILE
      // ==========================================
      UserModel? freshUser = await _authService.login(_user!.username!, pwd,
          deviceId: await _getOrCreatePersistentDeviceId());
      if (freshUser != null) {
        _user = freshUser; // Overwrite RAM
        // Overwrite Local DB
        await _dataRepository!
            .saveDataToLocal(TableNames.users, freshUser.toSQLLiteMap());
        // Overwrite Secure Storage
        await SecureStorageService.instance.write(
            key: StorageStringsConstants.userDataKey,
            value: jsonEncode(freshUser.toMap()));
        // Phase 2 (v9 security): persist this login's refresh token too -
        // otherwise syncData() (called a few lines below via
        // startSyncScheduler) would read back the now-stale previously
        // stored one instead of the one this very login just issued.
        if (_authService.refreshToken != null) {
          await SecureStorageService.instance.write(
            key: StorageStringsConstants.refreshTokenKey(_user!.username!),
            value: _authService.refreshToken!,
          );
        }

        // 🚀 Run the Smart Topic Healer with the new data!
        _syncFCMToken();
        notifyListeners(); // Updates the UI Dashboard Dropdown!
      }

      // ✅ FIX: catch any payload still sitting in the queue before the
      // regular incremental sync below runs, as a safety net alongside the
      // login-time call (see tryAutoLogin()'s comment) - harmless if
      // there's nothing queued.
      await PushNotificationService.instance.processPendingBackgroundPayloads();

      // Proceed with the standard data sync
      await DataSyncService.instance.startSyncScheduler(
        _dataRepository!,
        _sqLiteDB!,
        _authService,
        _user!.username!,
        pwd,
        onlyEntities: onlyEntities,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text("Sync complete!"),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 2)),
        );
      }
    } catch (e) {
      print("Manual Sync Error: $e");
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text("Sync failed: $e"), backgroundColor: Colors.red));
      }
    }
  }

  // --- ADD THIS TO LoginController ---

  // Attempt to log in automatically using stored credentials
  Future<bool> tryAutoLogin() async {
    try {
      // print("Attempting Auto-Login...");

      // 1. Read stored User Data JSON
      String? userJson = await SecureStorageService.instance
          .read(key: StorageStringsConstants.userDataKey);
      if (userJson == null) {
        print("Auto-Login: No user data found.");
        return false;
      }

      // 2. Reconstruct User Object
      _user = UserModel.fromMap(jsonDecode(userJson));
      if (_user == null || _user!.username == null) return false;

      // 3. Read Stored Password (needed for Sync Service authentication)
      String? storedPwd =
          await SecureStorageService.instance.read(key: _user!.username!);
      if (storedPwd == null) {
        print("Auto-Login: No password found for ${_user!.username}.");
        // ✅ FIX: this used to fail completely silently - the login screen
        // would just appear with no explanation, which a teacher reported
        // as the app "logging her out automatically." We had a cached
        // profile for this user (unlike the plain "nothing stored" case
        // above), so losing just the password here means secure storage
        // genuinely lost data it had before, not a normal first launch.
        pendingAutoLoginFailureMessage =
            "You were logged out because your saved login could not be found. Please log in again.";
        return false;
      }

      // 4. Restore State in Controller
      username = _user!.username!;
      password = storedPwd;

      // 5. Initialize Database & Repository
      await createDB(username);

      var dbSuccess = await _sqLiteDB!.open();
      if (!dbSuccess) {
        print("Auto-Login: Failed to open database.");
        return false;
      }

      // 6. Initialize Repo & Sync Service
      // We start the scheduler immediately so data stays fresh
      /*
      DataSyncService.instance.startSyncScheduler(
        _dataRepository!,
        _sqLiteDB!,
        _authService,
        username,
        password,
      );

      setSyncingStateListener();
*/
      // 7. Try to refresh the profile from the server (picks up class
      // transfers, fee-defaulter status, etc. before the topic healer
      // runs); silently keep the cached copy already loaded above if
      // the device is offline or the server is unreachable.
      UserModel? freshUser = await _authService.login(username, storedPwd,
          deviceId: await _getOrCreatePersistentDeviceId());
      if (freshUser != null) {
        _user = freshUser;
        await _dataRepository!
            .saveDataToLocal(TableNames.users, freshUser.toSQLLiteMap());
        await SecureStorageService.instance.write(
            key: StorageStringsConstants.userDataKey,
            value: jsonEncode(freshUser.toMap()));
        if (_authService.refreshToken != null) {
          await SecureStorageService.instance.write(
            key: StorageStringsConstants.refreshTokenKey(username),
            value: _authService.refreshToken!,
          );
        }
      } else if (_authService.lastLoginFailureReason ==
          LoginFailureReason.invalidCredentials) {
        // Phase 2 (v9 security, gap #9 fix): the server reached us and
        // genuinely rejected this cached password (e.g. changed via the
        // web admin panel or support) - unlike a network failure, running
        // on indefinitely with the stale cached session is wrong here.
        // Force the normal login screen instead of silently continuing.
        print(
            "Auto-Login: cached credentials were rejected by the server - logging out.");
        removeLoggedInUser();
        removeUserStorageData(username);
        await SecureStorageService.instance
            .delete(key: StorageStringsConstants.refreshTokenKey(username));
        pendingAutoLoginFailureMessage =
            "You were logged out because your password was changed. Please log in again.";
        await _sqLiteDB?.close();
        return false;
      }
      // Any other failure reason (networkError, or none if login() threw
      // before setting one) falls through exactly as before - keep running
      // on the cached copy already loaded in step 2.

      // 8. Restore Authentication State
      // Important: Ensure AuthService has the token/cookie so API calls work
      _authService.setCredentials(
        userId: _user!.id,
        accessToken: _user!.accessToken,
        cookie: "", // Cookies might be stale, but Token is what matters now
      );

      _syncFCMToken();

      // ✅ FIX: deterministically drain any payloads a push queued while the
      // app was fully closed, instead of relying solely on main.dart's
      // _checkColdStartDirtyFlag() polling loop (up to 10s, once a second).
      // That poll has no fallback within the same session if auto-login/DB
      // init takes longer than its window - the flag stays set for "next
      // time," but "next time" means the next full close+reopen, not
      // anything later in this session. This runs from SplashScreen (which
      // calls tryAutoLogin() on every cold start), right after login/DB
      // state is confirmed ready, so there's no timing window to lose.
      await PushNotificationService.instance.processPendingBackgroundPayloads();
      // print("✅ Auto-Login Successful for ${username}");
      return true;
    } catch (e, stackTrace) {
      print("❌ Auto-Login Error: $e, stackTrace: $stackTrace");
      return false;
    }
  }

  // clearAllData: Wipes DB, Storage, and resets State
  Future<void> clearAllData(BuildContext context) async {
    try {
      // 1. Stop Sync
      DataSyncService.instance.dispose();

      // 2. Close DB
      await _sqLiteDB?.close();

      // 3. Delete DB File
      if (username.isNotEmpty) {
        await SQLiteDB.deleteDatabase(username);
      }

      // 4. Clear Secure Storage
      // ✅ FIX: deleteAll() used to wipe _deviceInstallIdKey along with
      // everything else, even though that key identifies the physical
      // device/install, not the user session. Losing it here meant every
      // Reset Data regenerated a fresh device id on the same phone, so the
      // next login inserted a new user_fcm_tokens row instead of updating
      // the existing one - an orphaned row left behind every time a user
      // reset data (observed: 3 rows for one userId, same FCM token, 3
      // different device ids, after one physical phone did a normal login
      // then a Reset Data). Preserve just this one key across the wipe;
      // everything else (auth/session data) still gets cleared as intended.
      final preservedDeviceId =
          await SecureStorageService.instance.read(key: _deviceInstallIdKey);
      await SecureStorageService.instance.deleteAll();
      if (preservedDeviceId != null && preservedDeviceId.isNotEmpty) {
        await SecureStorageService.instance
            .write(key: _deviceInstallIdKey, value: preservedDeviceId);
      }

      // ✅ 1. Burn the Firebase Token so notifications stop arriving for the old user!
      try {
        await FirebaseMessaging.instance.deleteToken();
      } catch (e) {
        print("Error deleting FCM token: $e");
      }

      // 5. Reset State
      _user = null;
      username = "";
      password = "";
      _dataRepository = null;
      _sqLiteDB = null;

      print("⚠️ App Data Wiped Successfully");

      // 6. Navigate to Login (Remove all history)
      if (context.mounted) {
        Navigator.of(context)
            .pushNamedAndRemoveUntil('/login', (route) => false);
      }
    } catch (e) {
      print("Error clearing data: $e");
    }
  }

  // --- FCM TOKEN & SMART TOPIC HELPER ---
  // ✅ FIX: every call site below fires this without awaiting it. It used
  // to be awaited before navigating to the dashboard, which worked fine on
  // the emulator and for accounts with a quick sync, but a wide-scope
  // coordinator account (52 classes, ~5min total sync) failed to register
  // any device token on two different real phones even though login
  // completed normally - getDeviceToken()'s 10s timeout (added to stop
  // login hanging forever on an unreachable Play Services) was apparently
  // being hit by a real device needing longer to re-establish its FCM
  // connection after that long a sync, while the always-awake emulator
  // (direct host network, no battery/doze interference) didn't hit the
  // same delay. Nothing downstream of any call site depends on this
  // having finished, so there's no reason to block login on it - this
  // function's own try/catch already handles any failure gracefully, and
  // letting it run in the background removes the need for login to ever
  // wait on a slow/flaky FCM connection at all.
  Future<void> _syncFCMToken() async {
    try {
      if (_user != null && _dataRepository != null) {
        // 1. Update the Device Token on the Server
        String? fcmToken =
            await PushNotificationService.instance.getDeviceToken();
        if (fcmToken != null) {
          String deviceId = await _getOrCreatePersistentDeviceId();

          await _dataRepository!.updateDeviceToken(
            fcmToken: fcmToken,
            userId: _user!.id,
            deviceId: deviceId,
            authService: _authService,
          );
        }

        // ==========================================
        // ✅ 2. THE SMART DIFFERENCE ALGORITHM
        // ==========================================
        final prefs = await SharedPreferences.getInstance();

        // A. Get Old Topics as a Set
        Set<String> oldTopics =
            (prefs.getStringList('subscribed_topics') ?? []).toSet();

        // B. Build New Topics as a Set
        Set<String> newTopics = {'school_all'};
        if (_user!.students != null) {
          for (var s in _user!.students!) {
            if (s['class_id'] != null) newTopics.add('class_${s['class_id']}');
          }
        }

        // ==========================================
        // ✅ NEW: DYNAMIC FEE DEFAULTER ROUTING
        // ==========================================
        // fee_defaulters is deliberately kept OUT of newTopics/oldTopics
        // diffing below - see the dedicated block further down for why.
        bool shouldBeFeeDefaulter =
            _user!.role == 'parent' && _user!.isFeeDefaulter == 1;
        // ==========================================

        // C. Calculate the exact differences! (fee_defaulters excluded -
        // handled unconditionally below instead of diffed)
        Set<String> topicsToRemove = oldTopics.difference(newTopics)
          ..remove('fee_defaulters');
        Set<String> topicsToAdd = newTopics.difference(oldTopics)
          ..remove('fee_defaulters');

        // D. Execute only the changes
        // ✅ FIX: subscribeToTopic()/unsubscribeFromTopic() can hang
        // indefinitely (rather than throw) when Google Play Services is
        // unreachable. This no longer needs to be as tight as it once was -
        // _syncFCMToken() runs fire-and-forget now (see its own comment),
        // so there's no login spinner left to block, and a wide-scope
        // account can genuinely need longer than a few seconds per topic on
        // a real device. Each topic still gets its own timeout + catch so
        // one unreachable topic can't also block every other topic in the
        // same loop. The actually-persisted topic set is built up from only
        // the operations that really succeeded, not optimistically from
        // newTopics - otherwise a topic that failed/timed out here would
        // still get cached as "subscribed", and the diff above would never
        // retry it later.
        Set<String> actualTopics = Set.from(oldTopics);
        bool anyChangeSucceeded = false;

        for (String topic in topicsToRemove) {
          try {
            await FirebaseMessaging.instance
                .unsubscribeFromTopic(topic)
                .timeout(const Duration(seconds: 30));
            actualTopics.remove(topic);
            anyChangeSucceeded = true;
            // print("🔕 Auto-Heal: Unsubscribed from stale topic -> $topic");
          } catch (e) {
            print("Error unsubscribing from topic $topic: $e");
          }
        }

        for (String topic in topicsToAdd) {
          try {
            await FirebaseMessaging.instance
                .subscribeToTopic(topic)
                .timeout(const Duration(seconds: 30));
            actualTopics.add(topic);
            anyChangeSucceeded = true;
            // print("🔔 Auto-Heal: Subscribed to fresh topic -> $topic");
          } catch (e) {
            print("Error subscribing to topic $topic: $e");
          }
        }

        // ✅ FIX (2026-10-08): fee_defaulters can be changed server-side
        // without this device ever being told - Challan::receiveSingleChallan()/
        // revertSingleChallan() subscribe/unsubscribe a parent's tokens
        // directly against FCM the instant a payment is received/reverted.
        // Diffing against the local subscribed_topics cache like every other
        // topic above means that once the server removes someone, this cache
        // permanently (and incorrectly) believes they're still subscribed -
        // so if they become a defaulter again later, the diff sees no change
        // needed and never re-subscribes them. subscribeToTopic()/
        // unsubscribeFromTopic() are idempotent, so call the correct one
        // unconditionally instead of diffing: a no-op in the common case
        // (already correct), but self-heals whenever the server and this
        // device's cache have drifted.
        try {
          if (shouldBeFeeDefaulter) {
            await FirebaseMessaging.instance
                .subscribeToTopic('fee_defaulters')
                .timeout(const Duration(seconds: 30));
            actualTopics.add('fee_defaulters');
          } else {
            await FirebaseMessaging.instance
                .unsubscribeFromTopic('fee_defaulters')
                .timeout(const Duration(seconds: 30));
            actualTopics.remove('fee_defaulters');
          }
          anyChangeSucceeded = true;
        } catch (e) {
          print("Error syncing fee_defaulters topic: $e");
        }

        // E. Save the new state if anything changed
        if (anyChangeSucceeded) {
          await prefs.setStringList('subscribed_topics', actualTopics.toList());
        } else {
          // print("✅ FCM Topics are perfectly up to date.");
        }
      }
    } catch (e) {
      print("Error syncing FCM token/topics: $e");
    }
  }

  // Android's device_info_plus `.id` is actually the OS build ID (e.g.
  // "SQ1D.220205.004"), which changes on every OS update - not a stable
  // per-device identifier. Using it as deviceId meant updateDeviceToken()'s
  // upsert never matched an existing row for a returning device, so
  // user_fcm_tokens accumulated a new row per OS update/reinstall instead of
  // updating one. Generate a UUID once and persist it instead, for both
  // platforms, so the same install is recognized as the same device.
  static const String _deviceInstallIdKey = 'device_install_id';

  Future<String> _getOrCreatePersistentDeviceId() async {
    const storageKey = _deviceInstallIdKey;
    try {
      String? existing =
          await SecureStorageService.instance.read(key: storageKey);
      if (existing != null && existing.isNotEmpty) return existing;

      final random = Random.secure();
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 0x0F) | 0x40; // UUID v4 version bits
      bytes[8] = (bytes[8] & 0x3F) | 0x80; // UUID v4 variant bits
      final hex =
          bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final uuid = '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
          '${hex.substring(20)}';

      await SecureStorageService.instance.write(key: storageKey, value: uuid);
      return uuid;
    } catch (e) {
      print("Error generating persistent device id: $e");
      return "unknown";
    }
  }
}
