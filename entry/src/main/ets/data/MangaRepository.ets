/**
 * 墨痕 Mohen - 数据仓库层
 * 对应 Mihon 的 data 模块中各 *Repository。目前为文件级导出函数，
 * 后续量大可再按 Manga/Chapter/History 拆分文件。
 */

import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Chapter, Category, HistoryItem, Manga } from '../model/MangaModels';
import { SManga, SChapter } from '../model/SourceModels';
import { Database } from './Database';

const MANGA_COLUMNS: string = 'id, source_id, remote_url, remote_title, remote_author, remote_artist,' +
  ' remote_description, remote_genre, remote_status, remote_cover, remote_update_strategy,' +
  ' user_favorite_at, user_notes, state_initialized';

function mangaFromRow(rs: relationalStore.ResultSet): Manga {
  const m: Manga = new Manga();
  m.id = rs.getLong(rs.getColumnIndex('id'));
  m.sourceId = rs.getLong(rs.getColumnIndex('source_id'));
  m.url = rs.getString(rs.getColumnIndex('remote_url'));
  m.title = rs.getString(rs.getColumnIndex('remote_title'));
  const authorIdx = rs.getColumnIndex('remote_author');
  m.author = rs.isColumnNull(authorIdx) ? '' : rs.getString(authorIdx);
  const artistIdx = rs.getColumnIndex('remote_artist');
  m.artist = rs.isColumnNull(artistIdx) ? '' : rs.getString(artistIdx);
  const descIdx = rs.getColumnIndex('remote_description');
  m.description = rs.isColumnNull(descIdx) ? '' : rs.getString(descIdx);
  const genreIdx = rs.getColumnIndex('remote_genre');
  m.genre = rs.isColumnNull(genreIdx) ? '[]' : rs.getString(genreIdx);
  m.status = rs.getLong(rs.getColumnIndex('remote_status'));
  const coverIdx = rs.getColumnIndex('remote_cover');
  m.coverUrl = rs.isColumnNull(coverIdx) ? '' : rs.getString(coverIdx);
  m.updateStrategy = rs.getLong(rs.getColumnIndex('remote_update_strategy'));
  const favIdx = rs.getColumnIndex('user_favorite_at');
  m.favoriteAt = rs.isColumnNull(favIdx) ? 0 : rs.getLong(favIdx);
  m.favorite = m.favoriteAt > 0;
  const notesIdx = rs.getColumnIndex('user_notes');
  m.notes = rs.isColumnNull(notesIdx) ? '' : rs.getString(notesIdx);
  m.initialized = rs.getLong(rs.getColumnIndex('state_initialized')) !== 0;
  return m;
}

function chapterFromRow(rs: relationalStore.ResultSet): Chapter {
  const c: Chapter = new Chapter();
  c.id = rs.getLong(rs.getColumnIndex('id'));
  c.mangaId = rs.getLong(rs.getColumnIndex('manga_id'));
  c.url = rs.getString(rs.getColumnIndex('remote_url'));
  c.name = rs.getString(rs.getColumnIndex('remote_name'));
  const scanIdx = rs.getColumnIndex('remote_scanlator');
  c.scanlator = rs.isColumnNull(scanIdx) ? '' : rs.getString(scanIdx);
  c.chapterNumber = rs.getDouble(rs.getColumnIndex('remote_chapter_number'));
  const dateIdx = rs.getColumnIndex('remote_date_upload');
  c.dateUpload = rs.isColumnNull(dateIdx) ? 0 : rs.getLong(dateIdx);
  c.order = rs.getLong(rs.getColumnIndex('remote_order'));
  c.read = rs.getLong(rs.getColumnIndex('user_read')) !== 0;
  c.bookmark = rs.getLong(rs.getColumnIndex('user_bookmark')) !== 0;
  c.lastPageRead = rs.getLong(rs.getColumnIndex('user_last_page_read'));
  c.dateFetch = rs.getLong(rs.getColumnIndex('state_date_fetch'));
  return c;
}

export async function getMangaById(id: number): Promise<Manga | null> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(
    `SELECT ${MANGA_COLUMNS} FROM manga WHERE id = ?`, [id]);
  try {
    if (rs.goToNextRow()) {
      return mangaFromRow(rs);
    }
    return null;
  } finally {
    rs.close();
  }
}

/**
 * 收藏列表（书架页），附带章节总数子查询。
 * categoryId = 0 表示全部分类；否则仅返回该分类下的收藏（Mihon 书架按分类过滤）。
 */
export async function getFavoriteManga(categoryId: number = 0): Promise<Manga[]> {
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
      m.chapterCount = rs.getLong(rs.getColumnIndex('chapter_count'));
      list.push(m);
    }
  } finally {
    rs.close();
  }
  return list;
}

// ==================== 分类/收藏夹 ====================

function categoryFromRow(rs: relationalStore.ResultSet): Category {
  const c: Category = new Category();
  c.id = rs.getLong(rs.getColumnIndex('id'));
  c.name = rs.getString(rs.getColumnIndex('name'));
  c.sortOrder = rs.getLong(rs.getColumnIndex('sort_order'));
  c.flags = rs.getLong(rs.getColumnIndex('flags'));
  return c;
}

/** 全部分类，按 sort_order 排序 */
export async function getCategories(): Promise<Category[]> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(`SELECT * FROM category ORDER BY sort_order ASC`);
  const list: Category[] = [];
  try {
    while (rs.goToNextRow()) {
      list.push(categoryFromRow(rs));
    }
  } finally {
    rs.close();
  }
  return list;
}

/**
 * 保证「默认」分类存在并返回其 id（Mihon 建库即插入 Default 分类；
 * 本项目改为首次需要时懒创建，避免空库显示无意义分类）。
 */
export async function ensureDefaultCategory(): Promise<number> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(`SELECT id FROM category WHERE name = '默认' LIMIT 1`);
  try {
    if (rs.goToNextRow()) {
      return rs.getLong(rs.getColumnIndex('id'));
    }
  } finally {
    rs.close();
  }
  await store.executeSql(
    `INSERT INTO category(name, sort_order, flags) VALUES('默认', 0, 0)`);
  const rs2 = await store.querySql(`SELECT id FROM category WHERE name = '默认' LIMIT 1`);
  try {
    if (rs2.goToNextRow()) {
      return rs2.getLong(rs2.getColumnIndex('id'));
    }
  } finally {
    rs2.close();
  }
  throw new Error('ensureDefaultCategory failed');
}

/** 新建分类（sort_order 取当前最大值 +1），返回新 id */
export async function insertCategory(name: string): Promise<number> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(`SELECT max(sort_order) AS mo FROM category`);
  let next: number = 0;
  try {
    if (rs.goToNextRow()) {
      next = rs.getLong(rs.getColumnIndex('mo')) + 1;
    }
  } finally {
    rs.close();
  }
  await store.executeSql(
    `INSERT INTO category(name, sort_order, flags) VALUES(?, ?, 0)`, [name, next]);
  const rs2 = await store.querySql(
    `SELECT id FROM category WHERE name = ? AND sort_order = ? LIMIT 1`, [name, next]);
  try {
    if (rs2.goToNextRow()) {
      return rs2.getLong(rs2.getColumnIndex('id'));
    }
  } finally {
    rs2.close();
  }
  throw new Error('insertCategory failed');
}

/** 重命名分类 */
export async function renameCategory(id: number, name: string): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(`UPDATE category SET name = ? WHERE id = ?`, [name, id]);
}

/** 删除分类（关联表级联清理；不影响漫画本体与收藏状态） */
export async function deleteCategory(id: number): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(`DELETE FROM manga_category WHERE category_id = ?`, [id]);
  await store.executeSql(`DELETE FROM category WHERE id = ?`, [id]);
}

/** 漫画当前所属分类 */
export async function getCategoriesForManga(mangaId: number): Promise<Category[]> {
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
    rs.close();
  }
  return list;
}

/** 覆盖式设置漫画所属分类（收藏时调用；传空数组即解除全部关联） */
export async function setMangaCategories(mangaId: number, categoryIds: number[]): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(`DELETE FROM manga_category WHERE manga_id = ?`, [mangaId]);
  for (const cid of categoryIds) {
    await store.executeSql(
      `INSERT OR IGNORE INTO manga_category(manga_id, category_id) VALUES(?, ?)`,
      [mangaId, cid]);
  }
}

// ==================== 图源启停 ====================

/** 已禁用图源的 id 集合（source 表仅存禁用/变更行，缺省视为启用） */
export async function getDisabledSourceIds(): Promise<Set<number>> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(`SELECT id FROM source WHERE enabled = 0`);
  const set = new Set<number>();
  try {
    while (rs.goToNextRow()) {
      set.add(rs.getLong(rs.getColumnIndex('id')));
    }
  } finally {
    rs.close();
  }
  return set;
}

/** 启用/禁用图源（图源管理页 Toggle 用） */
export async function setSourceEnabled(id: number, enabled: boolean): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(
    `INSERT INTO source(id, enabled) VALUES(?, ?)
     ON CONFLICT(id) DO UPDATE SET enabled = excluded.enabled`,
    [id, enabled ? 1 : 0]);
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
  const store = await Database.getInstance().getStore();
  const now = Date.now();
  const bucket: relationalStore.ValuesBucket = {
    'source_id': sourceId,
    'remote_url': s.url,
    'remote_title': s.title,
    'remote_author': s.author,
    'remote_artist': s.artist,
    'remote_description': s.description,
    'remote_genre': s.genre,
    'remote_status': s.status,
    'remote_cover': s.thumbnailUrl,
    'remote_update_strategy': s.updateStrategy,
    'user_notes': '',
    'state_initialized': s.initialized ? 1 : 0,
    'state_chapter_last_update': now
  };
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
}

export async function getMangaByUrlAndSource(sourceId: number, url: string): Promise<Manga | null> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(
    `SELECT ${MANGA_COLUMNS} FROM manga WHERE source_id = ? AND remote_url = ?`, [sourceId, url]);
  try {
    if (rs.goToNextRow()) {
      return mangaFromRow(rs);
    }
    return null;
  } finally {
    rs.close();
  }
}

/** 图源详情回填（fetchMangaDetails 之后调用） */
export async function updateMangaDetails(id: number, s: SManga): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(
    `UPDATE manga SET
       remote_title = ?, remote_author = ?, remote_artist = ?, remote_description = ?,
       remote_genre = ?, remote_status = ?, remote_cover = ?, remote_update_strategy = ?,
       state_initialized = 1
     WHERE id = ?`,
    [s.title, s.author, s.artist, s.description, s.genre, s.status, s.thumbnailUrl,
      s.updateStrategy, id]);
}

/** 加入/移出书架（移出时顺带清分类关联，与上游行为一致） */
export async function setMangaFavorite(id: number, favorite: boolean): Promise<void> {
  const store = await Database.getInstance().getStore();
  const now = Date.now();
  if (favorite) {
    await store.executeSql(
      `UPDATE manga SET user_favorite_at = ? WHERE id = ?`, [now, id]);
  } else {
    await store.executeSql(
      `UPDATE manga SET user_favorite_at = NULL WHERE id = ?`, [id]);
    await store.executeSql(
      `DELETE FROM manga_category WHERE manga_id = ?`, [id]);
  }
}

/** 章节列表（按 remote_order 升序） */
export async function getChaptersByMangaId(mangaId: number): Promise<Chapter[]> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(
    `SELECT * FROM chapter WHERE manga_id = ? ORDER BY remote_order ASC`, [mangaId]);
  const list: Chapter[] = [];
  try {
    while (rs.goToNextRow()) {
      list.push(chapterFromRow(rs));
    }
  } finally {
    rs.close();
  }
  return list;
}

/**
 * 图源章节列表同步入库（对应上游 syncChapters，事务式增量）：
 * 1. 新章节 INSERT；已存在章节 UPDATE 远端元数据（name/scanlator/number/date_upload），
 *    user_*（已读/书签/进度）与 remote_order（排序稳定性）原样保留；
 * 2. 上游已移除且本地未读的章节删除（已读章节保留，防站点临时抽风丢用户进度）；
 * 3. 全程单事务，500+ 章不逐条落盘。
 */
export async function syncChapters(mangaId: number, chapters: SChapter[]): Promise<void> {
  const store = await Database.getInstance().getStore();
  const now = Date.now();
  const urls: Set<string> = new Set();
  store.beginTransaction();
  try {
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
           remote_date_upload = excluded.remote_date_upload`,
        [mangaId, c.url, c.name, c.scanlator, c.chapterNumber, c.dateUpload, i, now]);
    }
    const rs = await store.querySql(
      `SELECT id, remote_url FROM chapter WHERE manga_id = ?`, [mangaId]);
    const staleIds: number[] = [];
    try {
      while (rs.goToNextRow()) {
        const url: string = rs.getString(rs.getColumnIndex('remote_url'));
        if (!urls.has(url)) {
          staleIds.push(rs.getLong(rs.getColumnIndex('id')));
        }
      }
    } finally {
      rs.close();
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
    store.rollBack();
    const err = e as BusinessError;
    throw new Error(`syncChapters failed ${mangaId}: ${err.message}`);
  }
}

/** 阅读历史（历史页，三表联查） */
export async function getHistory(): Promise<HistoryItem[]> {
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
      item.historyId = rs.getLong(rs.getColumnIndex('history_id'));
      const readAtIdx = rs.getColumnIndex('read_at');
      item.readAt = rs.isColumnNull(readAtIdx) ? 0 : rs.getLong(readAtIdx);
      item.readDuration = rs.getLong(rs.getColumnIndex('read_duration'));
      item.mangaId = rs.getLong(rs.getColumnIndex('manga_id'));
      item.sourceId = rs.getLong(rs.getColumnIndex('source_id'));
      item.mangaTitle = rs.getString(rs.getColumnIndex('remote_title'));
      const coverIdx = rs.getColumnIndex('remote_cover');
      item.coverUrl = rs.isColumnNull(coverIdx) ? '' : rs.getString(coverIdx);
      item.chapterId = rs.getLong(rs.getColumnIndex('chapter_id'));
      item.chapterName = rs.getString(rs.getColumnIndex('remote_name'));
      list.push(item);
    }
  } finally {
    rs.close();
  }
  return list;
}

// ==================== 阅读器相关 ====================

export async function getChapterById(chapterId: number): Promise<Chapter | null> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(`SELECT * FROM chapter WHERE id = ?`, [chapterId]);
  try {
    if (rs.goToNextRow()) {
      return chapterFromRow(rs);
    }
    return null;
  } finally {
    rs.close();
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
  const store = await Database.getInstance().getStore();
  await store.executeSql(
    `UPDATE chapter SET user_read = ? WHERE id = ?`, [read ? 1 : 0, chapterId]);
}

/** 记录当前阅读页（进度续读用） */
export async function updateLastPageRead(chapterId: number, lastPageRead: number): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(
    `UPDATE chapter SET user_last_page_read = ? WHERE id = ?`, [lastPageRead, chapterId]);
}

/**
 * 阅读历史 upsert（移植自上游 history.sq 的 upsert 语句）：
 * 冲突时累加阅读时长。
 */
export async function upsertHistory(mangaId: number, chapterId: number,
  readAt: number, durationMs: number): Promise<void> {
  const store = await Database.getInstance().getStore();
  await store.executeSql(
    `INSERT INTO history(manga_id, chapter_id, read_at, read_duration)
     VALUES(?, ?, ?, ?)
     ON CONFLICT(chapter_id) DO UPDATE SET
       read_at = excluded.read_at,
       read_duration = history.read_duration + excluded.read_duration`,
    [mangaId, chapterId, readAt, durationMs]);
}

/** 第一章未读章节（“开始阅读”入口用；全部已读返回 null） */
export async function getFirstUnreadChapter(mangaId: number): Promise<Chapter | null> {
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
    rs.close();
  }
}

/** 相邻章节查询：direction = -1 取上一章，+1 取下一章 */
export async function getAdjacentChapter(mangaId: number, currentOrder: number,
  direction: number): Promise<Chapter | null> {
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
    rs.close();
  }
}

/** 各漫画未读章节数（书架未读角标）：mangaId -> 未读数 */
export async function getUnreadCounts(): Promise<Map<number, number>> {
  const store = await Database.getInstance().getStore();
  const rs = await store.querySql(
    `SELECT manga_id, count(*) AS cnt FROM chapter WHERE user_read = 0 GROUP BY manga_id`);
  const out: Map<number, number> = new Map<number, number>();
  try {
    while (rs.goToNextRow()) {
      out.set(rs.getLong(rs.getColumnIndex('manga_id')), rs.getLong(rs.getColumnIndex('cnt')));
    }
  } finally {
    rs.close();
  }
  return out;
}

