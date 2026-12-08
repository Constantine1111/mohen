/**
 * 墨痕 Mohen - 源浏览页（NavDestination，经 router_map 注册，v0.9 Browse 重构）
 * 对应 Mihon 的源详情浏览：热门 / 最新 两个 tab + 搜索 + 翻页网格。
 * 参数：源 id（pushPathByName('sourceBrowse', id)）。
 * 打开即记录「最近使用」（RecentSourceStore）。
 */

import { common } from '@kit.AbilityKit';
import { ImageFetcher } from '../common/ImageFetcher';
import { MangaCard } from '../components/MangaCard';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { RecentSourceStore } from '../common/RecentSourceStore';
import { insertNetworkManga } from '../data/MangaRepository';
import { Manga, mangaStatusToLabel } from '../model/MangaModels';
import { MangasPage, SManga } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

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
    const ctx = getContext(this) as common.Context;
    try {
      RecentSourceStore.push(ctx, this.sourceId);
    } catch (e) {
    }
    this.resetAndLoad();
  }

  /** 实际按当前 mode / 搜索词拉取一页 */
  private fetchPage(pageNum: number): Promise<MangasPage> {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      const empty: MangasPage = { mangas: [], hasNextPage: false };
      return Promise.resolve(empty);
    }
    const query: string = this.searchQuery.trim();
    if (query !== '') {
      return src.fetchSearchManga(pageNum, query);
    }
    return this.mode === 1
      ? src.fetchLatestUpdates(pageNum)
      : src.fetchPopularManga(pageNum);
  }

  private resetAndLoad(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null || this.loading) {
      return;
    }
    this.loading = true;
    this.page = 1;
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
        this.getUIContext().getPromptAction().showToast({ message: '加载失败，请检查网络' });
      })
      .finally(() => {
        this.loading = false;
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
        this.getUIContext().getPromptAction().showToast({ message: '加载失败，请检查网络' });
      })
      .finally(() => {
        this.loading = false;
      });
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
        this.getUIContext().getPromptAction().showToast({ message: '打开漫画失败' });
      });
  }

  /** 源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCovers(): void {
    const src: CatalogueSource | null = this.source;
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
    NavDestination() {
      Column() {
        this.searchBarBuilder()
        this.tabBarBuilder()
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
              }, (m: SManga) => `${m.url}-${this.coverFiles.size}`)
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
    .title(this.sourceName)
    .backgroundColor($r('app.color.page_bg'))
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
      TextInput({ placeholder: '搜索本源漫画', text: this.searchQuery })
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
        .backgroundColor(this.mode === 0 ? $r('app.color.card_bg') : Color.Transparent)
        .onClick(() => {
          if (this.mode !== 0) {
            this.mode = 0;
            this.resetAndLoad();
          }
        })
      Text('最新')
        .fontSize(14)
        .fontWeight(this.mode === 1 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.mode === 1 ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(14)
        .backgroundColor(this.mode === 1 ? $r('app.color.card_bg') : Color.Transparent)
        .onClick(() => {
          if (this.mode !== 1) {
            this.mode = 1;
            this.resetAndLoad();
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 })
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
}

@Builder
export function SourceBrowseBuilder(name: string) {
  if (name === 'sourceBrowse') {
    SourceBrowsePage()
  }
}
