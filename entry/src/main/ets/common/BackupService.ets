/**
 * 墨痕 Mohen - 备份/恢复服务
 * 对应 Mihon 的 BackupCreator/BackupRestorer（JSON 简化版，参考 TachiyomiOH BackupService）。
 *
 * 格式（JSON，version=1）：
 * - categories：名称列表（恢复时按名称 upsert，跨设备可合并）
 * - mangas：收藏漫画全量远端字段 + 分类名称内联
 * - chapters：仅含用户进度的章节（read/bookmark/lastPageRead 任一非默认才导出）
 * - history：阅读历史（定位到 mangaUrl+chapterUrl）
 *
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

const BACKUP_VERSION: number = 1;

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
        `SELECT * FROM manga WHERE user_favorite_at IS NOT NULL ORDER BY user_favorite_at ASC`);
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
         WHERE c.user_read = 1 OR c.user_bookmark = 1 OR c.user_last_page_read > 0`);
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

      let restored: number = 0;
      for (const bm of data.mangas) {
        await store.executeSql(
          `INSERT INTO manga(source_id, remote_url, remote_title, remote_author, remote_artist,
             remote_description, remote_genre, remote_status, remote_cover, remote_update_strategy,
             user_notes, user_favorite_at, state_initialized, state_chapter_last_update)
          VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, 0, '', ?, 1, ?)
          ON CONFLICT(source_id, remote_url) DO UPDATE SET
            user_favorite_at = CASE WHEN manga.user_favorite_at IS NULL
              THEN excluded.user_favorite_at ELSE manga.user_favorite_at END`,
          [bm.sourceId, bm.url, bm.title, bm.author, bm.artist, bm.description, bm.genre,
            bm.status, bm.coverUrl, bm.favoriteAt > 0 ? bm.favoriteAt : now, now]);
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

      for (const bc of data.chapters) {
        await store.executeSql(
          `UPDATE chapter SET
             user_read = CASE WHEN ? = 1 THEN 1 ELSE user_read END,
             user_bookmark = CASE WHEN ? = 1 THEN 1 ELSE user_bookmark END,
             user_last_page_read = max(user_last_page_read, ?)
           WHERE manga_id = (SELECT id FROM manga WHERE source_id = ? AND remote_url = ?)
             AND remote_url = ?`,
          [bc.read ? 1 : 0, bc.bookmark ? 1 : 0, bc.lastPageRead, bc.sourceId, bc.mangaUrl, bc.url]);
      }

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
