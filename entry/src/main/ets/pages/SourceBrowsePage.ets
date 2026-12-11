/**
 * 墨痕 Mohen - 源浏览页（NavDestination，经 router_map 注册，v0.9 Browse 重构）
 * 对应 Mihon 的源详情浏览：热门 / 最新 两个 tab + 搜索 + 翻页网格。
 * 参数：源 id（pushPathByName('sourceBrowse', id)）。
 * 打开即记录「最近使用」（RecentSourceStore）。
 */

import { common } from '@kit.AbilityKit';
import { ImageFetcher } from '../common/ImageFetcher';
import { MangaCard } from '../components/MangaCard';
import { SkeletonBlock } from '../components/Skeleton';
import { pageGlowColors } from '../components/Glass';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { RecentSourceStore } from '../common/RecentSourceStore';
import { showToast } from '../common/Toast';
import { insertNetworkManga } from '../data/MangaRepository';
import { Manga, mangaStatusToLabel } from '../model/MangaModels';
import { FilterDef, FilterOption, MangasPage, SManga } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

/**
 * 单个筛选条目（子组件修复 @Builder 按值传参不随状态刷新的问题）：
 * @Prop fd 声明 + @Link values 整表双向绑定，写值时整体替换 Record 驱动刷新。
 * select → 单选 chips（key 含选中态强制重建）；checkbox → 勾选行；
 * text → 输入框；header → 分组标题；separator → 分隔线。
 */
@Component
struct FilterItemView {
  @Prop fd: FilterDef;
  @Link values: Record<string, Object>;

  private setValue(key: string, value: Object): void {
    const next: Record<string, Object> = {};
    const keys: string[] = Object.keys(this.values);
    for (const k of keys) {
      next[k] = this.values[k];
    }
    next[key] = value;
    this.values = next;
  }

  build() {
    if (this.fd.type === 'header') {
      Text(this.fd.title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
    } else if (this.fd.type === 'separator') {
      Divider()
        .color($r('app.color.divider'))
        .width('100%')
    } else if (this.fd.type === 'checkbox') {
      Row({ space: 10 }) {
        Checkbox()
          .select(this.values[this.fd.key] === true)
          .selectedColor($r('app.color.accent'))
          .width(22)
          .height(22)
          .onChange((checked: boolean) => {
            this.setValue(this.fd.key, checked);
          })
        Text(this.fd.title)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
    } else if (this.fd.type === 'text') {
      Column({ space: 8 }) {
        Text(this.fd.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        TextInput({ placeholder: this.fd.hint === '' ? this.fd.title : this.fd.hint,
          text: filterTextValue(this.values, this.fd.key) })
          .onChange((v: string) => {
            this.setValue(this.fd.key, v);
          })
          .height(40)
          .fontSize(14)
          .backgroundColor($r('app.color.chip_bg'))
          .borderRadius(12)
          .padding({ left: 12, right: 12 })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    } else {
      Column({ space: 8 }) {
        Text(this.fd.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.fd.options, (opt: FilterOption) => {
             Text(opt.label)
               .fontSize(13)
               .fontColor(this.values[this.fd.key] === opt.value
                 ? Color.White : $r('app.color.text_primary'))
               .backgroundColor(this.values[this.fd.key] === opt.value
                 ? $r('app.color.accent') : $r('app.color.chip_bg'))
               .padding({ left: 12, right: 12, top: 6, bottom: 6 })
               .margin({ right: 8, bottom: 8 })
               .borderRadius(14)
               .onClick(() => {
                 this.setValue(this.fd.key, opt.value);
               })
          }, (opt: FilterOption) => `${this.fd.key}-${opt.value}-${this.values[this.fd.key] === opt.value}`)
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
  }
}

@Component
struct SourceBrowsePage {
  @State sourceId: number = 0;
  /** 0 热门 1 最新 */
  @State mode: number = 0;
  @State searchQuery: string = '';
  @State mangaList: SManga[] = [];
  @State hasNextPage: boolean = false;
  @State page: number = 1;
  @State loading: boolean = false;
  @State sourceName: string = '';
  /** 源要求带头下载时的封面本地路径（远程 URL -> file://） */
  @State coverFiles: Map<string, string> = new Map();
  /** 源筛选器声明（v0.9.3；空 = 该源无筛选栏） */
  @State filterDefs: FilterDef[] = [];
  /** 筛选器当前值（key -> string|boolean；整体替换驱动刷新） */
  @State filterValues: Record<string, Object> = {};
  @State filterSheetVisible: boolean = false;
  /** 已应用筛选（对齐 Mihon：应用筛选 = 进入 Search listing；切热门/最新即退出） */
  @State filterApplied: boolean = false;
  /** 首屏加载失败（内联重试展示用） */
  @State loadError: boolean = false;
  /** 响应式网格列模板（sm 3 / md 6 / lg 8） */
  @State gridColumns: string = '1fr 1fr 1fr';
  private pathStack: NavPathStack = new NavPathStack();
  private source: CatalogueSource | null = null;
  private bpListener: BreakpointListener = (bp: AppBreakpoint): void => {
    this.gridColumns = BreakpointManager.get(this.getUIContext()).columnsFor(3, 6, 8);
  };

  aboutToAppear(): void {
    BreakpointManager.get(this.getUIContext()).register(this.bpListener);
  }

  aboutToDisappear(): void {
    BreakpointManager.get(this.getUIContext()).unregister(this.bpListener);
  }

  /** NavDestination onReady：参数在此才可用（aboutToAppear 时仍为 0） */
  private onNavReady(param: number): void {
    this.sourceId = param;
    this.source = SourceManager.getSourceById(this.sourceId);
    if (this.source === null) {
      this.sourceName = '未知图源';
      return;
    }
    this.sourceName = this.source.getName();
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      try {
        RecentSourceStore.push(ctx, this.sourceId);
      } catch (e) {
      }
    }
    this.loadFilterDefs();
    this.resetAndLoad();
  }

  /** 拉源筛选器声明并初始化值表（无声明/失败 = 无筛选栏，零影响） */
  private loadFilterDefs(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      return;
    }
    src.getFilterList()
      .then((defs: FilterDef[]) => {
        this.filterDefs = defs;
        this.filterValues = defaultFilterValues(defs);
      })
      .catch(() => {
        this.filterDefs = [];
      });
  }

  /** 是否有筛选项偏离默认（筛选按钮高亮点） */
  private hasActiveFilter(): boolean {
    for (const fd of this.filterDefs) {
      const v: Object | undefined = this.filterValues[fd.key];
      if (fd.type === 'checkbox') {
        if ((v === true) !== fd.defChecked) {
          return true;
        }
      } else if (fd.type === 'select' || fd.type === 'text') {
        if ((v ?? '') !== fd.def) {
          return true;
        }
      }
    }
    return false;
  }

  /** 重置全部筛选为默认值（面板保持打开，对齐 Mihon onReset） */
  private resetFilters(): void {
    this.filterValues = defaultFilterValues(this.filterDefs);
  }

  /** 实际拉取一页（对齐 Mihon：筛选/搜索走 Search listing；热门/最新不带筛选） */
  private fetchPage(pageNum: number): Promise<MangasPage> {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      const empty: MangasPage = { mangas: [], hasNextPage: false };
      return Promise.resolve(empty);
    }
    const query: string = this.searchQuery.trim();
    if (this.filterApplied || query !== '') {
      return src.fetchSearchManga(pageNum, query, this.filterValues);
    }
    return this.mode === 1
      ? src.fetchLatestUpdates(pageNum)
      : src.fetchPopularManga(pageNum);
  }

  /** 加载中收到重载请求时挂起，结束后补跑（修复竞态下静默丢弃筛选/搜索） */
  private pendingReload: boolean = false;

  private resetAndLoad(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      return;
    }
    if (this.loading) {
      this.pendingReload = true;
      return;
    }
    this.loading = true;
    this.page = 1;
    this.loadError = false;
    this.coverFiles = new Map();
    this.fetchPage(1)
      .then((result: MangasPage) => {
        this.mangaList = result.mangas;
        this.hasNextPage = result.hasNextPage;
        this.resolveCovers();
      })
      .catch(() => {
        this.mangaList = [];
        this.hasNextPage = false;
        this.loadError = true;
        showToast(this.getUIContext(), '加载失败，请检查网络');
      })
      .finally(() => {
        this.loading = false;
        if (this.pendingReload) {
          this.pendingReload = false;
          this.resetAndLoad();
        }
      });
  }

  private loadNextPage(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null || this.loading || !this.hasNextPage) {
      return;
    }
    this.loading = true;
    const nextPage: number = this.page + 1;
    this.fetchPage(nextPage)
      .then((result: MangasPage) => {
        this.mangaList = this.mangaList.concat(result.mangas);
        this.hasNextPage = result.hasNextPage;
        this.page = nextPage;
        this.resolveCovers();
      })
      .catch(() => {
        this.hasNextPage = false;
        showToast(this.getUIContext(), '加载失败，请检查网络');
      })
      .finally(() => {
        this.loading = false;
      });
  }

  /** 清空搜索词（不自动重载，对齐 Mihon：改动需重新搜索才生效） */
  private clearSearch(): void {
    this.searchQuery = '';
  }

  private openManga(s: SManga): void {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      return;
    }
    insertNetworkManga(src.getId(), s)
      .then((manga: Manga) => {
        this.pathStack.pushPathByName('mangaDetail', manga.id);
      })
      .catch(() => {
        showToast(this.getUIContext(), '打开漫画失败');
      });
  }

  /** 源声明图片头或路由时，封面经 ImageFetcher 下载/路由到本地再显示 */
  private resolveCovers(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      return;
    }
    for (const m of this.mangaList) {
      const url: string = m.thumbnailUrl;
      if (url === '' || this.coverFiles.has(url)) {
        continue;
      }
      ImageFetcher.fetchForSource(url, src)
        .then((fileUri: string) => {
          this.coverFiles.set(url, fileUri);
        })
        .catch(() => {
        });
    }
  }

  build() {
    NavDestination() {
      Column() {
        this.searchBarBuilder()
        this.tabBarBuilder()
        if (this.loading && this.mangaList.length === 0) {
          this.skeletonBuilder()
        } else if (this.loadError && this.mangaList.length === 0) {
          this.errorBuilder()
        } else {
          if (this.mangaList.length === 0) {
            this.emptyBuilder()
          } else {
            Grid() {
              ForEach(this.mangaList, (m: SManga) => {
                GridItem() {
                  MangaCard({
                    cardTitle: m.title,
                    coverUrl: this.coverFiles.get(m.thumbnailUrl) ?? m.thumbnailUrl,
                    badgeText: mangaStatusToLabel(m.status),
                    onCardClick: (): void => {
                      this.openManga(m);
                    }
                  })
                }
                .transition(TransitionEffect.OPACITY
                  .animation({ duration: 250, curve: Curve.FastOutSlowIn }))
              }, (m: SManga) => `${m.url}-${this.coverFiles.get(m.thumbnailUrl) ?? ''}`)
            }
            .columnsTemplate(this.gridColumns)
            .columnsGap(12)
            .rowsGap(16)
            .padding({ left: 16, right: 16 })
            .layoutWeight(1)
            .onReachEnd(() => {
              this.loadNextPage();
            })
            this.footerBuilder()
          }
        }
      }
      .width('100%')
      .height('100%')
    }
    .title(this.sourceName)
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      if (typeof ctx.pathInfo.param === 'number') {
        this.onNavReady(ctx.pathInfo.param);
      }
    })
  }

  @Builder
  searchBarBuilder() {
    Row({ space: 8 }) {
      Row({ space: 0 }) {
        TextInput({ placeholder: '搜索本源漫画', text: this.searchQuery })
          .onChange((v: string) => {
            this.searchQuery = v;
          })
          .layoutWeight(1)
          .height(40)
          .backgroundColor(Color.Transparent)
          .borderRadius(20)
          .padding({ left: 16, right: 8 })
          .enterKeyType(EnterKeyType.Search)
          .onSubmit(() => {
            this.resetAndLoad();
          })

        if (this.searchQuery !== '') {
          Text('✕')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .width(40)
            .height(40)
            .textAlign(TextAlign.Center)
            .accessibilityText('清空搜索')
            .onClick(() => {
              this.clearSearch();
            })
        }
      }
      .layoutWeight(1)
      .height(40)
      .backgroundColor($r('app.color.surface_translucent'))
      .borderRadius(20)
      .border({ width: 0.5, color: $r('app.color.surface_border') })

      Button('搜索')
        .height(40)
        .fontSize(14)
        .backgroundColor($r('app.color.accent'))
        .borderRadius(20)
        .onClick(() => {
          this.resetAndLoad();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
  }

  @Builder
  tabBarBuilder() {
    Row({ space: 8 }) {
      Text('热门')
        .fontSize(14)
        .fontWeight(this.mode === 0 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.mode === 0 ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(14)
        .backgroundColor(this.mode === 0 ? $r('app.color.chip_bg') : Color.Transparent)
        .animation({ duration: 180, curve: Curve.FastOutSlowIn })
        .onClick(() => {
          if (this.mode !== 0) {
            this.mode = 0;
            this.filterApplied = false;
            this.resetAndLoad();
          }
        })
      Text('最新')
        .fontSize(14)
        .fontWeight(this.mode === 1 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.mode === 1 ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(14)
        .backgroundColor(this.mode === 1 ? $r('app.color.chip_bg') : Color.Transparent)
        .animation({ duration: 180, curve: Curve.FastOutSlowIn })
        .onClick(() => {
          if (this.mode !== 1) {
            this.mode = 1;
            this.filterApplied = false;
            this.resetAndLoad();
          }
        })
      if (this.filterDefs.length > 0) {
        Blank()
        Text(this.hasActiveFilter() ? '筛选 ●' : '筛选')
          .fontSize(13)
          .fontColor(this.hasActiveFilter() ? $r('app.color.accent') : $r('app.color.text_secondary'))
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor($r('app.color.chip_bg'))
          .onClick(() => {
            this.filterSheetVisible = true;
          })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 })
    .bindSheet($$this.filterSheetVisible, this.filterSheetBuilder(),
      { detents: [SheetSize.MEDIUM, SheetSize.LARGE], dragBar: true, showClose: false })
  }

  /** 筛选面板（对齐 Mihon SourceFilterDialog）：顶部常驻 重置|筛选，条目按类型渲染 */
  @Builder
  filterSheetBuilder() {
    Column() {
      Row() {
        Text('重置')
          .fontSize(14)
          .fontColor($r('app.color.accent'))
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => {
            this.resetFilters();
          })
        Blank()
        Button('筛选')
          .fontSize(14)
          .height(36)
          .backgroundColor($r('app.color.accent'))
          .onClick(() => {
            this.filterApplied = true;
            this.filterSheetVisible = false;
            this.resetAndLoad();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 4 })

      Divider()
        .color($r('app.color.divider'))
        .margin({ left: 12, right: 12 })

      Scroll() {
        Column({ space: 16 }) {
          ForEach(this.filterDefs, (fd: FilterDef) => {
            FilterItemView({ fd: fd, values: this.filterValues })
          }, (fd: FilterDef) => `fdef-${fd.type}-${fd.key}-${fd.title}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 20, right: 20, top: 12, bottom: 24 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Fade)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
  }

  @Builder
  emptyBuilder() {
    Column({ space: 10 }) {
      Text('没有找到漫画')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('换个关键词或稍后再试')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .margin({ top: 100 })
  }

  /** 首屏加载骨架：网格占位 */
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
      }, (idx: number) => `skel-sb-${idx}`)
    }
    .columnsTemplate(this.gridColumns)
    .columnsGap(12)
    .rowsGap(16)
    .padding({ left: 16, right: 16 })
    .layoutWeight(1)
  }

  /** 首屏失败内联态：说明 + 重试（替代孤 toast） */
  @Builder
  errorBuilder() {
    Column({ space: 14 }) {
      Text('加载失败')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('网络异常或源暂时不可用')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
      Button('重试')
        .height(36)
        .fontSize(14)
        .padding({ left: 24, right: 24 })
        .backgroundColor($r('app.color.accent'))
        .onClick(() => {
          this.resetAndLoad();
        })
    }
    .width('100%')
    .margin({ top: 100 })
  }

  /** 翻页 footer：加载中转圈；无下一页提示到底 */
  @Builder
  footerBuilder() {
    Row({ space: 8 }) {
      if (this.loading) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color($r('app.color.accent'))
        Text('加载中...')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      } else if (!this.hasNextPage) {
        Text('已经到底啦')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .height(40)
    .justifyContent(FlexAlign.Center)
  }
}

@Builder
export function SourceBrowseBuilder(name: string) {
  if (name === 'sourceBrowse') {
    SourceBrowsePage()
  }
}

/** 筛选默认值表（select/text → def；checkbox → defChecked；header/separator 跳过） */
function defaultFilterValues(defs: FilterDef[]): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const fd of defs) {
    if (fd.type === 'checkbox') {
      out[fd.key] = fd.defChecked;
    } else if (fd.type === 'select' || fd.type === 'text') {
      out[fd.key] = fd.def;
    }
  }
  return out;
}

/** text 型筛选当前值（非 string 归一为空串，供 TextInput 安全回显） */
function filterTextValue(values: Record<string, Object>, key: string): string {
  const v: Object | undefined = values[key];
  return typeof v === 'string' ? v : '';
}
