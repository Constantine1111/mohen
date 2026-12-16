/**
 * 墨痕 Mohen - 造源工坊页（v0.11，NavDestination，经 router_map 注册）
 * 四步造源：抓取列表页 → DOM 树摊开点选映射（容器/标题/链接/封面）→
 * 选择器命中预览（兄弟重复组启发式）→ 生成插件骨架并走导入链安装。
 * 列表链路（热门/最新/搜索）即刻可用；详情/章节/翻页留 TODO。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { ChipGroup, ChipGroupItemOptions, ChipSize } from '@kit.ArkUI';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { SourceManager } from '../source/SourceManager';
import { PluginManager } from '../plugin/PluginManager';
import { WsEntry, WsNode, WorkshopSession, WORKSHOP_DEFAULT_UA } from '../plugin/WorkshopSession';
import { showToast } from '../common/Toast';

/** 点选角色（容器/标题/链接必选，封面可选） */
const WORKSHOP_ROLES: string[] = ['容器', '标题', '链接', '封面'];
/** 步骤名（与 step 1..4 对应） */
const WORKSHOP_STEPS: string[] = ['抓取', '点选', '预览', '安装'];

@Component
struct SourceWorkshopPage {
  @State step: number = 1;
  @State urlInput: string = '';
  @State uaInput: string = WORKSHOP_DEFAULT_UA;
  @State fetching: boolean = false;
  @State nodes: WsNode[] = [];
  @State expanded: Set<number> = new Set();
  @State activeRole: number = 0;
  @State selContainer: number = -1;
  @State selTitle: number = -1;
  @State selLink: number = -1;
  @State selCover: number = -1;
  @State analyzing: boolean = false;
  @State anContainerSel: string = '';
  @State anTitleSel: string = '';
  @State anLinkSel: string = '';
  @State anCoverSel: string = '';
  @State anTotal: number = 0;
  @State anMissTitle: number = 0;
  @State anMissLink: number = 0;
  @State anMissCover: number = 0;
  @State anEntries: WsEntry[] = [];
  @State suggestedName: string = '';
  @State nameInput: string = '';
  @State installing: boolean = false;
  private pathStack: NavPathStack = new NavPathStack();

  /** 步骤 1：抓取列表页并摊开节点树 */
  private async doFetch(): Promise<void> {
    const url: string = this.urlInput.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      showToast(this.getUIContext(), '请输入 http(s) 开头的页面地址');
      return;
    }
    this.fetching = true;
    try {
      const result = await WorkshopSession.fetch(getContext(this), url, this.uaInput.trim());
      this.nodes = result.nodes;
      const exp: Set<number> = new Set();
      for (const n of result.nodes) {
        if (n.d < 3 && n.nc > 0) {
          exp.add(n.i);
        }
      }
      this.expanded = exp;
      this.selContainer = -1;
      this.selTitle = -1;
      this.selLink = -1;
      this.selCover = -1;
      this.activeRole = 0;
      this.suggestedName = result.title !== '' ? result.title : this.hostOf(url);
      this.nameInput = '';
      this.step = 2;
      showToast(this.getUIContext(), `已摊开 ${result.count} 个节点，请点选容器`);
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `抓取失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.fetching = false;
    }
  }

  /** 步骤 2 → 3：启发式推导选择器并预览命中 */
  private async doAnalyze(): Promise<void> {
    if (this.selContainer < 0 || this.selTitle < 0 || this.selLink < 0) {
      showToast(this.getUIContext(), '请先点选 容器/标题/链接 三个必选角色');
      return;
    }
    this.analyzing = true;
    try {
      const r = await WorkshopSession.analyze(getContext(this),
        this.selContainer, this.selTitle, this.selLink, this.selCover);
      this.anContainerSel = r.containerSel;
      this.anTitleSel = r.titleSel;
      this.anLinkSel = r.linkSel;
      this.anCoverSel = r.coverSel;
      this.anTotal = r.total;
      this.anMissTitle = r.missTitle;
      this.anMissLink = r.missLink;
      this.anMissCover = r.missCover;
      this.anEntries = r.entries;
      this.step = 3;
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `分析失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.analyzing = false;
    }
  }

  /** 步骤 4：生成骨架并走正式导入链安装 */
  private async doInstall(): Promise<void> {
    const name: string = this.nameInput.trim() !== '' ? this.nameInput.trim() : this.suggestedName;
    if (name === '') {
      showToast(this.getUIContext(), '请填写源名称');
      return;
    }
    this.installing = true;
    try {
      const code: string = WorkshopSession.buildSkeleton(name, this.urlInput.trim(), this.uaInput.trim(),
        this.anContainerSel, this.anTitleSel, this.anLinkSel, this.anCoverSel);
      await PluginManager.importPlugin(`${name}.js`, code);
      SourceManager.invalidate();
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
      this.getUIContext().showAlertDialog({
        title: '安装完成',
        message: `源「${name}」已加入图源列表。\n列表浏览已可用；详情、章节与翻页的解析函数已留 TODO 注释，可导出脚本继续完善。`,
        primaryButton: {
          value: '完成',
          action: (): void => {
            this.pathStack.pop();
          }
        }
      });
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `安装失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.installing = false;
    }
  }

  private hostOf(url: string): string {
    const schemeEnd: number = url.indexOf('://') + 3;
    if (schemeEnd < 3) {
      return url;
    }
    const rest: string = url.substring(schemeEnd);
    const slash: number = rest.indexOf('/');
    const host: string = slash >= 0 ? rest.substring(0, slash) : rest;
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /** 可见节点（先序遍历：父展开则子可见） */
  private getVisible(): WsNode[] {
    const total: number = this.nodes.length;
    const out: WsNode[] = [];
    const vis: boolean[] = [];
    for (let k = 0; k < total; k++) {
      const n: WsNode = this.nodes[k];
      const v: boolean = n.p < 0 || (vis[n.p] && this.expanded.has(n.p));
      vis.push(v);
      if (v) {
        out.push(n);
      }
    }
    return out;
  }

  private toggleExpand(n: WsNode): void {
    const next: Set<number> = new Set(this.expanded);
    if (next.has(n.i)) {
      next.delete(n.i);
    } else {
      next.add(n.i);
    }
    this.expanded = next;
  }

  /** 点选节点 → 分配给当前角色，并自动推进到下一个未选角色 */
  private assignRole(n: WsNode): void {
    if (this.activeRole === 0) {
      this.selContainer = n.i;
      if (this.selTitle < 0) {
        this.activeRole = 1;
      }
    } else if (this.activeRole === 1) {
      this.selTitle = n.i;
      if (this.selLink < 0) {
        this.activeRole = 2;
      }
    } else if (this.activeRole === 2) {
      this.selLink = n.i;
      if (this.selCover < 0) {
        this.activeRole = 3;
      }
    } else {
      this.selCover = n.i;
    }
  }

  private roleOf(n: WsNode): string {
    if (this.selContainer === n.i) {
      return WORKSHOP_ROLES[0];
    }
    if (this.selTitle === n.i) {
      return WORKSHOP_ROLES[1];
    }
    if (this.selLink === n.i) {
      return WORKSHOP_ROLES[2];
    }
    if (this.selCover === n.i) {
      return WORKSHOP_ROLES[3];
    }
    return '';
  }

  private nodeSummary(n: WsNode): string {
    let s: string = n.t;
    if (n.id !== '') {
      s += `#${n.id}`;
    }
    if (n.cls !== '') {
      s += `.${n.cls.replace(/ /g, '.')}`;
    }
    return s;
  }

  private nodeSubline(n: WsNode): string {
    let s: string = '';
    if (n.txt !== '') {
      s += n.txt;
    }
    if (n.attrs !== '') {
      s += s !== '' ? `  ${n.attrs}` : n.attrs;
    }
    return s;
  }

  private expandGlyph(n: WsNode): string {
    if (n.nc === 0) {
      return '·';
    }
    return this.expanded.has(n.i) ? '▾' : '▸';
  }

  private roleChipLabel(idx: number): string {
    const picked: boolean = idx === 0 ? this.selContainer >= 0
      : idx === 1 ? this.selTitle >= 0
        : idx === 2 ? this.selLink >= 0
          : this.selCover >= 0;
    return WORKSHOP_ROLES[idx] + (picked ? ' ✓' : '');
  }

  /** 角色切换 ChipGroup 选项（含已点选 ✓ 标记） */
  private roleChipItems(): ChipGroupItemOptions[] {
    const items: ChipGroupItemOptions[] = [];
    for (let i = 0; i < WORKSHOP_ROLES.length; i++) {
      items.push({ label: { text: this.roleChipLabel(i) } });
    }
    return items;
  }

  build() {
    NavDestination() {
      Column() {
        // 步骤指示
        Row({ space: 6 }) {
          ForEach(WORKSHOP_STEPS, (s: string, idx: number) => {
            Row({ space: 4 }) {
              Text(`${idx + 1}`)
                .fontSize(10)
                .fontColor(Color.White)
                .textAlign(TextAlign.Center)
                .constraintSize({ minWidth: 16 })
                .backgroundColor(this.step === idx + 1 ? $r('app.color.accent') : $r('app.color.chip_bg'))
                .fontColor(this.step === idx + 1 ? Color.White : $r('app.color.text_secondary'))
                .borderRadius(8)
                .padding(2)
              Text(s)
                .fontSize(12)
                .fontColor(this.step === idx + 1 ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
              if (idx < WORKSHOP_STEPS.length - 1) {
                Text('›')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
            }
          }, (s: string, idx: number) => `step-${idx}`)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 4 })

        if (this.step === 1) {
          // ── 步骤 1：抓取 ──
          Column({ space: 12 }) {
            Text('输入漫画站的列表页地址（如分类、排行页）。工坊会抓取页面并把结构摊开成节点树，供你点选映射。')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(20)
            Text('页面地址')
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
            TextInput({ placeholder: 'https://…（漫画列表页）', text: this.urlInput })
              .fontSize(14)
              .height(44)
              .backgroundColor($r('app.color.chip_bg'))
              .borderRadius(12)
              .onChange((v: string) => {
                this.urlInput = v;
              })
            Text('User-Agent')
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
            TextInput({ text: this.uaInput })
              .fontSize(13)
              .height(44)
              .backgroundColor($r('app.color.chip_bg'))
              .borderRadius(12)
              .onChange((v: string) => {
                this.uaInput = v;
              })
            Button(this.fetching ? '抓取中…' : '抓取分析')
              .fontSize(15)
              .height(46)
              .width('100%')
              .backgroundColor($r('app.color.accent'))
              .enabled(!this.fetching)
              .onClick(() => {
                this.doFetch();
              })
            if (this.fetching) {
              LoadingProgress()
                .width(28)
                .height(28)
                .color($r('app.color.accent'))
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 720 })
          .padding({ left: 16, right: 16, top: 12 })
          .alignItems(HorizontalAlign.Start)
        } else if (this.step === 2) {
          // ── 步骤 2：点选映射 ──
          Column() {
            // 角色状态 + 切换（系统 ChipGroup，可获沉浸光感）
            Row() {
              ChipGroup({
                items: this.roleChipItems(),
                itemStyle: {
                  size: ChipSize.SMALL,
                  backgroundColor: $r('app.color.chip_bg'),
                  selectedBackgroundColor: $r('app.color.accent'),
                  fontColor: $r('app.color.text_primary'),
                  selectedFontColor: Color.White
                },
                selectedIndexes: [this.activeRole],
                multiple: false,
                chipGroupSpace: { itemSpace: 8, startSpace: 0, endSpace: 0 },
                chipGroupPadding: { top: 0, bottom: 0 },
                onChange: (indexes: Array<number>): void => {
                  this.activeRole = indexes.length > 0 ? indexes[0] : 0;
                }
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6 })

            Text(`正在为「${WORKSHOP_ROLES[this.activeRole]}」点选节点：点一个示例卡片（容器），再点其中的标题、链接与封面。封面可不选。`)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 4 })

            // 节点树
            List({ space: 0 }) {
              ForEach(this.getVisible(), (n: WsNode) => {
                ListItem() {
                  Row({ space: 6 }) {
                    Text(this.expandGlyph(n))
                      .fontSize(12)
                      .width(18)
                      .textAlign(TextAlign.Center)
                      .fontColor($r('app.color.text_secondary'))
                      .onClick(() => {
                        this.toggleExpand(n);
                      })
                    Column({ space: 1 }) {
                      Text(this.nodeSummary(n))
                        .fontSize(12)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      if (this.nodeSubline(n) !== '') {
                        Text(this.nodeSubline(n))
                          .fontSize(10)
                          .fontColor($r('app.color.text_secondary'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (this.roleOf(n) !== '') {
                      Text(this.roleOf(n))
                        .fontSize(10)
                        .fontColor(Color.White)
                        .backgroundColor($r('app.color.accent'))
                        .borderRadius(4)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    }
                  }
                  .width('100%')
                  .padding({ left: 8 + n.d * 12, right: 12, top: 5, bottom: 5 })
                  .onClick(() => {
                    this.assignRole(n);
                  })
                }
              }, (n: WsNode) => `n-${n.i}`)
            }
            .width('100%')
            .constraintSize({ maxWidth: 720 })
            .layoutWeight(1)
            .backgroundColor($r('app.color.surface_translucent'))
            .borderRadius(12)
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .margin({ left: 16, right: 16 })
            .scrollBar(BarState.Auto)

            // 底部操作
            Row({ space: 10 }) {
              Button('返回重抓')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.text_primary'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .onClick(() => {
                  this.step = 1;
                })
              Button(this.analyzing ? '分析中…' : '预览命中')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.accent'))
                .enabled(!this.analyzing && this.selContainer >= 0 && this.selTitle >= 0 && this.selLink >= 0)
                .onClick(() => {
                  this.doAnalyze();
                })
            }
            .width('100%')
            .constraintSize({ maxWidth: 720 })
            .padding({ left: 16, right: 16, top: 10, bottom: 12 })
          }
          .width('100%')
          .height('100%')
        } else if (this.step === 3) {
          // ── 步骤 3：命中预览 ──
          Column() {
            Scroll() {
              Column({ space: 8 }) {
                // 选择器
                Column({ space: 3 }) {
                  Text(`容器  ${this.anContainerSel}`).fontSize(11).fontColor($r('app.color.text_primary'))
                  Text(`标题  ${this.anTitleSel}`).fontSize(11).fontColor($r('app.color.text_primary'))
                  Text(`链接  ${this.anLinkSel}`).fontSize(11).fontColor($r('app.color.text_primary'))
                  Text(`封面  ${this.anCoverSel !== '' ? this.anCoverSel : '(未选)'}`)
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                }
                .width('100%')
                .padding(10)
                .backgroundColor($r('app.color.surface_translucent'))
                .borderRadius(10)
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .alignItems(HorizontalAlign.Start)

                if (this.anTotal === 0) {
                  Text('容器选择器未命中任何节点，请返回重新点选容器。')
                    .fontSize(13)
                    .fontColor('#E5484D')
                } else {
                  Text(`命中 ${this.anTotal} 个条目：标题缺 ${this.anMissTitle} · 链接缺 ${this.anMissLink} · 封面缺 ${this.anMissCover}`)
                    .fontSize(12)
                    .fontColor(this.anMissLink === this.anTotal ? '#E5484D' : $r('app.color.text_secondary'))
                  if (this.anMissLink === this.anTotal) {
                    Text('链接全部缺失：请返回重新点选「链接」角色（卡片内的 a 或可点元素）。')
                      .fontSize(12)
                      .fontColor('#E5484D')
                  }
                  ForEach(this.anEntries, (e: WsEntry, idx: number) => {
                    Column({ space: 2 }) {
                      Text(e.title !== '' ? e.title : '(标题缺失)')
                        .fontSize(13)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(e.url !== '' ? e.url : '(链接缺失)')
                        .fontSize(10)
                        .fontColor(e.url !== '' ? $r('app.color.text_secondary') : '#E5484D')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.surface_translucent'))
                    .borderRadius(10)
                    .border({ width: 0.5, color: $r('app.color.surface_border') })
                    .alignItems(HorizontalAlign.Start)
                  }, (e: WsEntry, idx: number) => `en-${idx}`)
                }
              }
              .width('100%')
              .constraintSize({ maxWidth: 720 })
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .layoutWeight(1)
            .align(Alignment.TopStart)

            // 底部操作
            Row({ space: 10 }) {
              Button('重新点选')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.text_primary'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .onClick(() => {
                  this.step = 2;
                })
              Button('生成插件')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.accent'))
                .enabled(this.anTotal > 0 && this.anMissLink < this.anTotal)
                .onClick(() => {
                  this.step = 4;
                })
            }
            .width('100%')
            .constraintSize({ maxWidth: 720 })
            .padding({ left: 16, right: 16, top: 10, bottom: 12 })
          }
          .width('100%')
          .height('100%')
        } else {
          // ── 步骤 4：命名安装 ──
          Column({ space: 12 }) {
            Text('为生成的源命名并安装。列表浏览（热门/最新/搜索）即刻可用；详情、章节与翻页的解析函数已留 TODO 注释，可导出脚本继续完善。')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(20)
            Text('源名称')
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
            TextInput({ placeholder: this.suggestedName, text: this.nameInput })
              .fontSize(14)
              .height(44)
              .backgroundColor($r('app.color.chip_bg'))
              .borderRadius(12)
              .onChange((v: string) => {
                this.nameInput = v;
              })
            Row({ space: 10 }) {
              Button('上一步')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.text_primary'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .onClick(() => {
                  this.step = 3;
                })
              Button(this.installing ? '安装中…' : '生成并安装')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .backgroundColor($r('app.color.accent'))
                .enabled(!this.installing)
                .onClick(() => {
                  this.doInstall();
                })
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxWidth: 720 })
          .padding({ left: 16, right: 16, top: 12 })
          .alignItems(HorizontalAlign.Start)
        }
      }
      .width('100%')
      .height('100%')
    }
    .title('造源工坊')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }
}

@Builder
export function SourceWorkshopBuilder(name: string) {
  if (name === 'sourceWorkshop') {
    SourceWorkshopPage()
  }
}
