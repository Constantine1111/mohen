/**
 * 墨痕 Mohen - 全局搜索页（NavDestination，经 router_map 注册）
 * NEXT-TASKS 2.2/2.5：一次关键词并发查询所有已启用源，结果按源分组展示；
 * 结果卡片可直接「加入书架」（不进详情）。
 * 刷新架构沿用队列页定稿：@Observed 组模型 + @ObjectLink 子组件就地变更，
 * ForEach key 只含业务身份（g-{sourceId}-{gen}，gen 防重搜时旧组复用）。
 */

import { ImageFetcher } from '../common/ImageFetcher';
import { pageGlowColors } from '../components/Glass';
import { showToast } from '../common/Toast';
import { LocalEventBus, EVENT_LIBRARY_CHANGED } from '../common/EventBus';
import {
  getDisabledSourceIds,
  getFavoritedKeys,
  insertNetworkManga,
  setMangaFavorite
} from '../data/MangaRepository';
import { Manga } from '../model/MangaModels';
import { SManga, MangasPage } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

/** 组状态：搜索中 / 完成 / 失败 */
const GS_LOADING: number = 0;
const GS_DONE: number = 1;
const GS_ERROR: number = 2;

/** 单源搜索结果组（@Observed：搜索完成就地改写 status/results 驱动组视图刷新） */
@Observed
class GlobalSearchGroup {
  sourceId: number = 0;
  sourceName: string = '';
  status: number = GS_LOADING;
  results: SManga[] = [];

  constructor(sourceId: number, sourceName: string) {
    this.sourceId = sourceId;
    this.sourceName = sourceName;
  }
}

/** 单源结果组视图：组头（源名 + 状态）+ 横向结果卡片行（卡片带直接收藏） */
@Component
struct GlobalSearchGroupView {
  @ObjectLink @Watch('onGroupChange') group: GlobalSearchGroup;
  /** 页级书架键集合（`${sourceId}:${url}`），搜索开始前已就绪 */
  @Prop favKeys: Set<string> = new Set();
  /** 本组本次搜索新收藏的 url（与 favKeys 并集判断收藏态） */
  @State favAdded: Set<string> = new Set();
  /** 收藏中的卡片 url（防连点） */
  @State busyUrl: string = '';
  /** 远程封面 -> 本地 file://（源要求带头/路由时经 ImageFetcher） */
  @State coverFiles: Map<string, string> = new Map();
  private source: CatalogueSource | null = null;
  onOpenManga: (m: SManga) => void = (): void => {
  };

  aboutToAppear(): void {
    this.source = SourceManager.getSourceById(this.group.sourceId);
    this.resolveCovers();
  }

  /** 组数据就地变更（status/results）时重解析封面 */
  private onGroupChange(): void {
    this.resolveCovers();
  }

  private isFav(m: SManga): boolean {
    return this.favAdded.has(m.url)
      || this.favKeys.has(`${this.group.sourceId}:${m.url}`);
  }

  /** 2.5 结果卡片直接收藏：入库 → 收藏 → toast，不弹分类、不进详情 */
  private favorite(m: SManga): void {
    if (this.busyUrl !== '' || this.isFav(m)) {
      return;
    }
    this.busyUrl = m.url;
    insertNetworkManga(this.group.sourceId, m)
      .then((manga: Manga) => {
        return setMangaFavorite(manga.id, true);
      })
      .then(() => {
        const next: Set<string> = new Set(this.favAdded);
        next.add(m.url);
        this.favAdded = next;
        LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      })
      .catch(() => {
        showToast(this.getUIContext(), '加入书架失败');
      })
      .finally(() => {
        this.busyUrl = '';
      });
  }

  /** 源声明图片头或路由时，封面经 ImageFetcher 下载/路由到本地再显示 */
  private resolveCovers(): void {
    const src: CatalogueSource | null = this.source;
    if (src === null) {
      return;
    }
    for (const m of this.group.results) {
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
    Column() {
      Row({ space: 8 }) {
        Text(this.group.sourceName)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.group.status === GS_LOADING) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color($r('app.color.accent'))
          Text('搜索中')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        } else if (this.group.status === GS_ERROR) {
          Text('搜索失败')
            .fontSize(12)
            .fontColor($r('app.color.danger'))
        } else if (this.group.results.length === 0) {
          Text('无结果')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        } else {
          Text(`${this.group.results.length} 个结果`)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .width('100%')

      if (this.group.status === GS_DONE && this.group.results.length > 0) {
        Scroll() {
          Row({ space: 10 }) {
            ForEach(this.group.results, (m: SManga) => {
              Column({ space: 6 }) {
                Image(ImageFetcher.coverSrc(m.thumbnailUrl, this.coverFiles.get(m.thumbnailUrl), this.source))
                  .width(96)
                  .aspectRatio(0.72)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(10)
                  .backgroundColor($r('app.color.divider'))
                  .onClick(() => {
                    this.onOpenManga(m);
                  })
                Text(m.title)
                  .fontSize(12)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(2)
                  .textAlign(TextAlign.Start)
                  .height(32)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(96)
                  .onClick(() => {
                    this.onOpenManga(m);
                  })
                if (this.isFav(m)) {
                  Text('✓ 已在书架')
                    .fontSize(12)
                    .fontColor($r('app.color.accent'))
                    .width(96)
                    .textAlign(TextAlign.Center)
                    .padding({ top: 4, bottom: 4 })
                    .borderRadius(10)
                    .backgroundColor($r('app.color.chip_bg'))
                } else if (this.busyUrl === m.url) {
                  LoadingProgress()
                    .width(18)
                    .height(18)
                    .color($r('app.color.accent'))
                } else {
                  Text('+ 加入书架')
                    .fontSize(12)
                    .fontColor(Color.White)
                    .width(96)
                    .textAlign(TextAlign.Center)
                    .padding({ top: 4, bottom: 4 })
                    .borderRadius(10)
                    .backgroundColor($r('app.color.accent'))
                    .onClick(() => {
                      this.favorite(m);
                    })
                }
              }
              .width(96)
              .alignItems(HorizontalAlign.Start)
            }, (m: SManga) => `${m.url}-${this.isFav(m)}-${this.busyUrl === m.url}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .margin({ top: 10 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .margin({ bottom: 8 })
    .backgroundColor($r('app.color.surface_translucent'))
    .borderRadius(16)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
  }
}

@Component
struct GlobalSearchPage {
  @State query: string = '';
  @State searched: boolean = false;
  @State groups: GlobalSearchGroup[] = [];
  /** 搜索代数：+1/次，编入 ForEach key 防重搜时旧组组件复用绑定旧模型 */
  private gen: number = 0;
  /** 页级书架键集合（组视图 @Prop 传入；runSearch 内先查后建组保证就绪） */
  @State favKeys: Set<string> = new Set();
  private pathStack: NavPathStack = new NavPathStack();

  /** 并发查询所有已启用源；逐源完成就地更新组状态（先完成先显示） */
  private async runSearch(): Promise<void> {
    const kw: string = this.query.trim();
    if (kw === '') {
      showToast(this.getUIContext(), '请输入关键词');
      return;
    }
    const all: CatalogueSource[] = SourceManager.getSources();
    let disabled: Set<number> = new Set();
    try {
      disabled = await getDisabledSourceIds();
    } catch (e) {
    }
    try {
      this.favKeys = await getFavoritedKeys();
    } catch (e) {
      this.favKeys = new Set();
    }
    const enabled: CatalogueSource[] = all.filter((s: CatalogueSource): boolean =>
      !disabled.has(s.getId()));
    if (enabled.length === 0) {
      showToast(this.getUIContext(), '没有已启用的图源');
      return;
    }
    this.gen += 1;
    const nextGroups: GlobalSearchGroup[] = [];
    for (const s of enabled) {
      nextGroups.push(new GlobalSearchGroup(s.getId(), s.getName()));
    }
    this.groups = nextGroups;
    this.searched = true;
    for (const s of enabled) {
      this.searchOne(s, kw);
    }
  }

  private searchOne(s: CatalogueSource, kw: string): void {
    const gid: number = this.gen;
    s.fetchSearchManga(1, kw, {})
      .then((result: MangasPage) => {
        if (gid !== this.gen) {
          return;
        }
        this.applyResult(s.getId(), GS_DONE, result.mangas);
      })
      .catch(() => {
        if (gid !== this.gen) {
          return;
        }
        this.applyResult(s.getId(), GS_ERROR, []);
      });
  }

  /** 就地改写目标组（@Observed 驱动组视图刷新；gen 不匹配的迟到结果丢弃） */
  private applyResult(sourceId: number, status: number, results: SManga[]): void {
    for (const g of this.groups) {
      if (g.sourceId === sourceId) {
        g.status = status;
        g.results = results;
        return;
      }
    }
  }

  private openManga(m: SManga, sourceId: number): void {
    const src: CatalogueSource | null = SourceManager.getSourceById(sourceId);
    if (src === null) {
      return;
    }
    insertNetworkManga(sourceId, m)
      .then((manga: Manga) => {
        this.pathStack.pushPathByName('mangaDetail', manga.id);
      })
      .catch(() => {
        showToast(this.getUIContext(), '打开漫画失败');
      });
  }

  build() {
    NavDestination() {
      Column() {
        Row({ space: 8 }) {
          Row({ space: 0 }) {
            TextInput({ placeholder: '搜索全部图源', text: this.query })
              .onChange((v: string) => {
                this.query = v;
              })
              .layoutWeight(1)
              .height(40)
              .backgroundColor(Color.Transparent)
              .borderRadius(20)
              .padding({ left: 16, right: 8 })
              .enterKeyType(EnterKeyType.Search)
              .onSubmit(() => {
                this.runSearch();
              })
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
              this.runSearch();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })

        Scroll() {
          Column() {
            if (!this.searched) {
              Column({ space: 10 }) {
                Text('🔍')
                  .fontSize(32)
                Text('输入关键词，一次搜索所有已启用图源')
                  .fontSize(14)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ top: 120 })
            } else {
              ForEach(this.groups, (g: GlobalSearchGroup) => {
                GlobalSearchGroupView({
                  group: g,
                  favKeys: this.favKeys,
                  onOpenManga: (m: SManga): void => {
                    this.openManga(m, g.sourceId);
                  }
                })
              }, (g: GlobalSearchGroup) => `g-${g.sourceId}-${this.gen}`)
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 720 })
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Fade)
      }
      .width('100%')
      .height('100%')
    }
    .title('全局搜索')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      const param: string = ctx.pathInfo.param as string;
      if (typeof param === 'string' && param !== '') {
        this.query = param;
        this.runSearch();
      }
    })
  }
}

@Builder
export function GlobalSearchBuilder() {
  GlobalSearchPage()
}
