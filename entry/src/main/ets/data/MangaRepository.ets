/**
 * 墨痕 Mohen - 数据仓库层
 * 对应 Mihon 的 data 模块中各 *Repository。目前为文件级导出函数，
 * 后续量大可再按 Manga/Chapter/History 拆分文件。
 * v0.9.7：SDK 调用统一 try-catch 包裹 + ResultSet 安全读取助手，
 * 清掉构建期「Function may throw」批量 WARN（行为不变，异常统一带上下文重抛）。
 */

import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Chapter, Category, HistoryItem, Manga } from '../model/MangaModels';
import { SManga, SChapter } from '../model/SourceModels';
import { Database } from './Database';

const MANGA_COLUMNS: string = 'id, source_id, remote_url, remote_title, remote_author, remote_artist,' +
  ' remote_description, remote_genre, remote_status, remote_cover, remote_update_strategy,' +
  ' user_favorite_at, user_notes, state_initialized';

/** ResultSet 读取助手：列缺失/取值异常统一包装为带列名的 Error */
function rsLong(rs: relationalStore.ResultSet, col: string): number {
  try {
    const idx: number = rs.getColumnIndex(col);
    return rs.isColumnNull(idx) ? 0 : rs.getLong(idx);
  } catch (e) {
    const err = e as BusinessError;
    throw new Error(`column ${col}: ${err.message}`);
  }
}

function rsDouble(rs: relationalStore.ResultSet, col: string): number {
  try {
    const idx: number = rs.getColumnIndex(col);
    return rs.isColumnNull(idx) ? 0 : rs.getDouble(idx);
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

/** 关闭结果集（finally 里调用；关闭失败不掩盖业务异常） */
function closeRs(rs: relationalStore.ResultSet): void {
  try {
    rs.close();
  } catch (e) {
    // ignore
  }
}

/** 异常统一包装：带操作名上下文重抛 */
function dbWrap(op: string, e: Object): Error {
  const err = e as BusinessError;
  return new Error(`${op} failed: ${err.message}`);
}

function mangaFromRow(rs: relationalStore.ResultSet): Manga {
  const m: Manga = new Manga();
  m.id = rsLong(rs, 'id');
  m.sourceId = rsLong(rs, 'source_id');
  m.url = rsString(rs, 'remote_url');
  m.title = rsString(rs, 'remote_title');
  m.author = rsString(rs, 'remote_author');
  m.artist = rsString(rs, 'remote_artist');
  m.description = rsString(rs, 'remote_description');
  m.genre = rsString(rs, 'remote_genre', '[]');
  m.status = rsLong(rs, 'remote_status');
  m.coverUrl = rsString(rs, 'remote_cover');
  m.updateStrategy = rsLong(rs, 'remote_update_strategy');
  m.favoriteAt = rsLong(rs, 'user_favorite_at');
  m.favorite = m.favoriteAt > 0;
  m.notes = rsString(rs, 'user_notes');
  m.initialized = rsLong(rs, 'state_initialized') !== 0;
  return m;
}

function chapterFromRow(rs: relationalStore.ResultSet): Chapter {
  const c: Chapter = new Chapter();
  c.id = rsLong(rs, 'id');
  c.mangaId = rsLong(rs, 'manga_id');
  c.url = rsString(rs, 'remote_url');
  c.name = rsString(rs, 'remote_name');
  c.scanlator = rsString(rs, 'remote_scanlator');
  c.chapterNumber = rsDouble(rs, 'remote_chapter_number');
  c.dateUpload = rsLong(rs, 'remote_date_upload');
  c.order = rsLong(rs, 'remote_order');
  c.read = rsLong(rs, 'user_read') !== 0;
  c.bookmark = rsLong(rs, 'user_bookmark') !== 0;
  c.lastPageRead = rsLong(rs, 'user_last_page_read');
  c.dateFetch = rsLong(rs, 'state_date_fetch');
  return c;
}

export async function getMangaById(id: number): Promise<Manga | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT ${MANGA_COLUMNS} FROM manga WHERE id = ?`, [id]);
    try {
      if (rs.goToNextRow()) {
        return mangaFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getMangaById', e);
  }
}

/**
 * 收藏列表（书架页），附带章节总数子查询。
 * categoryId = 0 表示全部分类；否则仅返回该分类下的收藏（Mihon 书架按分类过滤）。
 */
export async function getFavoriteManga(categoryId: number = 0): Promise<Manga[]> {
  try {
    const store = await Database.getInstance().getStore();
    const where: string = categoryId > 0
      ? `FROM manga JOIN manga_category mc ON mc.manga_id = manga.id
          WHERE manga.user_favorite_at IS NOT NULL AND mc.category_id = ${categoryId}`
      : `FROM manga WHERE user_favorite_at IS NOT NULL`;
    const rs = await store.querySql(
      `SELECT ${MANGA_COLUMNS},
        (SELECT count(*) FROM chapter c WHERE c.manga_id = manga.id) AS chapter_count
       ${where} ORDER BY manga.user_favorite_at DESC`);
    const list: Manga[] = [];
    try {
      while (rs.goToNextRow()) {
        const m: Manga = mangaFromRow(rs);
        m.chapterCount = rsLong(rs, 'chapter_count');
        list.push(m);
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getFavoriteManga', e);
  }
}

// ==================== 分类/收藏夹 ====================

function categoryFromRow(rs: relationalStore.ResultSet): Category {
  const c: Category = new Category();
  c.id = rsLong(rs, 'id');
  c.name = rsString(rs, 'name');
  c.sortOrder = rsLong(rs, 'sort_order');
  c.flags = rsLong(rs, 'flags');
  return c;
}

/** 全部分类，按 sort_order 排序 */
export async function getCategories(): Promise<Category[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT * FROM category ORDER BY sort_order ASC`);
    const list: Category[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(categoryFromRow(rs));
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getCategories', e);
  }
}

/**
 * 保证「默认」分类存在并返回其 id（Mihon 建库即插入 Default 分类；
 * 本项目改为首次需要时懒创建，避免空库显示无意义分类）。
 */
export async function ensureDefaultCategory(): Promise<number> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT id FROM category WHERE name = '默认' LIMIT 1`);
    try {
      if (rs.goToNextRow()) {
        return rsLong(rs, 'id');
      }
    } finally {
      closeRs(rs);
    }
    await store.executeSql(
      `INSERT INTO category(name, sort_order, flags) VALUES('默认', 0, 0)`);
    const rs2 = await store.querySql(`SELECT id FROM category WHERE name = '默认' LIMIT 1`);
    try {
      if (rs2.goToNextRow()) {
        return rsLong(rs2, 'id');
      }
    } finally {
      closeRs(rs2);
    }
    throw new Error('ensureDefaultCategory failed');
  } catch (e) {
    throw dbWrap('ensureDefaultCategory', e);
  }
}

/** 新建分类（sort_order 取当前最大值 +1），返回新 id */
export async function insertCategory(name: string): Promise<number> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT max(sort_order) AS mo FROM category`);
    let next: number = 0;
    try {
      if (rs.goToNextRow()) {
        next = rsLong(rs, 'mo') + 1;
      }
    } finally {
      closeRs(rs);
    }
    await store.executeSql(
      `INSERT INTO category(name, sort_order, flags) VALUES(?, ?, 0)`, [name, next]);
    const rs2 = await store.querySql(
      `SELECT id FROM category WHERE name = ? AND sort_order = ? LIMIT 1`, [name, next]);
    try {
      if (rs2.goToNextRow()) {
        return rsLong(rs2, 'id');
      }
    } finally {
      closeRs(rs2);
    }
    throw new Error('insertCategory failed');
  } catch (e) {
    throw dbWrap('insertCategory', e);
  }
}

/** 重命名分类 */
export async function renameCategory(id: number, name: string): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(`UPDATE category SET name = ? WHERE id = ?`, [name, id]);
  } catch (e) {
    throw dbWrap('renameCategory', e);
  }
}

/** 删除分类（关联表级联清理；不影响漫画本体与收藏状态） */
export async function deleteCategory(id: number): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(`DELETE FROM manga_category WHERE category_id = ?`, [id]);
    await store.executeSql(`DELETE FROM category WHERE id = ?`, [id]);
  } catch (e) {
    throw dbWrap('deleteCategory', e);
  }
}

/** 漫画当前所属分类 */
export async function getCategoriesForManga(mangaId: number): Promise<Category[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT category.* FROM category
        JOIN manga_category mc ON mc.category_id = category.id
        WHERE mc.manga_id = ? ORDER BY category.sort_order ASC`, [mangaId]);
    const list: Category[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(categoryFromRow(rs));
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getCategoriesForManga', e);
  }
}

/** 覆盖式设置漫画所属分类（收藏时调用；传空数组即解除全部关联） */
export async function setMangaCategories(mangaId: number, categoryIds: number[]): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(`DELETE FROM manga_category WHERE manga_id = ?`, [mangaId]);
    for (const cid of categoryIds) {
      await store.executeSql(
        `INSERT OR IGNORE INTO manga_category(manga_id, category_id) VALUES(?, ?)`,
        [mangaId, cid]);
    }
  } catch (e) {
    throw dbWrap('setMangaCategories', e);
  }
}

// ==================== 图源启停 ====================

/** 已禁用图源的 id 集合（source 表仅存禁用/变更行，缺省视为启用） */
export async function getDisabledSourceIds(): Promise<Set<number>> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT id FROM source WHERE enabled = 0`);
    const set = new Set<number>();
    try {
      while (rs.goToNextRow()) {
        set.add(rsLong(rs, 'id'));
      }
    } finally {
      closeRs(rs);
    }
    return set;
  } catch (e) {
    throw dbWrap('getDisabledSourceIds', e);
  }
}

/** 启用/禁用图源（图源管理页 Toggle 用） */
export async function setSourceEnabled(id: number, enabled: boolean): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `INSERT INTO source(id, enabled) VALUES(?, ?)
       ON CONFLICT(id) DO UPDATE SET enabled = excluded.enabled`,
      [id, enabled ? 1 : 0]);
  } catch (e) {
    throw dbWrap('setSourceEnabled', e);
  }
}

/** Manga -> SManga（调用图源接口时使用） */
export function mangaToSManga(m: Manga): SManga {
  const s: SManga = {
    url: m.url,
    title: m.title,
    author: m.author,
    artist: m.artist,
    description: m.description,
    genre: m.genre,
    status: m.status,
    thumbnailUrl: m.coverUrl,
    updateStrategy: m.updateStrategy,
    initialized: m.initialized
  };
  return s;
}

/**
 * 网络漫画入库（对应上游 insertNetworkManga）：
 * 新条目插入；已存在且未收藏的条目刷新远端字段；书架内条目保持用户已有数据。
 * 返回入库后的 Manga。
 */
export async function insertNetworkManga(sourceId: number, s: SManga): Promise<Manga> {
  try {
    const store = await Database.getInstance().getStore();
    const now = Date.now();
    await store.executeSql(
      `INSERT INTO manga(source_id, remote_url, remote_title, remote_author, remote_artist,
         remote_description, remote_genre, remote_status, remote_cover, remote_update_strategy,
         user_notes, state_initialized, state_chapter_last_update)
       VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(source_id, remote_url) DO UPDATE SET
         remote_title = excluded.remote_title,
         remote_cover = excluded.remote_cover
       WHERE manga.user_favorite_at IS NULL`,
      [sourceId, s.url, s.title, s.author, s.artist, s.description, s.genre, s.status,
        s.thumbnailUrl, s.updateStrategy, '', s.initialized ? 1 : 0, now]);
    const existing = await getMangaByUrlAndSource(sourceId, s.url);
    if (existing === null) {
      throw new Error(`insertNetworkManga failed for ${s.url}`);
    }
    return existing;
  } catch (e) {
    throw dbWrap('insertNetworkManga', e);
  }
}

export async function getMangaByUrlAndSource(sourceId: number, url: string): Promise<Manga | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT ${MANGA_COLUMNS} FROM manga WHERE source_id = ? AND remote_url = ?`, [sourceId, url]);
    try {
      if (rs.goToNextRow()) {
        return mangaFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getMangaByUrlAndSource', e);
  }
}

/** 图源详情回填（fetchMangaDetails 之后调用） */
export async function updateMangaDetails(id: number, s: SManga): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE manga SET
         remote_title = ?, remote_author = ?, remote_artist = ?, remote_description = ?,
         remote_genre = ?, remote_status = ?, remote_cover = ?, remote_update_strategy = ?,
         state_initialized = 1
       WHERE id = ?`,
      [s.title, s.author, s.artist, s.description, s.genre, s.status, s.thumbnailUrl,
        s.updateStrategy, id]);
  } catch (e) {
    throw dbWrap('updateMangaDetails', e);
  }
}

/** 加入/移出书架（移出时顺带清分类关联，与上游行为一致） */
export async function setMangaFavorite(id: number, favorite: boolean): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    if (favorite) {
      const now = Date.now();
      await store.executeSql(
        `UPDATE manga SET user_favorite_at = ? WHERE id = ?`, [now, id]);
    } else {
      await store.executeSql(
        `UPDATE manga SET user_favorite_at = NULL WHERE id = ?`, [id]);
      await store.executeSql(
        `DELETE FROM manga_category WHERE manga_id = ?`, [id]);
    }
  } catch (e) {
    throw dbWrap('setMangaFavorite', e);
  }
}

/**
 * 书架已收藏键集合（`${sourceId}:${remoteUrl}`）：
 * 全局搜索结果标记「已在书架」用（2.5），一次查询避免逐条 getMangaByUrlAndSource。
 */
export async function getFavoritedKeys(): Promise<Set<string>> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT source_id, remote_url FROM manga WHERE user_favorite_at IS NOT NULL`);
    const keys: Set<string> = new Set();
    try {
      while (rs.goToNextRow()) {
        const sid: number = rsLong(rs, 'source_id');
        const url: string = rsString(rs, 'remote_url');
        keys.add(`${sid}:${url}`);
      }
    } finally {
      closeRs(rs);
    }
    return keys;
  } catch (e) {
    throw dbWrap('getFavoritedKeys', e);
  }
}

/** 章节列表（按 remote_order 升序） */
export async function getChaptersByMangaId(mangaId: number): Promise<Chapter[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT * FROM chapter WHERE manga_id = ? ORDER BY remote_order ASC`, [mangaId]);
    const list: Chapter[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(chapterFromRow(rs));
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getChaptersByMangaId', e);
  }
}

/**
 * 图源章节列表同步入库（对应上游 syncChapters，事务式增量）：
 * 1. 新章节 INSERT；已存在章节 UPDATE 远端元数据（name/scanlator/number/date_upload/order），
 *    user_*（已读/书签/进度）原样保留；
 *    remote_order 跟随最新抓取（v0.9.8）：备份恢复补的占位章节序号不可靠，
 *    必须靠首次同步刷成正式序号，否则占位 0 基序与同步 0 基序混序破坏翻章；
 * 2. 上游已移除且本地未读的章节删除（已读章节保留，防站点临时抽风丢用户进度）；
 * 3. 全程单事务，500+ 章不逐条落盘。
 */
export async function syncChapters(mangaId: number, chapters: SChapter[]): Promise<void> {
  const store = await Database.getInstance().getStore();
  const now = Date.now();
  const urls: Set<string> = new Set();
  try {
    store.beginTransaction();
    for (let i = 0; i < chapters.length; i++) {
      const c: SChapter = chapters[i];
      urls.add(c.url);
      await store.executeSql(
        `INSERT INTO chapter(manga_id, remote_url, remote_name, remote_scanlator,
           remote_chapter_number, remote_date_upload, remote_order, user_read, user_bookmark,
           user_last_page_read, state_date_fetch)
         VALUES(?, ?, ?, ?, ?, ?, ?, 0, 0, 0, ?)
         ON CONFLICT(manga_id, remote_url) DO UPDATE SET
           remote_name = excluded.remote_name,
           remote_scanlator = excluded.remote_scanlator,
           remote_chapter_number = excluded.remote_chapter_number,
           remote_date_upload = excluded.remote_date_upload,
           remote_order = excluded.remote_order`,
        [mangaId, c.url, c.name, c.scanlator, c.chapterNumber, c.dateUpload, i, now]);
    }
    const rs = await store.querySql(
      `SELECT id, remote_url FROM chapter WHERE manga_id = ?`, [mangaId]);
    const staleIds: number[] = [];
    try {
      while (rs.goToNextRow()) {
        const url: string = rsString(rs, 'remote_url');
        if (!urls.has(url)) {
          staleIds.push(rsLong(rs, 'id'));
        }
      }
    } finally {
      closeRs(rs);
    }
    for (const id of staleIds) {
      await store.executeSql(`DELETE FROM history WHERE chapter_id = ?`, [id]);
      await store.executeSql(
        `DELETE FROM chapter WHERE id = ? AND user_read = 0`, [id]);
    }
    await store.executeSql(
      `UPDATE manga SET state_chapter_last_update = ? WHERE id = ?`, [now, mangaId]);
    store.commit();
  } catch (e) {
    try {
      store.rollBack();
    } catch (e2) {
      // 回滚失败不掩盖原始异常
    }
    throw dbWrap(`syncChapters ${mangaId}`, e);
  }
}

/** 迁移换绑后的统计信息（供 UI toast 展示） */
export interface MigrationStats {
  /** 按章节号成功迁移的已读标记数 */
  carriedRead: number;
  /** 成功重映射的阅读历史行数 */
  historyKept: number;
  /** 成功重映射的下载记录数 */
  downloadKept: number;
}

/** 迁移过程中旧章节的进度快照（模块内部用） */
class MigChapterSnapshot {
  id: number = 0;
  remoteNumber: number = 0;
  read: boolean = false;
  bookmark: boolean = false;
  lastPageRead: number = 0;
}

/** 迁移过程中旧阅读历史的快照 */
class MigHistorySnapshot {
  id: number = 0;
  remoteNumber: number = 0;
  readAt: number = 0;
}

/** 迁移过程中旧下载记录的快照 */
class MigDownloadSnapshot {
  id: number = 0;
  remoteNumber: number = 0;
  updatedAt: number = 0;
}

/**
 * 跨源迁移（对应 Mihon MangaMigration 有损迁移的简化版）：
 * 将 mangaId 对应的收藏漫画从当前源换绑到 newSourceId 下的新地址 s.url，
 * 在单个事务内完成：
 *  1. 快照旧章节的进度（user_read/user_bookmark/user_last_page_read）与
 *     history/download 关联行；
 *  2. 目标 (source_id, remote_url) 已被其他 manga 行占用时——若该行已收藏则抛错拒绝；
 *     未收藏（浏览残留）则连章清掉让位（下载文件不删）；
 *  3. UPDATE manga 行换绑（收藏/分类/笔记等用户字段不动）；
 *  4. 删旧章、按 SChapter 列表重建章节，旧进度按 remote_chapter_number 匹配迁移；
 *  5. history/download 换绑：目标章 id 由写语句内子查询即时解析（relationalStore
 *     的 querySql 在显式事务中读不到未提交写，见 DEVLOG 踩坑），同目标章保留
 *     read_at/updated_at 最新的一行，其余记录删除，下载文件保留在磁盘。
 * 失败回滚整表，commit 后回查迁移统计返回。
 */
export async function migrateManga(mangaId: number, newSourceId: number, s: SManga,
  chapters: SChapter[]): Promise<MigrationStats> {
  const stats: MigrationStats = { carriedRead: 0, historyKept: 0, downloadKept: 0 };
  const now = Date.now();
  try {
    const store = await Database.getInstance().getStore();
    store.beginTransaction();

    // 0. 目标 (source_id, remote_url) 冲突检查：manga 表 UNIQUE 约束
    const conflict = await getMangaByUrlAndSource(newSourceId, s.url);
    if (conflict !== null && conflict.id !== mangaId) {
      if (conflict.favorite) {
        throw new Error(`目标源书架已收藏该作品，无法迁移`);
      }
      // 未收藏的浏览残留行：连章清掉让位（下载文件保留磁盘）
      await store.executeSql(
        `DELETE FROM history WHERE chapter_id IN (SELECT id FROM chapter WHERE manga_id = ?)`,
        [conflict.id]);
      await store.executeSql(
        `DELETE FROM download WHERE chapter_id IN (SELECT id FROM chapter WHERE manga_id = ?)`,
        [conflict.id]);
      await store.executeSql(`DELETE FROM chapter WHERE manga_id = ?`, [conflict.id]);
      await store.executeSql(`DELETE FROM manga_category WHERE manga_id = ?`, [conflict.id]);
      await store.executeSql(`DELETE FROM manga WHERE id = ?`, [conflict.id]);
    }

    // 1. 快照旧章节进度
    const oldChapters: MigChapterSnapshot[] = [];
    let rs = await store.querySql(
      `SELECT id, remote_chapter_number, user_read, user_bookmark, user_last_page_read
       FROM chapter WHERE manga_id = ?`, [mangaId]);
    try {
      while (rs.goToNextRow()) {
        const row: MigChapterSnapshot = new MigChapterSnapshot();
        row.id = rsLong(rs, 'id');
        row.remoteNumber = rsDouble(rs, 'remote_chapter_number');
        row.read = rsLong(rs, 'user_read') !== 0;
        row.bookmark = rsLong(rs, 'user_bookmark') !== 0;
        row.lastPageRead = rsLong(rs, 'user_last_page_read');
        oldChapters.push(row);
      }
    } finally {
      rs.close();
    }
    const oldByNumber = new Map<number, MigChapterSnapshot>();
    for (let i = 0; i < oldChapters.length; i++) {
      const row = oldChapters[i];
      if (row.remoteNumber > 0 && !oldByNumber.has(row.remoteNumber)) {
        oldByNumber.set(row.remoteNumber, row);
      }
    }

    // 2. 快照旧阅读历史（按 read_at 新到旧）
    const oldHistories: MigHistorySnapshot[] = [];
    rs = await store.querySql(
      `SELECT h.id AS h_id, h.read_at, c.remote_chapter_number
       FROM history h JOIN chapter c ON c.id = h.chapter_id
       WHERE h.manga_id = ? ORDER BY h.read_at DESC`, [mangaId]);
    try {
      while (rs.goToNextRow()) {
        const row: MigHistorySnapshot = new MigHistorySnapshot();
        row.id = rsLong(rs, 'h_id');
        row.readAt = rsLong(rs, 'read_at');
        row.remoteNumber = rsDouble(rs, 'remote_chapter_number');
        oldHistories.push(row);
      }
    } finally {
      rs.close();
    }

    // 3. 快照旧下载记录（按 updated_at 新到旧）
    const oldDownloads: MigDownloadSnapshot[] = [];
    rs = await store.querySql(
      `SELECT d.id AS d_id, d.updated_at, c.remote_chapter_number
       FROM download d JOIN chapter c ON c.id = d.chapter_id
       WHERE d.manga_id = ? ORDER BY d.updated_at DESC`, [mangaId]);
    try {
      while (rs.goToNextRow()) {
        const row: MigDownloadSnapshot = new MigDownloadSnapshot();
        row.id = rsLong(rs, 'd_id');
        row.updatedAt = rsLong(rs, 'updated_at');
        row.remoteNumber = rsDouble(rs, 'remote_chapter_number');
        oldDownloads.push(row);
      }
    } finally {
      rs.close();
    }

    // 4. 换绑 manga 行（收藏/分类/笔记等用户字段不动）
    await store.executeSql(
      `UPDATE manga SET source_id = ?, remote_url = ?, remote_title = ?, remote_author = ?,
       remote_artist = ?, remote_description = ?, remote_genre = ?, remote_status = ?,
       remote_cover = ?, state_initialized = 1, state_chapter_last_update = ?
       WHERE id = ?`,
      [newSourceId, s.url, s.title, s.author, s.artist, s.description, s.genre,
        s.status, s.thumbnailUrl, now, mangaId]);

    // 5. 删旧章、重建章节并迁移进度
    await store.executeSql(`DELETE FROM chapter WHERE manga_id = ?`, [mangaId]);
    for (let i = 0; i < chapters.length; i++) {
      const c = chapters[i];
      const old = c.chapterNumber > 0 ? oldByNumber.get(c.chapterNumber) : undefined;
      const read = old !== undefined && old.read;
      const bookmark = old !== undefined && old.bookmark;
      await store.executeSql(
        `INSERT INTO chapter(manga_id, remote_url, remote_name, remote_scanlator,
         remote_chapter_number, remote_date_upload, remote_order, user_read,
         user_bookmark, user_last_page_read, state_date_fetch)
         VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(manga_id, remote_url) DO UPDATE SET
           remote_name = excluded.remote_name, remote_scanlator = excluded.remote_scanlator,
           remote_chapter_number = excluded.remote_chapter_number,
           remote_date_upload = excluded.remote_date_upload, remote_order = excluded.remote_order`,
        [mangaId, c.url, c.name, c.scanlator, c.chapterNumber, c.dateUpload, i,
          read ? 1 : 0, bookmark ? 1 : 0, read ? old.lastPageRead : 0, now]);
    }

    // 6. 重映射阅读历史：目标章 id 由写语句内子查询即时解析。
    //    陷阱：relationalStore 的 querySql 在显式事务中读不到未提交写（拿到的会是
    //    删前旧章快照），必须把「查 id」折叠进 UPDATE 的子查询走写连接。
    //    同号多行：read_at 最新者先重映射成功，其余 UNIQUE(chapter_id) 冲突被
    //    OR IGNORE 跳过；无匹配章时 COALESCE 置 -id（非 NULL、互不冲突）。
    for (let i = 0; i < oldHistories.length; i++) {
      const h = oldHistories[i];
      await store.executeSql(
        `UPDATE OR IGNORE history SET chapter_id = COALESCE(
           (SELECT id FROM chapter WHERE manga_id = ? AND remote_chapter_number = ?
            ORDER BY remote_order ASC LIMIT 1), -id)
         WHERE id = ?`,
        [mangaId, h.remoteNumber, h.id]);
    }

    // 7. 重映射下载记录（同上；文件保留磁盘，仅记录换绑）
    for (let i = 0; i < oldDownloads.length; i++) {
      const d = oldDownloads[i];
      await store.executeSql(
        `UPDATE OR IGNORE download SET chapter_id = COALESCE(
           (SELECT id FROM chapter WHERE manga_id = ? AND remote_chapter_number = ?
            ORDER BY remote_order ASC LIMIT 1), -id)
         WHERE id = ?`,
        [mangaId, d.remoteNumber, d.id]);
    }

    // 8. 清理：chapter_id 不再指向本 manga 现存章节的 history/download 行
    //    （含 OR IGNORE 跳过的旧引用、COALESCE 置负的、悬空旧章引用）
    await store.executeSql(
      `DELETE FROM history WHERE manga_id = ? AND chapter_id NOT IN
         (SELECT id FROM chapter WHERE manga_id = ?)`, [mangaId, mangaId]);
    await store.executeSql(
      `DELETE FROM download WHERE manga_id = ? AND chapter_id NOT IN
         (SELECT id FROM chapter WHERE manga_id = ?)`, [mangaId, mangaId]);

    store.commit();

    // 9. commit 后统计（事务中 querySql 读不到未提交写，须提交后再查）
    const rsStat = await store.querySql(
      `SELECT (SELECT COUNT(*) FROM chapter WHERE manga_id = ? AND user_read = 1) AS carried,
              (SELECT COUNT(*) FROM history WHERE manga_id = ?) AS hist,
              (SELECT COUNT(*) FROM download WHERE manga_id = ?) AS dl`,
      [mangaId, mangaId, mangaId]);
    try {
      if (rsStat.goToNextRow()) {
        stats.carriedRead = rsLong(rsStat, 'carried');
        stats.historyKept = rsLong(rsStat, 'hist');
        stats.downloadKept = rsLong(rsStat, 'dl');
      }
    } finally {
      closeRs(rsStat);
    }
    return stats;
  } catch (e) {
    try {
      const store = await Database.getInstance().getStore();
      store.rollBack();
    } catch (rollbackError) {
      // 回滚失败不掩盖原始异常
    }
    // 业务错误（目标源已收藏等）原样抛出，保持用户可读文案
    if (e instanceof Error && e.message.indexOf('无法迁移') >= 0) {
      throw e;
    }
    throw dbWrap(`migrateManga ${mangaId}`, e);
  }
}

/** 阅读历史（历史页，三表联查） */
export async function getHistory(): Promise<HistoryItem[]> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT h.id AS history_id, h.read_at, h.read_duration,
         m.id AS manga_id, m.source_id, m.remote_title, m.remote_cover,
         c.id AS chapter_id, c.remote_name
       FROM history h
       JOIN chapter c ON h.chapter_id = c.id
       JOIN manga m ON h.manga_id = m.id
       WHERE h.read_at IS NOT NULL
       ORDER BY h.read_at DESC`);
    const list: HistoryItem[] = [];
    try {
      while (rs.goToNextRow()) {
        const item: HistoryItem = new HistoryItem();
        item.historyId = rsLong(rs, 'history_id');
        item.readAt = rsLong(rs, 'read_at');
        item.readDuration = rsLong(rs, 'read_duration');
        item.mangaId = rsLong(rs, 'manga_id');
        item.sourceId = rsLong(rs, 'source_id');
        item.mangaTitle = rsString(rs, 'remote_title');
        item.coverUrl = rsString(rs, 'remote_cover');
        item.chapterId = rsLong(rs, 'chapter_id');
        item.chapterName = rsString(rs, 'remote_name');
        list.push(item);
      }
    } finally {
      closeRs(rs);
    }
    return list;
  } catch (e) {
    throw dbWrap('getHistory', e);
  }
}

/** 书架「最近阅读」置顶卡（2.6）：最近阅读过的收藏漫画，无则 null */
export async function getLatestFavoriteHistory(): Promise<HistoryItem | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT h.id AS history_id, h.read_at, h.read_duration,
         m.id AS manga_id, m.source_id, m.remote_title, m.remote_cover,
         c.id AS chapter_id, c.remote_name
       FROM history h
       JOIN chapter c ON h.chapter_id = c.id
       JOIN manga m ON h.manga_id = m.id
       WHERE h.read_at IS NOT NULL AND m.user_favorite_at IS NOT NULL
       ORDER BY h.read_at DESC
       LIMIT 1`);
    let item: HistoryItem | null = null;
    try {
      if (rs.goToNextRow()) {
        const found: HistoryItem = new HistoryItem();
        found.historyId = rsLong(rs, 'history_id');
        found.readAt = rsLong(rs, 'read_at');
        found.readDuration = rsLong(rs, 'read_duration');
        found.mangaId = rsLong(rs, 'manga_id');
        found.sourceId = rsLong(rs, 'source_id');
        found.mangaTitle = rsString(rs, 'remote_title');
        found.coverUrl = rsString(rs, 'remote_cover');
        found.chapterId = rsLong(rs, 'chapter_id');
        found.chapterName = rsString(rs, 'remote_name');
        item = found;
      }
    } finally {
      closeRs(rs);
    }
    return item;
  } catch (e) {
    throw dbWrap('getLatestFavoriteHistory', e);
  }
}

// ==================== 阅读器相关 ====================

export async function getChapterById(chapterId: number): Promise<Chapter | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(`SELECT * FROM chapter WHERE id = ?`, [chapterId]);
    try {
      if (rs.goToNextRow()) {
        return chapterFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getChapterById', e);
  }
}

/** Chapter -> SChapter（调用图源 fetchPageList 时使用） */
export function chapterToSChapter(c: Chapter): SChapter {
  const s: SChapter = {
    url: c.url,
    name: c.name,
    scanlator: c.scanlator,
    dateUpload: c.dateUpload,
    chapterNumber: c.chapterNumber
  };
  return s;
}

/** 标记章节已读/未读 */
export async function markChapterRead(chapterId: number, read: boolean): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE chapter SET user_read = ? WHERE id = ?`, [read ? 1 : 0, chapterId]);
  } catch (e) {
    throw dbWrap('markChapterRead', e);
  }
}

/** 记录当前阅读页（进度续读用） */
export async function updateLastPageRead(chapterId: number, lastPageRead: number): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `UPDATE chapter SET user_last_page_read = ? WHERE id = ?`, [lastPageRead, chapterId]);
  } catch (e) {
    throw dbWrap('updateLastPageRead', e);
  }
}

/**
 * 阅读历史 upsert（移植自上游 history.sq 的 upsert 语句）：
 * 冲突时累加阅读时长。
 */
export async function upsertHistory(mangaId: number, chapterId: number,
  readAt: number, durationMs: number): Promise<void> {
  try {
    const store = await Database.getInstance().getStore();
    await store.executeSql(
      `INSERT INTO history(manga_id, chapter_id, read_at, read_duration)
       VALUES(?, ?, ?, ?)
       ON CONFLICT(chapter_id) DO UPDATE SET
         read_at = excluded.read_at,
         read_duration = history.read_duration + excluded.read_duration`,
      [mangaId, chapterId, readAt, durationMs]);
  } catch (e) {
    throw dbWrap('upsertHistory', e);
  }
}

/** 第一章未读章节（“开始阅读”入口用；全部已读返回 null） */
export async function getFirstUnreadChapter(mangaId: number): Promise<Chapter | null> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT * FROM chapter WHERE manga_id = ? AND user_read = 0
       ORDER BY remote_order ASC LIMIT 1`, [mangaId]);
    try {
      if (rs.goToNextRow()) {
        return chapterFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getFirstUnreadChapter', e);
  }
}

/** 相邻章节查询：direction = -1 取上一章，+1 取下一章 */
export async function getAdjacentChapter(mangaId: number, currentOrder: number,
  direction: number): Promise<Chapter | null> {
  try {
    const store = await Database.getInstance().getStore();
    const sql: string = direction < 0
      ? `SELECT * FROM chapter WHERE manga_id = ? AND remote_order < ?
         ORDER BY remote_order DESC LIMIT 1`
      : `SELECT * FROM chapter WHERE manga_id = ? AND remote_order > ?
         ORDER BY remote_order ASC LIMIT 1`;
    const rs = await store.querySql(sql, [mangaId, currentOrder]);
    try {
      if (rs.goToNextRow()) {
        return chapterFromRow(rs);
      }
      return null;
    } finally {
      closeRs(rs);
    }
  } catch (e) {
    throw dbWrap('getAdjacentChapter', e);
  }
}

/** 各漫画未读章节数（书架未读角标）：mangaId -> 未读数 */
export async function getUnreadCounts(): Promise<Map<number, number>> {
  try {
    const store = await Database.getInstance().getStore();
    const rs = await store.querySql(
      `SELECT manga_id, count(*) AS cnt FROM chapter WHERE user_read = 0 GROUP BY manga_id`);
    const out: Map<number, number> = new Map<number, number>();
    try {
      while (rs.goToNextRow()) {
        out.set(rsLong(rs, 'manga_id'), rsLong(rs, 'cnt'));
      }
    } finally {
      closeRs(rs);
    }
    return out;
  } catch (e) {
    throw dbWrap('getUnreadCounts', e);
  }
}
