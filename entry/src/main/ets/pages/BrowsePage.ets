/**
 * 墨痕 Mohen - 浏览页（v0.9 重构：三子页 图源 | 插件 | 迁移）
 * 对应 Mihon 的 BrowseScreen（SourcesScreen / ExtensionsScreen / MigrateScreen）。
 *  - 图源：启用源分类列表（最近使用 / 中文 / 其他），点源进入源浏览页（热门/最新/搜索）
 *  - 插件：就地管理（点击行弹菜单：浏览/源设置/调试/删除，开关直切）+ 仓库/本地导入入口
 *  - 迁移：跨源换绑流程（书架漫画从 A 源迁到 B 源，保留收藏与进度）
 */

import { picker } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { RecentSourceStore } from '../common/RecentSourceStore';
import { getDisabledSourceIds, setSourceEnabled } from '../data/MangaRepository';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { ImportedPluginStore } from '../plugin/ImportedPluginStore';
import { JSPluginSourceAdapter } from '../plugin/JSPluginSourceAdapter';
import { PluginManager } from '../plugin/PluginManager';
import { SourcePrefsSheet } from '../plugin/SourcePrefsSheet';
import { MigratePanel } from './MigratePanel';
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
  /** 是否有「内容图源」（排除本地源 900001）：无则显示新用户引导空态 */
  @State hasContentSource: boolean = false;
  @State disabledIds: Set<number> = new Set();
  @State importing: boolean = false;
  /** 源设置弹层目标（插件子页「源设置」菜单项驱动 SourcePrefsSheet） */
  @State prefsTargetId: number = -1;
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
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      try {
        recentIds = RecentSourceStore.load(ctx);
      } catch (e) {
      }
    }
    this.groups = this.buildGroups(enabled, recentIds);
    // 内容图源 = 启用源中除本地源(900001)外还有任意源；WebDAV 源也算内容源
    this.hasContentSource = enabled.some((s: CatalogueSource): boolean => s.getId() !== 900001);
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

  /** 插件行点击菜单（v0.9.5 功能合并：浏览/源设置/调试/删除 就地管理，不再跳源管理页） */
  private pluginMenuItems(s: CatalogueSource): MenuElement[] {
    const items: MenuElement[] = [];
    items.push({
      value: '浏览',
      action: (): void => {
        this.openSource(s.getId());
      }
    });
    if (s instanceof JSPluginSourceAdapter) {
      items.push({
        value: '源设置',
        action: (): void => {
          this.prefsTargetId = s.getId();
        }
      });
      items.push({
        value: '调试控制台',
        action: (): void => {
          this.navPathStack.pushPathByName('debugConsole', s.getId());
        }
      });
    }
    if (PluginManager.isImported(s.getId())) {
      items.push({
        value: '删除',
        action: (): void => {
          this.confirmRemove(s.getId(), s.getName());
        }
      });
    }
    return items;
  }

  /** 删除导入插件（确认后） */
  private confirmRemove(id: number, name: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除插件',
      message: `确定删除「${name}」吗？相关收藏与进度记录保留。`,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          const ok: boolean = PluginManager.removePlugin(id);
          if (ok) {
            SourceManager.invalidate();
            LocalEventBus.emit(EVENT_SOURCE_CHANGED);
            showToast(this.getUIContext(), '已删除');
          } else {
            showToast(this.getUIContext(), '删除失败');
          }
          this.load();
        }
      }
    });
  }

  /** 选 .js 文件 → 校验导入 → 刷新列表 */
  private async pickAndImport(): Promise<void> {
    if (this.importing) {
      return;
    }
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.js'];
    try {
      const uris: string[] = await docPicker.select(opts);
      if (uris.length === 0) {
        return;
      }
      this.importing = true;
      const code: string = ImportedPluginStore.readTextFromUri(uris[0]);
      const fileName: string = uris[0].substring(uris[0].lastIndexOf('/') + 1);
      await PluginManager.importPlugin(fileName, code);
      SourceManager.invalidate();
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
      showToast(this.getUIContext(), '导入成功');
      this.load();
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `导入失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.importing = false;
    }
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
    Stack() {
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

      // 源设置弹层（共享组件；关闭态不渲染）
      SourcePrefsSheet({ targetId: this.prefsTargetId })
    }
    .width('100%')
    .height('100%')
    /** 底部悬浮页签栏让位（barOverlap 叠加，内容不被遮挡） */
    .padding({ bottom: 72 })
  }

  @Builder
  tabLabelBuilder(label: string, index: number) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(16)
        .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === index
          ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
      /** 下划线常驻渲染：选中宽度 24、未选中 0，宽度动画渐变（避免 if 硬切） */
      Divider()
        .strokeWidth(2)
        .width(this.currentTab === index ? 24 : 0)
        .color($r('app.color.accent'))
        .borderRadius(1)
        .animation({ duration: 200, curve: Curve.Friction })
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
        /** 2.2 全局搜索入口：一次关键词查所有已启用源 */
        Row({ space: 10 }) {
          Text('🔍')
            .fontSize(16)
          Text('搜索全部图源')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
          Text('搜索')
            .fontSize(13)
            .fontColor($r('app.color.accent'))
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .margin({ left: 16, right: 16, top: 12 })
        .backgroundColor($r('app.color.surface_translucent'))
        .borderRadius(16)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .onClick(() => {
          this.navPathStack.pushPathByName('globalSearch', '');
        })

        /** 新用户空态：无任何内容图源时给出明确引导（v0.16，取代首启三页教程） */
        if (!this.hasContentSource) {
          Column({ space: 12 }) {
            Text('还没有图源')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('墨痕不自带漫画内容。添加图源或导入插件后，就能在这里浏览、搜索和阅读。')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(20)
            Row({ space: 10 }) {
              Button('添加图源')
                .fontSize(14)
                .height(40)
                .layoutWeight(1)
                .backgroundColor($r('app.color.accent'))
                .onClick(() => {
                  this.navPathStack.pushPathByName('pluginRepo', '');
                })
              Button('使用说明')
                .fontSize(14)
                .height(40)
                .layoutWeight(1)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.accent'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .onClick(() => {
                  this.navPathStack.pushPathByName('help', '');
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(20)
          .margin({ left: 16, right: 16, top: 8 })
          .backgroundColor($r('app.color.surface_translucent'))
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
          .borderRadius(16)
          .border({ width: 0.5, color: $r('app.color.surface_border') })
        }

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
            .margin({ bottom: 8 })
            .backgroundColor($r('app.color.surface_translucent'))
            .borderRadius(16)
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .shadow({
              radius: 10,
              color: $r('app.color.shadow_soft'),
              offsetX: 0,
              offsetY: 4
            })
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

  /** 插件子页：已装插件就地管理（点击行弹菜单：浏览/源设置/调试/删除；开关直切） */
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
                Text(`ID ${s.getId()} · 点击管理`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .bindMenu(this.pluginMenuItems(s))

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
            .margin({ bottom: 8 })
            .backgroundColor($r('app.color.surface_translucent'))
            .borderRadius(16)
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .shadow({
              radius: 10,
              color: $r('app.color.shadow_soft'),
              offsetX: 0,
              offsetY: 4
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
        Button(this.importing ? '导入中…' : '导入插件 (.js)')
          .fontSize(14)
          .height(42)
          .layoutWeight(1)
          .backgroundColor($r('app.color.surface_translucent'))
          .fontColor($r('app.color.accent'))
          .border({ width: 0.5, color: $r('app.color.surface_border') })
          .enabled(!this.importing)
          .onClick(() => {
            this.pickAndImport();
          })
      }
      .width('100%')
      .constraintSize({ maxWidth: 720 })
      .padding({ left: 16, right: 16, top: 10, bottom: 14 })
    }
    .width('100%')
    .height('100%')
  }

  /** 迁移子页：跨源换绑流程（收藏列表 → 选目标源 → 搜索匹配 → 确认迁移） */
  @Builder
  migratePanelBuilder() {
    MigratePanel()
  }
}
