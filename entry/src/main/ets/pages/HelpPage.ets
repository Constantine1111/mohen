/**
 * 墨痕 Mohen - 使用说明（NavDestination，经 router_map 注册，v0.16）
 * 取代首启强制三页引导：一份随时可查、通俗易懂的静态说明页。
 * 由设置页「我的 · 关于 · 使用说明」进入；纯 ArkTS 原生排版，跟随深浅主题、离线可用。
 * 措辞红线：不内置 / 不推荐任何图源仓库，所有内容由用户自行添加与管理。
 */

import { pageGlowColors } from '../components/Glass';

/** 一个说明小节：标题 + 正文（可为多段） */
interface HelpSection {
  no: string;
  title: string;
  body: string[];
}

@Builder
function helpCardBuilder(section: HelpSection): void {
  Column({ space: 8 }) {
    Row({ space: 10 }) {
      Text(section.no)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .backgroundColor($r('app.color.accent'))
        .borderRadius(12)
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .alignSelf(ItemAlign.Start)
      Text(section.title)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')

    ForEach(section.body, (para: string) => {
      Text(para)
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .lineHeight(20)
        .width('100%')
    }, (para: string) => para)
  }
  .width('100%')
  .padding(16)
  .backgroundColor($r('app.color.surface_translucent'))
  .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
  .borderRadius(16)
  .border({ width: 0.5, color: $r('app.color.surface_border') })
}

@Component
struct HelpPage {
  private pathStack: NavPathStack = new NavPathStack();
  private sections: HelpSection[] = [
    {
      no: '1', title: '墨痕是什么',
      body: [
        '墨痕是一个漫画阅读器，本身不带任何漫画。它像一个"阅读框架"：你添加什么来源，就能看什么内容。',
        '也正因如此，第一次打开时书架和探索页是空的——这不是坏了，而是需要你先添加一个图源。'
      ]
    },
    {
      no: '2', title: '第一步：添加图源',
      body: [
        '进入底部「我的」→「图源管理」。你可以通过两种方式添加来源：',
        '① 添加图源仓库：复制仓库地址，粘贴进来，确认后即可一键安装里面的图源。仓库地址由你自行寻找和添加，墨痕不内置、也不推荐任何仓库。',
        '② 导入插件：如果你手上有别人分享的 .js 插件文件，直接用「导入插件」选中它即可。',
        '添加完成后，回到「探索」页就能看到来源，切换后即可浏览。'
      ]
    },
    {
      no: '3', title: '找书、收藏、阅读',
      body: [
        '在「探索」页选择图源，可以人气/最新浏览或搜索漫画；看到喜欢的点进详情，加入书架。',
        '从书架单击漫画即可接着上次的位置继续读。阅读器支持长条、翻页、垂直三种模式，可在阅读菜单里切换；日漫右开本可选从右到左的阅读方向。'
      ]
    },
    {
      no: '4', title: '把漫画存到本地',
      body: [
        '详情页可以下载章节，下载后在无网络时也能阅读。你也可以把自己手机里的漫画文件夹或 CBZ/ZIP 压缩包导入，作为本地来源阅读。',
        '如果你有 NAS 或网盘，支持通过 WebDAV 连接，像读本地漫画一样浏览上面的内容。'
      ]
    },
    {
      no: '5', title: '几个实用功能',
      body: [
        '全局搜索：一次搜遍所有已启用的来源，结果按来源分组。',
        '无痕浏览：开启后阅读不写历史、不记进度、不标已读，设置页和阅读菜单都能一键切换。',
        '跨源迁移：收藏的漫画可以从 A 源换绑到 B 源，收藏、进度、历史都会保留。',
        '备份：设置里可把全部数据导出成 JSON 文件，换机或重装时再导入。'
      ]
    },
    {
      no: '6', title: '常见问题',
      body: [
        'Q：为什么打开什么都没有？ A：墨痕不自带内容，请先在「图源管理」添加图源或导入插件。',
        'Q：某个来源打不开 / 报错？ A：来源由第三方提供，可能失效或改版，可尝试更新插件或换一个来源。',
        'Q：这些漫画是从哪来的？ A：内容来自你自己添加的来源，墨痕只负责读取和呈现，不对内容负责。'
      ]
    }
  ];

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 6 }) {
            Text('使用说明')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
            Text('几分钟上手墨痕 · 随时可回来查看')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          }
          .width('100%')
          .padding({ left: 4, right: 4, top: 4, bottom: 4 })

          ForEach(this.sections, (section: HelpSection) => {
            helpCardBuilder(section)
          }, (section: HelpSection) => 'help-' + section.no)

          Text('提示：来源由用户自行添加与管理，请遵守当地法律法规。')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 4, bottom: 24 })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 16 })
      }
      .width('100%')
      .height('100%')
    }
    .title('使用说明')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }
}

@Builder
export function HelpBuilder(name: string) {
  if (name === 'help') {
    HelpPage()
  }
}
