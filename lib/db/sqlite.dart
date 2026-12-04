import 'package:bla_flutter_app/db/database.dart';
import 'package:bla_flutter_app/models/base_model.dart';
import 'package:bla_flutter_app/constants/api_strings.dart';
import 'package:bla_flutter_app/utils/logger_manager.dart';

import 'dart:io';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class SQLiteDB extends BaseDB {
  // Convert a Dog into a Map. The keys must correspond to the names of the
  // columns in the database.

  static const classLogName = "SQLiteDB:";

  static Future<bool> databaseExists(String dbName) async {
    // databaseFactory = databaseFactoryFfi;
    // var databasesPath = await getDatabasesPath();
    // String path = join(databasesPath, "$dbName.db");
    // Future<bool> exists = databaseFactory.databaseExists(path);
    // print("databaseExists - path: $path, exists: $exists");
    Directory appDocDir = Platform.isIOS
        ? await getLibraryDirectory()
        : await getApplicationDocumentsDirectory();
    String databasePath = join(
      '${appDocDir.path}/${APIStrings.env}',
      '$dbName.db',
    );
    // print("databaseExists() - databasePath: $databasePath");
    if (await File(databasePath).exists()) return true;

    // ✅ FIX (2026-12-04): login()'s own dbExists check (the one that
    // decides first-login vs returning-user flow) uses this - a user whose
    // DB hasn't been migrated to the new location yet (see open()'s own
    // comment) would otherwise be wrongly treated as brand-new on their
    // first login after this update, even with 50+MB of real existing
    // local data sitting at the old cache-dir path. open()'s migration
    // still runs and preserves the data regardless, but the flow/UX
    // (fresh "Setting Up Profile" dialog, redundant server login) is
    // wrong without this fallback.
    if (!Platform.isIOS) {
      Directory oldAppDocDir = await getApplicationCacheDirectory();
      String oldDatabasePath = join(
        '${oldAppDocDir.path}/${APIStrings.env}',
        '$dbName.db',
      );
      return await File(oldDatabasePath).exists();
    }
    return false;
    // return exists;
  }

  static Future<String> deleteDBFileIfExists(String dbName) async {
    Directory appDocDir = Platform.isIOS
        ? await getLibraryDirectory()
        : await getApplicationDocumentsDirectory();
    String databasePath = join(
      '${appDocDir.path}/${APIStrings.env}',
      '$dbName.db',
    );

    var bFileExists = await File(databasePath).exists();
    // print("deleteDBFileIfExists() - databasePath: $databasePath, bFileExists: $bFileExists");
    if (bFileExists) {
      await File(databasePath).delete();
    }
    return "$databasePath - bFileExists: $bFileExists";
  }

  static Future<void> deleteDatabase(String dbName) async {
    // FIX: Initialize FFI for Desktop support inside this static method
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    var appDocDir = Platform.isIOS
        ? await getLibraryDirectory()
        : await getApplicationDocumentsDirectory();

    String path = join(
      '${appDocDir.path}/${APIStrings.env}',
      '$dbName.db',
    );

    // print("databaseDeleted - path: $path");
    // FIX: Await the deletion
    await databaseFactory.deleteDatabase(path);
  }

  SQLiteDB(pDbName) {
    dbName = pDbName;
    // open();
  }

  @override
  Future<bool> open() async {
    try {
      if (Platform.isWindows || Platform.isLinux) {
        // Initialize FFI
        sqfliteFfiInit();
        // ✅ MOVED: Tell Windows/Linux to use the FFI factory
        databaseFactory = databaseFactoryFfi;
      }

      // // Construct a file path to copy database to
      // Directory documentsDirectory = await getApplicationDocumentsDirectory();
      // String path = join(documentsDirectory.path, '$dbName.db');
      //
      // // Only copy if the database doesn't exist
      // if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound){
      //   // Load database from asset and copy
      //   ByteData data = await rootBundle.load(join('assets', 'database.db'));
      //   List<int> bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      //
      //   // Save copied asset to documents
      //   await File(path).writeAsBytes(bytes);
      // }

      // Change the default factory. On iOS/Android, if not using `sqlite_flutter_lib` you can forget
      // this step, it will use the sqlite version available on the system.
      // print("dbName: $dbName");

      // ✅ FIX (2026-12-04): was getApplicationCacheDirectory() on Android -
      // the OS is explicitly allowed to wipe an app's cache directory on
      // its own, with no warning, whenever the device is low on storage.
      // Observed live: the DB (all tables, including `users`) vanished
      // between sessions while flutter_secure_storage's cached
      // password/profile (stored elsewhere, never subject to this) stayed
      // intact - the returning-user/auto-login paths below then believed
      // they had a ready local DB and crashed deep in later, unrelated
      // calls with "no such table", surfacing as a frozen login screen
      // instead of a clear error. getApplicationDocumentsDirectory() is
      // never cleared by the OS this way. iOS already used
      // getLibraryDirectory(), which was never affected.
      Directory appDocDir = Platform.isIOS
          ? await getLibraryDirectory()
          : await getApplicationDocumentsDirectory();
      if (!await appDocDir.exists()) {
        await appDocDir.create(recursive: true);
      }
      String databasePath = join(
        '${appDocDir.path}/${APIStrings.env}',
        '$dbName.db',
      );

      // One-time migration (Android only - iOS never used the cache dir):
      // an already-installed user's existing, still-good local DB is
      // sitting at the old cache-dir path. Move it over instead of
      // treating this version's first run as a fresh DB, so they don't
      // silently lose their local cache and pay for a full resync.
      if (!Platform.isIOS) {
        final newFile = File(databasePath);
        if (!await newFile.exists()) {
          Directory oldAppDocDir = await getApplicationCacheDirectory();
          String oldDatabasePath = join(
            '${oldAppDocDir.path}/${APIStrings.env}',
            '$dbName.db',
          );
          final oldFile = File(oldDatabasePath);
          if (await oldFile.exists()) {
            // File.copy() doesn't create missing parent directories, unlike
            // openDatabase() below (which does this internally) - this
            // runs before that, so the destination's env subdirectory
            // (e.g. app_flutter/prod/) may not exist yet on a device that
            // has never used the new location before. Confirmed live:
            // without this, the copy throws PathNotFoundException and
            // crashes the entire login/auto-login flow.
            await newFile.parent.create(recursive: true);
            await oldFile.copy(databasePath);
            // WAL mode (see onConfigure below) can leave recent writes
            // sitting in -wal/-shm sidecar files rather than the main file
            // itself until checkpointed - normally checkpointed on a clean
            // close(), but an abrupt OS process kill (routine, and the
            // whole reason this migration exists) can skip that. Bring
            // those along too so a migrated DB can't silently lose
            // whatever was last written.
            for (final suffix in ['-wal', '-shm']) {
              final sidecar = File('$oldDatabasePath$suffix');
              if (await sidecar.exists()) {
                await sidecar.copy('$databasePath$suffix');
              }
            }
            try {
              await oldFile.delete();
              for (final suffix in ['-wal', '-shm']) {
                final sidecar = File('$oldDatabasePath$suffix');
                if (await sidecar.exists()) await sidecar.delete();
              }
            } catch (_) {
              // best-effort - leftover cache files are harmless either way
            }
          }
        }
      }

      // Directory appDocDir = await getApplicationDocumentsDirectory();
      // String databasePath = join(appDocDir.path, '$dbName.db');

      database = await openDatabase(
        // Set the path to the database. Note: Using the `join` function from the
        // `path` package is best practice to ensure the path is correctly
        // constructed for each platform.
        databasePath,
        // join(await getDatabasesPath(), '$dbName.db'),
        // When the database is first created, create a table to store dogs.
        onCreate: (db, version) async {
          // Run the CREATE TABLE statement on the database.
          // await createDb();
        },
        onOpen: (db) {
          // print("SQLLite: Db is opened with name: $dbName");
        },
        // Set the version. This executes the onCreate function and provides a
        // path to perform database upgrades and downgrades.
        version: 5,
        onUpgrade: (db, oldVersion, newVersion) async {
          // idx_diaries_optimized (is_deleted, bRead, studentId, classId,
          // diaryType, diaryId DESC) doesn't cover createdDate, so
          // getDiaries()'s "is_deleted = 0 AND createdDate >= ?" academic-year
          // cutoff filter was a near-full-table-scan once an account's local
          // diaries table grew into the tens of thousands of rows (observed:
          // multi-second spinner opening the Diary screen / switching tabs
          // for a coordinator role). This must run via onUpgrade, not just
          // added to schema.sql, since real installed users already have a
          // local DB and won't get a fresh schema.sql run on update.
          if (oldVersion < 2) {
            await db.execute(
                "CREATE INDEX IF NOT EXISTS idx_diaries_date ON diaries(is_deleted, createdDate, diaryId DESC);");
          }

          // The diaries table has never had a primary key or unique
          // constraint, so insertOrUpdate()/executeTransaction()'s
          // ConflictAlgorithm.replace never actually triggers - every sync
          // and every push just keeps adding new rows for the same diary
          // forever (observed on a real account: 19,293 rows for only
          // 14,601 distinct diaryIds). Separately, the push-notification
          // insert path never set `id` at all, unlike bulk sync (which gets
          // "{diaryId}-{classId}" directly from the backend's own "Unique
          // ID trick" - see API.class.php's getAPIDiaryList()), so
          // push-inserted rows accumulated with a blank id and also showed
          // up with incomplete fields (e.g. missing className) compared to
          // their bulk-synced counterpart for the same diary. Now that the
          // push path constructs a matching id (see push_notification_
          // service.dart's _saveDiaryLocally()), backfill any existing rows
          // still missing one, collapse exact-id duplicates down to the
          // most recently-inserted copy, then add the unique index so
          // REPLACE actually works going forward.
          if (oldVersion < 3) {
            await db.execute('''
              UPDATE diaries
              SET id = CAST(diaryId AS TEXT) || '-' || (
                CASE
                  WHEN studentId IS NOT NULL AND CAST(studentId AS TEXT) NOT IN ('', 'null')
                    THEN CAST(studentId AS TEXT)
                  WHEN classId IS NULL OR CAST(classId AS TEXT) IN ('', 'null')
                    THEN '0'
                  ELSE CAST(classId AS TEXT)
                END
              )
              WHERE id IS NULL OR CAST(id AS TEXT) = '';
            ''');
            await db.execute('''
              DELETE FROM diaries
              WHERE rowid NOT IN (SELECT MAX(rowid) FROM diaries GROUP BY id);
            ''');
            await db.execute(
                "CREATE UNIQUE INDEX IF NOT EXISTS idx_diaries_unique_id ON diaries(id);");
          }

          // Report Cards (v9) - new tables only, no existing data to migrate.
          // Mirrors schema.sql exactly, except IF NOT EXISTS (this path hits
          // every already-installed user's existing local DB, not a fresh
          // one, so it must be safe to re-run and must never DROP).
          if (oldVersion < 4) {
            // user_data_fetches.action has a CHECK constraint listing valid
            // action names - SQLite can't ALTER a CHECK constraint directly,
            // so widening it for the 3 new Report Card sync actions means
            // the standard recreate-copy-swap, preserving every existing
            // row (diaries/correspondences/etc.'s sync cursors) exactly.
            await db.execute('''
              CREATE TABLE user_data_fetches_v4 (
                username        TEXT,
                action          TEXT PRIMARY KEY CHECK (action IN ('login', 'diaries', 'diariesComments', 'correspondences', 'correspondencesMessages', 'users', 'contacts', 'classes', 'reportCardsList', 'reportCard6Plus', 'reportCardNur5')),
                serverTimestamp TEXT,
                numRowsFetched  INT ,
                lastID          TEXT
              );
            ''');
            await db.execute(
                'INSERT INTO user_data_fetches_v4 SELECT * FROM user_data_fetches;');
            await db.execute('DROP TABLE user_data_fetches;');
            await db.execute(
                'ALTER TABLE user_data_fetches_v4 RENAME TO user_data_fetches;');

            await db.execute('''
              CREATE TABLE IF NOT EXISTS report_cards_list (
                studentId     INT  PRIMARY KEY,
                studentName   TEXT,
                classId       INT ,
                classNumber   INT ,
                classBand     TEXT,
                reportCardId  INT ,
                modifiedDate  TEXT,
                state         TEXT,
                stateMessage  TEXT,
                bRead         INT  DEFAULT 0,
                is_deleted    INT  DEFAULT 0
              );
            ''');
            await db.execute('''
              CREATE TABLE IF NOT EXISTS report_card_header_6plus (
                reportCardId  INT  PRIMARY KEY,
                studentName   TEXT,
                fathersName   TEXT,
                grNo          TEXT,
                rollNo        TEXT,
                branch        TEXT,
                classNumber   INT ,
                section       TEXT,
                classTeacher  TEXT
              );
            ''');
            await db.execute('''
              CREATE TABLE IF NOT EXISTS report_card_marks_6plus (
                reportCardId    INT ,
                examTypeId      INT ,
                examTypeLabel   TEXT,
                subjectId       INT ,
                subjectName     TEXT,
                maxMarks        INT ,
                obtainedMarks   INT ,
                passingMarks    INT ,
                highestMarks    INT ,
                PRIMARY KEY (reportCardId, examTypeId, subjectId)
              );
            ''');
            await db.execute('''
              CREATE TABLE IF NOT EXISTS report_card_summary_6plus (
                reportCardId      INT ,
                examTypeId        INT ,
                isAnnual          INT  DEFAULT 0,
                attendanceVal     INT ,
                attendanceTotal   INT ,
                highestInClass    INT ,
                totalStudents     INT ,
                behavior          TEXT,
                punctuality       TEXT,
                academicPotential TEXT,
                participation     TEXT,
                creativity        TEXT,
                examDate          TEXT,
                remarks           TEXT,
                PRIMARY KEY (reportCardId, isAnnual, examTypeId)
              );
            ''');
            await db.execute('''
              CREATE TABLE IF NOT EXISTS report_card_nur5_data (
                reportCardId   INT ,
                examTypeId     INT ,
                examTypeLabel  TEXT,
                fieldId        INT ,
                fieldLabel     TEXT,
                fieldType      TEXT,
                fieldIndex     TEXT,
                value          TEXT,
                isRtl          INT  DEFAULT 0,
                sortIndex      INT ,
                PRIMARY KEY (reportCardId, examTypeId, fieldId)
              );
            ''');
          }

          // Report Card header data (2026-11-28) - NUR-5 was missing student
          // name/father's name/GR#/class/class teacher entirely (confirmed
          // gap on both client and server, see getAPIReportCardNur5()'s
          // matching fix). Denormalized onto report_card_nur5_data's
          // existing rows rather than a new table, mirroring how
          // examTypeLabel already rides along per-row in that same table.
          if (oldVersion < 5) {
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN studentName TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN fathersName TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN grNo TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN rollNo TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN branch TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN classNumber INT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN section TEXT;');
            await db.execute(
                'ALTER TABLE report_card_nur5_data ADD COLUMN classTeacher TEXT;');
          }
        },
        onConfigure: (Database db) async {
          // ✅ Add this line! It allows simultaneous reads and writes.
          // ToDo - disable this for testing purposes to see if it fixes the "database is locked" error
          await db.rawQuery('PRAGMA journal_mode = WAL;');
        },
      );

      // ✅ FIX (2026-11-25, widened 2026-12-04): createDb() can report
      // success while actually leaving the real file with no schema at all
      // (observed live: no exception anywhere, yet only sqflite's own
      // auto-created android_metadata table existed afterward). This used
      // to only be checked when shouldCreateSchema was true (the
      // first-time-login path) - but the far more common returning-user/
      // auto-login paths pass shouldCreateSchema:false precisely because
      // they assume the schema is already there, so they never checked at
      // all and would crash much later with a confusing "no such table"
      // error (e.g. after the OS wiped the old cache-dir DB location -
      // see above) instead of a clear "Database Error". Checking
      // unconditionally is always safe: a real schema already being
      // present (the normal case) just skips createDb() entirely.
      final existingTables = await database.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='users'");
      if (existingTables.isEmpty) {
        final bool schemaOk = await createDb();
        if (!schemaOk) {
          return false;
        }
      }

      return true;
    } catch (e, s) {
      LoggerManager()
          .log(Logger.level, "Error in ${runtimeType.toString()}: $e\n$s");
      return false;
    }
  }

  @override
  close() async {
    Database db = database;
    await db.close();
  }

  // ✅ FIX (2026-11-25): now returns a real success/failure result instead
  // of silently swallowing every error - see open()'s call site comment.
  Future<bool> createDb() async {
    final db = database;
    try {
      // print("SQLite::createDb() - Loading schema...");

      // 1. Load asset directly as String (Much faster than writing to file)
      String schemaContent =
          await rootBundle.loadString("assets/db/schema.sql");

      // Remove SQL comments to prevent parser breakage
      schemaContent =
          schemaContent.replaceAll(RegExp(r'--.*', multiLine: true), '');

      // 2. Split by semicolon to separate commands
      //    (This handles multi-line SQL statements correctly)
      List<String> commands = schemaContent.split(';');

      for (String command in commands) {
        String finalCommand = command.trim();

        // 3. Skip empty lines or just comments
        if (finalCommand.isEmpty || finalCommand.startsWith('--')) continue;

        // 4. Execute the command
        // print("Executing SQL: ${finalCommand.substring(0, 20)}...");
        await db.execute(finalCommand);
      }

      // ✅ FIX: verify the schema actually landed before reporting success.
      // This has been observed to "succeed" (every db.execute() call
      // above resolving, no exception reaching the catch block below)
      // while the real file ended up with zero real tables - only
      // sqflite's own auto-created `android_metadata`. Root cause not
      // fully pinned down, but checking for a real table's existence
      // catches the failure regardless of the underlying mechanism,
      // instead of letting the caller believe schema creation worked when
      // it didn't.
      final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='users'");
      if (tables.isEmpty) {
        print(
            "❌ SQLite::createDb() - schema verification failed: 'users' table missing after running schema.sql");
        return false;
      }

      // print("✅ SQLite::createDb() - Schema initialized successfully");
      return true;
    } catch (e) {
      print("❌ SQLite::createDb() Error: $e");
      // Helpful tip for the specific error you saw
      if (e.toString().contains("Unable to load asset")) {
        // print("⚠️ HINT: Did you add 'assets/db/schema.sql' to your pubspec.yaml?");
      }
      return false;
    }
  }

  @override
  execute(String sql) async {
    final db = database;
    db.execute(sql);
  }

  @override
  Future<List<Map<String, dynamic>>> rawQuery(String sql) async {
    final db = database;

    final List<Map<String, dynamic>> list = await db.rawQuery(sql);
    return list;
  }

  @override
  Future<List<Map<String, dynamic>>> query(
    String tableName,
    String columnName,
    dynamic whereArg, {
    String? orderBy,
  }) async {
    final db = database;
    final List<Map<String, dynamic>> list = await db.query(
      tableName,
      where: columnName,
      whereArgs: whereArg,
      orderBy: orderBy,
    );
    return list;
  }

  @override
  Future<int> insertOrUpdate(String tableName, Map<String, dynamic> row) async {
    final db = database;
    // Insert the row into the correct table. You might also specify the
    // `conflictAlgorithm` to use in case the same row is inserted twice.
    //
    // In this case, replace any previous data.
    return (await db.insert(
      tableName,
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    ));
  }

  @override
  Future<int> insert(String tableName, Map<String, dynamic> row) async {
    final db = database;
    // Insert the row into the correct table. You might also specify the
    // `conflictAlgorithm` to use in case the same row is inserted twice.
    //
    // In this case, replace any previous data.
    return (await db.insert(
      tableName,
      row,
    ));
  }

  @override
  Future<int> rawInsert(String sql, List<String> args) async {
    final db = database;
    return await db.rawInsert(sql, args);
  }

  @override
  Future<int> rawUpdate(String sql, List<String> args) async {
    final db = database;
    return await db.rawUpdate(sql, args);
  }

  @override
  createViaModel(String tableName, BaseModel model) {
    insertOrUpdate(tableName, model.toMap());
  }

  @override
  update(String tableName, Map<String, dynamic> row, String where,
      List<String> whereArgs) async {
    // Get a reference to the database.
    final db = database;
    // Update the given row.
    await db.update(
      tableName,
      row,
      where: where,
      whereArgs: whereArgs,
    );
  }

  @override
  updateViaModel(
      String tableName, BaseModel model, String where, List<String> whereArgs) {
    update(tableName, model.toMap(), where, whereArgs);
  }

  // NOT a genuine reactive stream, despite the name: database.rawQuery(...)
  // returns a Future, and .asStream() just wraps that single result into a
  // one-element stream that completes immediately after - it fires once at
  // subscription time and never again on later writes. Building a real
  // version would mean a per-table StreamController that every write
  // (insert/update/delete/batch sync inserts) notifies, re-running the
  // query and emitting fresh results on each change - not done, since no
  // current consumer actually needs it (see data_repository.dart's wrapper
  // for why). Found/left as-is 2026-10-10, formally retired as dead code
  // 2026-10-12.
  Stream<List<Map<String, dynamic>>> listenTableChanges(String rawQueryStr) {
    return database
        .rawQuery(rawQueryStr)
        .asStream()
        .map((rows) => rows.toList());
  }

  @override
  Future<int> delete(
      String tableName, String where, List<dynamic> whereArgs) async {
    // Get a reference to the database.
    final db = database;

    // Remove the row from the database.
    return await db.delete(
      tableName,
      // Use a `where` clause to delete a specific row.
      where: where,
      // Pass the row's id as a whereArg to prevent SQL injection.
      whereArgs: whereArgs,
    );
  }
}
