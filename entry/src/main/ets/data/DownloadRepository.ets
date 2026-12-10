/**
 * 墨痕 Mohen - 下载数据层（v0.10）
 * download 表 CRUD：队列状态全在库不在盘（设计定稿），取消即删行。
 * 风格对齐 MangaRepository：SDK 调用 try-catch 包裹 + ResultSet 安全读取助手。
 */

import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DownloadTask, DownloadQueueItem, DownloadState } from '../model/DownloadModels';
import { Database } from './Database';

const TAG: string = 'MohenDlRepo';

function rsLong(rs: relationalStore.ResultSet, col: string): number {
  try {
    const idx: number = rs.getColumnIndex(col);
    return rs.isColumnNull(idx) ? 0 : rs.getLong(idx);
  } catch (e) {
    const err = e as BusinessError;
    throw new Error(`column ${col}: ${err.message}`);
  }
}

function rsString(rs: relationalStore.ResultSet, col: string, def: string = ''): string {
  try {
    const idx: number = rs.getColumnIndex(col);
    return rs.isColumnNull(idx) ? def : rs.getString(idx);
  } catch (e) {
    const err = e as BusinessError;
    throw new Error(`column ${col}: ${err.message}`);
  }
}

function closeRs(rs: relationalStore.ResultSet): void {
  try {
    rs.close();
  } catch (e) {
    // ignore
  }
}

function dbWrap(op: string, e: Object): Error {
  const err = e as BusinessError;
  return new Error(`${op} failed: ${err.message}`);
}

function taskFromRow(rs: relationalStore.ResultSet): DownloadTask {
  const t: DownloadTask = new DownloadTask();
  t.id = rsLong(rs, 'id');
  t.chapterId = rsLong(rs, 'chapter_id');
  t.mangaId = rsLong(rs, 'manga_id');
  t.state = rsString(rs, 'state');
  t.pagesTotal = rsLong(rs, 'pages_total');
  t.pagesDone = rsLong(rs, 'pages_done');
  t.mangaDir = rsString(rs, 'manga_dir');
  t.relPath = rsString(rs, 'rel_path');
  t.error = rsString(rs, 'error');
  t.createdAt = rsLong(rs, 'created_at');
  t.updatedAt = rsLong(rs, 'updated_at');
  return t;
}

export async function getDownloadByChapterId(chapterId: number): Promise<DownloadTask | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT * FROM download WHERE chapter_id = ?`, [chapterId]);
    try {
      if (rs.goToNextRow()) {
        return taskFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getDownloadByChapterId', e);
  }
}

export async function getDownloadsByMangaId(mangaId: number): Promise<DownloadTask[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT * FROM download WHERE manga_id = ? ORDER BY created_at ASC`, [mangaId]);
    const list: DownloadTask[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(taskFromRow(rs));
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getDownloadsByMangaId', e);
  }
}

/** 该漫画任一下载行的作品目录名（无记录返回空串；跨章复用目录用） */
export async function getDownloadMangaDir(mangaId: number): Promise<string> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT manga_dir FROM download WHERE manga_id = ? AND manga_dir != '' LIMIT 1`, [mangaId]);
    try {
      if (rs.goToNextRow()) {
        return rsString(rs, 'manga_dir');
      }
      return '';
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getDownloadMangaDir', e);
  }
}

/** 下一个排队任务（全局 FIFO；串行队列每轮取一个） */
export async function getNextQueuedDownload(): Promise<DownloadTask | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT * FROM download WHERE state = ? ORDER BY created_at ASC LIMIT 1`,
      [DownloadState.QUEUED]);
    try {
      if (rs.goToNextRow()) {
        return taskFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getNextQueuedDownload', e);
  }
}

export async function hasQueuedDownload(): Promise<boolean> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT count(*) AS cnt FROM download WHERE state = ?`, [DownloadState.QUEUED]);
    try {
      if (rs.goToNextRow()) {
        return rsLong(rs, 'cnt') > 0;
      }
      return false;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('hasQueuedDownload', e);
  }
}

export async function insertDownloadRecord(task: DownloadTask): Promise<number> {
  try {
    const store = await Database.getInstance().getStore();
    const now: number = Date.now();
    const values: relationalStore.ValuesBucket = {
      'chapter_id': task.chapterId,
      'manga_id': task.mangaId,
      'state': task.state,
      'pages_total': task.pagesTotal,
      'pages_done': task.pagesDone,
      'manga_dir': task.mangaDir,
      'rel_path': task.relPath,
      'error': task.error,
      'created_at': now,
      'updated_at': now
    };
    const rowId: number = await store.insert('download', values);
    if (rowId < 0) {
      throw new Error('insertDownloadRecord rejected (UNIQUE conflict)');
    }
    return rowId;
  } catch (e) {
    throw dbWrap('insertDownloadRecord', e);
  }
}

export async function updateDownloadState(id: number, state: string, error: string): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE download SET state = ?, error = ?, updated_at = ? WHERE id = ?`,
      [state, error, Date.now(), id]);
  } catch (e) {
    throw dbWrap('updateDownloadState', e);
  }
}

export async function updateDownloadProgress(id: number,
  pagesTotal: number, pagesDone: number): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE download SET pages_total = ?, pages_done = ?, updated_at = ? WHERE id = ?`,
      [pagesTotal, pagesDone, Date.now(), id]);
  } catch (e) {
    throw dbWrap('updateDownloadProgress', e);
  }
}

/** 成功收尾：state=done + rel_path */
export async function finishDownloadRecord(id: number, relPath: string): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE download SET state = ?, rel_path = ?, error = '', updated_at = ? WHERE id = ?`,
      [DownloadState.DONE, relPath, Date.now(), id]);
  } catch (e) {
    throw dbWrap('finishDownloadRecord', e);
  }
}

export async function deleteDownloadRecord(id: number): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(`DELETE FROM download WHERE id = ?`, [id]);
  } catch (e) {
    throw dbWrap('deleteDownloadRecord', e);
  }
}

/** 冷启动恢复：进程被杀时 state=downloading → 转 paused（保留 tmp 供续传） */
export async function markInterruptedDownloadingPaused(): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE download SET state = ?, updated_at = ? WHERE state = ?`,
      [DownloadState.PAUSED, Date.now(), DownloadState.DOWNLOADING]);
  } catch (e) {
    throw dbWrap('markInterruptedDownloadingPaused', e);
  }
}

/** 队列整体暂停（长时任务被用户划掉时）：queued/downloading → paused */
export async function pauseAllActiveDownloads(): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE download SET state = ?, updated_at = ? WHERE state IN (?, ?)`,
      [DownloadState.PAUSED, Date.now(), DownloadState.QUEUED, DownloadState.DOWNLOADING]);
  } catch (e) {
    throw dbWrap('pauseAllActiveDownloads', e);
  }
}

/** 全部下载记录（孤儿 tmp 清理等遍历场景） */
export async function getAllDownloads(): Promise<DownloadTask[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT * FROM download`);
    const list: DownloadTask[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(taskFromRow(rs));
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    hilog.warn(0x0000, TAG, `getAllDownloads failed: ${(e as BusinessError).message}`);
    return [];
  }
}

/**
 * 队列页视图（v0.10 Phase B）：download JOIN chapter/manga，
 * 活跃态在前（downloading → queued → paused → failed）、已完成在后。
 */
export async function getDownloadQueueItems(): Promise<DownloadQueueItem[]> {
  try {
    const store = await Database.getInstance().getStore();
    hilog.debug(0x0000, TAG, 'queue query start');
    const rs = await store.querySql(
      `SELECT d.*, c.remote_name AS chapter_name, c.remote_order AS chapter_order, ` +
      `m.remote_title AS manga_title FROM download d ` +
      `LEFT JOIN chapter c ON c.id = d.chapter_id ` +
      `LEFT JOIN manga m ON m.id = d.manga_id ` +
      `ORDER BY CASE d.state WHEN '${DownloadState.DOWNLOADING}' THEN 0 ` +
      `WHEN '${DownloadState.QUEUED}' THEN 1 WHEN '${DownloadState.PAUSED}' THEN 2 ` +
      `WHEN '${DownloadState.FAILED}' THEN 3 ELSE 4 END, d.created_at ASC, d.id ASC`);
    const list: DownloadQueueItem[] = [];
    try {
      while (rs.goToNextRow()) {
        const it: DownloadQueueItem = new DownloadQueueItem();
        it.id = rsLong(rs, 'id');
        it.chapterId = rsLong(rs, 'chapter_id');
        it.mangaId = rsLong(rs, 'manga_id');
        it.state = rsString(rs, 'state');
        it.pagesTotal = rsLong(rs, 'pages_total');
        it.pagesDone = rsLong(rs, 'pages_done');
        it.mangaDir = rsString(rs, 'manga_dir');
        it.relPath = rsString(rs, 'rel_path');
        it.error = rsString(rs, 'error');
        it.createdAt = rsLong(rs, 'created_at');
        it.updatedAt = rsLong(rs, 'updated_at');
        it.chapterName = rsString(rs, 'chapter_name');
        it.chapterOrder = rsLong(rs, 'chapter_order');
        it.mangaTitle = rsString(rs, 'manga_title');
        list.push(it);
      }
    } finally {
      closeRs(rs);
    }
    hilog.debug(0x0000, TAG, `queue query ok: ${list.length} rows`);
    return list;
  } catch (e) {
    hilog.warn(0x0000, TAG, `getDownloadQueueItems failed: ${(e as BusinessError).message}`);
    return [];
  }
}

/** 全部继续（队列页）：paused → queued，返回续跑章数 */
export async function resumeAllPausedDownloads(): Promise<number> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT count(*) AS cnt FROM download WHERE state = ?`, [DownloadState.PAUSED]);
    let cnt: number = 0;
    try {
      if (rs.goToNextRow()) {
        cnt = rsLong(rs, 'cnt');
      }
    } finally {
      closeRs(rs);
    }
    if (cnt > 0) {
      await store.executeSql(
        `UPDATE download SET state = ?, updated_at = ? WHERE state = ?`,
        [DownloadState.QUEUED, Date.now(), DownloadState.PAUSED]);
    }
    return cnt;
  } catch (e) {
    throw dbWrap('resumeAllPausedDownloads', e);
  }
}
