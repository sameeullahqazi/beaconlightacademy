import 'package:bla_flutter_app/constants/table_names_strings.dart';
import 'package:bla_flutter_app/controllers/dashboard_controller.dart';
import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:bla_flutter_app/models/correspondence_model.dart';
import 'package:bla_flutter_app/models/diary_model.dart';
import 'package:bla_flutter_app/screens/correspondence_details.dart';
import 'package:bla_flutter_app/screens/diary_details.dart';
import 'package:bla_flutter_app/screens/report_cards_list.dart';
import 'package:bla_flutter_app/services/data_sync_service.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_app_badger/flutter_app_badger.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';
import 'package:bla_flutter_app/utils/helpers.dart';
import 'dart:convert';

// ✅ NEW (2026-10-10): a real OS-level notification, replacing the
// GetX in-app toast removed earlier the same day (see the comment on
// the old call site further down for why - Get.snackbar() could freeze
// the whole app). HIGH importance explicitly, instead of leaving this
// to Firebase's own fallback channel (which defaults to DEFAULT
// importance and gets silently filed under Android's "Silent" category
// - confirmed via dumpsys during the same QA pass that this, not a
// delivery failure, was why background/terminated notifications looked
// "missing" all along). Firebase's own auto-display (background/
// terminated) is pointed at this same channel via the
// default_notification_channel_id meta-data in AndroidManifest.xml, so
// both paths get the same prominence - this .show() call here only
// covers foreground, which Firebase never auto-displays for by design.
const String _highPriorityChannelId = 'bla_connect_high_importance';
const AndroidNotificationChannel _highPriorityChannel = AndroidNotificationChannel(
  _highPriorityChannelId,
  'Important Updates',
  description: 'Diary, correspondence, and fee notices',
  importance: Importance.max,
);
final FlutterLocalNotificationsPlugin _localNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

// Stable per-message notification ID so multiple notifications stack in
// the tray instead of overwriting each other (flutter_local_notifications
// requires an int id). Falls back to the current time if neither id field
// is present/parseable, rather than letting everything collide on id 0.
int _notificationIdFor(Map<String, dynamic> data) {
  final raw = data['diaryId'] ?? data['correspondenceId'];
  final parsed = int.tryParse(raw?.toString() ?? '');
  return parsed ?? DateTime.now().millisecondsSinceEpoch.remainder(100000);
}

// Serializes read-modify-write access to the pending_payloads /
// app_icon_badge_count SharedPreferences keys. Background messages can
// arrive milliseconds apart (observed: 3 within 41ms), and without this
// lock, two concurrent handler invocations could both read the same
// starting list before either writes it back - whichever writes last
// silently discards the other's addition (a lost-update race). Top-level
// so it's shared by every invocation of the background handler below.
final _pendingPayloadsLock = Lock();

// Queues a payload into pending_payloads and sets the pending_background_sync
// dirty flag, same as the background handler below - shared so the
// foreground listener can defer a message to the same already-robust
// "process once the app is ready" machinery (_checkColdStartDirtyFlag() /
// processPendingBackgroundPayloads() in main.dart) instead of attempting a
// direct save that needs Get.context before it may actually be available.
Future<void> _queuePendingPayload(Map<String, dynamic> data) async {
  await _pendingPayloadsLock.synchronized(() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('pending_background_sync', true);

    // This can run from the background isolate/engine, whose
    // SharedPreferences cache can be stale relative to the main isolate's
    // (e.g. right after the main isolate clears pending_payloads once it
    // finishes processing them). Without reloading first, this could append
    // onto an already-processed list and cause the same message to be
    // handled - and its unread counter incremented - more than once.
    await prefs.reload();

    // ✅ NEW: Queue the payload as a JSON string so the main app can process it when it wakes up!
    List<String> pendingPayloads =
        prefs.getStringList('pending_payloads') ?? [];
    pendingPayloads.add(jsonEncode(data));
    await prefs.setStringList('pending_payloads', pendingPayloads);

    // Optimistic +1 on the OS icon badge: this isolate has no live DB/Provider
    // access to compute the true unread total, so we bump a persisted counter
    // instead. DashboardController.refreshCounts() resyncs this to the real
    // count the next time the app is opened, synced, or gets a foreground push.
    try {
      final next = (prefs.getInt('app_icon_badge_count') ?? 0) + 1;
      await prefs.setInt('app_icon_badge_count', next);
      await FlutterAppBadger.updateBadgeCount(next);
    } catch (e) {
      print("Error bumping app icon badge in background: $e");
    }
  });
}

// 1. Top-level background handler (MUST be outside any class)
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  print("Handling a background message: ${message.messageId}");
  await _queuePendingPayload(message.data);
}

class PushNotificationService {
  static final PushNotificationService instance = PushNotificationService._();
  PushNotificationService._();

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;

  // --- INITIALIZE LISTENERS ---
  Future<void> initialize() async {
    // ✅ NEW (2026-10-10): create the high-importance channel and
    // initialize the local notifications plugin before anything can try
    // to use it. Reuses the app's existing launcher icon as the small
    // icon - not a proper white/transparent silhouette (Android's
    // recommended format), but functional; a dedicated notification icon
    // asset is a separate, optional cosmetic follow-up, not a blocker.
    await _localNotificationsPlugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_highPriorityChannel);
    await _localNotificationsPlugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (details) {
        final payload = details.payload;
        if (payload != null && payload.isNotEmpty) {
          _handleNotificationTap(jsonDecode(payload));
        }
      },
    );

    // Register the background handler
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    // 1. FOREGROUND LISTENER
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      print(
          '🔥 Got a message whilst in the foreground! ${message.messageId}, type: ${message.data['type']}, data: ${message.data}');

      // ✅ Intercept and save the payload instantly - but only if the widget
      // tree is actually up. onMessage's listener is attached in main()
      // before runApp() (so Firebase can start delivering messages right
      // away), so a message landing in that brief window would otherwise
      // hit Get.context! with nothing registered yet and throw
      // (observed: "Error saving correspondence locally: Null check
      // operator used on a null value" during cold start). Defer to the
      // same pending_payloads queue + dirty flag the background handler
      // uses, which _checkColdStartDirtyFlag() in main.dart already
      // reliably drains once the app finishes booting.
      if (Get.context == null) {
        await _queuePendingPayload(message.data);
      } else if (message.data['type'] == 'diary_new') {
        await _saveDiaryLocally(message.data);
        // ✅ FIX (2026-11-29): this save-on-arrival path only ever existed
        // to persist the data - nothing told an already-open Diary list to
        // reload, unlike _handleNotificationTap()'s correspondence_new
        // branch, which does call this after its own save (see that
        // branch's own comment). Confirmed live: a push landing while the
        // Diary/Correspondence list was already on screen saved correctly
        // to SQLite every time, but the visible list stayed stale until a
        // manual pull-to-refresh or an unrelated sync happened to fire -
        // notifyExternalDataChange() is exactly what each list's own
        // stateStream listener (diary.dart/correspondence.dart/
        // report_cards_list.dart) is already waiting for.
        DataSyncService.instance.notifyExternalDataChange();
      } else if (message.data['type'] == 'correspondence_new') {
        await _saveCorrespondenceLocally(message.data); // uncomment when ready
        DataSyncService.instance.notifyExternalDataChange();
      } else if (message.data['type'] == 'diary_comment_new') {
        await _saveDiaryCommentLocally(message.data); // ✅ Catch the comment!
        DataSyncService.instance.notifyExternalDataChange();
      } else if (message.data['type'] == 'report_card_available') {
        await _syncReportCardListLocally(message.data);
        DataSyncService.instance.notifyExternalDataChange();
      }

      // ✅ NEW (2026-10-10): show a real OS notification instead of the
      // GetX in-app snackbar toast removed earlier today - that call
      // (Get.snackbar()) could freeze the whole app (ANR, SIGQUIT),
      // confirmed live during QA via a general-notice push landing during
      // a foreground/background transition. Get.snackbar() only *queues*
      // the job via GetX's GetQueue; the actual Overlay.of() call that can
      // throw happens later when the queue processes it, outside the
      // synchronous scope of any try/catch, so neither an
      // overlayContext-null guard nor a try/catch around the call itself
      // actually protected against it. This .show() call doesn't depend
      // on a mounted Overlay at all - Firebase never auto-displays a
      // notification while the app is in true foreground (by SDK design),
      // so without this, foreground was the one app state with no visible
      // signal at all.
      try {
        await _localNotificationsPlugin.show(
          _notificationIdFor(message.data),
          message.notification?.title ?? "New Notification",
          message.notification?.body ?? "",
          const NotificationDetails(
            android: AndroidNotificationDetails(
              _highPriorityChannelId,
              'Important Updates',
              channelDescription: 'Diary, correspondence, and fee notices',
              importance: Importance.max,
              priority: Priority.high,
            ),
          ),
          payload: jsonEncode(message.data),
        );
      } catch (e) {
        print("Error showing foreground notification: $e");
      }
    });

    // 2. BACKGROUND TAP LISTENER (App is minimized)
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      print(
          '🔥 Notification tapped from Background! ${message.messageId}, type: ${message.data['type']}, data: ${message.data}');
      _handleNotificationTap(message.data);
    });

    // 3. TERMINATED TAP LISTENER (App is fully closed)
    RemoteMessage? initialMessage = await _fcm.getInitialMessage();
    print("🔥 Initial message on cold start: $initialMessage");
    if (initialMessage != null) {
      print('🔥 App opened from Terminated state via notification tap!');

      // ✅ THE FIX: Wait for the app state to be fully ready before attempting to route
      _waitForAppReadyAndHandleTap(initialMessage.data);
    }
  }

  // ✅ NEW HELPER METHOD: Add this right below the initialize() method
  void _waitForAppReadyAndHandleTap(Map<String, dynamic> data) async {
    int retries = 0;
    bool isReady = false;

    // Wait up to 10 seconds for the LoginController and SQLite database to initialize
    while (retries < 10 && !isReady) {
      await Future.delayed(const Duration(seconds: 1));
      try {
        if (Get.context != null) {
          final loginCtrl =
              Provider.of<LoginController>(Get.context!, listen: false);
          if (loginCtrl.getUser != null &&
              loginCtrl.getDataRepository() != null) {
            isReady = true;
            _handleNotificationTap(data); // Safely trigger the routing now!
          }
        }
      } catch (_) {
        // Provider not mounted yet, keep waiting
      }
      retries++;
    }

    if (!isReady) {
      print(
          "Timeout waiting for app to be ready for terminated notification tap.");
    }
  }

  // --- ROUTING LOGIC ---
  void _handleNotificationTap(Map<String, dynamic> data) async {
    // print("Notification Tapped! Payload Data: $data");

    if (data.isEmpty) return;

    String? type = data['type'];

    if (type == 'diary_new') {
      try {
        // 1. Force the offline-first save just in case the app was in the background
        //    (If it was in the foreground, this just harmlessly overwrites the existing row)
        await _saveDiaryLocally(data);

        // 2. Fetch the newly constructed DiaryModel directly from SQLite
        final loginCtrl =
            Provider.of<LoginController>(Get.context!, listen: false);
        final repo = loginCtrl.getDataRepository();

        if (repo != null) {
          String diaryId = data['diaryId'].toString();
          final dbResult = await repo.rawQuery(
              "SELECT * FROM ${TableNames.diaries} WHERE diaryId = '$diaryId' LIMIT 1");
          // print("DB Result for Diary ID $diaryId: $dbResult");

          if (dbResult.isNotEmpty) {
            final diary = DiaryModel.fromSQLLiteMap(dbResult.first);

            // 3. Mark as read instantly (Safe Offline Mode)
            try {
              // If we have the server ID, tell the server!
              await repo.markDiaryAsRead(
                diary.diaryId,
                authService: loginCtrl.authService,
                id: diary.id.toString(),
              );
              // DiaryDetailsScreen also marks-as-read on open (for swipe
              // support) - set this locally so it doesn't redundantly fire
              // a second markDiaryAsRead call for the same diary.
              diary.bRead = 1;
            } catch (e) {
              print("Server read sync skipped: $e");
            }

            try {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            } catch (_) {}

            // ✅ NEW (2026-10-10): tell the Diary list to reload so it
            // picks up the markAsRead above - unlike the in-list tap's
            // Navigator.push(...).then((_) => _loadData()), Get.to() here
            // has no refresh-on-return of its own. See
            // DataSyncService.notifyExternalDataChange()'s comment for why.
            DataSyncService.instance.notifyExternalDataChange();

            // ✅ 4. ADD THIS: Navigate to the Details Screen!
            Get.to(() => DiaryDetailsScreen(items: [diary], initialIndex: 0));
            return;
          }
        }
      } catch (e) {
        print("Error routing to Diary Details: $e");
      }

      // Fallback: Go to dashboard if something failed
      Get.offNamedUntil('/dashboard', (route) => route.isFirst);
    } else if (type == 'correspondence_new') {
      await _saveCorrespondenceLocally(data);

      // ✅ FIX (2026-11-19): was unguarded Get.context! with no try/catch,
      // unlike every sibling branch in this function (diary_new,
      // diary_comment_new) - confirmed live crash: tapping a correspondence
      // notification from a fully terminated app (cold start) can run this
      // before GetX has attached its context yet, throwing "Null check
      // operator used on a null value" uncaught. The message itself is
      // already saved locally by _saveCorrespondenceLocally() above either
      // way - this only affects whether the tap can deep-link straight to
      // the thread, so falling back to the dashboard on failure (same
      // fallback the diary_new branch uses) loses nothing real.
      try {
        final loginCtrl =
            Provider.of<LoginController>(Get.context!, listen: false);
        final repo = loginCtrl.getDataRepository();

        if (repo != null) {
          int corrId = int.tryParse(data['correspondenceId'].toString()) ?? 0;

          // Fetch the Parent Thread to pass to the Chat Screen
          final dbResult = await repo.rawQuery(
              "SELECT * FROM ${TableNames.correspondences} WHERE id = $corrId LIMIT 1");

          if (dbResult.isNotEmpty) {
            final thread = CorrespondenceModel.fromSQLLiteMap(
                dbResult.first); // Ensure you have this factory or similar

            // 3. Mark as read instantly (Safe Offline Mode)
            try {
              // If we have the server ID, tell the server!
              await repo.markCorrespondenceAsRead(
                thread.id,
                authService: loginCtrl.authService,
              );
            } catch (e) {
              print("Server read sync skipped: $e");
            }

            try {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            } catch (_) {}

            // ✅ NEW (2026-10-10): same reasoning as the diary_new branch
            // above - Get.to() has no refresh-on-return of its own.
            DataSyncService.instance.notifyExternalDataChange();

            // ✅ NAVIGATE TO CONVERSATION
            // Note: Check your ConversationView constructor. It usually takes a model.
            Get.to(() => CorrespondenceDetailsScreen(item: thread));
            return;
          }
        }
      } catch (e) {
        print("Error routing to Correspondence Details: $e");
      }

      // Fallback: Go to dashboard if something failed
      Get.offNamedUntil('/dashboard', (route) => route.isFirst);
    } else if (type == 'diary_comment_new') {
      // ✅ NEW: ROUTE TO DIARY DETAILS ON COMMENT TAP

      try {
        // 1. Save the comment locally so it's there when the screen opens
        await _saveDiaryCommentLocally(data);

        final loginCtrl =
            Provider.of<LoginController>(Get.context!, listen: false);
        final repo = loginCtrl.getDataRepository();

        if (repo != null) {
          String diaryId = data['diaryId'].toString();

          // 2. Fetch the Parent Diary directly from SQLite
          final dbResult = await repo.rawQuery(
              "SELECT * FROM ${TableNames.diaries} WHERE diaryId = '$diaryId' LIMIT 1");

          if (dbResult.isNotEmpty) {
            final diary = DiaryModel.fromSQLLiteMap(dbResult.first);

            // 3. Mark the parent diary as read (since they are opening it)
            try {
              await repo.markDiaryAsRead(
                diary.diaryId,
                authService: loginCtrl.authService,
                id: diary.id.toString(),
              );
              // See the diary_new branch above - avoids a redundant second
              // markDiaryAsRead call when DiaryDetailsScreen opens.
              diary.bRead = 1;
            } catch (_) {}

            try {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            } catch (_) {}

            // ✅ 4. Navigate directly to the Diary Details Screen!
            Get.to(() => DiaryDetailsScreen(items: [diary], initialIndex: 0));
            return;
          } else {
            // Edge case: They tapped a comment for a diary their phone doesn't have yet!
            print("Parent diary not found locally. Triggering fallback sync.");
            loginCtrl.runDataSync();
          }
        }
      } catch (e) {
        print("Error routing to Diary Comment Details: $e");
      }

      // Fallback: If anything fails, safely drop them at the dashboard
      Get.offNamedUntil('/dashboard', (route) => route.isFirst);
    } else if (type == 'report_card_available') {
      // Unlike diary/correspondence, this push can't name a specific
      // report card to jump straight to - the class-wide "App" button
      // broadcasts to a shared topic with no per-recipient reportCardId,
      // and even the per-student Save-button push is just a nudge. So
      // this always syncs the list (if it hasn't already run via the
      // foreground/background handlers above) and opens the list screen,
      // same place a parent would land on tapping the Report Cards
      // dashboard card.
      await _syncReportCardListLocally(data);
      try {
        Provider.of<DashboardController>(Get.context!, listen: false)
            .refreshCounts();
      } catch (_) {}
      Get.to(() => const ReportCardsListScreen());
    }
  }

  // --- OFFLINE FIRST: SAVE INCOMING DATA DIRECTLY TO SQLITE ---
  Future<void> _saveDiaryLocally(Map<String, dynamic> data) async {
    try {
      final loginCtrl =
          Provider.of<LoginController>(Get.context!, listen: false);
      final repo = loginCtrl.getDataRepository();
      final user = loginCtrl.getUser;

      if (repo != null) {
        var objDiary = {
          'diaryId': data['diaryId'],
          'classId': data['classId'],
          'className': data['className'],
          'title': data['title'],
          'details': data['details'],
          'diaryType': data['diaryType'],
          'subject': data['subject'],
          'dateDue': data['dateDue'] == 'NULL' || data['dateDue'] == ''
              ? null
              : data['dateDue'],
          // ✅ FIX (2026-11-19, staff report 2026-11-18 #4): was
          // DateTime.now().toString() - the device's clock at the moment
          // the push was PROCESSED, not the diary's real posting time. A
          // delayed push (app backgrounded/killed, processed later -
          // possibly the next day) showed the diary dated "today" instead
          // of when it was actually posted, confirmed live: a diary posted
          // 17 Nov showed as 18 Nov on the parent side only (staff/web read
          // straight from the server and were unaffected). data['createdDate']
          // is the real server timestamp (see saveDiary()'s $exactServerTime),
          // sent raw in UTC - converted via utcToLocal() the same way
          // _saveCorrespondenceLocally() already does for the identical
          // UTC-payload-field pattern, below in this same file.
          'createdDate': utcToLocal(data['createdDate']),
          'attachment':
              data['attachment'] == 'NULL' ? null : data['attachment'],
          'attachment2':
              data['attachment2'] == 'NULL' ? null : data['attachment2'],
          'bRead': 0,
          'is_deleted': 0,
        };
        // ✅ NEW: Handle Global vs Class-Specific matching
        List<dynamic> matchingStudents = [];
        if (user != null &&
            user.students != null &&
            user.students!.isNotEmpty) {
          // 1. Find which of the parent's students belong to this incoming class notification
          if (data['classId'] == 'all') {
            // It's a global notice: Apply to ALL of the parent's children
            matchingStudents = user.students!;
          } else {
            if (data['diaryType'] == 'fd') {
              matchingStudents = user.students!
                  .where((s) => s['id'].toString() == data['studentId'])
                  .toList();
            } else {
              // It's class-specific: Match the exact class
              matchingStudents = user.students!
                  .where((s) => s['class_id'].toString() == data['classId'])
                  .toList();
            }
          }

          for (var student in matchingStudents) {
            // ✅ PREVENT DUPLICATES: Check if it already exists
            final existing = await repo.rawQuery(
                "SELECT diaryId FROM ${TableNames.diaries} WHERE diaryId = '${data['diaryId']}' AND studentId = '${student['id']}'");
            objDiary['studentId'] =
                student['id']; // Set the studentId for this diary entry
            // ✅ FIX (2026-11-13): the bulk-sync path's `id` for a parent/
            // student row is the server's app_users_notifications.id - the
            // server now sends this per-recipient in the push payload too
            // (see API.class.php's saveDiary()/sendNotificationChunk()/
            // retryNotificationForRecipient()/retryFailedChunk(), all fixed
            // same day). Using the REAL id here (not an invented one) means
            // a later real sync's insertOrUpdate() updates this exact row in
            // place instead of inserting a second one under a different id -
            // this was the confirmed cause of live duplicate diary rows
            // (see bug_push_delivery_confirmation_gap_2026_11_05 memory).
            // Falls back to the old invented scheme only if an older server
            // build somehow omits the field, so this never regresses to no
            // id at all.
            final realId = data['appUsersNotificationId'];
            objDiary['id'] = (realId != null && realId.toString().isNotEmpty)
                ? realId.toString()
                : '${data['diaryId']}-${student['id']}';

            if (existing.isEmpty) {
              // 2. Insert the new diary for EACH matching student
              await repo.saveDataToLocal(TableNames.diaries, objDiary);
            }
          }

          // print("✅ Diary inserted for ${matchingStudents.length} students & UI refreshed!");
        } else {
          objDiary['classId'] = data['classId']; //
          objDiary['className'] = data['className']; //
          // Mirrors the backend's own "Unique ID trick" for staff/class-
          // scoped rows (API.class.php's getAPIDiaryList():
          // CONCAT(d.id, '-', IFNULL(dc.classId, '0'))) so a push-inserted
          // row's id matches what a later bulk sync would assign for the
          // same diary+class, letting idx_diaries_unique_id correctly
          // replace rather than duplicate it.
          final rawClassId = data['classId'];
          final normalizedClassId =
              (rawClassId == null || rawClassId == 'all' || rawClassId == '')
                  ? '0'
                  : rawClassId.toString();
          objDiary['id'] = '${data['diaryId']}-$normalizedClassId';
          await repo.saveDataToLocal(TableNames.diaries, objDiary);
          // print("✅ Diary inserted for staff & UI refreshed!");
        }
        // ✅ FIX (2026-11-13): REMOVED the serverTimestamp advance that used
        // to be here. Advancing the cursor from a single arriving push's own
        // timestamp asserts "everything up to this point is synced", when it
        // only proves "this one item arrived" - any earlier diary a push
        // missed (silently dropped by FCM/the OS, app not running, etc.)
        // would then be permanently stranded, since the real sync's
        // `d.modified > cursor` can never look behind a cursor that's
        // already past it. The cursor now only ever advances from a real
        // bulk sync (login, the manual Refresh button, or the new real
        // pull-to-refresh sync) - see
        // bug_push_delivery_confirmation_gap_2026_11_05 memory for the full
        // reasoning and the confirmed-live duplicate-row bug this (plus the
        // id fix above) resolves.

        // ✅ 4. Force UI refresh WITH A DELAY so SQLite can finish writing!
        Future.delayed(const Duration(milliseconds: 500), () {
          try {
            if (Get.context != null) {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            }
          } catch (e) {
            print("Dashboard refresh failed: $e");
          }
        });
      }
    } catch (e) {
      print("❌ Error saving diary locally: $e");
    }
  }

  // --- OFFLINE FIRST: SAVE CORRESPONDENCE LOCALLY ---
  Future<void> _saveCorrespondenceLocally(Map<String, dynamic> data) async {
    try {
      final loginCtrl =
          Provider.of<LoginController>(Get.context!, listen: false);
      final repo = loginCtrl.getDataRepository();

      print("saveCorrespondenceLocally called with data: ${data.toString()}");
      // print("Current Repo Instance: $repo");

      if (repo != null) {
        // ✅ FIX: Force parse IDs into Integers so the Dart Models don't crash!
        int corrId = int.tryParse(data['correspondenceId'].toString()) ?? 0;
        int msgId = int.tryParse(data['id'].toString()) ?? 0;
        int sId = int.tryParse(data['senderId'].toString()) ?? 0;

        // ✅ FIX (2026-11-19): compute these ONCE into local variables
        // instead of mutating `data['createdDate']`/`data['date']` in
        // place. The old in-place mutation was written so the message
        // insert further below (shared by both branches) could reuse the
        // converted value - but `data` is the actual Map this function
        // received, and if this function somehow gets invoked twice for
        // the same incoming message (confirmed live: a reply arrived
        // "twice" per the logs, seconds apart), a second call sharing that
        // same mutated Map would run utcToLocal() AGAIN on an
        // already-converted value - confirmed live via a real test
        // message that ended up stored 10 hours ahead of its real time
        // (two 5-hour shifts stacked) instead of 5, sorting it above a
        // genuinely more recent thread. Local variables can't leak between
        // calls the way a shared mutable parameter can, regardless of why
        // the double-invocation happens in the first place.
        //
        // `date` is derived from the converted `createdDate` rather than
        // converting data['date'] directly: the payload's `date` field is
        // already formatted ("Sat, 03/10/2026 05:33:16 AM"), which
        // utcToLocal() can't parse (it needs an ISO-ish string) - it
        // silently returned that string unconverted, leaving the displayed
        // time ~5 hours behind the correctly-converted modifiedDate.
        final String localCreatedDate = utcToLocal(data['createdDate']);
        final String localDate = formatLocalDisplayDate(localCreatedDate);

        // 1. CREATE OR UPDATE THE PARENT THREAD
        final existingThread = await repo.rawQuery(
            "SELECT id FROM ${TableNames.correspondences} WHERE id = $corrId");

        // print("Existing thread check for correspondenceId $corrId: $existingThread");

        if (existingThread.isEmpty) {
          // Brand new thread! Insert it so the UI can see it.
          await repo.saveDataToLocal(TableNames.correspondences, {
            'id': corrId, // <-- Int
            'studentId': data['studentId'],
            // ✅ FIX (2026-11-19, staff report 2026-11-18 #3): this never
            // set studentName at all - the only place it's ever written -
            // so a push-created thread permanently showed the sender's/
            // contact's name instead (correspondence.dart's
            // `studentName ?? senderName` fallback), confirmed NOT a Vue
            // bug since Vue computes this server-side on each page load;
            // this native-app-only gap only ever self-corrected if a real
            // bulk sync happened to touch the row later, which per Finding
            // B essentially never happens. Server now sends it in the
            // payload (see API.class.php's saveCorrespondence() fix, same
            // join getAPICorrespondenceList() already used).
            'studentName': data['studentName'],
            'subject': data['correspondenceTitle'],
            'message': data['message'],
            'date': localDate,
            'dateEnded': data['dateEnded'] == '' ? null : data['dateEnded'],
            'senderName': data['senderName'],
            'contactName': data['senderName'],
            'bRead': 0,
            // ✅ FIX (2026-11-22): was localCreatedDate (PKT-converted) -
            // modifiedDate is the sync cursor field (see
            // DataRepository.getLatestModifiedDateString()), never
            // displayed directly (`date` right above is what the UI
            // shows, and it's correctly local). Storing a converted value
            // here doesn't just look inconsistent - it can leave a
            // thread's sort order permanently wrong: the next incremental
            // sync only re-fetches threads whose *real* server timestamp
            // has moved past the cursor, so a thread that never receives
            // another message after this one has nothing to trigger a
            // re-fetch, and the wrong value sits there indefinitely
            // instead of self-correcting. Use the raw payload value
            // directly, matching correspondence_model.dart/diary_model.dart.
            'modifiedDate': data['createdDate'],
            'is_deleted': 0,
            'numUnreadMessages': 1,
          });

          // ✅ FIX (2026-11-13): REMOVED the serverTimestamp advance that
          // used to be here - same reasoning as _saveDiaryLocally()'s
          // identical fix above, applied to the 'correspondences' cursor.
        } else {
          // Thread exists! Just update the preview snippet and mark unread
          // ✅ FIX (2026-11-22): modifiedDate uses the raw payload value,
          // not localCreatedDate - same reasoning as the new-thread branch
          // above.
          await repo.rawUpdate(
              "UPDATE ${TableNames.correspondences} SET bRead = 0, message = ?, date = ?, modifiedDate = ?, numUnreadMessages = IFNULL(numUnreadMessages, 0) + 1 WHERE id = ?",
              [data['message'], localDate, data['createdDate'], corrId.toString()]);
        }

        // 2. INSERT THE MESSAGE
        final existingMsg = await repo.rawQuery(
            "SELECT id FROM ${TableNames.correspondencesMessages} WHERE id = $msgId");

        // print("Existing message check for messageId $msgId: $existingMsg");

        if (existingMsg.isEmpty) {
          await repo.saveDataToLocal(TableNames.correspondencesMessages, {
            'id': msgId, // <-- Int
            'correspondenceId': corrId, // <-- Int
            'senderId': sId, // <-- Int
            'senderName': data['senderName'],
            'message': data['message'],
            'date': localDate,
            // 'correspondenceTitle': data['correspondenceTitle'],
            // 'correspondenceDate': data['correspondenceDate'],
            // 'dateEnded': data['dateEnded'] == '' ? null : data['dateEnded'],
            'createdDate': localCreatedDate,
            // ✅ FIX (2026-11-22): same reasoning as the thread-level
            // modifiedDate fix above - raw payload value, not
            // localCreatedDate. createdDate (just above) stays local since
            // that one's used for display.
            'modifiedDate': data['createdDate'],
            'is_deleted': 0,
            'bLocal': 0,
          });
        }

        // ✅ FIX (2026-11-13): REMOVED the serverTimestamp advance that used
        // to be here - same reasoning as _saveDiaryLocally()'s identical fix
        // above, applied to the 'correspondencesMessages' cursor.

        // ✅ 4. Force UI refresh WITH A DELAY so SQLite can finish writing!
        Future.delayed(const Duration(milliseconds: 500), () {
          try {
            if (Get.context != null) {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            }
          } catch (e) {
            print("Dashboard refresh failed: $e");
          }
        });
      }
    } catch (e) {
      print("❌ Error saving correspondence locally: $e");
    }
  }

  // --- OFFLINE FIRST: SAVE DIARY COMMENTS LOCALLY ---
  Future<void> _saveDiaryCommentLocally(Map<String, dynamic> data) async {
    try {
      final loginCtrl =
          Provider.of<LoginController>(Get.context!, listen: false);
      final repo = loginCtrl.getDataRepository();

      if (repo != null) {
        // Parse IDs safely
        int msgId = int.tryParse(data['commentId'].toString()) ?? 0;
        int diaryId = int.tryParse(data['diaryId'].toString()) ?? 0;
        int sId = int.tryParse(data['senderId'].toString()) ?? 0;
        String senderName = data['senderName'] ?? 'Unknown';

        // Note: Make sure 'diary_comments' matches the exact string you use in TableNames
        final String tableName = TableNames.diariesComments;

        // 1. Check if it already exists
        final existing =
            await repo.rawQuery("SELECT id FROM $tableName WHERE id = $msgId");

        if (existing.isEmpty) {
          // 2. Save it locally so the UI updates instantly
          await repo.saveDataToLocal(tableName, {
            'id': msgId,
            'diaryId': diaryId,
            'senderId': sId,
            'senderName': senderName,
            'message': data['message'],
            // ✅ FIX: was DateTime.now() (device-local clock) - use the
            // server's own raw created value, same as every other push
            // handler in this file, so the displayed comment time matches
            // what's actually stored server-side.
            'createdDate': data['createdDate'].toString(),
          });

          // ✅ FIX (2026-11-13): REMOVED the serverTimestamp advance that
          // used to be here - same reasoning as _saveDiaryLocally()'s
          // identical fix, applied to the 'diariesComments' cursor.

          // 3. Force UI refresh (If they are currently looking at the DiaryDetails screen, it will pop in!)
          Future.delayed(const Duration(milliseconds: 500), () {
            try {
              if (Get.context != null) {
                Provider.of<DashboardController>(Get.context!, listen: false)
                    .refreshCounts();
              }
            } catch (_) {}
          });
        }
      }
    } catch (e) {
      print("❌ Error saving diary comment locally: $e");
    }
  }

  // --- REPORT CARDS: TARGETED LIST-ONLY RESYNC (see DataRepository.
  // syncReportCardsListOnly() for why this hits the network instead of
  // saving straight from the payload like the diary/correspondence
  // handlers above) ---
  Future<void> _syncReportCardListLocally(Map<String, dynamic> data) async {
    try {
      final loginCtrl =
          Provider.of<LoginController>(Get.context!, listen: false);
      final repo = loginCtrl.getDataRepository();

      if (repo != null) {
        await repo.syncReportCardsListOnly(
          cookies: loginCtrl.authService.cookieValue,
          userId: loginCtrl.authService.userId,
          accessToken: loginCtrl.authService.accessToken,
        );

        // Without this, an already-open ReportCardsListScreen never finds
        // out - this sync runs standalone via DataRepository directly, not
        // through DataSyncService.syncData(), so stateStream (which the
        // list screen listens on) never fires on its own. Confirmed live:
        // the local DB updates correctly but the list stays stale until
        // this is called. Same gap/fix as _handleNotificationTap()'s diary
        // branch - see notifyExternalDataChange()'s own comment.
        DataSyncService.instance.notifyExternalDataChange();

        Future.delayed(const Duration(milliseconds: 500), () {
          try {
            if (Get.context != null) {
              Provider.of<DashboardController>(Get.context!, listen: false)
                  .refreshCounts();
            }
          } catch (e) {
            print("Dashboard refresh failed: $e");
          }
        });
      }
    } catch (e) {
      print("❌ Error syncing report card list: $e");
    }
  }

  // --- FETCH TOKEN (Your existing code) ---
  Future<String?> getDeviceToken() async {
    try {
      // ✅ FIX: these native Firebase Messaging calls can hang indefinitely
      // (rather than throw) when Google Play Services is unreachable
      // (observed: "SERVICE_NOT_AVAILABLE" logged natively, but nothing ever
      // threw on the Dart side). This used to need a tight timeout because
      // _syncFCMToken() was awaited before login could navigate to the
      // dashboard - now that every call site fires it without awaiting
      // (see the comment on _syncFCMToken() itself), there's no UI left to
      // block, so this can afford to wait longer for a real device's FCM
      // connection to re-establish (observed: a wide-scope account with a
      // long preceding sync failed to register a token within 10s on real
      // hardware, while the always-connected emulator succeeded).
      NotificationSettings settings = await _fcm
          .requestPermission(
            alert: true,
            badge: true,
            sound: true,
          )
          .timeout(const Duration(seconds: 30));

      if (settings.authorizationStatus == AuthorizationStatus.authorized) {
        String? token =
            await _fcm.getToken().timeout(const Duration(seconds: 30));
        // print("🔥 FCM Device Token: $token");
        return token;
      }
      return null;
    } catch (e) {
      print("Error getting FCM token: $e");
      return null;
    }
  }

  // ✅ NEW: Process the background queue when the app wakes up
  Future<void> processPendingBackgroundPayloads() async {
    // Claim the queue atomically (read then immediately clear, under the
    // same lock the background handler uses) instead of reading now and
    // clearing only after the whole loop below finishes. Previously, a
    // message queued by the background handler *during* that loop would
    // get silently wiped by the final clear, since it blindly reset the
    // list to [] regardless of what had been added since the initial read.
    List<String> pendingPayloads = [];
    await _pendingPayloadsLock.synchronized(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      pendingPayloads = prefs.getStringList('pending_payloads') ?? [];
      if (pendingPayloads.isNotEmpty) {
        await prefs.setStringList('pending_payloads', []);
      }
    });

    if (pendingPayloads.isNotEmpty) {
      print(
          "🔥 Processing ${pendingPayloads.length} payloads from the background queue...");
      for (String payloadStr in pendingPayloads) {
        try {
          Map<String, dynamic> data = jsonDecode(payloadStr);
          String? type = data['type'];

          if (type == 'diary_new') {
            await _saveDiaryLocally(data);
          } else if (type == 'correspondence_new') {
            await _saveCorrespondenceLocally(data);
          } else if (type == 'diary_comment_new') {
            await _saveDiaryCommentLocally(data);
          } else if (type == 'report_card_available') {
            await _syncReportCardListLocally(data);
          } else {
            print("Skipping pending payload with unrecognized type '$type': $payloadStr");
          }
        } catch (e) {
          print("Error processing pending payload: $e");
        }
      }
    }
  }

  // --- TOPIC SUBSCRIPTIONS ---
  Future<void> subscribeToTopics(List<String> classIds) async {
    try {
      // Subscribe to a global topic for school-wide notices
      await _fcm.subscribeToTopic('school_all');
      // print("🔔 Subscribed to topic: school_all");

      // Subscribe to specific classes (parents might have multiple kids in different classes!)
      for (String classId in classIds) {
        await _fcm.subscribeToTopic('class_$classId');
        // print("🔔 Subscribed to topic: class_$classId");
      }
    } catch (e) {
      print("Error subscribing to topics: $e");
    }
  }
}
