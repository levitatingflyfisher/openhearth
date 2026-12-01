import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:still_life/services/database/database.dart';

import '../../../test_setup.dart';

/// Verifies v17 -> v18 schema migration:
/// - creates `sync_metadata`
/// - adds `deleted_with_item_at` to `photos` and `appraisals`
/// - backfills legacy `receipts.item_id` into `items.receipt_id`
/// - removes reverse FK `receipts.item_id -> items.id` and adds canonical
///   `items.receipt_id -> receipts.id` FK
void main() {
  ensureSqlite3();

  raw.Database buildV17Database() {
    final db = raw.sqlite3.openInMemory();
    db.execute('''
      CREATE TABLE properties (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        address TEXT,
        type TEXT NOT NULL DEFAULT 'Home',
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
    db.execute('''
      CREATE TABLE rooms (
        id TEXT NOT NULL PRIMARY KEY,
        property_id TEXT NOT NULL REFERENCES properties (id),
        parent_id TEXT,
        name TEXT NOT NULL,
        floor TEXT,
        sort_order INTEGER NOT NULL DEFAULT 0,
        photo_path TEXT,
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
    db.execute('''
      CREATE TABLE categories (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        parent_id TEXT,
        icon_code_point INTEGER,
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
    db.execute('''
      CREATE TABLE profiles (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        color_hex TEXT NOT NULL DEFAULT '#6750A4',
        avatar_emoji TEXT NOT NULL DEFAULT '👤',
        is_default INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
    db.execute('''
      CREATE TABLE items (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        category_id TEXT NOT NULL REFERENCES categories (id),
        room_id TEXT NOT NULL REFERENCES rooms (id),
        purchase_date INTEGER,
        purchase_price_cents INTEGER,
        current_value_cents INTEGER,
        replacement_cost_cents INTEGER,
        condition TEXT,
        serial_number TEXT,
        warranty_expiration INTEGER,
        container_id TEXT,
        barcode TEXT,
        store_url TEXT,
        notes TEXT,
        is_insured INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0,
        quantity REAL,
        quantity_unit TEXT,
        low_stock_threshold REAL,
        creator_profile_id TEXT REFERENCES profiles (id),
        owner_profile_id TEXT REFERENCES profiles (id),
        brand TEXT,
        model TEXT,
        asin TEXT,
        receipt_id TEXT
      )
    ''');
    db.execute('''
      CREATE TABLE receipts (
        id TEXT NOT NULL PRIMARY KEY,
        item_id TEXT REFERENCES items (id),
        photo_path TEXT NOT NULL,
        photo_bytes BLOB,
        store_name TEXT,
        purchase_date INTEGER,
        total_amount_cents INTEGER,
        ocr_text TEXT,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');
    db.execute('''
      CREATE TABLE photos (
        id TEXT NOT NULL PRIMARY KEY,
        item_id TEXT NOT NULL REFERENCES items (id),
        file_path TEXT NOT NULL,
        bytes BLOB,
        thumb_bytes BLOB,
        is_primary INTEGER NOT NULL DEFAULT 0,
        source TEXT NOT NULL DEFAULT 'camera',
        captured_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        modified_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
    db.execute('''
      CREATE TABLE appraisals (
        id TEXT NOT NULL PRIMARY KEY,
        item_id TEXT NOT NULL REFERENCES items (id),
        mode TEXT NOT NULL,
        value_cents INTEGER NOT NULL,
        currency TEXT NOT NULL DEFAULT 'USD',
        confidence REAL NOT NULL DEFAULT 0.5,
        source_urls TEXT NOT NULL DEFAULT '[]',
        item_model_key TEXT NOT NULL,
        country_code TEXT NOT NULL DEFAULT 'US',
        queried_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        node_id TEXT NOT NULL DEFAULT '',
        hlc TEXT NOT NULL DEFAULT '',
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');

    db.execute("INSERT INTO properties (id, name, created_at, modified_at) VALUES ('p1', 'Home', 0, 0)");
    db.execute("INSERT INTO rooms (id, property_id, name, created_at, modified_at) VALUES ('r1', 'p1', 'Room', 0, 0)");
    db.execute("INSERT INTO categories (id, name, created_at, modified_at) VALUES ('c1', 'Tools', 0, 0)");
    db.execute("INSERT INTO items (id, name, category_id, room_id, created_at, modified_at) VALUES ('i1', 'Drill', 'c1', 'r1', 0, 0)");
    db.execute("INSERT INTO receipts (id, item_id, photo_path, store_name, created_at) VALUES ('rc1', 'i1', '', 'Hardware', 100)");
    db.execute('PRAGMA user_version = 17');
    return db;
  }

  test('v17 -> v18 creates sync_metadata, adds deleted_with_item_at, and canonicalizes Item -> Receipt FK', () async {
    final rawDb = buildV17Database();
    final db = AppDatabase(
      NativeDatabase.opened(rawDb, closeUnderlyingOnClose: false),
    );
    addTearDown(() async {
      await db.close();
      rawDb.dispose();
    });

    final item = await (db.select(db.items)..where((t) => t.id.equals('i1'))).getSingle();
    expect(item.receiptId, 'rc1',
        reason: 'legacy receipts.item_id link must backfill into items.receipt_id');

    expect(rawDb.select('PRAGMA user_version').single.values.first, 18);

    final tables = rawDb
        .select("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((r) => r['name'])
        .toSet();
    expect(tables, contains('sync_metadata'));

    final photoCols = rawDb
        .select('PRAGMA table_info(photos)')
        .map((r) => r['name'])
        .toList();
    expect(photoCols, contains('deleted_with_item_at'));

    final appraisalCols = rawDb
        .select('PRAGMA table_info(appraisals)')
        .map((r) => r['name'])
        .toList();
    expect(appraisalCols, contains('deleted_with_item_at'));

    final receiptFks = rawDb.select('PRAGMA foreign_key_list(receipts)');
    expect(receiptFks.any((r) => r['table'] == 'items'), isFalse,
        reason: 'reverse FK receipts.item_id -> items.id must be removed');

    final itemFks = rawDb.select('PRAGMA foreign_key_list(items)');
    expect(itemFks.any((r) => r['table'] == 'receipts' && r['from'] == 'receipt_id'), isTrue,
        reason: 'canonical FK items.receipt_id -> receipts.id must exist');
  });
}
