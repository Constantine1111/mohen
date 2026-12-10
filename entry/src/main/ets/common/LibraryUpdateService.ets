/**
 * 墨痕 Mohen - 书架检查更新服务（2.4 追更角标）
 * 对应 Mihon 的 LibraryUpdateService（取「手动全库更新」子集）：
 * 对全部收藏漫画逐本拉取源站章节列表，增量同步入库（syncChapters 事务式），
 * 新增章节经未读角标（「N 未读」）在书架卡片上被动呈现，用户不再逐本点详情页发现更新。
 * 后台定时刷新列为后续增强（需长时任务/Worker），当前为书架头部手动入口。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { getChaptersByMangaId, getFavoriteManga, mangaToSManga, syncChapters } from '../data/MangaRepository';
import { Manga } from '../model/MangaModels';
import { SChapter } from '../model/SourceModels';
import { SourceManager } from '../source/SourceManager';

/** 一次全库检查更新的结果汇总 */
export interface LibraryUpdateSummary {
  /** 检查的漫画总数（= 收藏总数） */
  checked: number;
  /** 有新章节的漫画数 */
  updated: number;
  /** 拉取失败数（网络异常/源不可用） */
  failed: number;
  /** 有更新的漫画标题（最多记 3 个，toast 展示用） */
  updatedTitles: string[];
}

export class LibraryUpdateService {
  /**
   * 全库检查更新：串行逐本拉章节列表（避免并发请求打爆源站）。
   * 「有更新」判定：拉到的章节 url 中存在本地 chapter 表没有的 → syncChapters 增量入库。
   * 单本失败不中断整体（failed 计数），进度经 onProgress 回调驱动书架按钮文案。
   */
  public static async updateLibrary(
    onProgress: (done: number, total: number) => void
  ): Promise<LibraryUpdateSummary> {
    const summary: LibraryUpdateSummary = {
      checked: 0, updated: 0, failed: 0, updatedTitles: []
    };
    const favorites: Manga[] = await getFavoriteManga(0);
    summary.checked = favorites.length;
    for (let i = 0; i < favorites.length; i++) {
      const m: Manga = favorites[i];
      try {
        const src = SourceManager.getSourceById(m.sourceId);
        if (src === null) {
          summary.failed++;
          continue;
        }
        const existing = await getChaptersByMangaId(m.id);
        const knownUrls: Set<string> = new Set();
        for (const c of existing) {
          knownUrls.add(c.url);
        }
        const chapters: SChapter[] = await src.fetchChapterList(mangaToSManga(m));
        let hasNew: boolean = false;
        for (const c of chapters) {
          if (!knownUrls.has(c.url)) {
            hasNew = true;
            break;
          }
        }
        if (hasNew && chapters.length > 0) {
          await syncChapters(m.id, chapters);
          summary.updated++;
          if (summary.updatedTitles.length < 3) {
            summary.updatedTitles.push(m.title);
          }
        }
      } catch (e) {
        summary.failed++;
        hilog.warn(0x0000, 'MohenUpdate', `update check manga ${m.id} failed: ${(e as Error).message}`);
      }
      onProgress(i + 1, favorites.length);
    }
    return summary;
  }
}
