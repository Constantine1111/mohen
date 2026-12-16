/**
 * 墨痕 Mohen - 漫画详情页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 MangaScreen。
 */

import { MangaCard } from '../components/MangaCard';
import { GlassModal, pageGlowColors } from '../components/Glass';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { formatDate } from '../common/DateUtils';
import { ImageFetcher } from '../common/ImageFetcher';
import { DownloadManager } from '../common/DownloadManager';
import { DownloadTask, DownloadState } from '../model/DownloadModels';
import { getDownloadsByMangaId } from '../data/DownloadRepository';
import { LocalEventBus, EVENT_CATEGORY_CHANGED, EVENT_HISTORY_CHANGED, EVENT_LIBRARY_CHANGED, EVENT_DOWNLOAD_CHANGED } from '../common/EventBus';
import {
  ensureDefaultCategory,
  getCategories,
  getChaptersByMangaId,
  getFirstUnreadChapter,
  getMangaById,
  insertCategory,
  mangaToSManga,
  setMangaCategories,
  setMangaFavorite,
  syncChapters,
  updateMangaDetails
} from '../data/MangaRepository';
import { Category, Chapter, Manga, mangaStatusToLabel } from '../model/MangaModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

@Component
export struct MangaDetailPage {
  @State manga: Manga = new Manga();
  @State displayChapters: Chapter[] = [];
  @State loaded: boolean = false;
  @State sortLabel: string = '最早在前';
  @State favBtnLabel: string = '加入书架';
  @State favBtnFavored: boolean = false;
  /** 源要求带头下载时的封面本地路径（file://），空串表示直连或未就绪 */
  @State coverFile: string = '';
  /** 封面是否必须走代理（Basic 认证源）：未就绪时用占位块，不直连原始 URL 避免 401 */
  @State coverNeedsProxy: boolean = false;
  /** 收藏分类选择弹层 */
  @State categoryPickerVisible: boolean = false;
  @State categories: Category[] = [];
  @State checkedMap: Map<number, boolean> = new Map();
  @State newCategoryName: string = '';
  /** 源来源名（SourceManager 按 sourceId 现查；空串表示源已卸载） */
  @State sourceName: string = '';
  /** 源内标签（remote_genre 解析；JSON 数组为主，逗号分隔文本兜底） */
  @State tags: string[] = [];
  /** 「开始阅读」按钮文案：首个未读章名（续读）/ 从头开始 / 开始阅读 */
  @State readBtnLabel: string = '开始阅读';
  /** 章节网络加载失败且无本地缓存（内联重试态） */
  @State chapterError: boolean = false;
  /** 按压缩放反馈：当前按下的章节 id（-1 = 无） */
  @State pressedChapterId: number = -1;
  /** 章节下载状态（chapterId -> DownloadTask；下载事件驱动刷新） */
  @State downloadMap: Map<number, DownloadTask> = new Map();
  private mangaId: number = 0;
  private pathStack: NavPathStack = new NavPathStack();
  private chapterList: Chapter[] = [];
  private chaptersAscending: boolean = true;
  private busy: boolean = false;
  private historyListener: () => void = (): void => {
    this.reloadChaptersFromDb();
  };
  private downloadListener: () => void = (): void => {
    this.reloadDownloadStates();
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_HISTORY_CHANGED, this.historyListener);
    LocalEventBus.on(EVENT_DOWNLOAD_CHANGED, this.downloadListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_HISTORY_CHANGED, this.historyListener);
    LocalEventBus.off(EVENT_DOWNLOAD_CHANGED, this.downloadListener);
  }

  private async loadDetail(): Promise<void> {
    try {
      const m = await getMangaById(this.mangaId);
      if (m === null) {
        this.loaded = true;
        return;
      }
      this.manga = m;
      const src: CatalogueSource | null = SourceManager.getSourceById(m.sourceId);
      if (src !== null) {
        this.sourceName = src.getName();
        this.resolveCover(src);
      }
      this.tags = this.parseTags(m.genre);
      /** 离线优先：先渲染 DB 缓存章节立即出内容，网络刷新放后台 */
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
      this.refreshReadButton();
      this.reloadDownloadStates();
      this.loaded = true;
      if (src !== null) {
        await this.refreshFromNetwork(src);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, 'MohenDetail', `loadDetail manga ${this.mangaId} failed: ${err.message}`);
      showToast(this.getUIContext(), '详情加载失败，请检查网络');
    } finally {
      this.refreshFavState();
      this.loaded = true;
    }
  }

  /** 网络刷新：详情元数据 + 章节增量同步；失败时保留 DB 缓存章节，toast 带真实原因 */
  private async refreshFromNetwork(src: CatalogueSource): Promise<void> {
    this.chapterError = false;
    try {
      if (!this.manga.initialized) {
        const detailed = await src.fetchMangaDetails(mangaToSManga(this.manga));
        await updateMangaDetails(this.manga.id, detailed);
        const refreshed = await getMangaById(this.mangaId);
        if (refreshed !== null) {
          this.manga = refreshed;
          this.resolveCover(src);
          this.tags = this.parseTags(refreshed.genre);
        }
      }
      const chapters = await src.fetchChapterList(mangaToSManga(this.manga));
      if (chapters.length > 0) {
        await syncChapters(this.mangaId, chapters);
      }
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
      this.refreshReadButton();
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, 'MohenDetail', `refresh manga ${this.mangaId} failed: ${err.message}`);
      const reason: string = err.message.length > 40 ? `${err.message.substring(0, 40)}…` : err.message;
      if (this.chapterList.length === 0) {
        /** 无任何可读章节：展示内联重试而非孤 toast */
        this.chapterError = true;
      } else {
        showToast(this.getUIContext(), `章节刷新失败：${reason}`);
      }
    }
  }

  /** 章节加载失败重试（内联按钮入口） */
  private retryChapterLoad(): void {
    const src: CatalogueSource | null = SourceManager.getSourceById(this.manga.sourceId);
    if (src === null) {
      showToast(this.getUIContext(), '源已卸载');
      return;
    }
    this.refreshFromNetwork(src);
  }

  /** 按钮文案定位：首个未读章（续读）/ 全读完（从头开始）/ 无章节（开始阅读）；章名超长截断 */
  private async refreshReadButton(): Promise<void> {
    try {
      const target: Chapter | null = await getFirstUnreadChapter(this.mangaId);
      if (target !== null) {
        const name: string = target.name.length > 14
          ? `${target.name.substring(0, 14)}…` : target.name;
        this.readBtnLabel = `续读：${name}`;
      } else if (this.chapterList.length > 0) {
        this.readBtnLabel = '从头开始';
      } else {
        this.readBtnLabel = '开始阅读';
      }
    } catch (e) {
      this.readBtnLabel = '开始阅读';
    }
  }

  /** 源声明图片头或路由时，封面经 ImageFetcher 下载/路由到本地再显示 */
  private resolveCover(src: CatalogueSource): void {
    const url: string = this.manga.coverUrl;
    this.coverNeedsProxy = src.coverNeedsProxy();
    if (url === '') {
      return;
    }
    ImageFetcher.fetchForSource(url, src)
      .then((fileUri: string) => {
        if (this.manga.coverUrl === url) {
          this.coverFile = fileUri;
        }
      })
      .catch(() => {
      });
  }

  private applyChapterSort(): void {
    const arr: Chapter[] = this.chapterList.slice();
    if (!this.chaptersAscending) {
      arr.reverse();
    }
    this.displayChapters = arr;
    this.sortLabel = this.chaptersAscending ? '最早在前' : '最新在前';
  }

  /** 解析源标签：正常为 JSON 字符串数组（'["恋爱","喜剧"]'），解析失败按逗号分隔文本兜底 */
  private parseTags(genre: string): string[] {
    const out: string[] = [];
    if (genre === '' || genre === '[]') {
      return out;
    }
    try {
      const arr: string[] = JSON.parse(genre) as string[];
      if (Array.isArray(arr)) {
        for (const t of arr) {
          const s: string = typeof t === 'string' ? t : `${t}`;
          if (s.trim() !== '') {
            out.push(s.trim());
          }
        }
        return out;
      }
    } catch (e) {
      /** 非 JSON 文本走逗号兜底 */
    }
    const parts: string[] = genre.split(',');
    for (const p of parts) {
      if (p.trim() !== '') {
        out.push(p.trim());
      }
    }
    return out;
  }

  private refreshFavState(): void {
    this.favBtnFavored = this.manga.favorite;
    this.favBtnLabel = this.manga.favorite ? '已在书架' : '加入书架';
  }

  private toggleFavorite(): void {
    if (this.busy) {
      return;
    }
    if (this.manga.favorite) {
      this.removeFavorite();
    } else {
      this.openCategoryPicker();
    }
  }

  private async removeFavorite(): Promise<void> {
    this.busy = true;
    try {
      await setMangaFavorite(this.mangaId, false);
      const m = await getMangaById(this.mangaId);
      if (m !== null) {
        this.manga = m;
      }
      this.refreshFavState();
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
    } finally {
      this.busy = false;
    }
  }

  /** 收藏前选分类：保证「默认」分类存在并默认勾选 */
  private async openCategoryPicker(): Promise<void> {
    try {
      await ensureDefaultCategory();
      this.categories = await getCategories();
      const checked: Map<number, boolean> = new Map();
      for (const c of this.categories) {
        if (c.name === '默认') {
          checked.set(c.id, true);
        }
      }
      this.checkedMap = checked;
      this.newCategoryName = '';
      this.categoryPickerVisible = true;
    } catch (e) {
      showToast(this.getUIContext(), '加载分类失败');
    }
  }

  private toggleCategoryChecked(id: number): void {
    const next: Map<number, boolean> = new Map(this.checkedMap);
    if (next.has(id)) {
      next.delete(id);
    } else {
      next.set(id, true);
    }
    this.checkedMap = next;
  }

  private async createCategoryInline(): Promise<void> {
    const name: string = this.newCategoryName.trim();
    if (name.length === 0) {
      return;
    }
    try {
      const id: number = await insertCategory(name);
      this.categories = await getCategories();
      const next: Map<number, boolean> = new Map(this.checkedMap);
      next.set(id, true);
      this.checkedMap = next;
      this.newCategoryName = '';
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '创建失败，名称可能重复');
    }
  }

  private async confirmFavorite(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ids: number[] = [];
      this.checkedMap.forEach((_v: boolean, k: number) => {
        ids.push(k);
      });
      await setMangaFavorite(this.mangaId, true);
      await setMangaCategories(this.mangaId, ids);
      const m = await getMangaById(this.mangaId);
      if (m !== null) {
        this.manga = m;
      }
      this.refreshFavState();
      this.categoryPickerVisible = false;
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
      /** P0 操作流压缩（2.3）：加入书架后自动返回上一页，不停留详情页 */
      showToast(this.getUIContext(), '已加入书架');
      this.pathStack.pop();
    } catch (e) {
      showToast(this.getUIContext(), '收藏失败');
    } finally {
      this.busy = false;
    }
  }

  private toggleChapterOrder(): void {
    this.chaptersAscending = !this.chaptersAscending;
    this.applyChapterSort();
  }

  private openChapter(): void {
    this.openFirstUnread();
  }

  /** 「开始阅读」：定位第一个未读章节；全读完则从头开始 */
  private async openFirstUnread(): Promise<void> {
    let target: Chapter | null = await getFirstUnreadChapter(this.mangaId);
    if (target === null) {
      const all: Chapter[] = await getChaptersByMangaId(this.mangaId);
      if (all.length > 0) {
        target = all[0];
      }
    }
    if (target !== null) {
      this.pathStack.pushPathByName('reader', target.id);
    } else {
      showToast(this.getUIContext(), '暂无章节');
    }
  }

  private openReaderAtChapter(c: Chapter): void {
    this.pathStack.pushPathByName('reader', c.id);
  }

  /** 阅读事件回调：仅从本地库刷新章节列表（不从网络重新拉取） */
  private async reloadChaptersFromDb(): Promise<void> {
    if (this.mangaId <= 0) {
      return;
    }
    try {
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
      this.refreshReadButton();
    } catch (e) {
    }
  }

  /** 下载状态刷新（下载事件驱动 + loadDetail 首次） */
  private async reloadDownloadStates(): Promise<void> {
    if (this.mangaId <= 0) {
      return;
    }
    try {
      const tasks: DownloadTask[] = await getDownloadsByMangaId(this.mangaId);
      const map: Map<number, DownloadTask> = new Map();
      for (const t of tasks) {
        map.set(t.chapterId, t);
      }
      this.downloadMap = map;
    } catch (e) {
      // 下载状态加载失败不阻断页面
    }
  }

  /** 章节行下载角标文案 */
  private downloadBadgeLabel(c: Chapter): string {
    const task: DownloadTask | undefined = this.downloadMap.get(c.id);
    if (task === undefined) {
      return '下载';
    }
    if (task.state === DownloadState.DOWNLOADING) {
      return `${task.pagesDone}/${task.pagesTotal}`;
    }
    if (task.state === DownloadState.QUEUED) {
      return '排队中';
    }
    if (task.state === DownloadState.PAUSED) {
      return '已暂停';
    }
    if (task.state === DownloadState.FAILED) {
      return '重试';
    }
    return '已下载';
  }

  private downloadBadgeColor(c: Chapter): ResourceColor {
    const task: DownloadTask | undefined = this.downloadMap.get(c.id);
    if (task !== undefined && task.state === DownloadState.FAILED) {
      return $r('app.color.danger');
    }
    return $r('app.color.accent');
  }

  /** 章节下载角标点击：下载/取消/重试/删除分发 */
  private onDownloadBadgeTap(c: Chapter): void {
    const task: DownloadTask | undefined = this.downloadMap.get(c.id);
    if (task === undefined) {
      this.startDownload(c);
      return;
    }
    const state: string = task.state;
    if (state === DownloadState.DONE) {
      this.getUIContext().showAlertDialog({
        title: '删除下载',
        message: `仅删除已下载的文件，收藏与阅读进度保留。\n${c.name}`,
        primaryButton: {
          value: '取消',
          action: (): void => {
          }
        },
        secondaryButton: {
          value: '删除',
          fontColor: $r('app.color.danger'),
          action: (): void => {
            DownloadManager.removeDownloadedChapter(c.id)
              .then(() => {
                showToast(this.getUIContext(), '已删除下载文件');
              })
              .catch((e: BusinessError) => {
                showToast(this.getUIContext(), `删除失败: ${e.message}`);
              });
          }
        }
      });
      return;
    }
    if (state === DownloadState.QUEUED || state === DownloadState.DOWNLOADING) {
      this.getUIContext().showAlertDialog({
        title: '取消下载',
        message: `停止下载并清除已下载的临时文件。\n${c.name}`,
        primaryButton: {
          value: '继续下载',
          action: (): void => {
          }
        },
        secondaryButton: {
          value: '取消下载',
          fontColor: $r('app.color.danger'),
          action: (): void => {
            DownloadManager.cancelChapter(c.id)
              .then(() => {
                showToast(this.getUIContext(), '已取消');
              })
              .catch((e: BusinessError) => {
                showToast(this.getUIContext(), `操作失败: ${e.message}`);
              });
          }
        }
      });
      return;
    }
    /** paused / failed → 重新排队续传（tmp 已有页自动跳过） */
    this.startDownload(c);
  }

  private startDownload(c: Chapter): void {
    DownloadManager.enqueueChapter(c.id)
      .then(() => {
        showToast(this.getUIContext(), '已加入下载队列');
      })
      .catch((e: BusinessError) => {
        showToast(this.getUIContext(), `下载失败: ${e.message}`);
      });
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
          if (!this.loaded) {
            LoadingProgress()
              .width(36)
              .height(36)
              .margin({ top: 140 })
          } else {
            Column() {
              this.infoBuilder()
              this.metaBuilder()
              this.actionBuilder()
              this.chapterHeaderBuilder()
              this.chapterListBuilder()
            }
            .width('100%')
            .height('100%')
            .constraintSize({ maxWidth: 720 })
          }
        }
        .width('100%')
        .height('100%')

        if (this.categoryPickerVisible) {
          this.categoryPickerBuilder()
        }
      }
      .width('100%')
      .height('100%')
    }
    .title(this.manga.title)
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      if (typeof ctx.pathInfo.param === 'number') {
        this.mangaId = ctx.pathInfo.param;
        this.loadDetail();
      }
    })
  }

  /** 收藏分类选择弹层（点背景关闭） */
  @Builder
  categoryPickerBuilder() {
    GlassModal({
      onClose: (): void => {
        this.categoryPickerVisible = false;
      }
    }) {
      Column({ space: 14 }) {
        Text('加入书架')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)

        Scroll() {
          Column({ space: 4 }) {
            ForEach(this.categories, (c: Category) => {
              Row({ space: 10 }) {
                Text(c.name)
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Checkbox()
                  .select(this.checkedMap.get(c.id) === true)
                  .selectedColor($r('app.color.accent'))
                  .onChange((value: boolean) => {
                    if (value === (this.checkedMap.get(c.id) === true)) {
                      return;
                    }
                    this.toggleCategoryChecked(c.id);
                  })
              }
              .width('100%')
              .padding({ top: 8, bottom: 8 })
            }, (c: Category) => `pick-${c.id}-${c.name}`)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 240 })
        .width('100%')

        Row({ space: 8 }) {
          TextInput({ placeholder: '新建分类', text: this.newCategoryName })
            .height(40)
            .fontSize(14)
            .maxLength(20)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.newCategoryName = value;
            })
          Button('新建')
            .height(40)
            .fontSize(13)
            .backgroundColor($r('app.color.chip_bg'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.createCategoryInline();
            })
        }
        .width('100%')

        Row({ space: 10 }) {
          Button('取消')
            .height(38)
            .fontSize(14)
            .backgroundColor($r('app.color.chip_bg'))
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .onClick(() => {
              this.categoryPickerVisible = false;
            })
          Button('确认收藏')
            .height(38)
            .fontSize(14)
            .backgroundColor($r('app.color.accent'))
            .layoutWeight(1)
            .onClick(() => {
              this.confirmFavorite();
            })
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  infoBuilder() {
      Row({ space: 14 }) {
      if (this.manga.coverUrl !== '' && !(this.coverNeedsProxy && this.coverFile === '')) {
        Image(this.coverFile !== '' ? this.coverFile : this.manga.coverUrl)
          .width(100)
          .height(140)
          .objectFit(ImageFit.Cover)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider'))
      } else {
        Column() {
          Text(this.manga.title)
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(4)
            .textAlign(TextAlign.Center)
        }
        .width(100)
        .height(140)
        .borderRadius(12)
        .backgroundColor($r('app.color.chip_bg'))
        .justifyContent(FlexAlign.Center)
        .padding(10)
      }

      Column({ space: 8 }) {
        Text(this.manga.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
        Text(this.manga.author === '' ? '未知作者' : this.manga.author)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Text(mangaStatusToLabel(this.manga.status))
          .fontSize(12)
          .fontColor($r('app.color.accent'))
        Text(this.manga.description)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }

  /** 源来源 + 源内标签展示 */
  @Builder
  metaBuilder() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        Text('来源')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
        Text(this.sourceName === '' ? `已卸载源 #${this.manga.sourceId}` : this.sourceName)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '80%' })
      }

      if (this.tags.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.tags, (t: string, idx: number) => {
            Text(t)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(10)
              .backgroundColor($r('app.color.chip_bg'))
              .maxLines(1)
              .margin({ right: 8, bottom: 8 })
          }, (t: string, idx: number) => `${idx}-${t}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, bottom: 12 })
  }

  @Builder
  actionBuilder() {
    Row({ space: 12 }) {
      /** 主次按钮（2.3）：未在架 → 「加入书架」主按钮；已在架 → 「开始阅读」主按钮，双主禁止 */
      Button(this.favBtnLabel)
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .buttonStyle(this.favBtnFavored ? ButtonStyleMode.NORMAL : ButtonStyleMode.EMPHASIZED)
        .backgroundColor(this.favBtnFavored ? $r('app.color.chip_bg') : $r('app.color.accent'))
        .fontColor(this.favBtnFavored ? $r('app.color.text_primary') : Color.White)
        .onClick(() => {
          this.toggleFavorite();
        })

      Button(this.readBtnLabel)
        .layoutWeight(1)
        .height(40)
        .fontSize(13)
        .buttonStyle(this.favBtnFavored ? ButtonStyleMode.EMPHASIZED : ButtonStyleMode.NORMAL)
        .backgroundColor(this.favBtnFavored ? $r('app.color.accent') : $r('app.color.chip_bg'))
        .fontColor(this.favBtnFavored ? Color.White : $r('app.color.text_primary'))
        .onClick(() => {
          this.openChapter();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 12 })
  }

  @Builder
  chapterHeaderBuilder() {
    Row() {
      Text(`章节目录 (${this.displayChapters.length})`)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Blank()
      Text(this.sortLabel)
        .fontSize(13)
        .fontColor($r('app.color.accent'))
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .onClick(() => {
          this.toggleChapterOrder();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  chapterListBuilder() {
    if (this.chapterError && this.displayChapters.length === 0) {
      /** 章节加载失败且无缓存：内联说明 + 重试（同玻璃容器风格） */
      Column({ space: 12 }) {
        Text('章节加载失败')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Text('网络异常或源暂时不可用')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
        Button('重试')
          .height(34)
          .fontSize(13)
          .padding({ left: 22, right: 22 })
          .backgroundColor($r('app.color.accent'))
          .onClick(() => {
            this.retryChapterLoad();
          })
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.surface_translucent'))
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .borderRadius({ topLeft: 20, topRight: 20 })
      .border({ width: 0.5, color: $r('app.color.surface_border') })
    } else {
      List({ space: 0 }) {
        ForEach(this.displayChapters, (c: Chapter) => {
          ListItem() {
            Row() {
              Column({ space: 3 }) {
                Text(c.name)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(c.read
                    ? $r('app.color.text_secondary') : $r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(c.dateUpload > 0 ? formatDate(c.dateUpload) : '')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(c.read ? '已读' : '')
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))

              /** 下载角标：下载/进度/排队/暂停/重试/已下载，点击按状态分发 */
              Text(this.downloadBadgeLabel(c))
                .fontSize(11)
                .fontColor(this.downloadBadgeColor(c))
                .padding({ left: 10, right: 2, top: 6, bottom: 6 })
                .onClick(() => {
                  this.onDownloadBadgeTap(c);
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .scale({
              x: this.pressedChapterId === c.id ? 0.98 : 1,
              y: this.pressedChapterId === c.id ? 0.98 : 1
            })
            .animation({ duration: 120, curve: Curve.FastOutLinearIn })
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down) {
                this.pressedChapterId = c.id;
              } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                this.pressedChapterId = -1;
              }
            })
            .onClick(() => {
              this.openReaderAtChapter(c);
            })
          }
        }, (c: Chapter) => `ch-${c.id}`)
      }
      .layoutWeight(1)
      .backgroundColor($r('app.color.surface_translucent'))
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .borderRadius({ topLeft: 20, topRight: 20 })
      .border({ width: 0.5, color: $r('app.color.surface_border') })
      .clip(true)
      .divider({
        strokeWidth: 1,
        color: $r('app.color.divider'),
        startMargin: 16,
        endMargin: 16
      })
    }
  }
}

@Builder
export function MangaDetailBuilder(name: string) {
  if (name === 'mangaDetail') {
    MangaDetailPage()
  }
}
