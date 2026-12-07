/**
 * 墨痕 Mohen - 探索页（图源浏览与搜索）
 * 对应 Mihon 的 BrowseScreen / SourcesScreen。
 */

import { ImageFetcher } from '../common/ImageFetcher';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { MangaCard } from '../components/MangaCard';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { getDisabledSourceIds, insertNetworkManga } from '../data/MangaRepository';
import { mangaStatusToLabel } from '../model/MangaModels';
import { MangasPage, SManga } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

@Component
export struct BrowsePage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State sourceList: CatalogueSource[] = [];
  @State selectedSourceId: number = 0;
  @State searchQuery: string = '';
  @State mangaList: SManga[] = [];
  @State hasNextPage: boolean = false;
  @State page: number = 1;
  @State loading: boolean = false;
  /** 源要求带头下载时的封面本地路径（远程 URL -> file://） */
  @State coverFiles: Map<string, string> = new Map();
  /** 响应式网格列模板（sm 3 / md 6 / lg 8，随窗口尺寸切换） */
  @State gridColumns: string = '1fr 1fr 1fr';
  private sourceListener: () => void = (): void => {
    this.loadSources();
  };
  private bpListener: BreakpointListener = (bp: AppBreakpoint): void => {
    this.gridColumns = BreakpointManager.get(this.getUIContext()).columnsFor(3, 6, 8);
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_SOURCE_CHANGED, this.sourceListener);
    BreakpointManager.get(this.getUIContext()).register(this.bpListener);
    this.loadSources();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_SOURCE_CHANGED, this.sourceListener);
    BreakpointManager.get(this.getUIContext()).unregister(this.bpListener);
  }

  /** 加载启用的源列表；当前选中源被禁用时回落到第一个 */
  private async loadSources(): Promise<void> {
    const all: CatalogueSource[] = SourceManager.getSources();
    let disabled: Set<number> = new Set();
    try {
      disabled = await getDisabledSourceIds();
    } catch (e) {
    }
    const enabled: CatalogueSource[] = all.filter((s: CatalogueSource): boolean =>
      !disabled.has(s.getId()));
    const previousSelected: number = this.selectedSourceId;
    this.sourceList = enabled;
    if (enabled.length === 0) {
      this.selectedSourceId = 0;
      return;
    }
    const stillSelected: boolean = enabled.some((s: CatalogueSource): boolean =>
      s.getId() === previousSelected);
    if (previousSelected === 0 || !stillSelected) {
      this.selectedSourceId = enabled[0].getId();
      this.loadFirstPage();
    }
  }

  private currentSource(): CatalogueSource | null {
    return SourceManager.getSourceById(this.selectedSourceId);
  }

  async loadFirstPage(): Promise<void> {
    const src = this.currentSource();
    if (src === null || this.loading) {
      return;
    }
    this.loading = true;
    this.page = 1;
    try {
      const query: string = this.searchQuery.trim();
      const result: MangasPage = query !== ''
        ? await src.fetchSearchManga(1, query)
        : await src.fetchPopularManga(1);
      this.mangaList = result.mangas;
      this.hasNextPage = result.hasNextPage;
      this.resolveCovers();
    } catch (e) {
      this.mangaList = [];
      this.hasNextPage = false;
      this.getUIContext().getPromptAction().showToast({ message: '加载失败，请检查网络' });
    } finally {
      this.loading = false;
    }
  }

  async loadNextPage(): Promise<void> {
    const src = this.currentSource();
    if (src === null || this.loading || !this.hasNextPage) {
      return;
    }
    this.loading = true;
    const nextPage: number = this.page + 1;
    try {
      const query: string = this.searchQuery.trim();
      const result: MangasPage = query !== ''
        ? await src.fetchSearchManga(nextPage, query)
        : await src.fetchPopularManga(nextPage);
      this.mangaList = this.mangaList.concat(result.mangas);
      this.hasNextPage = result.hasNextPage;
      this.page = nextPage;
      this.resolveCovers();
    } catch (e) {
      this.hasNextPage = false;
      this.getUIContext().getPromptAction().showToast({ message: '加载失败，请检查网络' });
    } finally {
      this.loading = false;
    }
  }

  async openManga(s: SManga): Promise<void> {
    const src = this.currentSource();
    if (src === null) {
      return;
    }
    try {
      const m = await insertNetworkManga(src.getId(), s);
      this.navPathStack.pushPathByName('mangaDetail', m.id);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: '打开漫画失败' });
    }
  }

  /** 源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCovers(): void {
    const src = this.currentSource();
    if (src === null) {
      return;
    }
    const headers: Record<string, string> = src.getImageHeaders();
    if (Object.keys(headers).length === 0) {
      return;
    }
    for (const m of this.mangaList) {
      const url: string = m.thumbnailUrl;
      if (url === '' || this.coverFiles.has(url)) {
        continue;
      }
      ImageFetcher.fetchToFile(url, headers)
        .then((fileUri: string) => {
          this.coverFiles.set(url, fileUri);
        })
        .catch(() => {
        });
    }
  }

  build() {
    Column() {
      this.headerBuilder()
      this.searchBarBuilder()
      this.sourceChipsBuilder()
      if (this.loading && this.mangaList.length === 0) {
        LoadingProgress()
          .width(36)
          .height(36)
          .margin({ top: 100 })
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
            }, (m: SManga) => `${m.url}-${this.selectedSourceId}-${this.coverFiles.size}`)
          }
          .columnsTemplate(this.gridColumns)
          .columnsGap(12)
          .rowsGap(16)
          .padding({ left: 16, right: 16, bottom: 16 })
          .layoutWeight(1)
          .onReachEnd(() => {
            this.loadNextPage();
          })
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('探索')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 12 })
  }

  @Builder
  searchBarBuilder() {
    Row({ space: 8 }) {
      TextInput({ placeholder: '搜索漫画', text: this.searchQuery })
        .onChange((v: string) => {
          this.searchQuery = v;
        })
        .layoutWeight(1)
        .height(40)
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(20)
        .padding({ left: 16, right: 16 })

      Button('搜索')
        .height(36)
        .fontSize(14)
        .backgroundColor($r('app.color.accent'))
        .onClick(() => {
          this.loadFirstPage();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 })
  }

  @Builder
  sourceChipsBuilder() {
    Row({ space: 8 }) {
      ForEach(this.sourceList, (s: CatalogueSource) => {
        Text(s.getName())
          .fontSize(13)
          .fontColor(this.selectedSourceId === s.getId()
            ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.selectedSourceId === s.getId()
            ? $r('app.color.accent') : $r('app.color.card_bg'))
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .onClick(() => {
            if (this.selectedSourceId !== s.getId()) {
              this.selectedSourceId = s.getId();
              this.loadFirstPage();
            }
          })
      }, (s: CatalogueSource) => `src-${s.getId()}`)
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 12 })
  }

  @Builder
  emptyBuilder() {
    Column({ space: 10 }) {
      Text('没有找到漫画')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('换个关键词试试')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .margin({ top: 100 })
  }
}
