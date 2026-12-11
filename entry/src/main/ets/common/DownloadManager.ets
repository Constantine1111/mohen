/**
 * 墨痕 Mohen - 下载管理器核心（v0.10 Phase A）
 * 参考 Mihon ChapterDownloadService / TachiyomiOH 的职责划分，全部原创实现。
 * 设计定稿见 DEVLOG「v0.10 下载管理 + 本地源设计定稿」：
 * - 全局串行队列（同一时刻只下载一章），章内页并发 3，单页 3 次退避重试
 * - 图片字节走 ImageFetcher.fetchBytes（与阅读器同一条 rcp/DNS/头通道）
 * - tmp 三态：进行中（.{chapterId}.tmp 保留可续传，以实际文件为准）→ 成功（原子 rename）
 *   → 用户取消（删行 + 删 tmp）；失败/暂停/进程被杀保留 tmp
 * - 冷启动：downloading→paused、孤儿 tmp 清理、queued 自动续跑
 * - 落盘即本地源目录约定：downloads/{作品目录}/{序号前缀 章节名}/{0001.jpg…} + ComicInfo.xml
 * - 长时任务 DATA_TRANSFER 四坑：实况窗进度（typeCode=8 downloadTemplate）防 10 分钟取消、
 *   划通知即暂停队列、队列空即释放、module.json5 声明 backgroundModes
 */

import { fileIo } from '@kit.CoreFileKit';
import { bundleManager, common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { ImageFetcher } from './ImageFetcher';
import { LocalEventBus, EVENT_DOWNLOAD_CHANGED, EVENT_LIBRARY_CHANGED } from './EventBus';
import { DownloadTask, DownloadState } from '../model/DownloadModels';
import { Manga, Chapter } from '../model/MangaModels';
import { ReaderPage, SChapter } from '../model/SourceModels';
import {
  getChapterById,
  getMangaById,
  chapterToSChapter,
  setMangaFavorite
} from '../data/MangaRepository';
import {
  getDownloadByChapterId,
  getDownloadMangaDir,
  getNextQueuedDownload,
  hasQueuedDownload,
  insertDownloadRecord,
  updateDownloadState,
  updateDownloadProgress,
  finishDownloadRecord,
  deleteDownloadRecord,
  markInterruptedDownloadingPaused,
  pauseAllActiveDownloads,
  resumeAllPausedDownloads,
  getAllDownloads
} from '../data/DownloadRepository';

const TAG: string = 'MohenDownload';
const DOMAIN: number = 0x0000;
/** 章内页下载并发数（设计定稿：3） */
const PAGE_CONCURRENCY: number = 3;
/** 单页下载尝试次数（对齐阅读器 processPage 的 3 次退避） */
const PAGE_ATTEMPTS: number = 3;
/** 图片白名单扩展名（本地源页白名单同款；续传跳页探测/离线读列表用） */
export const IMAGE_EXTS: string[] = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'avif'];

/** 章内页游标（3 worker 共享：next 分发 / done 计数 / failed 首错） */
class PageCursor {
  next: number = 0;
  done: number = 0;
  failed: string = '';
}

export class DownloadManager {
  /** 下载根目录：filesDir/downloads（应用私有；卸载/清数据即清空，写进删除契约文案） */
  private static rootDir: string = '';
  private static context: common.Context | null = null;
  private static bundleName: string = '';
  private static pumping: boolean = false;
  /** 已请求取消的 chapterId（下载循环每页检查；行存在即视为陈旧标记并在章首清除） */
  private static cancelFlags: Set<number> = new Set<number>();
  private static bgTaskHeld: boolean = false;
  private static bgNotificationId: number = 0;
  /** 实况窗进度文案（downloadChapter 期间维护） */
  private static progressTitle: string = '';
  private static progressText: string = '';
  private static progressPercent: number = 0;
  private static initPromise: Promise<void> | null = null;
  /** 长时任务被用户划掉（continuousTaskCancel）：暂停队列，保留 tmp 可续 */
  private static taskCancelCallback =
    (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
      hilog.warn(DOMAIN, TAG, `bg task cancelled (reason=${info.reason}), pausing queue`);
      DownloadManager.bgTaskHeld = false;
      DownloadManager.bgNotificationId = 0;
      pauseAllActiveDownloads()
        .then(() => {
          LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
        })
        .catch((e: BusinessError) => {
          hilog.warn(DOMAIN, TAG, `pauseAll on task cancel failed: ${e.message}`);
        });
    };

  public static init(ctx: common.Context): void {
    DownloadManager.context = ctx;
    DownloadManager.rootDir = `${ctx.filesDir}/downloads`;
    try {
      backgroundTaskManager.on('continuousTaskCancel', DownloadManager.taskCancelCallback);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `register continuousTaskCancel failed: ${err.message}`);
    }
    if (DownloadManager.initPromise === null) {
      DownloadManager.initPromise = DownloadManager.recoverOnColdStart();
    }
  }

  /** 下载根目录（本地源扫描用：filesDir/downloads） */
  public static getRootDir(): string {
    return DownloadManager.rootDir;
  }

  /** 冷启动恢复：downloading→paused（保留 tmp）→ 清孤儿 tmp → queued 自动续跑 */
  private static async recoverOnColdStart(): Promise<void> {
    try {
      bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
        .then((info: bundleManager.BundleInfo) => {
          DownloadManager.bundleName = info.name;
        })
        .catch((e: BusinessError) => {
          hilog.warn(DOMAIN, TAG, `getBundleInfoForSelf failed: ${e.message}`);
        });
      DownloadManager.mkdirp(DownloadManager.rootDir);
      await markInterruptedDownloadingPaused();
      await DownloadManager.cleanOrphanTmpDirs();
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `cold start recovery failed: ${err.message}`);
    }
    try {
      if (await hasQueuedDownload()) {
        hilog.info(DOMAIN, TAG, 'cold start: resume queued downloads');
        DownloadManager.pump();
      }
    } catch (e) {
      // 恢复失败不影响手动下载
    }
  }

  // ==================== 对外操作（详情页/队列页） ====================

  /**
   * 下载/续传一章：
   * - 无记录：解析作品目录（复用或去重建名）→ 入队 + 顺手收藏 → 启动队列
   * - paused/failed：重新排队续传（tmp 已有页自动跳过）
   * - queued/downloading/done：幂等返回
   */
  public static async enqueueChapter(chapterId: number): Promise<void> {
    const existing: DownloadTask | null = await getDownloadByChapterId(chapterId);
    if (existing !== null) {
      if (existing.state === DownloadState.PAUSED || existing.state === DownloadState.FAILED) {
        await updateDownloadState(existing.id, DownloadState.QUEUED, '');
        LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
        DownloadManager.pump();
      }
      return;
    }
    const chapter: Chapter | null = await getChapterById(chapterId);
    if (chapter === null) {
      throw new Error('章节记录不存在');
    }
    const manga: Manga | null = await getMangaById(chapter.mangaId);
    if (manga === null) {
      throw new Error('漫画记录不存在');
    }
    const mangaDir: string = await DownloadManager.resolveMangaDir(manga);
    const task: DownloadTask = new DownloadTask();
    task.chapterId = chapterId;
    task.mangaId = manga.id;
    task.mangaDir = mangaDir;
    task.state = DownloadState.QUEUED;
    await insertDownloadRecord(task);
    /** 下载顺手入书架：断网后书架可达（已收藏幂等） */
    if (!manga.favorite) {
      await setMangaFavorite(manga.id, true);
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
    }
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG, `enqueue chapter ${chapterId} (${manga.title} -> ${mangaDir})`);
    DownloadManager.pump();
  }

  /** 取消下载：删行 + 删 tmp（queued/downloading/paused/failed 均可取消） */
  public static async cancelChapter(chapterId: number): Promise<void> {
    const task: DownloadTask | null = await getDownloadByChapterId(chapterId);
    if (task === null || task.state === DownloadState.DONE) {
      DownloadManager.cancelFlags.delete(chapterId);
      return;
    }
    DownloadManager.cancelFlags.add(chapterId);
    await deleteDownloadRecord(task.id);
    DownloadManager.removeDirIfExists(
      `${DownloadManager.rootDir}/${task.mangaDir}/.${chapterId}.tmp`);
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG, `cancel chapter ${chapterId}, tmp cleaned`);
  }

  /** 删除已下载章节：只删文件，收藏/进度/历史保留（删除契约） */
  public static async removeDownloadedChapter(chapterId: number): Promise<void> {
    const task: DownloadTask | null = await getDownloadByChapterId(chapterId);
    if (task === null) {
      return;
    }
    await deleteDownloadRecord(task.id);
    if (task.relPath !== '') {
      DownloadManager.removeDirIfExists(`${DownloadManager.rootDir}/${task.relPath}`);
    }
    DownloadManager.removeDirIfExists(
      `${DownloadManager.rootDir}/${task.mangaDir}/.${chapterId}.tmp`);
    DownloadManager.removeDirIfEmpty(`${DownloadManager.rootDir}/${task.mangaDir}`);
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG, `remove downloaded chapter ${chapterId}`);
  }

  /** 暂停一章（队列页）：queued 直接转 paused；downloading 置取消标记（保留 tmp 可续） */
  public static async pauseChapter(chapterId: number): Promise<void> {
    const task: DownloadTask | null = await getDownloadByChapterId(chapterId);
    if (task === null) {
      return;
    }
    if (task.state !== DownloadState.QUEUED && task.state !== DownloadState.DOWNLOADING) {
      return;
    }
    if (task.state === DownloadState.DOWNLOADING) {
      DownloadManager.cancelFlags.add(chapterId);
    }
    await updateDownloadState(task.id, DownloadState.PAUSED, task.error);
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG, `pause chapter ${chapterId}`);
  }

  /** 全部暂停（队列页）：downloading 置标记 + queued/downloading → paused */
  public static async pauseQueue(): Promise<void> {
    const all: DownloadTask[] = await getAllDownloads();
    for (const t of all) {
      if (t.state === DownloadState.DOWNLOADING) {
        DownloadManager.cancelFlags.add(t.chapterId);
      }
    }
    await pauseAllActiveDownloads();
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG, 'queue paused');
  }

  /** 全部继续（队列页）：paused → queued 续跑 */
  public static async resumeQueue(): Promise<void> {
    const count: number = await resumeAllPausedDownloads();
    if (count > 0) {
      LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
      DownloadManager.pump();
    }
    hilog.info(DOMAIN, TAG, `queue resumed: ${count} chapters`);
  }

  /** 离线读路径助手：rel_path → 绝对章节目录（未初始化/空参数返回空串） */
  public static chapterDirAbs(relPath: string): string {
    if (DownloadManager.rootDir === '' || relPath === '') {
      return '';
    }
    return `${DownloadManager.rootDir}/${relPath}`;
  }

  // ==================== 串行队列 ====================

  private static pump(): void {
    if (DownloadManager.pumping) {
      return;
    }
    DownloadManager.pumping = true;
    DownloadManager.pumpLoop()
      .catch((e: BusinessError) => {
        hilog.error(DOMAIN, TAG, `pumpLoop crashed: ${e.message}`);
      })
      .finally(() => {
        DownloadManager.pumping = false;
        /** 收尾竞态兜底：pumping 置 false 前后入队的新任务重新拉起 */
        hasQueuedDownload()
          .then((has: boolean) => {
            if (has) {
              DownloadManager.pump();
            }
          })
          .catch(() => {
          });
      });
  }

  private static async pumpLoop(): Promise<void> {
    while (true) {
      const task: DownloadTask | null = await getNextQueuedDownload();
      if (task === null) {
        break;
      }
      try {
        await DownloadManager.downloadChapter(task);
      } catch (e) {
        const err = e as BusinessError;
        hilog.error(DOMAIN, TAG, `downloadChapter ${task.chapterId} crashed: ${err.message}`);
        await DownloadManager.markFailedSafely(task, err.message);
      }
    }
    /** 队列空即释放长时任务 */
    DownloadManager.releaseBgTask();
  }

  /** 失败回写前再查一次行：取消并发下行可能已被删除/已完成 */
  private static async markFailedSafely(task: DownloadTask, message: string): Promise<void> {
    try {
      const fresh: DownloadTask | null = await getDownloadByChapterId(task.chapterId);
      if (fresh === null || fresh.state === DownloadState.DONE) {
        return;
      }
      await updateDownloadState(fresh.id, DownloadState.FAILED, message);
      LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
      hilog.warn(DOMAIN, TAG, `chapter ${task.chapterId} failed: ${message}`);
    } catch (e) {
      // 回写失败仅打日志，不让队列中断
    }
  }

  // ==================== 单章下载 ====================

  private static async downloadChapter(task: DownloadTask): Promise<void> {
    const chapterId: number = task.chapterId;
    /** 排队期间可能已被取消/改状态：以库为准 */
    const fresh: DownloadTask | null = await getDownloadByChapterId(chapterId);
    if (fresh === null || fresh.state !== DownloadState.QUEUED) {
      return;
    }
    /** 行存在即代表当前请求有效：清除陈旧取消标记 */
    DownloadManager.cancelFlags.delete(chapterId);
    await updateDownloadState(fresh.id, DownloadState.DOWNLOADING, '');
    DownloadManager.ensureBgTask();
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);

    const chapter: Chapter | null = await getChapterById(chapterId);
    if (chapter === null) {
      await DownloadManager.markFailedSafely(fresh, '章节记录不存在');
      return;
    }
    const manga: Manga | null = await getMangaById(chapter.mangaId);
    if (manga === null) {
      await DownloadManager.markFailedSafely(fresh, '漫画记录不存在');
      return;
    }
    const src: CatalogueSource | null = SourceManager.getSourceById(manga.sourceId);
    if (src === null) {
      await DownloadManager.markFailedSafely(fresh, '源已卸载');
      return;
    }
    const sch: SChapter = chapterToSChapter(chapter);
    const pages: ReaderPage[] = await src.fetchPageList(sch);
    if (pages.length === 0) {
      await DownloadManager.markFailedSafely(fresh, '章节无页面');
      return;
    }
    if (DownloadManager.cancelFlags.has(chapterId)) {
      DownloadManager.cancelFlags.delete(chapterId);
      return;
    }
    const mangaDirAbs: string = `${DownloadManager.rootDir}/${task.mangaDir}`;
    const tmpAbs: string = `${mangaDirAbs}/.${chapterId}.tmp`;
    DownloadManager.mkdirp(tmpAbs);
    await updateDownloadProgress(fresh.id, pages.length, 0);
    DownloadManager.progressTitle = manga.title;
    DownloadManager.progressText = `${chapter.name} · 0/${pages.length}`;
    DownloadManager.progressPercent = 0;
    DownloadManager.publishProgress();
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);

    const cursor: PageCursor = new PageCursor();
    const workers: Promise<void>[] = [];
    for (let w = 0; w < PAGE_CONCURRENCY; w++) {
      workers.push(DownloadManager.runPageWorker(
        src, sch, pages, tmpAbs, chapterId, fresh.id, cursor));
    }
    await Promise.all(workers);

    if (DownloadManager.cancelFlags.has(chapterId)) {
      DownloadManager.cancelFlags.delete(chapterId);
      return;
    }
    if (cursor.failed !== '') {
      await DownloadManager.markFailedSafely(fresh, cursor.failed);
      return;
    }
    /** 元数据（章级/作品级 ComicInfo + 封面尽力下载，失败不阻断） */
    DownloadManager.writeChapterComicInfo(tmpAbs, manga, chapter);
    DownloadManager.writeMangaComicInfo(mangaDirAbs, manga);
    await DownloadManager.downloadCoverBestEffort(src, manga, mangaDirAbs);
    /** 原子落盘：tmp → 序号前缀 + 章节名 */
    const chapterDirName: string =
      `${DownloadManager.padSeq(chapter.order)} ${DownloadManager.sanitizeDirName(chapter.name)}`;
    const finalAbs: string = `${mangaDirAbs}/${chapterDirName}`;
    DownloadManager.removeDirIfExists(finalAbs);
    try {
      fileIo.renameSync(tmpAbs, finalAbs);
    } catch (e) {
      /** rename 失败 = 章节落盘失败，上抛由 pumpLoop 标记 FAILED */
      const err = e as BusinessError;
      throw new Error(`rename chapter dir failed: ${err.message}`);
    }
    await finishDownloadRecord(fresh.id, `${task.mangaDir}/${chapterDirName}`);
    LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    hilog.info(DOMAIN, TAG,
      `chapter ${chapterId} done: ${pages.length} pages -> ${task.mangaDir}/${chapterDirName}`);
  }

  /** 单 worker：从共享游标取页，下载落盘 tmp，直到取尽/失败/取消 */
  private static async runPageWorker(src: CatalogueSource, sch: SChapter, pages: ReaderPage[],
    tmpAbs: string, chapterId: number, taskId: number, cursor: PageCursor): Promise<void> {
    while (true) {
      if (cursor.failed !== '' || DownloadManager.cancelFlags.has(chapterId)) {
        return;
      }
      const index: number = cursor.next;
      cursor.next++;
      if (index >= pages.length) {
        return;
      }
      const ok: boolean = await DownloadManager.downloadPageInto(
        chapterId, src, sch, pages[index], tmpAbs, index);
      if (DownloadManager.cancelFlags.has(chapterId)) {
        return;
      }
      if (!ok) {
        cursor.failed = `第 ${index + 1} 页下载失败`;
        return;
      }
      cursor.done++;
      await updateDownloadProgress(taskId, pages.length, cursor.done);
      DownloadManager.progressText = `${sch.name} · ${cursor.done}/${pages.length}`;
      DownloadManager.progressPercent =
        Math.floor(cursor.done * 100 / pages.length);
      DownloadManager.publishProgress();
      LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
    }
  }

  /** 下载单页到 tmp（零填充名 + 实际格式扩展名）；已有文件（任意白名单扩展名）跳过 = 续传 */
  private static async downloadPageInto(chapterId: number, src: CatalogueSource, sch: SChapter,
    page: ReaderPage, tmpAbs: string, index: number): Promise<boolean> {
    const pageNo: string = String(index + 1).padStart(4, '0');
    if (DownloadManager.pageFileExists(tmpAbs, pageNo)) {
      return true;
    }
    for (let attempt = 1; attempt <= PAGE_ATTEMPTS; attempt++) {
      /** 取消后立即退出：不再发起抓取/重试（tmp 已被 cancel 清理） */
      if (DownloadManager.cancelFlags.has(chapterId)) {
        return false;
      }
      try {
        let remote: string = page.imageUrl;
        if (remote === '' && page.url !== '') {
          remote = await src.fetchPageImageUrl(sch, page);
        }
        if (remote === '') {
          throw new Error('imageUrl empty');
        }
        const buf: ArrayBuffer = await ImageFetcher.fetchBytes(remote, src);
        if (DownloadManager.cancelFlags.has(chapterId)) {
          return false;
        }
        const ext: string = DownloadManager.sniffImageExt(buf);
        const filePath: string = `${tmpAbs}/${pageNo}.${ext}`;
        const fd: number = fileIo.openSync(filePath,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC).fd;
        try {
          fileIo.writeSync(fd, buf);
        } finally {
          fileIo.closeSync(fd);
        }
        return true;
      } catch (e) {
        const err = e as BusinessError;
        if (DownloadManager.cancelFlags.has(chapterId)) {
          return false;
        }
        if (attempt >= PAGE_ATTEMPTS) {
          hilog.warn(DOMAIN, TAG, `page ${pageNo} failed after ${attempt} attempts: ${err.message}`);
          return false;
        }
        await DownloadManager.delay(800 * attempt);
      }
    }
    return false;
  }

  // ==================== 长时任务（DATA_TRANSFER 四坑） ====================

  /** 申请长时任务 + 实况窗通知 id（队列启动时；已持有幂等） */
  private static ensureBgTask(): void {
    if (DownloadManager.bgTaskHeld || DownloadManager.context === null) {
      return;
    }
    const ctx: common.Context = DownloadManager.context;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: DownloadManager.bundleName,
        abilityName: 'EntryAbility'
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    wantAgent.getWantAgent(info)
      .then((agent: WantAgent) => {
        return backgroundTaskManager.startBackgroundRunning(ctx, ['dataTransfer'], agent);
      })
      .then((notification: backgroundTaskManager.ContinuousTaskNotification) => {
        DownloadManager.bgTaskHeld = true;
        DownloadManager.bgNotificationId = notification.notificationId;
        hilog.info(DOMAIN, TAG, `bg task acquired, notificationId=${notification.notificationId}`);
      })
      .catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, `acquire bg task failed: ${e.message}`);
      });
  }

  /** 队列空即释放（失败不影响下载） */
  private static releaseBgTask(): void {
    if (!DownloadManager.bgTaskHeld || DownloadManager.context === null) {
      return;
    }
    DownloadManager.bgTaskHeld = false;
    const ctx: common.Context = DownloadManager.context;
    const notificationId: number = DownloadManager.bgNotificationId;
    DownloadManager.bgNotificationId = 0;
    backgroundTaskManager.stopBackgroundRunning(ctx)
      .then(() => {
        hilog.info(DOMAIN, TAG, 'bg task released');
        if (notificationId > 0) {
          notificationManager.cancel(notificationId).catch(() => {
          });
        }
      })
      .catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, `release bg task failed: ${e.message}`);
      });
  }

  /**
   * 实况窗进度（防「10 分钟无进度被系统取消」）：
   * ContentType.SYSTEM_LIVE_VIEW + typeCode=8 + downloadTemplate 模板，
   * id 用 startBackgroundRunning 返回的 notificationId。
   */
  private static publishProgress(): void {
    const notificationId: number = DownloadManager.bgNotificationId;
    if (notificationId <= 0) {
      return;
    }
    try {
      const data: Record<string, Object> = {
        'title': DownloadManager.progressTitle,
        'fileName': DownloadManager.progressText,
        'progressValue': DownloadManager.progressPercent
      };
      const template: notificationManager.NotificationTemplate = {
        name: 'downloadTemplate',
        data: data
      };
      const request: notificationManager.NotificationRequest = {
        id: notificationId,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
          systemLiveView: {
            typeCode: 8,
            title: DownloadManager.progressTitle,
            text: DownloadManager.progressText
          }
        },
        notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
        template: template
      };
      notificationManager.publish(request).catch(() => {
        /** 进度通知失败不影响下载 */
      });
    } catch (e) {
      // 同上
    }
  }

  // ==================== 落盘格式（= 本地源目录约定） ====================

  /** 作品目录解析：同漫画已有下载复用其目录；否则 sanitize(标题) + 磁盘去重「 (n)」 */
  private static async resolveMangaDir(manga: Manga): Promise<string> {
    const existing: string = await getDownloadMangaDir(manga.id);
    if (existing !== '') {
      return existing;
    }
    const base: string = DownloadManager.sanitizeDirName(manga.title);
    let name: string = base;
    let n: number = 2;
    while (DownloadManager.dirExists(`${DownloadManager.rootDir}/${name}`)) {
      name = `${base} (${n})`;
      n++;
    }
    return name;
  }

  /** 目录名净化：文件系统非法字符替换为空格、空白折叠、去尾点空格、限长 80 */
  private static sanitizeDirName(raw: string): string {
    let s: string = raw.replace(/[\\/:*?"<>|\u0000-\u001F]/g, ' ');
    s = s.replace(/\s+/g, ' ').trim();
    s = s.replace(/[.\s]+$/g, '');
    if (s.length > 80) {
      s = s.substring(0, 80);
    }
    if (s === '') {
      s = 'untitled';
    }
    return s;
  }

  /** 章节序号前缀（remote_order 0 基 → 目录名自然排序 = 章序） */
  private static padSeq(order: number): string {
    return String(order + 1).padStart(4, '0');
  }

  private static writeChapterComicInfo(dirAbs: string, manga: Manga, chapter: Chapter): void {
    const xml: string = `<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo>\n` +
      `  <Series>${DownloadManager.xmlEscape(manga.title)}</Series>\n` +
      `  <Title>${DownloadManager.xmlEscape(chapter.name)}</Title>\n` +
      `  <Number>${chapter.chapterNumber}</Number>\n` +
      `  <Manga>Unknown</Manga>\n</ComicInfo>\n`;
    DownloadManager.writeTextFile(`${dirAbs}/ComicInfo.xml`, xml);
  }

  /** 作品级 ComicInfo（首次下载时写入，不覆盖） */
  private static writeMangaComicInfo(dirAbs: string, manga: Manga): void {
    const target: string = `${dirAbs}/ComicInfo.xml`;
    if (DownloadManager.fileExists(target)) {
      return;
    }
    const desc: string = manga.description.length > 2000
      ? manga.description.substring(0, 2000) : manga.description;
    const xml: string = `<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo>\n` +
      `  <Series>${DownloadManager.xmlEscape(manga.title)}</Series>\n` +
      `  <Writer>${DownloadManager.xmlEscape(manga.author)}</Writer>\n` +
      `  <Summary>${DownloadManager.xmlEscape(desc)}</Summary>\n` +
      `  <Manga>Unknown</Manga>\n</ComicInfo>\n`;
    DownloadManager.writeTextFile(target, xml);
  }

  private static xmlEscape(s: string): string {
    return s.replace(/&/g, '&amp;').replace(/</g, '&lt;')
      .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }

  private static async downloadCoverBestEffort(src: CatalogueSource,
    manga: Manga, mangaDirAbs: string): Promise<void> {
    const target: string = `${mangaDirAbs}/cover.jpg`;
    if (manga.coverUrl === '' || DownloadManager.fileExists(target)) {
      return;
    }
    try {
      const buf: ArrayBuffer = await ImageFetcher.fetchBytes(manga.coverUrl, src);
      DownloadManager.writeBufferFile(target, buf);
    } catch (e) {
      // 封面失败不阻断章节下载
    }
  }

  // ==================== 文件系统助手 ====================

  /** 魔数嗅探图片扩展名（默认 jpg；与本地源页白名单一致） */
  private static sniffImageExt(buf: ArrayBuffer): string {
    const u8: Uint8Array = new Uint8Array(buf);
    if (u8.length >= 3 && u8[0] === 0xFF && u8[1] === 0xD8 && u8[2] === 0xFF) {
      return 'jpg';
    }
    if (u8.length >= 4 && u8[0] === 0x89 && u8[1] === 0x50 && u8[2] === 0x4E && u8[3] === 0x47) {
      return 'png';
    }
    if (u8.length >= 6 && u8[0] === 0x47 && u8[1] === 0x49 && u8[2] === 0x46) {
      return 'gif';
    }
    if (u8.length >= 12 && u8[0] === 0x52 && u8[1] === 0x49 && u8[2] === 0x46 && u8[3] === 0x46 &&
      u8[8] === 0x57 && u8[9] === 0x45 && u8[10] === 0x42 && u8[11] === 0x50) {
      return 'webp';
    }
    if (u8.length >= 12 && u8[4] === 0x66 && u8[5] === 0x74 && u8[6] === 0x79 && u8[7] === 0x70) {
      return 'avif';
    }
    if (u8.length >= 2 && u8[0] === 0x42 && u8[1] === 0x4D) {
      return 'bmp';
    }
    return 'jpg';
  }

  /** 续传探测：tmp 下该页号已存在任一白名单扩展名文件 */
  private static pageFileExists(tmpAbs: string, pageNo: string): boolean {
    for (const ext of IMAGE_EXTS) {
      if (DownloadManager.fileExists(`${tmpAbs}/${pageNo}.${ext}`)) {
        return true;
      }
    }
    return false;
  }

  private static fileExists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  private static dirExists(path: string): boolean {
    try {
      return fileIo.statSync(path).isDirectory();
    } catch (e) {
      return false;
    }
  }

  private static mkdirp(path: string): void {
    try {
      if (!DownloadManager.fileExists(path)) {
        fileIo.mkdirSync(path, true);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `mkdirp ${path} failed: ${err.message}`);
    }
  }

  private static removeDirIfExists(path: string): void {
    try {
      if (DownloadManager.fileExists(path)) {
        fileIo.rmdirSync(path);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `removeDir ${path} failed: ${err.message}`);
    }
  }

  private static removeDirIfEmpty(path: string): void {
    try {
      if (!DownloadManager.dirExists(path)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(path);
      if (names.length === 0) {
        fileIo.rmdirSync(path);
      }
    } catch (e) {
      // 清理失败不阻断
    }
  }

  private static writeTextFile(path: string, content: string): void {
    try {
      const fd: number = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC).fd;
      try {
        fileIo.writeSync(fd, content);
      } finally {
        fileIo.closeSync(fd);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `writeTextFile ${path} failed: ${err.message}`);
    }
  }

  private static writeBufferFile(path: string, buf: ArrayBuffer): void {
    try {
      const fd: number = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC).fd;
      try {
        fileIo.writeSync(fd, buf);
      } finally {
        fileIo.closeSync(fd);
      }
    } catch (e) {
      /** 调用方（封面 best-effort）语义即失败不阻断 */
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, `writeBufferFile ${path} failed: ${err.message}`);
    }
  }

  /**
   * 孤儿 tmp 清理（冷启动）：
   * 遍历 downloads/ 下各作品目录里的 .{chapterId}.tmp，DB 无对应记录即删除。
   */
  private static async cleanOrphanTmpDirs(): Promise<void> {
    const mangaDirNames: string[] = DownloadManager.listDirNames(DownloadManager.rootDir);
    for (const mangaDirName of mangaDirNames) {
      const mangaAbs: string = `${DownloadManager.rootDir}/${mangaDirName}`;
      if (!DownloadManager.dirExists(mangaAbs)) {
        continue;
      }
      const entries: string[] = DownloadManager.listDirNames(mangaAbs);
      for (const entry of entries) {
        if (!entry.startsWith('.') || !entry.endsWith('.tmp')) {
          continue;
        }
        const idStr: string = entry.substring(1, entry.length - 4);
        const chapterId: number = Number(idStr);
        if (!Number.isFinite(chapterId) || chapterId <= 0) {
          continue;
        }
        const task: DownloadTask | null = await getDownloadByChapterId(chapterId);
        if (task === null) {
          DownloadManager.removeDirIfExists(`${mangaAbs}/${entry}`);
          hilog.info(DOMAIN, TAG, `orphan tmp cleaned: ${mangaDirName}/${entry}`);
        }
      }
    }
  }

  private static listDirNames(dirAbs: string): string[] {
    const names: string[] = [];
    try {
      const listed: string[] = fileIo.listFileSync(dirAbs);
      for (const name of listed) {
        names.push(name);
      }
    } catch (e) {
      // 目录不存在等按空处理
    }
    return names;
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }
}
