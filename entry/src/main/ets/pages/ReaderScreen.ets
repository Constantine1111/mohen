/**
 * 墨痕 Mohen - 阅读器（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 ReaderActivity + reader 模块。
 *
 * 支持三种阅读模式（@StorageLink('readerMode') 持久化，PersistentStorage 存储）：
 * - webtoon：纵向连续滚动（List）
 * - paged：横向翻页（Swiper）
 * - vertical：垂直翻页（Swiper vertical）
 * 屏幕方向（@StorageLink('readerOrientation')）：auto/portrait/landscape，
 * 阅读期间锁定窗口方向，退出恢复系统方向。
 *
 * 页面加载为 Mihon 式懒加载：fetchPageList 回来即渲染占位，
 * 后台管线逐页「懒解析图片地址 -> 带头下载 -> 刷新」；
 * 切章/退出阅读器时管线中止，避免叠加加载。
 *
 * 离线优先（v0.10 Phase B）：download 表有 done 记录时直接构建本地
 * file:// 页列表（零网络），无记录回退在线懒加载管线。
 *
 * 阅读副作用：打开章节即标记已读 + 写入 history；翻页时更新 user_last_page_read；
 * 关闭阅读器/切章时累加阅读时长。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { display, window } from '@kit.ArkUI';
import { ImageFetcher } from '../common/ImageFetcher';
import { DownloadManager, IMAGE_EXTS } from '../common/DownloadManager';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { LocalEventBus, EVENT_HISTORY_CHANGED, EVENT_INCOGNITO_CHANGED } from '../common/EventBus';
import {
  chapterToSChapter,
  getAdjacentChapter,
  getChapterById,
  getMangaById,
  markChapterRead,
  updateLastPageRead,
  upsertHistory
} from '../data/MangaRepository';
import { getDownloadByChapterId } from '../data/DownloadRepository';
import { DownloadState, DownloadTask } from '../model/DownloadModels';
import { Chapter, Manga } from '../model/MangaModels';
import { PageState, ReaderPage, SChapter } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

/** 页面管线并发数（解析 + 下载合一） */
const PAGE_CONCURRENCY: number = 4;
/** 预加载窗口：当前页前后各 N 页优先预热（缓存命中后翻页零等待） */
const PRELOAD_AHEAD: number = 3;
const PRELOAD_BEHIND: number = 1;

@Component
export struct ReaderScreen {
  @State manga: Manga = new Manga();
  @State chapter: Chapter = new Chapter();
  @State pageList: ReaderPage[] = [];
  @State currentPageIndex: number = 0;
  @State menuVisible: boolean = false;
  @State loading: boolean = true;
  @State hasPrev: boolean = false;
  @State hasNext: boolean = false;
  /** 下一章名（webtoon 底部衔接卡展示） */
  @State nextChapterName: string = '';
  /** webtoon 纵向滚动 / paged 横向翻页 / vertical 垂直翻页 */
  @StorageLink('readerMode') readerMode: string = 'webtoon';
  /** auto 跟随系统 / portrait 竖屏 / landscape 横屏（阅读期间锁屏方向，退出恢复） */
  @StorageLink('readerOrientation') readerOrientation: string = 'auto';
  /** ltr 从左到右 / rtl 从右到左（日漫右开本：paged 模式页序反转渲染+点击分区反转） */
  @StorageLink('readerDirection') readerDirection: string = 'ltr';
  /** 无痕浏览：不写阅读历史、不更新进度、不标已读 */
  @StorageLink('incognitoMode') @Watch('onIncognitoChanged') incognitoMode: boolean = false;
  /** 阅读内容宽度（sm 全宽 / md 70% / lg 56%，大屏限宽居中） */
  @State contentWidth: string = '100%';
  private chapterId: number = 0;
  private pathStack: NavPathStack = new NavPathStack();
  private prevChapter: Chapter | null = null;
  private nextChapter: Chapter | null = null;
  private chapterOpenAt: number = 0;
  private disposed: boolean = false;
  private pipelineSeq: number = 0;
  private activeSrc: CatalogueSource | null = null;
  private activeSch: SChapter | null = null;
  private scroller: Scroller = new Scroller();
  private swiperController: SwiperController = new SwiperController();
  /** 续读恢复页（>0 时在 List 出现后跳转；用后即清） */
  private pendingRestoreIndex: number = -1;
  private bpListener: BreakpointListener = (bp: AppBreakpoint): void => {
    this.contentWidth = BreakpointManager.get(this.getUIContext()).readerWidth();
  };

  aboutToAppear(): void {
    BreakpointManager.get(this.getUIContext()).register(this.bpListener);
    this.applyOrientation();
  }

  aboutToDisappear(): void {
    BreakpointManager.get(this.getUIContext()).unregister(this.bpListener);
    this.disposed = true;
    this.flushReadDuration();
    /** 退出阅读器恢复系统方向（进入时可能锁定竖屏/横屏） */
    this.setWindowOrientation(window.Orientation.UNSPECIFIED);
  }

  /** 无痕开关切换：开启即丢弃未落库时长；关闭后从当前时刻重新计时，不追溯补记无痕期间的阅读 */
  private onIncognitoChanged(): void {
    if (this.disposed) {
      return;
    }
    if (this.incognitoMode) {
      // 开启无痕：丢弃此前未落库的时长，清续读恢复点
      this.chapterOpenAt = 0;
      this.pendingRestoreIndex = -1;
      return;
    }
    // 关闭无痕：仅从当前时刻重新计时；后续翻页/切章/退出由既有链路正常写进度与历史。
    // 不追溯补记无痕期间读过的章节（含当前章），保持"不留痕"语义一致。
    if (this.chapter.id > 0 && !this.loading) {
      this.chapterOpenAt = Date.now();
    }
  }

  /** 屏幕方向偏好 → window.Orientation */
  private orientationValue(): window.Orientation {
    if (this.readerOrientation === 'portrait') {
      return window.Orientation.PORTRAIT;
    }
    if (this.readerOrientation === 'landscape') {
      return window.Orientation.LANDSCAPE;
    }
    return window.Orientation.UNSPECIFIED;
  }

  private applyOrientation(): void {
    this.setWindowOrientation(this.orientationValue());
  }

  private async setWindowOrientation(o: window.Orientation): Promise<void> {
    /** 2in1 无方向概念，跳过（setPreferredOrientation 对 2in1 不可用） */
    if (deviceInfo.deviceType === '2in1') {
      return;
    }
    try {
      const ctx: Context | undefined = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return;
      }
      const win: window.Window = await window.getLastWindow(ctx);
      await win.setPreferredOrientation(o);
    } catch (e) {
      hilog.warn(0x0000, 'MohenReader', `setPreferredOrientation(${o}) failed`);
    }
  }

  private async loadChapter(chapterId: number): Promise<void> {
    this.loading = true;
    this.flushReadDuration();
    this.pipelineSeq += 1;
    const seq: number = this.pipelineSeq;
    try {
      const c = await getChapterById(chapterId);
      if (c === null) {
        return;
      }
      this.chapter = c;
      const m = await getMangaById(c.mangaId);
      if (m === null) {
        return;
      }
      this.manga = m;
      /** 续读：上次阅读进度有效（0 < lastPageRead < 页数）时恢复到该页；无痕模式不读旧进度 */
      const restore: number = this.incognitoMode ? 0 : c.lastPageRead;
      this.pendingRestoreIndex = -1;
      /** 离线优先（v0.10 Phase B）：download 表有 done 记录直接读本地文件，不走网络管线 */
      const offline: ReaderPage[] | null = await this.buildOfflinePages(chapterId);
      if (this.disposed || seq !== this.pipelineSeq) {
        return;
      }
      if (offline !== null) {
        this.pageList = offline;
        this.currentPageIndex = restore > 0 && restore < offline.length ? restore : 0;
        if (this.currentPageIndex > 0) {
          this.pendingRestoreIndex = this.currentPageIndex;
          showToast(this.getUIContext(), `续读第 ${restore + 1} 页`);
        }
      } else {
        const src: CatalogueSource | null = SourceManager.getSourceById(m.sourceId);
        if (src !== null) {
          const sch: SChapter = chapterToSChapter(c);
          const pages = await src.fetchPageList(sch);
          if (this.disposed || seq !== this.pipelineSeq) {
            return;
          }
          this.pageList = pages;
          this.currentPageIndex = restore > 0 && restore < pages.length ? restore : 0;
          if (this.currentPageIndex > 0) {
            this.pendingRestoreIndex = this.currentPageIndex;
            showToast(this.getUIContext(), `续读第 ${restore + 1} 页`);
          }
          this.startPagePipeline(src, sch, pages, seq);
        } else {
          this.pageList = [];
          this.currentPageIndex = 0;
        }
      }
      this.menuVisible = false;
      if (!this.incognitoMode) {
        await markChapterRead(chapterId, true);
        await upsertHistory(c.mangaId, chapterId, Date.now(), 0);
        this.chapterOpenAt = Date.now();
      } else {
        this.chapterOpenAt = 0;
      }
      await this.refreshNeighbors();
      if (!this.incognitoMode) {
        LocalEventBus.emit(EVENT_HISTORY_CHANGED);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, 'MohenReader', `loadChapter ${chapterId} failed: ${err.message}`);
      if (seq === this.pipelineSeq) {
        this.pageList = [];
        showToast(this.getUIContext(), '页面加载失败，请检查网络');
      }
    } finally {
      if (seq === this.pipelineSeq) {
        this.loading = false;
      }
    }
  }

  /**
   * 离线读页构建（v0.10 Phase B）：
   * download 表 state=done 且 rel_path 目录有图 → 按 0001 序文件名构建本地页
   * （file:// 直读，零网络）；无记录/目录缺失/无图 → null 回退在线管线。
   */
  private async buildOfflinePages(chapterId: number): Promise<ReaderPage[] | null> {
    try {
      const task: DownloadTask | null = await getDownloadByChapterId(chapterId);
      if (task === null || task.state !== DownloadState.DONE || task.relPath === '') {
        return null;
      }
      const dirAbs: string = DownloadManager.chapterDirAbs(task.relPath);
      if (dirAbs === '') {
        return null;
      }
      const names: string[] = fileIo.listFileSync(dirAbs);
      const images: string[] = [];
      for (const name of names) {
        const dot: number = name.lastIndexOf('.');
        if (dot <= 0) {
          continue;
        }
        if (IMAGE_EXTS.indexOf(name.substring(dot + 1).toLowerCase()) >= 0) {
          images.push(name);
        }
      }
      if (images.length === 0) {
        return null;
      }
      images.sort();
      const pages: ReaderPage[] = [];
      for (let i = 0; i < images.length; i++) {
        const p: ReaderPage = new ReaderPage();
        p.index = i;
        p.imageUrl = `file://${dirAbs}/${images[i]}`;
        p.state = PageState.READY;
        pages.push(p);
      }
      hilog.info(0x0000, 'MohenReader',
        `offline read chapter ${chapterId}: ${pages.length} pages from ${task.relPath}`);
      return pages;
    } catch (e) {
      // 目录缺失等按无离线处理，回退在线管线
      return null;
    }
  }

  /** 把当前章节的阅读时长落库（切章/退出时调用；用 chapterOpenAt==0 防重） */
  private flushReadDuration(): void {
    if (this.incognitoMode) {
      this.chapterOpenAt = 0;
      return;
    }
    if (this.chapterOpenAt === 0 || this.chapter.id === 0) {
      return;
    }
    const elapsed: number = Date.now() - this.chapterOpenAt;
    this.chapterOpenAt = 0;
    if (elapsed > 0) {
      upsertHistory(this.chapter.mangaId, this.chapter.id, Date.now(), elapsed)
        .then(() => {
          LocalEventBus.emit(EVENT_HISTORY_CHANGED);
        })
        .catch(() => {
        });
    }
  }

  /**
   * 逐页后台管线：按序 4 并发处理 ——
   * 懒解析图片地址（fetchPageList 未带回时）→ 经 ImageFetcher.fetchForSource
   * （源声明了图片头或动态 DNS 路由时下载/路由到本地 file://，否则直连）再显示。
   * disposed（退出阅读器）或 seq 变化（切章）时中止后续页。
   */
  private startPagePipeline(src: CatalogueSource, sch: SChapter, pages: ReaderPage[], seq: number): void {
    this.activeSrc = src;
    this.activeSch = sch;
    /** 加载顺序：当前页 → 向后 PRELOAD_AHEAD → 向前 PRELOAD_BEHIND → 其余。
     *  续读恢复页优先，用户翻页方向（向后读）次之，回看页再次；避免从第 1 页
     *  线性预热导致续读位置长时间白屏。 */
    const order: number[] = ReaderScreen.pageOrder(pages.length, this.currentPageIndex);
    let next: number = 0;
    for (let w = 0; w < PAGE_CONCURRENCY; w++) {
      const step: () => void = (): void => {
        if (this.disposed || seq !== this.pipelineSeq) {
          return;
        }
        const cursor: number = next;
        next++;
        if (cursor >= order.length) {
          return;
        }
        this.processPage(src, sch, pages[order[cursor]])
          .finally(() => {
            step();
          });
      };
      step();
    }
  }

  /** 生成页加载顺序：当前 → 后 3 → 前 1 → 全量剩余（去重、保序） */
  private static pageOrder(total: number, current: number): number[] {
    const order: number[] = [];
    const seen: Set<number> = new Set();
    const push = (i: number): void => {
      if (i >= 0 && i < total && !seen.has(i)) {
        seen.add(i);
        order.push(i);
      }
    };
    push(current);
    for (let d = 1; d <= PRELOAD_AHEAD; d++) {
      push(current + d);
    }
    for (let d = 1; d <= PRELOAD_BEHIND; d++) {
      push(current - d);
    }
    for (let i = 0; i < total; i++) {
      push(i);
    }
    return order;
  }

  /** 失败页点击重试（单页重新走解析 + 下载） */
  private retryPage(p: ReaderPage): void {
    hilog.info(0x0000, 'MohenRetry', `retryPage enter idx=${p.index} state=${p.state} url=${p.url}`);
    const src: CatalogueSource | null = this.activeSrc;
    const sch: SChapter | null = this.activeSch;
    if (src === null || sch === null) {
      return;
    }
    p.state = PageState.LOADING;
    this.processPage(src, sch, p)
      .catch(() => {
        p.state = PageState.ERROR;
      });
  }

  private async processPage(src: CatalogueSource, sch: SChapter, p: ReaderPage): Promise<void> {
    /** 单页最多尝试 3 次（瞬时 403 挑战/网络抖动），间隔递增退避 */
    const MAX_ATTEMPTS: number = 3;
    for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
      if (this.disposed) {
        return;
      }
      p.state = PageState.LOADING;
      try {
        let remote: string = p.imageUrl;
        if (remote === '' && p.url !== '') {
          remote = await src.fetchPageImageUrl(sch, p);
        }
        if (remote === '') {
          throw new Error(`page ${p.index} imageUrl empty`);
        }
        p.imageUrl = await ImageFetcher.fetchForSource(remote, src);
        p.state = PageState.READY;
        hilog.info(0x0000, 'MohenRetry', `processPage idx=${p.index} READY remote=${remote.slice(0, 60)}`);
        return;
      } catch (e) {
        const msg: string = e instanceof Error ? e.message : `${e}`;
        hilog.info(0x0000, 'MohenRetry', `processPage idx=${p.index} attempt=${attempt} failed: ${msg}`);
        if (attempt >= MAX_ATTEMPTS) {
          p.state = PageState.ERROR;
        } else {
          await ReaderScreen.delay(800 * attempt);
        }
      }
    }
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private async refreshNeighbors(): Promise<void> {
    this.prevChapter = await getAdjacentChapter(this.chapter.mangaId, this.chapter.order, -1);
    this.nextChapter = await getAdjacentChapter(this.chapter.mangaId, this.chapter.order, 1);
    this.hasPrev = this.prevChapter !== null;
    this.hasNext = this.nextChapter !== null;
    this.nextChapterName = this.nextChapter !== null ? this.nextChapter.name : '';
  }

  private onPageChanged(index: number): void {
    this.currentPageIndex = index;
    if (!this.incognitoMode && this.chapter.id > 0) {
      updateLastPageRead(this.chapter.id, index).catch(() => {
      });
    }
    this.prefetchAround(index);
  }

  /**
   * 翻页预热：把当前页之后 PRELOAD_AHEAD 页提前下载进缓存。
   * 只对「懒解析型」页（imageUrl 为空、需逐页 fetchPageImageUrl）预热——
   * 一次性带回全部 URL 的源其管线已全量加载，无需重复。
   */
  private prefetchAround(index: number): void {
    const src: CatalogueSource | null = this.activeSrc;
    const sch: SChapter | null = this.activeSch;
    if (src === null || sch === null || this.disposed) {
      return;
    }
    const pages: ReaderPage[] = this.pageList;
    for (let d = 1; d <= PRELOAD_AHEAD; d++) {
      const i: number = index + d;
      if (i >= pages.length) {
        break;
      }
      const p: ReaderPage = pages[i];
      if (p.imageUrl !== '' || p.state === PageState.READY) {
        continue;
      }
      src.fetchPageImageUrl(sch, p)
        .then((remote: string): void => {
          if (remote !== '') {
            ImageFetcher.preload(remote, src);
          }
        })
        .catch(() => {
          // 预热失败静默，真正翻到时走 processPage 重试
        });
    }
  }

  /** 跳到指定页（滑杆拖动结束 / 翻页按钮用） */
  private jumpToPage(index: number): void {
    const total: number = this.pageList.length;
    if (total === 0) {
      return;
    }
    const i: number = Math.max(0, Math.min(total - 1, Math.round(index)));
    if (i === this.currentPageIndex) {
      return;
    }
    this.currentPageIndex = i;
    if (this.readerMode === 'webtoon') {
      this.scroller.scrollToIndex(i, false);
    } else {
      /** rtl 反转渲染时阅读顺序页码需映射为 Swiper 物理索引 */
      this.swiperController.changeIndex(this.toSwiperIndex(i), false);
    }
  }

  /**
   * 内容区点击（Mihon tap zones）：
   * - paged ltr：左 1/3 上一页，右 1/3 下一页，中间切菜单
   * - paged rtl：左 1/3 下一页，右 1/3 上一页（页序反转渲染，物理手势相反）
   * - vertical / webtoon：点击切菜单
   * 注意：ClickEvent.windowX 单位是 vp，display.width 是 px，必须 px2vp 换算后比较
   */
  private onReaderTap(event: ClickEvent): void {
    if (this.readerMode === 'paged') {
      let widthVp: number = 0;
      try {
        widthVp = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
      } catch (e) {
        return;
      }
      const x: number = event.windowX;
      if (this.isRtlPaged()) {
        if (x < widthVp / 3) {
          if (this.currentPageIndex < this.pageList.length - 1) {
            this.swiperController.showPrevious();
          }
          return;
        }
        if (x > widthVp * 2 / 3) {
          if (this.currentPageIndex > 0) {
            this.swiperController.showNext();
          }
          return;
        }
        this.menuVisible = !this.menuVisible;
        return;
      }
      if (x < widthVp / 3) {
        if (this.currentPageIndex > 0) {
          this.swiperController.showPrevious();
        }
        return;
      }
      if (x > widthVp * 2 / 3) {
        if (this.currentPageIndex < this.pageList.length - 1) {
          this.swiperController.showNext();
        }
        return;
      }
    }
    this.menuVisible = !this.menuVisible;
  }

  private goPrevChapter(): void {
    if (this.prevChapter !== null) {
      this.loadChapter(this.prevChapter.id);
    }
  }

  private goNextChapter(): void {
    if (this.nextChapter !== null) {
      this.loadChapter(this.nextChapter.id);
    }
  }

  /** 下一章按钮文案（章名超长截断，防 Button 溢出） */
  private nextBtnLabel(): string {
    const n: string = this.nextChapterName;
    const short: string = n.length > 16 ? `${n.substring(0, 16)}…` : n;
    return `下一章：${short}`;
  }

  build() {
    NavDestination() {
      Stack() {
        if (this.loading) {
          this.loadingBuilder()
        } else {
          if (this.pageList.length === 0) {
            this.errorBuilder()
          } else {
            Stack({ alignContent: Alignment.Center }) {
              if (this.readerMode === 'paged') {
                if (this.isRtlPaged()) {
                  this.pagedRtlBuilder()
                } else {
                  this.pagedBuilder()
                }
              } else if (this.readerMode === 'vertical') {
                this.verticalBuilder()
              } else {
                this.webtoonBuilder()
              }
            }
            .width('100%')
            .height('100%')
            .onClick((event: ClickEvent) => {
              this.onReaderTap(event);
            })
          }
        }
        if (this.menuVisible) {
          this.menuBuilder()
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(Color.Black)
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      if (typeof ctx.pathInfo.param === 'number') {
        this.chapterId = ctx.pathInfo.param;
        this.loadChapter(this.chapterId);
      }
    })
  }

  @Builder
  loadingBuilder() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(36)
        .height(36)
        .color('#99FFFFFF')
      Text('正在加载章节...')
        .fontSize(13)
        .fontColor('#80FFFFFF')
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
  }

  @Builder
  errorBuilder() {
    Column({ space: 14 }) {
      Text('页面加载失败')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#CCFFFFFF')
      Text('请检查网络后重试')
        .fontSize(13)
        .fontColor('#80FFFFFF')
      Button('重试')
        .height(36)
        .fontSize(14)
        .backgroundColor('#33FFFFFF')
        .fontColor(Color.White)
        .padding({ left: 24, right: 24 })
        .onClick(() => {
          if (this.chapter.id > 0) {
            this.loadChapter(this.chapter.id);
          }
        })
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
  }

  @Builder
  webtoonBuilder() {
    List({ scroller: this.scroller }) {
      ForEach(this.pageList, (p: ReaderPage) => {
        ListItem() {
          ReaderPageItem({ page: p, mangaTitle: this.manga.title, chapterName: this.chapter.name,
            onRetry: (): void => {
              this.retryPage(p);
            } })
        }
      }, (p: ReaderPage) => `rp-${this.chapter.id}-${p.index}`)

      /** 到底衔接卡：直达下一章 / 完结提示（对齐 Mihon webtoon 结尾体验） */
      ListItem() {
        Column({ space: 12 }) {
          if (this.hasNext) {
            Text('本话完')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#CCFFFFFF')
            Button(this.nextBtnLabel())
              .height(40)
              .fontSize(13)
              .constraintSize({ maxWidth: '86%' })
              .backgroundColor('#33FFFFFF')
              .fontColor(Color.White)
              .padding({ left: 24, right: 24 })
              .onClick(() => {
                this.goNextChapter();
              })
          } else {
            Text('已是最后一话')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#CCFFFFFF')
          }
        }
        .width('100%')
        .padding({ top: 40, bottom: 60 })
        .justifyContent(FlexAlign.Center)
      }
    }
    .width(this.contentWidth)
    .height('100%')
    .onScrollIndex((first: number) => {
      this.onPageChanged(first);
    })
    .onAppear(() => {
      if (this.pendingRestoreIndex > 0) {
        const idx: number = this.pendingRestoreIndex;
        this.pendingRestoreIndex = -1;
        this.scroller.scrollToIndex(idx, false);
      }
    })
  }

  @Builder
  pagedBuilder() {
    Swiper(this.swiperController) {
      ForEach(this.pageList, (p: ReaderPage) => {
        ReaderPageItem({ page: p, mangaTitle: this.manga.title, chapterName: this.chapter.name,
          onRetry: (): void => {
            this.retryPage(p);
          } })
      }, (p: ReaderPage) => `rp-${this.chapter.id}-${p.index}`)
    }
    .loop(false)
    .indicator(false)
    .index(this.currentPageIndex)
    .width(this.contentWidth)
    .height('100%')
    .onChange((index: number) => {
      this.onPageChanged(index);
    })
  }

  /**
   * paged RTL（日漫右开本）：页序反转渲染（第 1 页在最右），滑动手势自然右开；
   * currentPageIndex/进度/滑杆统一保持「阅读顺序页码」语义，与 Swiper 物理索引经
   * toSwiperIndex/toPageIndex 双向映射隔离
   */
  @Builder
  pagedRtlBuilder() {
    Swiper(this.swiperController) {
      ForEach(this.reversedPages(), (p: ReaderPage) => {
        ReaderPageItem({ page: p, mangaTitle: this.manga.title, chapterName: this.chapter.name,
          onRetry: (): void => {
            this.retryPage(p);
          } })
      }, (p: ReaderPage) => `rp-${this.chapter.id}-${p.index}`)
    }
    .loop(false)
    .indicator(false)
    .index(this.toSwiperIndex(this.currentPageIndex))
    .width(this.contentWidth)
    .height('100%')
    .onChange((index: number) => {
      this.onPageChanged(this.toPageIndex(index));
    })
  }

  /** 垂直翻页（Swiper vertical）：上下滑动翻页，点击切菜单 */
  @Builder
  verticalBuilder() {
    Swiper(this.swiperController) {
      ForEach(this.pageList, (p: ReaderPage) => {
        ReaderPageItem({ page: p, mangaTitle: this.manga.title, chapterName: this.chapter.name,
          onRetry: (): void => {
            this.retryPage(p);
          } })
      }, (p: ReaderPage) => `rp-${this.chapter.id}-${p.index}`)
    }
    .loop(false)
    .indicator(false)
    .index(this.currentPageIndex)
    .vertical(true)
    .width(this.contentWidth)
    .height('100%')
    .onChange((index: number) => {
      this.onPageChanged(index);
    })
  }

  /** 阅读模式 ↔ Select 下拉索引/文案（webtoon / paged / vertical） */
  private modeIndexOf(mode: string): number {
    if (mode === 'paged') {
      return 1;
    }
    if (mode === 'vertical') {
      return 2;
    }
    return 0;
  }

  private modeOfIndex(index: number): string {
    if (index === 1) {
      return 'paged';
    }
    if (index === 2) {
      return 'vertical';
    }
    return 'webtoon';
  }

  private modeLabelOf(mode: string): string {
    if (mode === 'paged') {
      return '横向翻页';
    }
    if (mode === 'vertical') {
      return '垂直翻页';
    }
    return '纵向滚动';
  }

  /** rtl 仅对 paged 生效（webtoon/vertical 纵向滚动无左右方向概念） */
  private isRtlPaged(): boolean {
    return this.readerMode === 'paged' && this.readerDirection === 'rtl';
  }

  /** 阅读顺序页码 → Swiper 物理索引（rtl 反转渲染时第 0 页在最右） */
  private toSwiperIndex(pageIdx: number): number {
    if (this.isRtlPaged() && this.pageList.length > 0) {
      return this.pageList.length - 1 - pageIdx;
    }
    return pageIdx;
  }

  /** Swiper 物理索引 → 阅读顺序页码 */
  private toPageIndex(swiperIdx: number): number {
    if (this.isRtlPaged() && this.pageList.length > 0) {
      return this.pageList.length - 1 - swiperIdx;
    }
    return swiperIdx;
  }

  /** rtl 页序反转副本（仅 pagedRtlBuilder 渲染用，原 pageList 不动） */
  private reversedPages(): ReaderPage[] {
    const rev: ReaderPage[] = this.pageList.slice();
    rev.reverse();
    return rev;
  }

  /** 阅读方向（ltr / rtl）↔ Select 下拉索引/文案 */
  private directionIndexOf(d: string): number {
    return d === 'rtl' ? 1 : 0;
  }

  private directionOfIndex(index: number): string {
    return index === 1 ? 'rtl' : 'ltr';
  }

  private directionLabelOf(d: string): string {
    return d === 'rtl' ? '从右到左' : '从左到右';
  }

  /** 屏幕方向 ↔ Select 下拉索引/文案（auto / portrait / landscape） */
  private orientationIndexOf(o: string): number {
    if (o === 'portrait') {
      return 1;
    }
    if (o === 'landscape') {
      return 2;
    }
    return 0;
  }

  private orientationOfIndex(index: number): string {
    if (index === 1) {
      return 'portrait';
    }
    if (index === 2) {
      return 'landscape';
    }
    return 'auto';
  }

  private orientationLabelOf(o: string): string {
    if (o === 'portrait') {
      return '竖屏';
    }
    if (o === 'landscape') {
      return '横屏';
    }
    return '跟随系统';
  }

  @Builder
  menuBuilder() {
    Column() {
      Row({ space: 12 }) {
        Text('‹')
          .fontSize(30)
          .fontColor(Color.White)
          .accessibilityText('返回')
          .onClick(() => {
            this.pathStack.pop();
          })
        Column({ space: 3 }) {
          Text(this.manga.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.chapter.name)
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.incognitoMode) {
            Text('无痕浏览中')
              .fontSize(11)
              .fontColor($r('app.color.accent'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .backgroundColor('#CC000000')
      .transition(TransitionEffect.translate({ y: -60 })
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.Friction }))

      /** 点击菜单栏之外的空白区收起菜单，回到全屏阅读（Mihon 行为） */
      Blank()
        .onClick(() => {
          this.menuVisible = false;
        })

      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Text(`${this.currentPageIndex + 1}`)
            .fontSize(13)
            .fontColor('#B3FFFFFF')
          Slider({
            value: this.currentPageIndex,
            min: 0,
            max: Math.max(1, this.pageList.length - 1),
            step: 1,
            style: SliderStyle.OutSet
          })
            .layoutWeight(1)
            .blockColor(Color.White)
            .trackColor('#33FFFFFF')
            .selectedColor('#80FFFFFF')
            .onChange((value: number, mode: SliderChangeMode) => {
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.jumpToPage(value);
              }
            })
          Text(`${this.pageList.length}`)
            .fontSize(13)
            .fontColor('#B3FFFFFF')
        }
        .width('100%')
        Row({ space: 10 }) {
          Button('上一章')
            .enabled(this.hasPrev)
            .height(36)
            .fontSize(13)
            .backgroundColor('#26FFFFFF')
            .fontColor(Color.White)
            .layoutWeight(1)
            .onClick(() => {
              this.goPrevChapter();
            })
          Button('下一章')
            .enabled(this.hasNext)
            .height(36)
            .fontSize(13)
            .backgroundColor('#26FFFFFF')
            .fontColor(Color.White)
            .layoutWeight(1)
            .onClick(() => {
              this.goNextChapter();
            })
        }
        .width('100%')
        Divider()
          .color('#26FFFFFF')
          .width('100%')

        /** 阅读模式（对齐 Mihon ReadingMode 常用子集）：Select 下拉（沉浸光感材质），替代横排胶囊防窄屏文字截断 */
        Column({ space: 8 }) {
          Text('阅读模式')
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .width('100%')
          Select([
            { value: '纵向滚动' },
            { value: '横向翻页' },
            { value: '垂直翻页' }
          ])
            .selected(this.modeIndexOf(this.readerMode))
            .value(this.modeLabelOf(this.readerMode))
            .font({ size: 14 })
            .fontColor(Color.White)
            .width('100%')
            .onSelect((index: number) => {
              this.readerMode = this.modeOfIndex(index);
            })
        }
        .width('100%')

        /** 阅读方向（日漫右开本）：仅 paged 显示，webtoon/vertical 纵向滚动无左右概念 */
        if (this.readerMode === 'paged') {
          Column({ space: 8 }) {
            Text('阅读方向')
              .fontSize(12)
              .fontColor('#99FFFFFF')
              .width('100%')
            Select([
              { value: '从左到右' },
              { value: '从右到左' }
            ])
              .selected(this.directionIndexOf(this.readerDirection))
              .value(this.directionLabelOf(this.readerDirection))
              .font({ size: 14 })
              .fontColor(Color.White)
              .width('100%')
              .onSelect((index: number) => {
                this.readerDirection = this.directionOfIndex(index);
              })
          }
          .width('100%')
        }

        /** 屏幕方向（阅读期间锁定，退出恢复系统方向）：Select 下拉同上 */
        Column({ space: 8 }) {
          Text('屏幕方向')
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .width('100%')
          Select([
            { value: '跟随系统' },
            { value: '竖屏' },
            { value: '横屏' }
          ])
            .selected(this.orientationIndexOf(this.readerOrientation))
            .value(this.orientationLabelOf(this.readerOrientation))
            .font({ size: 14 })
            .fontColor(Color.White)
            .width('100%')
            .onSelect((index: number) => {
              this.readerOrientation = this.orientationOfIndex(index);
              this.applyOrientation();
            })
        }
        .width('100%')

        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text('无痕浏览')
              .fontSize(14)
              .fontColor(Color.White)
              .width('100%')
            Text('不记录历史、进度与已读状态')
              .fontSize(11)
              .fontColor('#99FFFFFF')
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.incognitoMode })
            .selectedColor($r('app.color.accent'))
            .onChange((isOn: boolean) => {
              if (isOn === this.incognitoMode) {
                return;
              }
              this.incognitoMode = isOn;
              LocalEventBus.emit(EVENT_INCOGNITO_CHANGED);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 24 })
      .backgroundColor('#CC000000')
      .transition(TransitionEffect.translate({ y: 60 })
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.Friction }))
    }
    .width('100%')
    .height('100%')
  }
}

@Builder
export function ReaderBuilder(name: string) {
  if (name === 'reader') {
    ReaderScreen()
  }
}

/** 单页视图：@ObjectLink 感知懒加载管线对该页 state/imageUrl 的改写 */
@Component
struct ReaderPageItem {
  @ObjectLink page: ReaderPage;
  @Prop mangaTitle: string;
  @Prop chapterName: string;
  onRetry: () => void = (): void => {
  };

  build() {
    if (this.page.state === PageState.READY && this.page.imageUrl !== '') {
      Image(this.page.imageUrl)
        .width('100%')
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
    } else {
      Column({ space: 14 }) {
        if (this.page.state === PageState.ERROR) {
          Text('图片加载失败，点击重试')
            .fontSize(13)
            .fontColor('#80FFFFFF')
        } else {
          LoadingProgress()
            .width(28)
            .height(28)
            .color('#66FFFFFF')
        }
        Text(`${this.page.index + 1}`)
          .fontSize(48)
          .fontWeight(FontWeight.Bold)
          .fontColor('#66FFFFFF')
        Text(`${this.mangaTitle} · ${this.chapterName}`)
          .fontSize(13)
          .fontColor('#40FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .height(560)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('#141414')
      .onClick(() => {
        if (this.page.state === PageState.ERROR) {
          this.onRetry();
        }
      })
    }
  }
}
