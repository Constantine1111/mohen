# 墨痕 Mohen

HarmonyOS（NEXT）原生**开放内容聚合阅读平台**：JS 插件源（网络站点）、本地源（文件夹/CBZ，规划中）、服务器源（WebDAV/SMB，规划中）统一为一个「源」体系。全部代码原创；受 [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi（插件生态模式）与 [Legado](https://github.com/gedoor/legado)（JS 书源模式）启发，非任何项目的移植。

## 特性

- **书架**：收藏网格、分类/收藏夹、未读角标、续读跳转
- **探索**：多图源浏览（人气/最新/搜索）、图源启用切换
- **阅读器**：webtoon 长条 + paged 翻页双模式、懒加载管线、页码滑杆、点击分区翻页、阅读进度记忆
- **历史**：阅读记录
- **备份**：JSON 全量导出/导入
- **JS 插件图源**：沙箱运行时（`mochen.http.get` + DOMParser），Legado 式「一个 .js 文件即一个源」；内置插件调试器（实时日志）
- **插件仓库**：在线添加仓库 → 浏览索引 → 一键安装/更新（兼容 Gitee/GitHub/任意静态 HTTP 目录）

## 插件仓库

本应用不内置、不推荐任何图源仓库——所有图源由用户自行添加与管理。仓库格式（`index.json` 契约、目录结构）开放，任何人都可自建并分享；一个社区维护的插件库示例：

```
https://gitee.com/constantine1/mohen-plugins
```

App 内「我的 → 图源管理 → 插件仓库」添加仓库地址即可（主页 / raw 目录 / index.json 直链均可识别）。

插件开发指南见 [mohen-plugins/README.md](mohen-plugins/README.md)。

## 工程结构

```
entry/src/main/ets/
├── data/            # RelationalStore DB + Repository（SQLite，schema 平移自 Mihon）
├── model/           # SManga/SChapter/Page/MangasPage 等领域模型
├── plugin/          # JS 插件运行时：JSRuntimeHub（沙箱）/ PluginManager / 仓库服务
├── source/          # CatalogueSource 抽象 + HttpHelper（重试/节流）
├── pages/           # 书架/探索/历史/详情/阅读器/设置/图源管理/插件仓库/调试器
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
- [ ] v0.10 下载管理（章节下载队列/进度/封面缓存，落盘格式即本地源目录约定）+ 本地源（文件夹/CBZ/ComicInfo.xml）；WebDAV 源顺延
- [ ] v0.11 造源工坊（网址 → DOM 摊开 → 点选映射 → 插件骨架，一站式造源）
- [ ] v0.12+ Legado 漫画源导入器、SMB、下载离线阅读、AppGallery 上架评估

## 致谢

- [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi —— 架构与交互设计蓝本
- [keiyoushi/extensions](https://github.com/keiyoushi/extensions) —— 图源契约参考（端点/请求头/解析规则），源码以 Apache-2.0 授权
- [Legado（阅读）](https://github.com/gedoor/legado) —— JS 书源生态的先行者

## 许可

[Apache-2.0](LICENSE)

本项目仅供学习交流，请于 24 小时内删除；漫画内容版权归各源站及作者所有。
