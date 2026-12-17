# 墨痕 Mohen

HarmonyOS（NEXT）原生**开放内容聚合阅读平台**：JS 插件源（网络站点）与本地源（文件夹）统一为一个「源」体系；服务器源（WebDAV/SMB）与 CBZ/ZIP 压缩包导入规划中。全部代码原创；受 [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi（插件生态模式）与 [Legado](https://github.com/gedoor/legado)（JS 书源模式）启发，非任何项目的移植。

## 下载与安装

- **发布包**：在 [Releases](https://github.com/Constantine1111/mohen/releases) 下载 `mohen-vX.Y-unsigned.hap`（未签名，供自行签名侧载）
- **安装方式**：纯血鸿蒙只信任应用市场签名与自有账号调试签名，墨痕不在应用市场上架。用你的华为账号签名后安装即可，全程图形化操作，见 [BUILD-AND-INSTALL.md](BUILD-AND-INSTALL.md)
- **源码**：GitHub 主仓（本仓库）｜ Gitee 镜像 `https://gitee.com/constantine1/mohen`
- 应用不内置、不推荐任何图源，安装后需自行添加

## 文档导航

| 文档 | 内容 | 入库 |
|---|---|---|
| 本文件（README） | 项目门面：定位、特性、构建、路线图 | ✅ |
| `STATUS.md` | **当前状态**：版本/下一步/关键约束/验收/工具链（本地工作文档，随时更新） | ❌ 本地 |
| `DEVLOG.md` | 历史档案：版本编年史、ADR、踩坑 #1-57、环境与对照表 | ✅ |
| [mohen-plugins](https://gitee.com/constantine1/mohen-plugins) | 专题仓库（独立）：插件仓库格式与插件开发指南 | ✅ |

## 特性

- **书架**：收藏网格、分类/收藏夹、未读角标、单击直达续读、最近阅读置顶卡、检查更新（新章角标）
- **探索**：多图源浏览（人气/最新/搜索）、图源启用切换、**全局搜索**（一次并发查所有源、按源分组、结果卡直接收藏）、**跨源迁移**（收藏漫画从 A 源换绑 B 源，收藏/分类/进度/历史/下载记录全保留）
- **阅读器**：webtoon 长条 / paged 翻页 / vertical 垂直翻页三模式、**阅读方向 LTR/RTL**（日漫右开：页序反转、手势与点击分区反转）、屏幕方向锁定、懒加载管线、页码滑杆、点击分区翻页、续读恢复、阅读进度记忆、离线读本地页
- **外观**：跟随系统/浅色/深色三档主题即时切换
- **无痕浏览**：阅读时不写历史、不记进度、不标已读；设置页或阅读器菜单一键切换
- **历史**：阅读记录
- **下载**：章节队列（全局串行/章内 3 并发、断点续传）、后台长时任务、队列页批量管理、落盘即本地源目录格式
- **本地源**：扫描 downloads 目录，作品/章节目录 + ComicInfo.xml 元数据，独立 id 900001；**本地漫画导入**——图源管理选文件夹导入（散图/章节目录/批量/卷层扁平化结构判定，同名自动去重，导入即本地源可读）；**CBZ/ZIP 导入**——选压缩包解压后走同款目录导入
- **WebDAV 源**：连接 NAS/网盘的 WebDAV 服务，像本地漫画一样浏览（覆盖 SMB 场景）；Basic 认证、目录/图片缓存
- **图片缓存优化**：所有源图片统一落盘缓存（512MB FIFO 淘汰），阅读器邻近页优先加载 + 翻页预热
- **自动检查更新**：打开应用时按间隔（关闭/6/12/24 小时）静默检查书架新章
- **备份**：JSON 全量导出/导入
- **JS 插件图源**：沙箱运行时（`mochen.http.get/post` + DOMParser，登录源插件 prefs），Legado 式「一个 .js 文件即一个源」；内置插件调试器（实时日志）
- **造源工坊（网页版）**：单文件网页工具（见插件仓库 `mohen-plugins/workshop.html`，本地直接打开），拖入目标列表页 HTML → DOM 树摊开点选映射（容器/标题/链接/封面）→ 选择器预览（命中统计）→ 生成插件骨架 .js 下载，经 App「导入插件」安装；列表链路即刻可用，预览即所得
- **Legado 源导入器**：导入 Legado 书源 JSON，自动转换 CSS / XPath / JSONPath 声明式规则为墨痕插件（三类可混用；`@js`/java 脚本规则跳过并提示）
- **插件仓库**：在线添加仓库 → 探测预览 → 确认入库 → 浏览索引 → 一键安装/更新（兼容 Gitee/GitHub/任意静态 HTTP 目录）；支持粘贴控件添加
- **使用说明**：设置「关于」里随时可查的原生说明页（框架定位、加图源、找书阅读、本地/WebDAV、无痕/备份、FAQ）；首启不再强制弹三页教程，浏览页/书架空态给出「添加图源 / 使用说明」轻引导

## 插件仓库

本应用不内置、不推荐任何图源仓库——所有图源由用户自行添加与管理。仓库格式（`index.json` 契约、目录结构）开放，任何人都可自建并分享；一个社区维护的插件库示例：

```
https://gitee.com/constantine1/mohen-plugins
```

App 内「我的 → 图源管理 → 插件仓库」添加仓库地址即可（主页 / raw 目录 / index.json 直链均可识别）。

插件开发指南见独立的 [mohen-plugins 仓库](https://gitee.com/constantine1/mohen-plugins)。

## 工程结构

```
entry/src/main/ets/
├── data/            # RelationalStore DB + Repository（SQLite，schema 平移自 Mihon）
├── model/           # SManga/SChapter/Page/MangasPage 等领域模型
├── plugin/          # JS 插件运行时：JSRuntimeHub（沙箱）/ PluginManager / 仓库服务
├── source/          # CatalogueSource 抽象 + HttpHelper（重试/节流）+ LocalSource
├── common/          # EventBus / DownloadManager / LibraryUpdateService / ImageFetcher / 备份
├── pages/           # 书架/探索/历史/详情/阅读器/设置/图源管理/插件仓库/迁移/全局搜索/下载队列/调试器
└── entryability/    # EntryAbility
```

## 构建

- DevEco Studio 5.0+（API 26）打开工程根目录直接运行
- 或 CLI：`devecocli build` / `devecocli run`（需已配置签名与设备）

零三方依赖（oh-package 无额外包）。

## 路线图

- [x] v0.4 JS 插件运行时 + 阅读器懒加载
- [x] v0.5 书架分类/续读/备份/MangaDex 翻页
- [x] v0.6 插件调试器 + 插件导入 + 全源插件化
- [x] v0.7 插件仓库（Gitee 分发）+ 智能地址识别 + Keiyoushi 源批量移植
- [x] v0.7.3 多设备适配 Phase 1（手机/平板/PC：断点网格、阅读器限宽、内容页 720vp 居中）
- [x] v0.8 哔咔(PicACG) 等登录源（`mochen.http.post` + 插件 prefs + rcp 静态 DNS）+ 源设置 UI
- [x] v0.9 浏览页重构（图源/插件/迁移）+ 全源筛选系统 + 仓库一键更新 + 沙箱 token 安全加固
- [x] v0.10 下载管理（章节队列/断点续传/后台下载/队列页）+ 本地源 900001（落盘格式即本地源目录约定、ComicInfo.xml）；WebDAV 源顺延
- [x] v0.10.1–0.10.5 操作流压缩（单击直达/收藏自动返回/置顶续读卡）、全局搜索、首启引导、仓库探测预览、检查更新角标
- [x] v0.10.6–0.10.7 沉浸光感 + 选项组 Select 化（UI 审计五类闭环）、弃用 API/异常防护 lint 收敛
- [x] v0.10.8 外观主题 + persistProp 时序修复、**跨源迁移**（探索页「迁移」Tab，单事务换绑）
- [x] v0.10.9 阅读方向 LTR/RTL（完整物理反转）
- [x] v0.11 造源工坊一期（网址 → DOM 摊开 → 点选映射 → 选择器预览 → 插件骨架安装，真实站点端到端验证）
- [x] v0.11.1 本地漫画文件夹导入（DocumentViewPicker 选文件夹 → 结构判定 → 拷贝入沙箱，散图/批量/卷层扁平化，端到端验证）
- [x] v0.12 造源工坊拆出为独立网页工具（`workshop.html`，拖入页面 HTML 免跨域，产物经「导入插件」安装，真实站点 e2e 对齐内置版）；二期（调试器联动/搜索翻页/详情页映射）在网页版上推进
- [x] v0.13 图片预加载/缓存优化、前台自动检查更新、CBZ/ZIP 导入、WebDAV 源（覆盖 SMB/NAS）、Legado 源导入器（代码级完成，构建 PASS）
- [x] v0.14 Legado 导入器规则扩展为 CSS/XPath/JSONPath 三合一；PC 桥测试 harness 安全加固适配（onResult dispatcher + token→pid 映射）+ 首图探测 ECONNRESET 稳健化；全源实网自检在架 8/9（失败均为站点/凭据非代码）
- [x] v0.15 无痕浏览（设置页 + 阅读器菜单双入口：阅读不写历史/进度/已读/时长，续读从第 1 页起；关闭后从当前时刻重新计时、不追溯补记）
- [x] v0.16 取消首启强制三页引导，改「使用说明」原生页（设置关于入口）+ 浏览页/书架空态轻提示；删除 OnboardingPage/AppFlagsStore 死代码
- [ ] WebDAV/Legado/CBZ 真机端到端验证、SMB 原生协议（如需）、AppGallery 上架评估；bika 源待注入账号凭据后复验

## 致谢

- [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi —— 架构与交互设计蓝本
- [keiyoushi/extensions](https://github.com/keiyoushi/extensions) —— 图源契约参考（端点/请求头/解析规则），源码以 Apache-2.0 授权
- [Legado（阅读）](https://github.com/gedoor/legado) —— JS 书源生态的先行者

## 许可

[Apache-2.0](LICENSE)

本项目仅供学习交流，请于 24 小时内删除；漫画内容版权归各源站及作者所有。
