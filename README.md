# 墨痕 Mohen

HarmonyOS（NEXT）漫画阅读器。ArkTS 全量重写，复用 [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi 的设计资产（数据模型、交互流、插件理念），非代码级移植。

## 特性

- **书架**：收藏网格、分类/收藏夹、未读角标、续读跳转
- **探索**：多图源浏览（人气/最新/搜索）、图源启用切换
- **阅读器**：webtoon 长条 + paged 翻页双模式、懒加载管线、页码滑杆、点击分区翻页、阅读进度记忆
- **历史**：阅读记录
- **备份**：JSON 全量导出/导入
- **JS 插件图源**：沙箱运行时（`mochen.http.get` + DOMParser），Legado 式「一个 .js 文件即一个源」；内置插件调试器（实时日志）
- **插件仓库**：在线添加仓库 → 浏览索引 → 一键安装/更新（兼容 Gitee/GitHub/任意静态 HTTP 目录）

## 插件仓库

官方维护的插件库（持续从 [keiyoushi/extensions](https://github.com/keiyoushi/extensions) 移植可达源）：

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
- [ ] v0.8 `mochen.http.post` + 插件 prefs（解锁登录源：哔咔/vomic 等）
- [ ] 多设备适配（手机 / 平板 / PC）
- [ ] 下载离线阅读、外观主题、AppGallery 上架评估

## 致谢

- [Mihon](https://github.com/mihonapp/mihon) / Tachiyomi —— 架构与交互设计蓝本
- [keiyoushi/extensions](https://github.com/keiyoushi/extensions) —— 图源契约参考（端点/请求头/解析规则），源码以 Apache-2.0 授权
- [Legado（阅读）](https://github.com/gedoor/legado) —— JS 书源生态的先行者

## 许可

[Apache-2.0](LICENSE)

本项目仅供学习交流，请于 24 小时内删除；漫画内容版权归各源站及作者所有。
