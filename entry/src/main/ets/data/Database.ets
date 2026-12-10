/**
 * 墨痕 Mohen - 数据库层
 * 基于 RelationalStore (SQLite) 封装单例，Schema 从 Mihon 的 SQLDelight
 * .sq 文件移植（manga/chapter/category/manga_category/history/source 六张表）。
 *
 * 与上游的差异（见 DEVLOG.md 决策记录）：
 * - category 表的 `order` 列改名 sort_order（order 是 SQL 关键字，避免转义麻烦）
 * - 去掉 SQLDelight 的适配器类型（Instant/List/JsonObject），统一落库为 INTEGER/TEXT
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0100;
const TAG: string = 'MohenDb';

export class Database {
  private static instance: Database | null = null;
  private store: relationalStore.RdbStore | null = null;
  private initPromise: Promise<void> | null = null;

  private constructor() {
  }

  public static getInstance(): Database {
    if (Database.instance === null) {
      Database.instance = new Database();
    }
    return Database.instance;
  }

  /**
   * 初始化数据库。应在 EntryAbility.onCreate 中尽早调用（同步发起）。
   * 重复调用返回同一个 Promise。
   */
  public init(context: common.Context): Promise<void> {
    if (this.initPromise !== null) {
      return this.initPromise;
    }
    this.initPromise = new Promise<void>((resolve: () => void, reject: (reason: BusinessError) => void) => {
      const config: relationalStore.StoreConfig = {
        name: 'mohen.db',
        securityLevel: relationalStore.SecurityLevel.S1
      };
      relationalStore.getRdbStore(context, config)
        .then(async (rdbStore: relationalStore.RdbStore) => {
          this.store = rdbStore;
          await this.createTables();
          hilog.info(DOMAIN, TAG, 'Database ready');
          resolve();
        })
        .catch((err: BusinessError) => {
          hilog.error(DOMAIN, TAG, 'getRdbStore failed: %{public}s', err.message);
          reject(err);
        });
    });
    return this.initPromise;
  }

  /** 获取底层 RdbStore；若初始化仍在进行中会先等待。 */
  public async getStore(): Promise<relationalStore.RdbStore> {
    if (this.store !== null) {
      return this.store;
    }
    if (this.initPromise !== null) {
      // 提升为非空 Promise 局部变量再 await（CodeLinter 对可空成员不做收窄，直报 await-thenable）
      const ready: Promise<void> = this.initPromise;
      await ready;
      if (this.store !== null) {
        return this.store;
      }
    }
    throw new Error('Database not initialized');
  }

  private async createTables(): Promise<void> {
    const store = this.store;
    if (store === null) {
      throw new Error('RdbStore is null');
    }
    const ddlList: string[] = [
      `CREATE TABLE IF NOT EXISTS manga(
        id INTEGER PRIMARY KEY,
        source_id INTEGER NOT NULL,
        remote_url TEXT NOT NULL,
        remote_title TEXT NOT NULL,
        remote_author TEXT,
        remote_artist TEXT,
        remote_description TEXT,
        remote_genre TEXT,
        remote_status INTEGER NOT NULL DEFAULT 0,
        remote_cover TEXT,
        remote_update_strategy INTEGER NOT NULL DEFAULT 0,
        user_favorite_at INTEGER,
        user_notes TEXT NOT NULL DEFAULT '',
        user_reader_flags INTEGER NOT NULL DEFAULT 0,
        user_chapter_flags INTEGER NOT NULL DEFAULT 0,
        state_initialized INTEGER NOT NULL DEFAULT 0,
        state_chapter_last_update INTEGER,
        state_cover_last_modified INTEGER,
        UNIQUE(source_id, remote_url)
      )`,
      `CREATE INDEX IF NOT EXISTS manga_favorite_index ON manga(user_favorite_at)
        WHERE user_favorite_at IS NOT NULL`,
      `CREATE TABLE IF NOT EXISTS chapter(
        id INTEGER PRIMARY KEY,
        manga_id INTEGER NOT NULL,
        remote_url TEXT NOT NULL,
        remote_name TEXT NOT NULL,
        remote_scanlator TEXT,
        remote_chapter_number REAL NOT NULL DEFAULT 0,
        remote_date_upload INTEGER,
        remote_order INTEGER NOT NULL DEFAULT 0,
        user_read INTEGER NOT NULL DEFAULT 0,
        user_bookmark INTEGER NOT NULL DEFAULT 0,
        user_last_page_read INTEGER NOT NULL DEFAULT 0,
        state_date_fetch INTEGER NOT NULL DEFAULT 0,
        UNIQUE(manga_id, remote_url)
      )`,
      `CREATE INDEX IF NOT EXISTS chapter_manga_index ON chapter(manga_id)`,
      `CREATE TABLE IF NOT EXISTS category(
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL UNIQUE DEFAULT 0,
        flags INTEGER NOT NULL DEFAULT 0
      )`,
      `CREATE TABLE IF NOT EXISTS manga_category(
        manga_id INTEGER NOT NULL,
        category_id INTEGER NOT NULL,
        UNIQUE(manga_id, category_id)
      )`,
      `CREATE INDEX IF NOT EXISTS manga_category_category_index ON manga_category(category_id)`,
      `CREATE TABLE IF NOT EXISTS history(
        id INTEGER PRIMARY KEY,
        manga_id INTEGER NOT NULL,
        chapter_id INTEGER NOT NULL UNIQUE,
        read_at INTEGER,
        read_duration INTEGER NOT NULL DEFAULT 0
      )`,
      `CREATE INDEX IF NOT EXISTS history_manga_index ON history(manga_id)`,
      `CREATE INDEX IF NOT EXISTS history_read_at_index ON history(read_at)`,
      `CREATE TABLE IF NOT EXISTS source(
        id INTEGER PRIMARY KEY,
        enabled INTEGER NOT NULL DEFAULT 1
      )`,
      `CREATE TABLE IF NOT EXISTS download(
        id INTEGER PRIMARY KEY,
        chapter_id INTEGER NOT NULL UNIQUE,
        manga_id INTEGER NOT NULL,
        state TEXT NOT NULL,
        pages_total INTEGER NOT NULL DEFAULT 0,
        pages_done INTEGER NOT NULL DEFAULT 0,
        manga_dir TEXT NOT NULL DEFAULT '',
        rel_path TEXT NOT NULL DEFAULT '',
        error TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )`,
      `CREATE INDEX IF NOT EXISTS download_state_index ON download(state)`,
      `CREATE INDEX IF NOT EXISTS download_manga_index ON download(manga_id)`
    ];
    for (const sql of ddlList) {
      try {
        await store.executeSql(sql);
      } catch (e) {
        const err = e as BusinessError;
        hilog.error(DOMAIN, TAG, 'createTables ddl failed: %{public}s', err.message);
        throw new Error(`建表失败: ${err.message}`);
      }
    }
  }
}
