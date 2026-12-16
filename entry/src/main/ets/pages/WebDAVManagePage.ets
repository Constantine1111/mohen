/**
 * 墨痕 Mohen - WebDAV 服务器管理页（NavDestination，v0.13）
 * 添加/删除 NAS/网盘服务器，配置存 WebDAVStore，保存后即时重挂源。
 * 覆盖 SMB 场景（多数 NAS 同时提供 WebDAV）。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { pageGlowColors } from '../components/Glass';
import { GlassModal } from '../components/Glass';
import { showToast } from '../common/Toast';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { SourceManager } from '../source/SourceManager';
import { WebDAVServer, WebDAVStore } from '../source/WebDAVStore';
import { WebDAVSource } from '../source/WebDAVSource';

@Component
struct WebDAVManagePage {
  @State servers: WebDAVServer[] = [];
  @State editVisible: boolean = false;
  @State editingId: number = 0;
  @State formName: string = '';
  @State formUrl: string = '';
  @State formUser: string = '';
  @State formPass: string = '';
  @State formRoot: string = '';
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    this.load();
  }

  private load(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      this.servers = WebDAVStore.load(ctx);
    }
  }

  /** 保存后重挂源列表（新配置立即在探索页可见） */
  private persistAndRemount(next: WebDAVServer[]): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    WebDAVStore.save(ctx, next);
    SourceManager.setWebDavSources(next.map((s: WebDAVServer): WebDAVSource => new WebDAVSource(s)));
    LocalEventBus.emit(EVENT_SOURCE_CHANGED);
    this.servers = next;
  }

  private openAdd(): void {
    this.editingId = 0;
    this.formName = '';
    this.formUrl = '';
    this.formUser = '';
    this.formPass = '';
    this.formRoot = '';
    this.editVisible = true;
  }

  private openEdit(s: WebDAVServer): void {
    this.editingId = s.id;
    this.formName = s.name;
    this.formUrl = s.url;
    this.formUser = s.username;
    this.formPass = s.password;
    this.formRoot = s.rootPath;
    this.editVisible = true;
  }

  private save(): void {
    if (this.formName.trim() === '' || this.formUrl.trim() === '') {
      showToast(this.getUIContext(), '请填写名称和地址');
      return;
    }
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    const next: WebDAVServer[] = this.servers.slice();
    if (this.editingId === 0) {
      const id: number = WebDAVStore.nextId(ctx);
      next.push(new WebDAVServer(id, this.formName.trim(), this.formUrl.trim(),
        this.formUser, this.formPass, this.formRoot.trim()));
    } else {
      const idx: number = next.findIndex((s: WebDAVServer): boolean => s.id === this.editingId);
      if (idx >= 0) {
        next[idx] = new WebDAVServer(this.editingId, this.formName.trim(), this.formUrl.trim(),
          this.formUser, this.formPass, this.formRoot.trim());
      }
    }
    try {
      this.persistAndRemount(next);
      this.editVisible = false;
      showToast(this.getUIContext(), '已保存');
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `保存失败: ${err.message ?? '未知错误'}`);
    }
  }

  private remove(id: number, name: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除服务器',
      message: `确定删除「${name}」吗？相关收藏与进度保留。`,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          const next: WebDAVServer[] = this.servers.filter((s: WebDAVServer): boolean => s.id !== id);
          this.persistAndRemount(next);
          showToast(this.getUIContext(), '已删除');
        }
      }
    });
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
          if (this.servers.length === 0) {
            Column({ space: 10 }) {
              Text('尚未添加 WebDAV 服务器')
                .fontSize(15)
                .fontColor($r('app.color.text_secondary'))
              Text('可连接 NAS 或网盘的 WebDAV 服务，像本地漫画一样浏览')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            List({ space: 8 }) {
              ForEach(this.servers, (s: WebDAVServer) => {
                ListItem() {
                  Row({ space: 10 }) {
                    Column({ space: 3 }) {
                      Text(s.name)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.text_primary'))
                      Text(s.url)
                        .fontSize(11)
                        .fontColor($r('app.color.text_secondary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text('编辑')
                      .fontSize(13)
                      .fontColor($r('app.color.accent'))
                      .padding({ left: 8, top: 6, bottom: 6 })
                      .onClick(() => this.openEdit(s))
                    Text('删除')
                      .fontSize(13)
                      .fontColor($r('app.color.danger'))
                      .padding({ left: 8, top: 6, bottom: 6 })
                      .onClick(() => this.remove(s.id, s.name))
                  }
                  .width('100%')
                  .padding(14)
                  .backgroundColor($r('app.color.surface_translucent'))
                  .borderRadius(16)
                  .border({ width: 0.5, color: $r('app.color.surface_border') })
                }
              }, (s: WebDAVServer): string => `dav-${s.id}`)
            }
            .width('100%')
            .layoutWeight(1)
            .scrollBar(BarState.Off)
          }

          Button('添加服务器')
            .fontSize(15)
            .height(44)
            .width('100%')
            .backgroundColor($r('app.color.accent'))
            .fontColor(Color.White)
            .margin({ top: 10 })
            .onClick(() => this.openAdd())
        }
        .width('100%')
        .height('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 18 })
        .constraintSize({ maxWidth: 720 })

        if (this.editVisible) {
          this.editBuilder()
        }
      }
      .width('100%')
      .height('100%')
    }
    .title('WebDAV 服务器')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }

  @Builder
  editBuilder() {
    GlassModal({
      onClose: (): void => {
        this.editVisible = false;
      }
    }) {
      Column({ space: 10 }) {
        Text(this.editingId === 0 ? '添加 WebDAV 服务器' : '编辑服务器')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)
        Text('地址填 WebDAV 根 URL，如 https://dav.example.com。漫画根目录留空则直接扫描根。')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .alignSelf(ItemAlign.Start)
        TextInput({ placeholder: '名称', text: this.formName })
          .onChange((v: string) => { this.formName = v; })
        TextInput({ placeholder: 'WebDAV 地址（http/https）', text: this.formUrl })
          .onChange((v: string) => { this.formUrl = v; })
        TextInput({ placeholder: '用户名（可选）', text: this.formUser })
          .onChange((v: string) => { this.formUser = v; })
        TextInput({ placeholder: '密码（可选）', text: this.formPass })
          .type(InputType.Password)
          .onChange((v: string) => { this.formPass = v; })
        TextInput({ placeholder: '漫画根目录（可选，相对地址）', text: this.formRoot })
          .onChange((v: string) => { this.formRoot = v; })
        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .backgroundColor($r('app.color.chip_bg'))
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => { this.editVisible = false; })
          Button('保存')
            .layoutWeight(1)
            .backgroundColor($r('app.color.accent'))
            .fontColor(Color.White)
            .onClick(() => this.save())
        }
        .width('100%')
      }
      .width('100%')
    }
  }
}

@Builder
export function WebDAVManageBuilder(name: string) {
  if (name === 'webdavManage') {
    WebDAVManagePage()
  }
}
