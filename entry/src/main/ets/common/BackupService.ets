/**
 * 墨痕 Mohen - 备份/恢复服务
 * 对应 Mihon 的 BackupCreator/BackupRestorer（JSON 简化版，参考 TachiyomiOH BackupService）。
 *
 * 格式（JSON，version=2）：
 * - categories：名称列表（恢复时按名称 upsert，跨设备可合并）
 * - mangas：收藏 + 有阅读状态（历史/章节进度）的漫画全量远端字段 + 分类名称内联
 *   （v0.9.8 起补导「读了没收藏」的漫画：章节进度/历史恢复都依赖 manga 主行存在）
 * - chapters：仅含用户进度的章节（read/bookmark/lastPageRead 任一非默认才导出）
 * - history：阅读历史（定位到 mangaUrl+chapterUrl）
 *
 * v0.9.8：恢复侧空库可落地——章节进度由 UPDATE 改为 upsert（行缺失时补占位章节，
 * syncChapters 后续命中 ON CONFLICT 只刷远端元数据，用户进度原样保留）；
 * 历史恢复前先保证 manga/chapter 行存在（旧版备份只导收藏，补最小主记录）。
 * v0.9.7：SDK 调用（fileIo/ResultSet/RdbStore）统一 try-catch 包裹 + 安全读取助手，
 * 清掉构建期「Function may throw」批量 WARN（行为不变，异常带上下文重抛；
 * importBackup 顺带修复 readSync 抛错时文件句柄不关闭的泄漏）。
 */

import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Database } from '../data/Database';
import { LocalEventBus, EVENT_CATEGORY_CHANGED, EVENT_HISTORY_CHANGED, EVENT_LIBRARY_CHANGED } from './EventBus';

const BACKUP_VERSION: number = 2;

export class BackupCategory {
  name: string = '';
}

export class BackupManga {
  sourceId: number = 0;
  url: string = '';
  title: string = '';
  author: string = '';
  artist: string = '';
  description: string = '';
  genre: string = '';
  status: number = 0;
  coverUrl: string = '';
  favoriteAt: number = 0;
  categories: string[] = [];
}

export class BackupChapter {
  mangaUrl: string = '';
  sourceId: number = 0;
  url: string = '';
  read: boolean = false;
  bookmark: boolean = false;
  lastPageRead: number = 0;
}

export class BackupHistory {
  mangaUrl: string = '';
  sourceId: number = 0;
  chapterUrl: string = '';
  readAt: number = 0;
  readDuration: number = 0;
}

export class BackupData {
  version: number = BACKUP_VERSION;
  createdAt: number = 0;
  categories: BackupCategory[] = [];
  mangas: BackupManga[] = [];
  chapters: BackupChapter[] = [];
  history: BackupHistory[] = [];
}

export class BackupService {
  /** 导出备份到用户选择的文件（DocumentSavePicker） */
  static async exportBackup(): Promise<boolean> {
    const data: BackupData = await BackupService.collect();
    const content: string = JSON.stringify(data);
    const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    options.newFileNames = [`mohen-backup-${BackupService.stamp()}.json`];
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const uris: Array<string> = await docPicker.save(options);
    if (uris.length === 0) {
      return false;
    }
    try {
      const file: fileIo.File = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY);
      try {
        fileIo.writeSync(file.fd, content);
      } finally {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // 关闭失败不掩盖写入异常
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`备份导出失败: ${err.message}`);
    }
    return true;
  }

  /** 从用户选择的文件恢复（DocumentSelectPicker），返回恢复的漫画数，-1 表示取消 */
  static async importBackup(): Promise<number> {
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const uris: Array<string> = await docPicker.select(options);
    if (uris.length === 0) {
      return -1;
    }
    let content: string = '';
    try {
      const file: fileIo.File = fileIo.openSync(uris[0], fileIo.OpenMode.READ_ONLY);
      try {
        const stat: fileIo.Stat = fileIo.statSync(file.fd);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        fileIo.readSync(file.fd, buf);
        const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
        content = decoder.decodeToString(new Uint8Array(buf));
      } finally {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // 关闭失败不掩盖读取异常
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`备份文件读取失败: ${err.message}`);
    }
    const data = JSON.parse(content) as BackupData;
    if (typeof data.version !== 'number' || data.mangas === null || data.mangas === undefined) {
      throw new Error('invalid backup file');
    }
    // 旧版备份可能缺 chapters/history/categories 字段：统一归一为空表再恢复
    if (!Array.isArray(data.categories)) {
      data.categories = [];
    }
    if (!Array.isArray(data.chapters)) {
      data.chapters = [];
    }
    if (!Array.isArray(data.history)) {
      data.history = [];
    }
    const restored: number = await BackupService.restore(data);
    LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
    LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    LocalEventBus.emit(EVENT_HISTORY_CHANGED);
    return restored;
  }

  private static stamp(): string {
    const d: Date = new Date();
    const p: (n: number) => string = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`;
  }

  /** ResultSet 安全读取：列缺失/取值异常统一包装为带列名的 Error */
  private static rsLong(rs: relationalStore.ResultSet, col: string): number {
    try {
      const idx: number = rs.getColumnIndex(col);
      return rs.isColumnNull(idx) ? 0 : rs.getLong(idx);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`column ${col}: ${err.message}`);
    }
  }

  private static rsString(rs: relationalStore.ResultSet, col: string): string {
    try {
      const idx: number = rs.getColumnIndex(col);
      return rs.isColumnNull(idx) ? '' : rs.getString(idx);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`column ${col}: ${err.message}`);
    }
  }

  /** 关闭结果集（finally 里调用；关闭失败不掩盖业务异常） */
  private static closeRs(rs: relationalStore.ResultSet): void {
    try {
      rs.close();
    } catch (e) {
      // ignore
    }
  }

  /** 异常统一包装：带操作名上下文重抛 */
  private static wrap(op: string, e: Object): Error {
    const err = e as BusinessError;
    return new Error(`${op} failed: ${err.message}`);
  }

  private static async collect(): Promise<BackupData> {
    const store: relationalStore.RdbStore = await Database.getInstance().getStore();
    const data: BackupData = new BackupData();
    try {
      data.createdAt = Date.now();

      const rsCat = await store.querySql(`SELECT name FROM category ORDER BY sort_order ASC`);
      try {
        while (rsCat.goToNextRow()) {
          const c: BackupCategory = new BackupCategory();
          c.name = BackupService.rsString(rsCat, 'name');
          data.categories.push(c);
        }
      } finally {
        BackupService.closeRs(rsCat);
      }

      const rsManga = await store.querySql(
        `SELECT * FROM manga
         WHERE user_favorite_at IS NOT NULL
            OR id IN (SELECT DISTINCT manga_id FROM history)
            OR id IN (SELECT DISTINCT manga_id FROM chapter
                      WHERE user_read = 1 OR user_bookmark = 1 OR user_last_page_read > 0)
         ORDER BY user_favorite_at ASC`);
      const mangaIds: number[] = [];
      try {
        while (rsManga.goToNextRow()) {
          const m: BackupManga = new BackupManga();
          m.sourceId = BackupService.rsLong(rsManga, 'source_id');
          m.url = BackupService.rsString(rsManga, 'remote_url');
          m.title = BackupService.rsString(rsManga, 'remote_title');
          m.author = BackupService.rsString(rsManga, 'remote_author');
          m.artist = BackupService.rsString(rsManga, 'remote_artist');
          m.description = BackupService.rsString(rsManga, 'remote_description');
          m.genre = BackupService.rsString(rsManga, 'remote_genre');
          m.status = BackupService.rsLong(rsManga, 'remote_status');
          m.coverUrl = BackupService.rsString(rsManga, 'remote_cover');
          m.favoriteAt = BackupService.rsLong(rsManga, 'user_favorite_at');
          data.mangas.push(m);
          mangaIds.push(BackupService.rsLong(rsManga, 'id'));
        }
      } finally {
        BackupService.closeRs(rsManga);
      }

      const catNameMap: Map<number, string> = new Map<number, string>();
      const rsAllCat = await store.querySql(`SELECT id, name FROM category`);
      try {
        while (rsAllCat.goToNextRow()) {
          catNameMap.set(BackupService.rsLong(rsAllCat, 'id'),
            BackupService.rsString(rsAllCat, 'name'));
        }
      } finally {
        BackupService.closeRs(rsAllCat);
      }
      for (const id of mangaIds) {
        const rsMc = await store.querySql(
          `SELECT category_id FROM manga_category WHERE manga_id = ?`, [id]);
        const names: string[] = [];
        try {
          while (rsMc.goToNextRow()) {
            const cid: number = BackupService.rsLong(rsMc, 'category_id');
            const name: string | undefined = catNameMap.get(cid);
            if (name !== undefined) {
              names.push(name);
            }
          }
        } finally {
          BackupService.closeRs(rsMc);
        }
        data.mangas[mangaIds.indexOf(id)].categories = names;
      }

      const rsCh = await store.querySql(
        `SELECT c.remote_url AS chapter_url, c.user_read, c.user_bookmark, c.user_last_page_read,
           m.remote_url AS manga_url, m.source_id
         FROM chapter c JOIN manga m ON c.manga_id = m.id
         WHERE c.user_read = 1 OR c.user_bookmark = 1 OR c.user_last_page_read > 0
         ORDER BY c.manga_id, c.id`);
      try {
        while (rsCh.goToNextRow()) {
          const c: BackupChapter = new BackupChapter();
          c.mangaUrl = BackupService.rsString(rsCh, 'manga_url');
          c.sourceId = BackupService.rsLong(rsCh, 'source_id');
          c.url = BackupService.rsString(rsCh, 'chapter_url');
          c.read = BackupService.rsLong(rsCh, 'user_read') !== 0;
          c.bookmark = BackupService.rsLong(rsCh, 'user_bookmark') !== 0;
          c.lastPageRead = BackupService.rsLong(rsCh, 'user_last_page_read');
          data.chapters.push(c);
        }
      } finally {
        BackupService.closeRs(rsCh);
      }

      const rsH = await store.querySql(
        `SELECT m.remote_url AS manga_url, m.source_id, c.remote_url AS chapter_url,
           h.read_at, h.read_duration
         FROM history h JOIN manga m ON h.manga_id = m.id JOIN chapter c ON h.chapter_id = c.id`);
      try {
        while (rsH.goToNextRow()) {
          const h: BackupHistory = new BackupHistory();
          h.mangaUrl = BackupService.rsString(rsH, 'manga_url');
          h.sourceId = BackupService.rsLong(rsH, 'source_id');
          h.chapterUrl = BackupService.rsString(rsH, 'chapter_url');
          h.readAt = BackupService.rsLong(rsH, 'read_at');
          h.readDuration = BackupService.rsLong(rsH, 'read_duration');
          data.history.push(h);
        }
      } finally {
        BackupService.closeRs(rsH);
      }
      return data;
    } catch (e) {
      throw BackupService.wrap('collect', e);
    }
  }

  /**
   * 章节进度/历史引用了 (sourceId, url)、但备份未含其主记录的漫画
   * （v0.9.8 之前的备份只导收藏）补一条最小 BackupManga（占位标题 = url）。
   * 不补则章节进度 upsert 的 SELECT 与历史恢复的 JOIN 双重落空。
   */
  private static addMissingManga(out: BackupManga[], known: Set<string>, seen: Set<string>,
    sourceId: number, url: string): void {
    const key: string = `${sourceId}|${url}`;
    if (known.has(key) || seen.has(key)) {
      return;
    }
    seen.add(key);
    const m: BackupManga = new BackupManga();
    m.sourceId = sourceId;
    m.url = url;
    m.title = url;
    out.push(m);
  }

  private static async restore(data: BackupData): Promise<number> {
    const store: relationalStore.RdbStore = await Database.getInstance().getStore();
    const now: number = Date.now();
    try {
      /** 分类名称 -> 本地 id（缺则建） */
      const catIdByName: Map<string, number> = new Map<string, number>();
      const rsCat = await store.querySql(`SELECT id, name FROM category`);
      try {
        while (rsCat.goToNextRow()) {
          catIdByName.set(BackupService.rsString(rsCat, 'name'),
            BackupService.rsLong(rsCat, 'id'));
        }
      } finally {
        BackupService.closeRs(rsCat);
      }
      for (const backupCat of data.categories) {
        if (catIdByName.has(backupCat.name)) {
          continue;
        }
        const rsMax = await store.querySql(`SELECT max(sort_order) AS mo FROM category`);
        let next: number = 0;
        try {
          if (rsMax.goToNextRow()) {
            next = BackupService.rsLong(rsMax, 'mo') + 1;
          }
        } finally {
          BackupService.closeRs(rsMax);
        }
        await store.executeSql(
          `INSERT INTO category(name, sort_order, flags) VALUES(?, ?, 0)`, [backupCat.name, next]);
        const rsNew = await store.querySql(
          `SELECT id FROM category WHERE name = ? AND sort_order = ? LIMIT 1`, [backupCat.name, next]);
        try {
          if (rsNew.goToNextRow()) {
            catIdByName.set(backupCat.name, BackupService.rsLong(rsNew, 'id'));
          }
        } finally {
          BackupService.closeRs(rsNew);
        }
      }

      /** 章节/历史引用但备份缺失主记录的漫画：补最小记录（见 addMissingManga） */
      const knownKeys: Set<string> = new Set<string>();
      for (const bm of data.mangas) {
        knownKeys.add(`${bm.sourceId}|${bm.url}`);
      }
      const allMangas: BackupManga[] = data.mangas.slice();
      const seenKeys: Set<string> = new Set<string>();
      for (const bc of data.chapters) {
        BackupService.addMissingManga(allMangas, knownKeys, seenKeys, bc.sourceId, bc.mangaUrl);
      }
      for (const bh of data.history) {
        BackupService.addMissingManga(allMangas, knownKeys, seenKeys, bh.sourceId, bh.mangaUrl);
      }

      let restored: number = 0;
      for (const bm of allMangas) {
        // favoriteAt = 0 表示「读了没收藏」：落 NULL 而非 now，避免恢复后全书架
        await store.executeSql(
          `INSERT INTO manga(source_id, remote_url, remote_title, remote_author, remote_artist,
             remote_description, remote_genre, remote_status, remote_cover, remote_update_strategy,
             user_notes, user_favorite_at, state_initialized, state_chapter_last_update)
          VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, 0, '', ?, 1, ?)
          ON CONFLICT(source_id, remote_url) DO UPDATE SET
            user_favorite_at = CASE WHEN excluded.user_favorite_at IS NOT NULL
              AND manga.user_favorite_at IS NULL
              THEN excluded.user_favorite_at ELSE manga.user_favorite_at END`,
          [bm.sourceId, bm.url, bm.title, bm.author, bm.artist, bm.description, bm.genre,
            bm.status, bm.coverUrl, bm.favoriteAt > 0 ? bm.favoriteAt : null, now]);
        const rsM = await store.querySql(
          `SELECT id FROM manga WHERE source_id = ? AND remote_url = ? LIMIT 1`, [bm.sourceId, bm.url]);
        let mangaId: number = 0;
        try {
          if (rsM.goToNextRow()) {
            mangaId = BackupService.rsLong(rsM, 'id');
          }
        } finally {
          BackupService.closeRs(rsM);
        }
        if (mangaId === 0) {
          continue;
        }
        restored += 1;
        await store.executeSql(`DELETE FROM manga_category WHERE manga_id = ?`, [mangaId]);
        for (const catName of bm.categories) {
          const cid: number | undefined = catIdByName.get(catName);
          if (cid === undefined) {
            continue;
          }
          await store.executeSql(
            `INSERT OR IGNORE INTO manga_category(manga_id, category_id) VALUES(?, ?)`,
            [mangaId, cid]);
        }
      }

      /**
       * 章节进度 upsert（v0.9.8）：行缺失时补「占位章节」（remote_name 空、
       * remote_order 按备份序号），空库恢复不再 0 行命中；行已存在时只并进度
       * （read/bookmark 取或、lastPageRead 取 max），远端元数据与正式排序不动。
       * 后续详情页 syncChapters 命中 ON CONFLICT 只刷远端字段，用户进度保留。
       */
      const placeholderOrder: Map<string, number> = new Map<string, number>();
      for (const bc of data.chapters) {
        const orderKey: string = `${bc.sourceId}|${bc.mangaUrl}`;
        const prevOrder: number | undefined = placeholderOrder.get(orderKey);
        const nextOrder: number = prevOrder === undefined ? 0 : prevOrder + 1;
        placeholderOrder.set(orderKey, nextOrder);
        await store.executeSql(
          `INSERT INTO chapter(manga_id, remote_url, remote_name, remote_scanlator,
             remote_chapter_number, remote_date_upload, remote_order,
             user_read, user_bookmark, user_last_page_read, state_date_fetch)
           SELECT m.id, ?, '', NULL, 0, NULL, ?, ?, ?, ?, 0
           FROM manga m WHERE m.source_id = ? AND m.remote_url = ?
           ON CONFLICT(manga_id, remote_url) DO UPDATE SET
             user_read = CASE WHEN ? = 1 THEN 1 ELSE chapter.user_read END,
             user_bookmark = CASE WHEN ? = 1 THEN 1 ELSE chapter.user_bookmark END,
             user_last_page_read = max(chapter.user_last_page_read, ?)`,
          [bc.url, nextOrder, bc.read ? 1 : 0, bc.bookmark ? 1 : 0, bc.lastPageRead,
            bc.sourceId, bc.mangaUrl,
            bc.read ? 1 : 0, bc.bookmark ? 1 : 0, bc.lastPageRead]);
      }

      // 历史恢复：chapter 行已由上面的进度 upsert 保证存在（空库不再 JOIN 0 行）
      for (const bh of data.history) {
        await store.executeSql(
          `INSERT INTO history(manga_id, chapter_id, read_at, read_duration)
           SELECT m.id, c.id, ?, ?
           FROM manga m JOIN chapter c ON c.manga_id = m.id
           WHERE m.source_id = ? AND m.remote_url = ? AND c.remote_url = ?
           LIMIT 1
           ON CONFLICT(chapter_id) DO UPDATE SET
             read_at = excluded.read_at,
             read_duration = max(history.read_duration, excluded.read_duration)`,
          [bh.readAt, bh.readDuration, bh.sourceId, bh.mangaUrl, bh.chapterUrl]);
      }
      return restored;
    } catch (e) {
      throw BackupService.wrap('restore', e);
    }
  }
}
