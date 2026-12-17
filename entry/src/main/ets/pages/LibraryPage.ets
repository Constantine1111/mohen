/**
 * 墨痕 Mohen - 书架页（收藏的漫画，按分类过滤）
 * 对应 Mihon 的 LibraryScreen（分类 tabs + 收藏网格）。
 * 操作流线（2026-12-10 P0 压缩）：
 *  - 卡片单击直达续读（第一个未读章节；全读完从头）——高频路径一步到位
 *  - 卡片长按菜单：查看详情 / 移出书架（次要动作藏深）
 *  - 阅读器由书架直接压栈，返回即回书架（不经过详情页）
 *  - 未读角标：badge 显示「N 未读」（accent 底色），全部已读显示总章数
 *  - 检查更新（2.4）：头部入口全库拉章节增量入库，新章经未读角标被动呈现
 *  - 空态「去探索」按钮经 EVENT_SWITCH_TAB 直达浏览页
 */

import { LocalEventBus, EVENT_CATEGORY_CHANGED, EVENT_HISTORY_CHANGED, EVENT_LIBRARY_CHANGED, EVENT_SOURCE_CHANGED, EVENT_SWITCH_TAB } from '../common/EventBus';
import { ImageFetcher } from '../common/ImageFetcher';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  getCategories,
  getChaptersByMangaId,
  getFavoriteManga,
  getFirstUnreadChapter,
  getLatestFavoriteHistory,
  getUnreadCounts,
  insertCategory,
  mangaToSManga,
  setMangaFavorite,
  updateMangaDetails
} from '../data/MangaRepository';
import { Category, Chapter, HistoryItem, Manga } from '../model/MangaModels';
import { SManga } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { MangaCard } from '../components/MangaCard';
import { SkeletonBlock } from '../components/Skeleton';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';
import { LibraryUpdateService, LibraryUpdateSummary } from '../common/LibraryUpdateService';

/** 新建分类输入弹窗 */
@CustomDialog
struct CategoryInputDialog {
  controller: CustomDialogController;
  inputName: string = '';
  onConfirm: (name: string) => void = (_name: string) => {
  };

  build() {
    Column({ space: 16 }) {
      Text('新建分类')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      TextInput({ placeholder: '分类名称', text: this.inputName })
        .height(44)
        .fontSize(15)
        .maxLength(20)
        .onChange((value: string) => {
          this.inputName = value;
        })
      Row({ space: 10 }) {
        Button('取消')
          .height(38)
          .fontSize(14)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .onClick(() => {
            this.controller.close();
          })
        Button('创建')
          .height(38)
          .fontSize(14)
          .backgroundColor($r('app.color.accent'))
          .fontColor(Color.White)
          .layoutWeight(1)
          .onClick(() => {
            const name: string = this.inputName.trim();
            if (name.length > 0) {
              this.onConfirm(name);
              this.controller.close();
            }
          })
      }
      .width('100%')
    }
    .width('88%')
    .padding(20)
    .backgroundColor($r('app.color.surface_translucent'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .borderRadius(20)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
  }
}

@Component
export struct LibraryPage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State mangaList: Manga[] = [];
  @State categories: Category[] = [];
  /** 0 = 全部分类 */
  @State currentCategoryId: number = 0;
  @State loading: boolean = true;
  /** 各漫画未读章节数（badge 用） */
  @State unreadMap: Map<number, number> = new Map();
  /** 源要求带头下载时的封面本地路径（远程 URL -> file://） */
  @State coverFiles: Map<string, string> = new Map();
  /** 响应式网格列模板（sm 3 / md 6 / lg 8，随窗口尺寸切换） */
  @State gridColumns: string = '1fr 1fr 1fr';
  /** 最近阅读置顶卡（2.6）：字段扁平化驱动精确刷新——@Builder 按值传参不随 @State 刷新，
   * 对象整体替换时 if 分支不重建、内部节点停留旧值，必须拆成原语各自绑定 */
  @State recentPresent: boolean = false;
  @State recentMangaId: number = 0;
  @State recentTitle: string = '';
  @State recentChapterName: string = '';
  @State recentCoverUrl: string = '';
  /** 最近阅读封面所属源 id（封面需代理判断用；0 表示未知/直连） */
  @State recentSourceId: number = 0;
  /** 检查更新（2.4）：进行中标记 + 进度计数（驱动头部按钮文案，防连点） */
  @State updateRunning: boolean = false;
  @State updateDone: number = 0;
  @State updateTotal: number = 0;
  /** 加载代际：快速切分类时旧异步未完成即被新请求取代，过期响应不得回写状态（防频闪/防串数据） */
  private loadGen: number = 0;
  /** 封面刷新已尝试的漫画 id（每会话每本一次，防失败循环打爆源站） */
  private coverRefreshTried: Set<number> = new Set();
  private dialogController: CustomDialogController = new CustomDialogController({
    builder: CategoryInputDialog({
      onConfirm: (name: string): void => {
        this.createCategory(name);
      }
    }),
    autoCancel: true,
    customStyle: true
  });
  private libraryListener: () => void = (): void => {
    this.loadLibrary();
    this.loadRecent();
  };
  private categoryListener: () => void = (): void => {
    this.loadCategories();
  };
  /** 读完一章/切章即刷新置顶卡 */
  private historyListener: () => void = (): void => {
    this.loadRecent();
  };
  /** 源就绪/源变更（插件装载完成、装删插件）：重试尚未解析成功的封面 */
  private sourceReadyListener: () => void = (): void => {
    this.resolveCovers();
    this.loadRecent();
  };
  private bpListener: BreakpointListener = (bp: AppBreakpoint): void => {
    this.gridColumns = BreakpointManager.get(this.getUIContext()).columnsFor(3, 6, 8);
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_LIBRARY_CHANGED, this.libraryListener);
    LocalEventBus.on(EVENT_CATEGORY_CHANGED, this.categoryListener);
    LocalEventBus.on(EVENT_HISTORY_CHANGED, this.historyListener);
    LocalEventBus.on(EVENT_SOURCE_CHANGED, this.sourceReadyListener);
    BreakpointManager.get(this.getUIContext()).register(this.bpListener);
    this.loadCategories();
    this.loadLibrary();
    this.loadRecent();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_LIBRARY_CHANGED, this.libraryListener);
    LocalEventBus.off(EVENT_CATEGORY_CHANGED, this.categoryListener);
    LocalEventBus.off(EVENT_HISTORY_CHANGED, this.historyListener);
    LocalEventBus.off(EVENT_SOURCE_CHANGED, this.sourceReadyListener);
    BreakpointManager.get(this.getUIContext()).unregister(this.bpListener);
  }

  async loadCategories(): Promise<void> {
    try {
      this.categories = await getCategories();
    } catch (e) {
      this.categories = [];
    }
  }

  private async createCategory(name: string): Promise<void> {
    try {
      await insertCategory(name);
      await this.loadCategories();
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '创建失败，名称可能重复');
    }
  }

  async loadLibrary(): Promise<void> {
    const gen: number = ++this.loadGen;
    try {
      const list: Manga[] = await getFavoriteManga(this.currentCategoryId);
      if (gen !== this.loadGen) {
        return;
      }
      this.mangaList = list;
      const unread: Map<number, number> = await getUnreadCounts();
      if (gen !== this.loadGen) {
        return;
      }
      this.unreadMap = unread;
      this.resolveCovers();
    } catch (e) {
      if (gen === this.loadGen) {
        this.mangaList = [];
      }
    } finally {
      if (gen === this.loadGen) {
        this.loading = false;
      }
    }
  }

  /** 最近阅读置顶卡数据（2.6）：无历史/未收藏则隐藏 */
  private async loadRecent(): Promise<void> {
    try {
      const r: HistoryItem | null = await getLatestFavoriteHistory();
      if (r === null) {
        this.recentPresent = false;
        this.recentMangaId = 0;
        this.recentTitle = '';
        this.recentChapterName = '';
        this.recentCoverUrl = '';
        this.recentSourceId = 0;
        return;
      }
      this.recentPresent = true;
      this.recentMangaId = r.mangaId;
      this.recentTitle = r.mangaTitle;
      this.recentChapterName = r.chapterName;
      this.recentCoverUrl = r.coverUrl;
      this.recentSourceId = r.sourceId;
      if (r.coverUrl !== '' && !this.coverFiles.has(r.coverUrl)) {
        const src = SourceManager.getSourceById(r.sourceId);
        if (src !== null) {
          ImageFetcher.fetchForSource(r.coverUrl, src)
            .then((fileUri: string) => {
              this.coverFiles.set(r.coverUrl, fileUri);
            })
            .catch(() => {
            });
        }
      }
    } catch (e) {
      this.recentPresent = false;
    }
  }

  private selectCategory(id: number): void {
    if (this.currentCategoryId === id) {
      return;
    }
    this.currentCategoryId = id;
    // 不置 loading：本地 DB 查询极快，骨架屏整格替换 + 网格 250ms 淡入会造成快速切换频闪；
    // 保留当前网格，数据到达即换（gen 防护过期响应）
    this.loadLibrary();
  }

  /**
   * 全库检查更新（2.4）：串行拉全部收藏的章节列表增量入库，
   * 未读角标随 EVENT_LIBRARY_CHANGED 刷新自然增加（被动呈现）；toast 汇总结果。
   */
  private startLibraryUpdate(): void {
    if (this.updateRunning) {
      return;
    }
    if (this.mangaList.length === 0) {
      showToast(this.getUIContext(), '书架空空如也，先去收藏几本吧');
      return;
    }
    this.updateRunning = true;
    this.updateDone = 0;
    this.updateTotal = this.mangaList.length;
    LibraryUpdateService.updateLibrary((done: number, total: number): void => {
      this.updateDone = done;
      this.updateTotal = total;
    })
      .then((summary: LibraryUpdateSummary) => {
        this.updateRunning = false;
        if (summary.updated > 0) {
          const names: string = summary.updatedTitles.join('、');
          const suffix: string = summary.updated > summary.updatedTitles.length ? '等' : '';
          showToast(this.getUIContext(), `检查完成：${summary.updated} 本有更新（${suffix}${names}）`);
          LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
        } else if (summary.failed === summary.checked) {
          showToast(this.getUIContext(), '检查失败，请检查网络后重试');
        } else {
          showToast(this.getUIContext(), `已检查 ${summary.checked} 本，暂无更新`);
        }
      })
      .catch(() => {
        this.updateRunning = false;
        showToast(this.getUIContext(), '检查更新失败');
      });
  }

  /** 长按菜单项：查看详情 / 移出书架（单击已直达续读，继续阅读不再是菜单项） */
  private menuItemsFor(m: Manga): MenuElement[] {
    const items: MenuElement[] = [
      {
        value: '查看详情',
        action: (): void => {
          this.navPathStack.pushPathByName('mangaDetail', m.id);
        }
      },
      {
        value: '移出书架',
        action: (): void => {
          this.confirmRemoveFavorite(m);
        }
      }
    ];
    return items;
  }

  /** 直达阅读：第一个未读章节；全读完从头再来 */
  private async continueReading(mangaId: number): Promise<void> {
    try {
      let target: Chapter | null = await getFirstUnreadChapter(mangaId);
      if (target === null) {
        const all: Chapter[] = await getChaptersByMangaId(mangaId);
        if (all.length > 0) {
          target = all[0];
        }
      }
      if (target !== null) {
        this.navPathStack.pushPathByName('reader', target.id);
      } else {
        showToast(this.getUIContext(), '暂无章节');
      }
    } catch (e) {
      showToast(this.getUIContext(), '打开失败');
    }
  }

  /** 移出书架确认（长按菜单入口，免进详情页） */
  private confirmRemoveFavorite(m: Manga): void {
    this.getUIContext().showAlertDialog({
      title: '移出书架',
      message: `确定把《${m.title}》移出书架吗？阅读历史保留。`,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '移出',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          this.removeFavorite(m.id);
        }
      }
    });
  }

  private async removeFavorite(mangaId: number): Promise<void> {
    try {
      await setMangaFavorite(mangaId, false);
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '操作失败');
    }
  }

  /** 收藏条目的源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCovers(): void {
    for (const m of this.mangaList) {
      const url: string = m.coverUrl;
      if (url === '' || this.coverFiles.has(url)) {
        continue;
      }
      const src = SourceManager.getSourceById(m.sourceId);
      if (src === null) {
        hilog.warn(0x0000, 'MohenLib', `cover skip: source not found src=${m.sourceId} url=${url}`);
        continue;
      }
      ImageFetcher.fetchForSource(url, src)
        .then((fileUri: string) => {
          this.coverFiles.set(url, fileUri);
        })
        .catch((e: BusinessError) => {
          hilog.error(0x0000, 'MohenLib', `cover fetch failed src=${m.sourceId} url=${url} err=${e.message}`);
          this.refreshCoverAfterFailure(m, src, url);
        });
    }
  }

  /**
   * 封面获取失败后的兜底（签名 URL 过期 / 缓存被系统清理 / 瞬时网络故障）：
   * 经源详情接口拉取最新封面地址——变更则入库，再重取一次本地缓存；
   * 同地址重试可覆盖瞬时故障。每本漫画每会话仅尝试一次，失败静默保留远程直连。
   */
  private async refreshCoverAfterFailure(m: Manga, src: CatalogueSource,
    failedUrl: string): Promise<void> {
    if (this.coverRefreshTried.has(m.id)) {
      return;
    }
    this.coverRefreshTried.add(m.id);
    try {
      const fresh: SManga = await src.fetchMangaDetails(mangaToSManga(m));
      const freshUrl: string = fresh.thumbnailUrl;
      if (freshUrl === '') {
        return;
      }
      if (freshUrl !== failedUrl) {
        await updateMangaDetails(m.id, fresh);
      }
      const fileUri: string = await ImageFetcher.fetchForSource(freshUrl, src);
      this.coverFiles.set(freshUrl, fileUri);
      if (freshUrl !== failedUrl) {
        this.coverFiles.set(failedUrl, fileUri);
      }
      hilog.info(0x0000, 'MohenLib', `cover refreshed manga=${m.id} url=${freshUrl}`);
    } catch (e) {
      hilog.warn(0x0000, 'MohenLib',
        `cover refresh failed manga=${m.id} err=${(e as BusinessError).message}`);
    }
  }

  build() {
    Column() {
      this.headerBuilder()
      this.categoryBarBuilder()
      if (this.recentPresent) {
        this.recentCardBuilder()
      }
      if (this.loading) {
        this.skeletonBuilder()
      } else {
        if (this.mangaList.length === 0) {
          this.emptyBuilder()
        } else {
          Grid() {
            ForEach(this.mangaList, (m: Manga) => {
              GridItem() {
                MangaCard({
                  cardTitle: m.title,
                  coverUrl: ImageFetcher.coverSrc(m.coverUrl, this.coverFiles.get(m.coverUrl),
                    SourceManager.getSourceById(m.sourceId)),
                  badgeText: this.badgeTextOf(m),
                  badgeAccent: (this.unreadMap.get(m.id) ?? 0) > 0,
                  onCardClick: (): void => {
                    this.continueReading(m.id);
                  }
                })
              }
              .bindMenu(this.menuItemsFor(m))
              .transition(TransitionEffect.OPACITY
                .animation({ duration: 250, curve: Curve.FastOutSlowIn }))
            }, (m: Manga) => `manga-${m.id}-${m.title}`)
          }
          .columnsTemplate(this.gridColumns)
          .columnsGap(12)
          .rowsGap(16)
          .padding({ left: 16, right: 16, bottom: 16 })
          .layoutWeight(1)
        }
      }
    }
    .width('100%')
    .height('100%')
    /** 底部悬浮页签栏让位（barOverlap 叠加，内容不被遮挡） */
    .padding({ bottom: 72 })
  }

  /** 最近阅读置顶卡（2.6）：无参 @Builder，节点直接绑定 @State 原语（按值传参不刷新的规避） */
  @Builder
  recentCardBuilder() {
    Row({ space: 12 }) {
      Image(ImageFetcher.coverSrc(this.recentCoverUrl, this.coverFiles.get(this.recentCoverUrl),
        this.recentSourceId > 0 ? SourceManager.getSourceById(this.recentSourceId) : null))
        .width(50)
        .height(68)
        .borderRadius(8)
        .objectFit(ImageFit.Cover)
        .backgroundColor($r('app.color.chip_bg'))
      Column({ space: 4 }) {
        Text(this.recentTitle)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`最近阅读 · ${this.recentChapterName}`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('继续读')
        .fontSize(12)
        .fontColor($r('app.color.accent'))
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .borderRadius(12)
        .backgroundColor($r('app.color.chip_bg'))
    }
    .alignItems(VerticalAlign.Center)
    .width('100%')
    .padding(12)
    .margin({ left: 16, right: 16, bottom: 12 })
    .backgroundColor($r('app.color.surface_translucent'))
    .borderRadius(16)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
    .onClick(() => {
      this.continueReading(this.recentMangaId);
    })
  }

  /** badge：有未读 → 「N 未读」（accent 底）；无未读 → 总章数 */
  private badgeTextOf(m: Manga): string {
    const unread: number = this.unreadMap.get(m.id) ?? 0;
    if (unread > 0) {
      return `${unread} 未读`;
    }
    return m.chapterCount > 0 ? `${m.chapterCount} 话` : '';
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('书架')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Blank()
      Text(this.updateRunning ? `检查中 ${this.updateDone}/${this.updateTotal}` : '检查更新')
        .fontSize(13)
        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
        .borderRadius(14)
        .backgroundColor($r('app.color.chip_bg'))
        .fontColor(this.updateRunning ? $r('app.color.text_secondary') : $r('app.color.accent'))
        .onClick(() => {
          this.startLibraryUpdate();
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 12 })
  }

  /** 分类切换条：「全部」 + 各分类 + 「+」新建。
   *  自绘 chips（不走系统 ChipGroup）：分类条需横向滚动，ChipGroup 在横向
   *  Scroll 的无限宽约束下高度塌陷（实测 1px），无法使用；自绘保留滚动能力。 */
  @Builder
  categoryBarBuilder() {
    Scroll() {
      Row({ space: 8 }) {
        Text('全部')
          .fontSize(13)
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor(this.currentCategoryId === 0 ? $r('app.color.accent') : $r('app.color.chip_bg'))
          .fontColor(this.currentCategoryId === 0 ? Color.White : $r('app.color.text_secondary'))
          .animation({ duration: 180, curve: Curve.FastOutSlowIn })
          .onClick(() => {
            this.selectCategory(0);
          })
        ForEach(this.categories, (c: Category) => {
          Text(c.name)
            .fontSize(13)
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor(this.currentCategoryId === c.id ? $r('app.color.accent') : $r('app.color.chip_bg'))
            .fontColor(this.currentCategoryId === c.id ? Color.White : $r('app.color.text_secondary'))
            .animation({ duration: 180, curve: Curve.FastOutSlowIn })
            .onClick(() => {
              this.selectCategory(c.id);
            })
        }, (c: Category) => `cat-${c.id}-${c.name}`)
        Text('+')
          .fontSize(16)
          .padding({ left: 14, right: 14, top: 2, bottom: 2 })
          .borderRadius(14)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_secondary'))
          .accessibilityText('新建分类')
          .onClick(() => {
            this.dialogController.open();
          })
      }
      .padding({ left: 20, right: 20 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .constraintSize({ maxHeight: 40 })
    .padding({ bottom: 12 })
  }

  /** 加载骨架：网格占位（封面块 + 标题行） */
  @Builder
  skeletonBuilder() {
    Grid() {
      ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8], (idx: number) => {
        GridItem() {
          Column({ space: 6 }) {
            SkeletonBlock({ skWidth: '100%', skRadius: 12, useAspect: true })
            SkeletonBlock({ skWidth: '80%', skHeight: 12, skRadius: 6 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }, (idx: number) => `skel-lib-${idx}`)
    }
    .columnsTemplate(this.gridColumns)
    .columnsGap(12)
    .rowsGap(16)
    .padding({ left: 16, right: 16, bottom: 16 })
    .layoutWeight(1)
  }

  @Builder
  emptyBuilder() {
    Column({ space: 14 }) {
      Text('书架空空如也')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('去「探索」页发现喜欢的漫画并加入书架吧')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
      Button('去探索')
        .height(38)
        .fontSize(14)
        .padding({ left: 28, right: 28 })
        .backgroundColor($r('app.color.accent'))
        .onClick(() => {
          LocalEventBus.emit(EVENT_SWITCH_TAB);
        })
      /** 无任何内容图源时补充引导：新用户直接加图源 / 看使用说明（v0.16） */
      if (!SourceManager.getSources().some((s: CatalogueSource): boolean => s.getId() !== 900001)) {
        Row({ space: 10 }) {
          Button('添加图源')
            .height(34)
            .fontSize(13)
            .backgroundColor($r('app.color.surface_translucent'))
            .fontColor($r('app.color.accent'))
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .onClick(() => {
              this.navPathStack.pushPathByName('pluginRepo', '');
            })
          Button('使用说明')
            .height(34)
            .fontSize(13)
            .backgroundColor($r('app.color.surface_translucent'))
            .fontColor($r('app.color.accent'))
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .onClick(() => {
              this.navPathStack.pushPathByName('help', '');
            })
        }
      }
    }
    .width('100%')
    .margin({ top: 120 })
  }
}
