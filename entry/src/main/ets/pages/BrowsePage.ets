/**
 * 墨痕 Mohen - 浏览页（v0.9 重构：三子页 图源 | 插件 | 迁移）
 * 对应 Mihon 的 BrowseScreen（SourcesScreen / ExtensionsScreen / MigrateScreen）。
 *  - 图源：启用源分类列表（最近使用 / 中文 / 其他），点源进入源浏览页（热门/最新/搜索）
 *  - 插件：已装插件快捷开关 + 完整管理 / 插件仓库入口
 *  - 迁移：占位（Phase 3 实装：书架漫画跨源换绑，保留收藏与进度）
 */

import { common } from '@kit.AbilityKit';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { RecentSourceStore } from '../common/RecentSourceStore';
import { getDisabledSourceIds, setSourceEnabled } from '../data/MangaRepository';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

/** 图源分组（图源子页渲染用） */
interface SourceGroup {
  title: string;
  sources: CatalogueSource[];
}

@Component
export struct BrowsePage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  /** 0 图源 1 插件 2 迁移 */
  @State currentTab: number = 0;
  @State groups: SourceGroup[] = [];
  @State pluginList: CatalogueSource[] = [];
  @State disabledIds: Set<number> = new Set();
  private sourceListener: () => void = (): void => {
    this.load();
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_SOURCE_CHANGED, this.sourceListener);
    this.load();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_SOURCE_CHANGED, this.sourceListener);
  }

  private async load(): Promise<void> {
    const all: CatalogueSource[] = SourceManager.getSources();
    let disabled: Set<number> = new Set();
    try {
      disabled = await getDisabledSourceIds();
    } catch (e) {
    }
    this.disabledIds = disabled;
    this.pluginList = all;
    const enabled: CatalogueSource[] = all.filter((s: CatalogueSource): boolean =>
      !disabled.has(s.getId()));
    let recentIds: number[] = [];
    try {
      const ctx = getContext(this) as common.Context;
      recentIds = RecentSourceStore.load(ctx);
    } catch (e) {
    }
    this.groups = this.buildGroups(enabled, recentIds);
  }

  /** 最近使用 → 中文 → 其他（Mihon 图源页分组；空组自动收起） */
  private buildGroups(enabled: CatalogueSource[], recentIds: number[]): SourceGroup[] {
    const out: SourceGroup[] = [];
    const byId: Map<number, CatalogueSource> = new Map();
    for (const s of enabled) {
      byId.set(s.getId(), s);
    }
    const recent: CatalogueSource[] = [];
    for (const id of recentIds) {
      const s: CatalogueSource | undefined = byId.get(id);
      if (s !== undefined) {
        recent.push(s);
      }
    }
    if (recent.length > 0) {
      const recentGroup: SourceGroup = { title: '最近使用', sources: recent };
      out.push(recentGroup);
    }
    const zh: CatalogueSource[] = [];
    const other: CatalogueSource[] = [];
    for (const s of enabled) {
      if (s.getLang().startsWith('zh')) {
        zh.push(s);
      } else {
        other.push(s);
      }
    }
    const zhGroup: SourceGroup = { title: '中文', sources: zh };
    out.push(zhGroup);
    if (other.length > 0) {
      const otherGroup: SourceGroup = { title: '其他语言', sources: other };
      out.push(otherGroup);
    }
    return out;
  }

  private openSource(id: number): void {
    this.navPathStack.pushPathByName('sourceBrowse', id);
  }

  private async toggleSource(id: number, enabled: boolean): Promise<void> {
    const next: Set<number> = new Set(this.disabledIds);
    if (enabled) {
      next.delete(id);
    } else {
      next.add(id);
    }
    this.disabledIds = next;
    try {
      await setSourceEnabled(id, enabled);
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '保存失败');
      this.load();
    }
  }

  build() {
    Column() {
      Row() {
        Text('浏览')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16, bottom: 12 })

      Row({ space: 0 }) {
        this.tabLabelBuilder('图源', 0)
        this.tabLabelBuilder('插件', 1)
        this.tabLabelBuilder('迁移', 2)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 4 })

      Divider()
        .color($r('app.color.divider'))

      Tabs({ index: this.currentTab, barPosition: BarPosition.Start }) {
        TabContent() {
          this.sourcesPanelBuilder()
        }
        .tabBar('图源')

        TabContent() {
          this.pluginsPanelBuilder()
        }
        .tabBar('插件')

        TabContent() {
          this.migratePanelBuilder()
        }
        .tabBar('迁移')
      }
      .barHeight(0)
      .scrollable(false)
      .layoutWeight(1)
      .onChange((index: number) => {
        this.currentTab = index;
      })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  tabLabelBuilder(label: string, index: number) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(16)
        .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === index
          ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
      if (this.currentTab === index) {
        Divider()
          .strokeWidth(2)
          .width(24)
          .color($r('app.color.accent'))
          .borderRadius(1)
      }
    }
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    .onClick(() => {
      this.currentTab = index;
    })
  }

  /** 图源子页：分类源列表（最近使用在前） */
  @Builder
  sourcesPanelBuilder() {
    Scroll() {
      Column() {
        ForEach(this.groups, (g: SourceGroup) => {
          Text(g.title)
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ left: 20, right: 16, top: 14, bottom: 6 })
          ForEach(g.sources, (s: CatalogueSource) => {
            Row({ space: 12 }) {
              Column({ space: 3 }) {
                Text(s.getName())
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`ID ${s.getId()} · ${s.getLang()}`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text('浏览')
                .fontSize(13)
                .fontColor($r('app.color.accent'))
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .backgroundColor($r('app.color.card_bg'))
            .margin({ bottom: 1 })
            .onClick(() => {
              this.openSource(s.getId());
            })
          }, (s: CatalogueSource) => `src-${s.getId()}`)
        }, (g: SourceGroup) => `group-${g.title}-${g.sources.length}`)
      }
      .width('100%')
      .constraintSize({ maxWidth: 720 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Fade)
  }

  /** 插件子页：已装插件快捷开关 + 管理 / 仓库入口 */
  @Builder
  pluginsPanelBuilder() {
    Column() {
      Scroll() {
        Column() {
          ForEach(this.pluginList, (s: CatalogueSource) => {
            Row({ space: 12 }) {
              Column({ space: 3 }) {
                Text(s.getName())
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`ID ${s.getId()}`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: !this.disabledIds.has(s.getId()) })
                .selectedColor($r('app.color.accent'))
                .onChange((isOn: boolean) => {
                  if (isOn === !this.disabledIds.has(s.getId())) {
                    return;
                  }
                  this.toggleSource(s.getId(), isOn);
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .backgroundColor($r('app.color.card_bg'))
            .margin({ bottom: 1 })
            .onClick(() => {
              this.navPathStack.pushPathByName('sourceManage', '');
            })
          }, (s: CatalogueSource) => `plg-${s.getId()}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Fade)

      Row({ space: 10 }) {
        Button('插件仓库')
          .fontSize(14)
          .height(42)
          .layoutWeight(1)
          .backgroundColor($r('app.color.accent'))
          .onClick(() => {
            this.navPathStack.pushPathByName('pluginRepo', '');
          })
        Button('源管理')
          .fontSize(14)
          .height(42)
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            this.navPathStack.pushPathByName('sourceManage', '');
          })
      }
      .width('100%')
      .constraintSize({ maxWidth: 720 })
      .padding({ left: 16, right: 16, top: 10, bottom: 14 })
    }
    .width('100%')
    .height('100%')
  }

  /** 迁移子页：占位（Phase 3 实装） */
  @Builder
  migratePanelBuilder() {
    Column({ space: 12 }) {
      Text('迁移')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 80 })
      Text('迁移功能即将推出')
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'))
      Text('将书架漫画从 A 源换绑到 B 源，保留收藏与阅读进度。')
        .fontSize(12)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .padding({ left: 40, right: 40 })
    }
    .width('100%')
    .height('100%')
  }
}
