# 墨痕 Mohen — 历史档案与工程知识库

> **本文档是历史档案**：版本编年史、技术决策（ADR）、踩坑记录、环境与上游对照。
> **当前状态不在本文档** —— 见 `STATUS.md`（本地工作文档：当前版本 / 下一步 / 关键约束 / 验收 / 工具链）。
> 每完成一个阶段，在下面进度看板追加一节；踩到新坑补进第 7 节。项目门面见 `README.md`。

---

## 1. 项目基本信息

| 项 | 值 |
|---|---|
| 中文名 | 墨痕 |
| 工程名 | Mohen |
| 工程路径 | `E:\HW\Mohen` |
| 包名 | `app.mohen.reader` |
| API Level | 26（`build-profile.json5`） |
| 设备类型 | phone / tablet / 2in1 |
| 灵感来源（非移植上游） | [mihonapp/mihon](https://github.com/mihonapp/mihon)（插件生态模式）、[gedoor/legado](https://github.com/gedoor/legado)（JS 书源模式），均 Apache-2.0 |
| 命名由来 | "Mihon" 音译 → 墨痕（"墨之痕迹"，契合阅读） |

## 2. 产品定位与总体策略（2026-12-07 定稿）

**定位**：墨痕是**鸿蒙原生的开放内容聚合阅读平台**——不是任何现有 App 的移植。受 Mihon（插件生态模式）与 Legado（JS 书源模式）启发；**全部代码原创**，外部源码仅作协议/端点参考，不抄实现。

**三类内容统一为「源」**，全部实现同一 `CatalogueSource` 抽象（DB/书架/阅读器/历史/备份零改动，源以稳定 id 段注册）：
- **JS 插件源**（网络站点，沙箱运行时，✅ 已有）
- **本地源**（文件夹/CBZ，规划 v0.9）
- **服务器源**（WebDAV 优先、SMB 后置，规划 v0.9+；NAS 几乎都带 WebDAV，纯 TS 实现 SMB 成本高后置）

**生态飞轮**：插件仓库（✅ 已有）+ 调试器（✅ 已有）+ 造源工坊（规划）。

**Legado 兼容范围**：只做**漫画源**导入；数据模型预留 `contentType`（manga/text）字段，架构不锁死但**不做文字阅读器**（Legado 生态以小说为主，全面兼容=范围失控）。

**路线图定稿**：

| 版本 | 内容 |
|---|---|
| v0.8 | **哔咔等登录源**（`mochen.http.post` + 插件 prefs + 纯 JS HMAC-SHA256）→ **阅读体验优化**；deviceTypes 修复（✅ phone/tablet/2in1） |
| v0.9 | **本地源** + **WebDAV 源一期** |
| v0.10 | **造源工坊一期** |
| v0.11+ | Legado 漫画源导入器、SMB、下载管理器、AppGallery 评估 |

**本地源规则草案**（深度消歧，参照 Mihon 本地源已验证约定；2026-12-07 补漏定稿）：
- 根目录：子文件夹/CBZ/ZIP = **一部作品**（压缩包文件名即作品名）；仅散图无子目录 → 整根视为单章作品；散图与作品混放 → 散图忽略并提示
- 作品目录：子文件夹/CBZ/ZIP = **一章**（去扩展名）；散图 = 合并为一个「散图」章
- **临时目录排除（v0.10 补定稿）**：作品目录扫描时，以 `.` 开头**或**以 `.tmp` 结尾的子目录整体跳过——下载器临时目录命名 `.{chapterId}.tmp`（点前缀 + 后缀双保险），否则下载中的半成品会被本地源当成一章读进去
- 章节目录：散图自然排序（0001 < 2 < 10）= 页，**不递归**
- **图片白名单而非黑名单**：只收 jpg/jpeg/png/webp/gif/bmp/avif（大小写不敏感）为页；隐藏文件（`.` 开头）与 info.txt/Thumbs.db/.DS_Store 等一律不当页
- **cover.\* 从页列表排除**（任何层级）：防「封面既当封面又当第一页」重复
- **跳过项必须报告**：扫描期收集被跳过的子目录，导入结束汇总提示「XX 下有 N 个子目录被跳过，图片请直接放章节文件夹里」——静默丢弃 = 用户以为程序没读到文件
- 封面三级 fallback：`cover.jpg/png` → 第一章第一页 → 品牌色占位
- 元数据：支持 **ComicInfo.xml**（ComicRack 社区标准，author/summary/status）；缺省字段不渲染，详情页收成紧凑形态（不跳过页面——历史/收藏入口挂在详情链路上）
- **ComicInfo 的 `Manga` 字段（Yes/No/Unknown）落库存原始串**（v0.9 建列）：决定 RTL/LTR 阅读方向，现未做 RTL 但先落库，将来做阅读方向老数据直接可用
- **已知局限（文案说明，不自动判）**：「我的漫画/vol1/…、vol2/…」按规则是两部作品而非一部两卷——保持「子文件夹=作品」的确定性优先，用户自行调整目录；将来可加手动「合并为一部」，不做自动识别

**CBZ 解压决策（工程预研定稿）**：`@ohos.zlib` 只有整包解压（decompressFile），无 ZIP 随机读——500 页 CBZ 不能翻到第 300 页时重解整包。定案：
- **v0.9 基准方案：章节级懒解压**——打开 CBZ 章节时整包解压**一次**到 cache 目录，此后翻页直接读盘（零重复解压）；配套 **LRU 清理策略**（容量上限 + 章节关闭清理 + 冷启动清扫孤儿目录）。普通章节（20-50 页）打开延迟 1~3 秒可接受，巨包配进度提示
- **v2 优化（大包实测慢再做）**：ZIP 中央目录手动解析 + 单条目按需解压——stored 条目直接偏移读；deflate 条目构造单条目 mini-zip 喂 `zlib.decompressFile` 桥接（或纯 TS inflate 移植）。打开 O(1)，但二进制解析 + 页缓存管理复杂度高，不先进

**造源工坊流程（定稿，人工点选为主、启发式辅助）**：
输入 URL（+UA/头）→ 抓页 → DOM 树摊开（可折叠，节点显示 tag#id.class + 属性 + 命中预览）→ **人工点选映射角色（主流程）** → 基于点选自动找兄弟重复组扩展为选择器（启发式仅作点选后的自动补全）→ 生成带 TODO 的插件骨架 → 一键送调试器跑五链路逐步绿。

**v0.10 下载管理 + 本地源设计定稿（2026-12-09，用户评审三轮收敛）**：

**核心架构判断：下载缓存 ≠ 本地源——两个机制共用一套落盘格式**：
- 下载缓存：source_id 保持在线源 id，离线读靠 DB `download` 表 chapter→rel_path 映射；
- 本地源：**固定常量 id 900001**（独立于插件 id 体系——高水位只管导入插件 100201+，900001 不参与分配）；
- 「下载器落盘即本地源可读」由目录约定的同构保证（验收用例 2 验证）。

**通道与并发**：
- 图片字节走 `ImageFetcher.fetchBytes`（新增公共入口，v0.10）：与阅读器**同一条通道**——源图片头 + rcp DynamicDns 分流（`fetchImageViaRcp`）兜底 netstack 带头下载；**不复用** ImageFetcher 实例与 cacheDir/imgcache 路径（cacheDir 系统可回收，不能放永久下载）；
- 全局串行队列：同一时刻只下载一章（跨源也串行）；**章内页并发 3**；单页 3 次退避重试（对齐阅读器 processPage）。

**tmp 三态与断点续传**（「中途失败整章回滚删 tmp」与「续传跳过已完成页」互斥，故分三态）：
- 临时目录 `.{chapterId}.tmp`（点前缀 + `.tmp` 后缀双保险），位于作品目录内，对本地源不可见（扫描排除规则见上）；
- **进行中**：tmp 保留，重试跳过已完成页——以 tmp 目录**实际文件**为准（扩展名按实际格式），DB pages_done 只是快速判断，两者不一致以文件为准；
- **成功**：全部页落盘后原子 rename 为正式章节目录；
- **用户取消**：删 DB 记录 + 删 tmp；**失败/暂停/进程被杀**：保留 tmp 供续传；
- **冷启动规则**：DB state=downloading → 转 paused（保留 tmp）；孤儿 tmp（DB 无对应记录）→ 清理；queued 保留自动续跑。

**落盘格式（= 本地源目录约定）**：
```
filesDir/downloads/{作品目录}/
  ├─ {0001 章节名}/{0001.jpg, 0002.png, …}   # 页零填充、扩展名按实际字节嗅探
  │              └─ ComicInfo.xml            # 章级（Series/Title/Number/Manga）
  ├─ ComicInfo.xml                            # 作品级（Series/Writer/Summary/Manga=Unknown）
  └─ cover.jpg                                # 封面尽力下载（失败不阻断）
```
- 作品目录名 = sanitize(标题)（文件系统非法字符过滤），磁盘冲突去重后缀「 (2)」；**DB 存 rel_path 不靠标题推导**（标题会变）；
- 章节目录名 = `pad4(remote_order+1) 章节名`（目录名自然排序 = 章序）；
- 队列状态全在 SQLite 不落盘任何 manifest；下载动作**顺手收藏**（书架空态防「下载了断网却找不到」）。

**长时任务（DATA_TRANSFER，Phase A 就接入，不留 Phase B——否则 Phase A 测下载时一切后台就断，会被误判成实现 bug）**，官方四坑对策：
- 申请：`startBackgroundRunning(context, ['dataTransfer'], wantAgent)`；module.json5 声明 `backgroundModes: ["dataTransfer"]` + `ohos.permission.KEEP_BACKGROUND_RUNNING`；
- **实况窗 + 10 分钟刷新**：进度通知必须为实况窗（`ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW`，typeCode=8）+ `downloadTemplate` 模板，id 用申请长时任务返回的 notificationId；每页 publish 一次进度——防「超 10 分钟无进度被系统取消」；
- **划通知即取消**：`on('continuousTaskCancel')` → 队列整体转 paused（保留 tmp，用户可续）；
- **队列空即释放**：`stopBackgroundRunning`；
- 失败兜底：长时任务被系统取消时前台照常下载；后台挂起 → 页面请求失败 → 章节转 failed 保留 tmp，续传无损。

**DB `download` 表**：`id / chapter_id UNIQUE / manga_id / state(queued|downloading|paused|failed|done) / pages_total / pages_done / manga_dir / rel_path / error / created_at / updated_at`；取消即删行。

**验收用例（5 条闭环契约）**：
1. 下载一章 → 断网 → 书架打开完整读完（Phase B 全链路）；
2. 手工按契约放文件夹进 downloads → 本地源识别打开（Phase C）；
3. 下载中取消 → 重下 → 已完成页不重抓（tmp 续传）；
4. 下载中杀进程 → 冷启动 → 队列自动恢复且已完成页不重抓（DB 持久化 + tmp 保留）；
5. 两个源的同名标题 → 目录不冲突、rel_path 各指各的（去重 + 不靠标题推导）。

**Phase 划分**：A（download 表 + DownloadManager 核心 + 长时任务 + 详情页章节下载入口）→ B（下载队列页 UI + 阅读器离线读）→ C（本地源 900001 + 文件夹/CBZ 扫描）。

**Phase A 实测验收（2026-12-10，模拟器 Mate 90 Pro，源=漫画1234/包子漫画）**：
1. ✅ 用例①（半链路）：详情页点角标 → enqueue → 长时任务申请（notificationId 实号）→ 12 页落盘 `0001 …` 原子 rename → 角标「已下载」→ 长时任务即时释放；顺手收藏生效（书架出现作品）；
2. ⏸ 用例②：Phase C 范围（本地源未实现），届时闭环；
3. ✅ 用例③：下载中再点角标 → 弹窗确认取消 → 删行 + tmp 清理 + **118ms 内释放长时任务**；重下全新抓取正常；**修复实测暴露的 bug**：原实现重试循环不查 cancelFlag，取消后 worker 对已删 tmp 目录空转退避重试 ~2.7s 才释放长时任务——`downloadPageInto` 重试每轮前后 + 抓取后增加取消检查，取消即出；
4. ✅ 用例④：连排 4 章 → 下载中 `aa force-stop` → 冷启动：queued 3 章自动续跑完成、被杀章 DB 转 paused 角标「已暂停」、点角标恢复续传完成（tmp 已有页跳过）；孤儿 tmp 清理逻辑随 init 执行；
5. ✅ 用例⑤：装第二源搜同名标题 → 下载 → 作品目录自动去重 `我的微信连三界 (2)`，rel_path 各指各的；跨源串行队列正常。
- 观察项：漫画160 源有反爬安全验证页（搜索被拦返回空），属插件/站点侧问题非下载器问题；实况窗进度通知在模拟器上正常发布（notificationId 递增实号）。

**Phase B 实测验收（2026-12-10，模拟器 Mate 90 Pro 127.0.0.1:5555，源=包子漫画）**：
1. ✅ 队列页全链路：设置页「下载管理」入口（router_map 注册 downloadQueue）→ 队列页渲染全部记录（活跃态置顶 downloading→queued→paused→failed→done 排序、done 按 created_at 排尾部）；
2. ✅ 实时进度：EVENT_DOWNLOAD_CHANGED 驱动逐页刷新（downloading 行 `N/M` 文案 + 线性进度条，hilog 密集触发 load）；
3. ✅ 删除：done 行「删除」→ 确认弹窗 → 文件删除 + 行消失 + 列表自动刷新，详情页角标同步回「下载」；
4. ✅ 全部暂停：连排 3 章 → 点「全部暂停」→ 3 章全转「已暂停」（downloading 置 cancelFlag 保留 tmp、queued 直接转）→ **591ms 释放长时任务**（hilog `queue paused` → `bg task released`）；
5. ✅ 全部继续：点「全部继续」→ paused 全部转 queued 续跑 → 3 章依序续传完成（tmp 已有页跳过）→ 队列清空自动释放长时任务；
6. ✅ 取消弹窗：排队行「取消」→ 确认弹窗正确弹出（标题/正文/双按钮）；确认后数据层路径与 Phase A 用例③一致（cancelChapter 删行+删 tmp，已实测 118ms 释放）——本次确认点击落地前该章恰好下载完成，未捕获到取消后的 UI 终态，风险低（同一方法 Phase A 已闭环）；
7. ✅ 阅读器离线读：打开已下载章节 → `offline read chapter 555: 11 pages from 我的微信连三界 (2)/0001 …`（file:// 本地页零网络，跳过在线管线）→ 截图确认漫画分镜/对话气泡正常渲染；无下载记录章节回退在线懒加载管线不受影响；
8. ✅ 修复实测暴露 bug：队列 JOIN 查询用了 `m.title`，manga 表实际列名是 `remote_title`；**RDB `querySql` 对非法 SQL 静默返回空结果集不抛异常**，导致队列页恒显「暂无下载任务」且无任何告警——改 `m.remote_title AS manga_title` 后 9 行全部显示。教训：relationalStore 查询列名错误不报错，新查询必须实测对数据；
- 测试技巧沉淀：模拟器上 UITest 点击往返 ~2s，包子源一章仅 5-6s，单行「暂停/取消」常被下载速度抢先——用设备端单 shell 命令串联多步操作消除往返延迟，点固定坐标的「全部暂停/继续」按钮（不随列表重排）最稳。

**Phase B 补丁：队列页聚合卡重构 + 组级 ForEach key 双 Bug（2026-12-10，模拟器实测回归 PASS）**：

队列页 UI 从平铺行改为**按作品聚合卡**（活跃组卡：组头「▸ 作品名 + 动态摘要（`正在下载 X N/M · 共 K 章` / `K 章暂停`）+ 组进度条 + 组级 暂停/继续/✕」，可展开单章明细行内操作；完成后整组降级为已下载组卡；「已下载」页签同构分组展示、行级删除带确认弹窗）。重构中实测暴露两个 bug，根因同源——**组级 ForEach key 设计错误**：

1. **状态冻结 bug**：初版组 key 含 `chapters.length + groupProgress(g)`——「全部暂停」时两者都不变、key 不变，整卡不重渲染，摘要/进度条冻结在暂停前状态；
2. **点击被吞 bug**：key 改纳入各章 state 指纹后又含 pagesDone——活跃下载期间每页事件（~3 页/秒）都使 key 变化 → ArkUI 把整卡当新节点**销毁重建 2-3 次/秒**，组级按钮点击撞上重建窗口被连续吞掉（实测复现连点 2 次均无响应）。

**架构定稿：@Observed 就地合并刷新，ForEach key 全稳定**（`DownloadModels.ets` 的 DownloadTask/DownloadQueueItem 加 @Observed + `DownloadQueuePage.ets` 全文重写）：
- 页面 `load()` 每次事件**就地合并**：章字段逐个拷贝到既有对象（保对象身份 → @ObjectLink 精确刷新，组件零销毁重建）；组聚合字段（summary/progress/hasRunnable/hasPaused）就地重算赋值驱动组头重渲染；章/组增删走 ForEach key diff（`g-{mangaId}` / `dl-{id}` 全稳定，永不换代）；
- 子组件 `ActiveGroupCard`（@ObjectLink group，内含 GroupChapterRow @ObjectLink item）+ `DownloadedGroupCard`：一层观测链无中间转换；展开态从页面级 Set 移入卡片自持 `@State expanded`——卡片不再销毁重建，展开态跨刷新天然保留；
- 展示逻辑收敛为模块级纯函数（stateLabelOf/stateColorOf/rowTitleOf/groupSummaryOf/groupProgressOf/hasRunnableOf/hasPausedOf）——V1 @Component 禁 getter、struct 外函数禁 this 的合规落点。

**重构版全流程回归（模拟器实测，源=包子漫画）**：活跃下载期组级「暂停」**一次点击即生效**（旧版连吞 2 次的复现场景，新版即时「3 章暂停」+ 进度冻结 89%）→ 组级继续（在暂停期完成一章自动移出、下一章接续）→ 展开明细就地刷新（行内 N/M 逐页走字不闪不跳）→ 下载中行行内「暂停」一次生效 → 行内继续 → 全部暂停/继续 → 组级 ✕ 取消弹窗（标题/正文/「保留」「全部取消」双按钮，「保留」关闭后组保留继续下载）→ 全部完成移出队列 → 空队列态（「暂无下载任务」+ 引导文案）→ 已下载页签分组渲染（武炼巅峰 10 章倒序）→ 行级删除确认弹窗（「删除下载」/「取消」「删除」，确认后 10 章→9 章即时消失）。arkts_check 0 错误、build SUCCESS、部署 smoke PASS。

## 3. 架构设计

```
entry/src/main/ets/
├── entryability/EntryAbility.ets   # 应用入口，onCreate 初始化数据库/插件运行时
├── model/                          # 数据模型（对应上游 domain/data 模型的实体）
│   ├── MangaModels.ets             #   Manga/Chapter/Category/HistoryItem + 枚举
│   └── SourceModels.ets            #   SManga/SChapter/ReaderPage/MangasPage（对应上游 source-api）
├── data/                           # 数据层
│   ├── Database.ets                #   RelationalStore 单例 + 建表 DDL（移植自 .sq）
│   └── MangaRepository.ets         #   漫画/章节/历史的 CRUD（文件级导出函数）
├── source/                         # 图源层（对应上游 source-api）
│   ├── CatalogueSource.ets         #   图源抽象基类（契约方法 + 筛选标签体系）
│   ├── HttpHelper.ets              #   网络封装（@ohos.net.http，重试/节流）
│   └── SourceManager.ets           #   图源注册中心（内置源已清空，v0.6 起全源插件化）
├── plugin/                         # JS 插件体系（v0.4 沙箱运行时；v0.6 全源插件化；v0.7 仓库分发；v0.9.6 token 安全）
│   ├── JSPluginHost.ets            #   隐藏 Web 组件（沙箱宿主，加载 rawfile plugin/runtime.html）
│   ├── JSRuntimeHub.ets            #   运行时中枢：loadPlugin/invoke/桥（http/prefs/图片 rcp）
│   ├── JSPluginSourceAdapter.ets   #   插件 → CatalogueSource 适配器（失败态/懒解析）
│   ├── PluginManager.ets           #   导入/仓库安装/更新/删除 + 沙箱试装校验（meta.id 认领链）
│   ├── PluginRepoService.ets       #   仓库索引拉取 + https 强制 + SHA-256 完整性校验
│   ├── PluginRepoStore.ets         #   仓库地址持久化
│   ├── ImportedPluginStore.ets     #   导入插件 registry + 脚本落盘
│   ├── PluginPrefsStore.ets        #   插件偏好隔离持久化（token 归属）
│   ├── WebNavChannel.ets           #   CF 挑战 Web 导航回退通道
│   └── SourcePrefsSheet.ets        #   源设置弹层（prefsSchema 驱动渲染）
├── common/                         # 公共工具：EventBus / DateUtils / BackupService（JSON v1 备份）/
│                                   #   DebugLogHub（调试日志）/ ImageFetcher / HttpResolve（rcp 分流规则）/
│                                   #   BreakpointManager（多设备断点）/ Toast / RecentSourceStore
├── components/
│   ├── MangaCard.ets               #   封面卡片（书架/探索网格共用）
│   ├── Glass.ets                   #   玻璃拟态容器
│   └── Skeleton.ets                #   骨架屏
└── pages/                          # Index（Navigation+Tabs）/ LibraryPage / BrowsePage /
                                    #   HistoryPage / SettingsPage / SourceManagePage（图源/插件/迁移三子页）/
                                    #   SourceBrowsePage / MangaDetailPage / ReaderScreen /
                                    #   PluginRepoPage / DebugConsolePage
```

**导航方案**：`Navigation(NavPathStack)` + 系统路由表（`resources/base/profile/router_map.json` + `module.json5` 的 `routerMap` 字段）。主页通过 `@Provide('navPathStack')` 向 Tab 子页共享栈；详情页作为 NavDestination 从 `onReady` 的 `NavDestinationContext` 取栈。

**状态管理**：全局统一 V1（`@Component` + `@State/@Consume/@Prop`），不用 V2，避免混用。

## 4. 数据库 Schema（与上游对照）

`Database.ets` 中的 DDL 移植自上游 `data/src/main/sqldelight/tachiyomi/data/*.sq`：

| 表 | 上游文件 | 差异说明 |
|---|---|---|
| manga | manga.sq | 去掉 SQLDelight 适配器类型（Instant/List/JsonObject→INTEGER/TEXT）；`remote_memo` 等列暂缓 |
| chapter | chapter.sq | 同上 |
| category | category.sq | ⚠️ 上游列名 `order` 是 SQL 关键字，改名 `sort_order` |
| manga_category | manga_category.sq | 原样 |
| history | history.sq | 原样 |
| source | source.sq | 暂未建（无多源管理时不需要） |

备份兼容性提示：将来做 Mihon `.tachibk` 备份导入时，按此列名映射还原即可。

## 5. 进度看板

### ✅ 已完成（2026-12-03，v0.1 骨架）
- [x] 工程脚手架（devecocli create，API 26）
- [x] 数据库六表 Schema + RelationalStore 单例封装
- [x] source-api 契约层（SManga/SChapter/ReaderPage/MangasPage + CatalogueSource 抽象基类）
- [x] 内置演示图源 DemoSource（30 部示例漫画/搜索/详情/12 级章节，纯离线）
- [x] 四 Tab 主页骨架：书架（收藏网格）/ 探索（源选择+搜索+分页）/ 历史 / 我的
- [x] 漫画详情页：详情初始化、章节同步入库、收藏切换（事件总线通知书架刷新）、章节排序切换
- [x] 深色模式颜色资源（base/dark 双份 color.json）
- [x] `devecocli build` 构建通过

### ✅ 已完成（2026-12-04，v0.2 阅读器）
- [x] 阅读器 ReaderScreen（NavDestination）：**纵向滚动（webtoon，List）** 与 **横向翻页（paged，Swiper）** 双模式
- [x] 阅读模式持久化：`PersistentStorage.persistProp('readerMode')` + `@StorageLink`
- [x] 阅读副作用链路：开章标记已读（user_read）→ 翻页写进度（user_last_page_read）→ 退出/切章累加时长（history.read_duration upsert）
- [x] 历史页写入闭环：阅读产生 history 记录 → 事件总线 `EVENT_HISTORY_CHANGED` → 历史页/详情页自动刷新
- [x] 详情页「开始阅读」：定位第一个未读章节；章节行点击直读该章
- [x] 阅读菜单栏：点击呼出/隐藏（书名/章节名/页码指示/上一章/模式切换/下一章）
- [x] 数据层新增：getChapterById / chapterToSChapter / markChapterRead / updateLastPageRead / upsertHistory / getFirstUnreadChapter / getAdjacentChapter

### ✅ 已完成（2026-12-04，v0.3 真实网络图源）
- [x] **MangaDex 图源**（`source/MangaDexSource.ets`，id 100002）：热门/最新/搜索列表、详情（含作者）、章节列表（zh/zh-hk/en 过滤）、at-home 页面列表；纯 JSON API，**无需 HTML 解析**
- [x] SourceManager 注册 MangaDexSource（探索页源切换 chips 出现两个源）
- [x] 网络失败 UI 反馈：探索页列表加载/翻页失败 toast；详情页加载失败 toast；阅读器页面加载失败 toast
- [x] 阅读器空页面错误态：`errorBuilder`（错误文案 + 重试按钮，重试重拉 `fetchPageList`）
- [x] 设置页图源数动态化（`SourceManager.getSources().length`，不再硬编码）
- [x] `arkts_check`（仅 SDK 误报）+ `devecocli build` 构建通过

**真机验证结论（2026-12-04 晚）**：
- ✅ **MangaDex 真机基本可用**：UA 改为中性 `Mohen/0.3 (HarmonyOS)` 后列表/详情/阅读器图片全部正常（之前伪装 Chrome UA 被 302 到 JS 挑战页）
- ✅ MangaDex 列表加 `availableTranslatedLanguage[]=zh/zh-hk/en` 过滤：修复「热门榜大作因版权下架中英章节、点开章节目录为 0」的问题（榜首 Solo Leveling 32 万关注但 en/zh 章节已删）
- ⚠️ MangaDex 到 45.129.229.x 的链路丢包严重，偶发 `2300016 HTTP2 framing layer` 错误（HttpHelper 待加重试）
- ❌ **拷贝漫画源（CopyMangaSource，id 100003）已写完但真机被阻断**：api.2025copy.com 的 CDN 按 TLS 指纹过滤，openssl/curl/netstack 直连均被 RST（App 内报 `2300999 Internal error`），仅浏览器/OkHttp（Mihon）可通。待办：改走 WebView fetch 通道或调研 rcp
- [x] HttpHelper 增加 hilog 错误日志（`MohenHttp` tag，含错误码/URL）——本轮排障的关键工具

### ✅ 已完成（2026-12-04，v0.3.1 HttpHelper 自动重试）
- [x] **HttpHelper 网络层自动重试**：`getString` 内部对 `req.request` 抛出的网络层错误（2300016 HTTP2 framing / 超时 / 2300999 等）最多重试 2 次，退避 600ms/1200ms 递增；每次尝试独立的 HttpRequest 即用即毁（`requestOnce` + finally destroy）
- [x] 非 2xx 应答**不重试**直接抛（服务器已应答，重试只会触发限频）；重试与最终失败均打 hilog warn/error
- [x] `arkts_check` + `devecocli build` 通过（仅既有 toast WARN）

### ✅ 已完成（2026-12-04，v0.3.2 漫画160 图源 + 图片防盗链通用方案）
- [x] **新源调研（mangabz 放弃 / mh160 入选）**：mangabz.com（Cloudflare）PC 可过但 DNS 污染（系统解析→假 IP 31.13.70.33，真机 netstack 无自定义 DNS，弃）；yymanhua SNI 阻断弃；批量候选实测 www.mh160mh.com 直连可用且最轻量（首页 64KB）→ 拟定目标
- [x] **漫画160 源（Manga160Source，id 100004，真机全链路验证通过）**：
  - 调研路径：keiyoushi 扩展 APK（~112KB）jadx 反编译（`--show-bad-code --comments-level debug` 才能拿到被跳过的方法 dump）→ `d0.java` 基类全部解析规则 + 站点 HTML 实测交叉验证
  - 站点结构（晴天 CMS/qTcms 模板）：人气 `m./kanmanhua/zaixian_hit.html`、最新 `zaixian_recent.html`（.itemBox 列表，单页）；详情/章节 `www./kanmanhua/{id}/`（mh-chapter-list-ol 容器，最新在前→入库反转升序）；正文 `www./kanmanhua/{mid}/{cid}.html` → `qTcms_S_m_murl_e` = base64(`$qingtiandy$` 分隔路径)，CDN 按 `qTcms_S_p_id` 选（>542724 取 CDNS[pid%5]，否则 mhpic6）
  - 真机验证：列表（50 部含封面）→ 斗罗大陆详情 → 开始阅读 → 正文图片渲染 → 页码 1/26，全链路 PASS（截图 `.verify/mh160/`）
  - 已知限制：搜索接口 `statics/searchelxt1e1.aspx` 被 Cloudflare 挑战拦截（403，www/m 两域同），待接 WebView 通道；旧章节（p_id≤542724）走 mhpic6 可能部分失效未测
- [x] **图片防盗链通用方案（ImageFetcher + getImageHeaders）**：
  - 背景：mh160 正文图（mhpic*.tgmhfc.uk）无 Referer 一律 404 且校验 Referer 值；封面（p.miyeye.cn）无 Referer 一律 403——ArkUI `Image` 组件无法带请求头
  - 方案：`CatalogueSource.getImageHeaders()` 默认空（直连源零影响）；`common/ImageFetcher` 带头下载到 `cacheDir/imgcache/`（FNV 双哈希文件名，并发去重，命中缓存跳过）；UI 层（Browse/Detail/Library/History 封面 + Reader 正文 4 并发预取整章）非空头时解析为 file:// 再显示
  - 对应 Mihon 的 Coil + source headersBuilder 机制；MangaDex/CopyManga 等无头源完全不走下载路径
  - 附带：HistoryItem/getHistory 增加 source_id 字段（封面解析需要按源带头）
- [x] `arkts_check` + `devecocli build` 通过；`getContext(this)` 已弃用 → 改 `this.getUIContext().getHostContext()`

### 🚧 进行中（v0.4：JS 插件图源运行时）
- [x] **WebView 通道 PoC（三轮真机实验，2026-12-04）**：
  - ✅ **桥全链路验证通过**：隐藏 Web 组件 + `javaScriptProxy`（`mohenBridge.onResult(callId, result)`）+ `runJavaScript` 注入 + 页内 `fetch`，单次往返约 400-600ms——JS 插件运行时的技术底座成立（`plugin/WebBridge.ets`）
  - ✅ 中性 UA 下 WebView 加载 api.mangadex.org + 同源 fetch('/ping') 返回 pong（`WebOK body=pong`）
  - ⚠️ ArkWeb 默认 UA 是浏览器 UA，访问 MangaDex 被 302 到 `/edge/challenge` Bot 挑战页——与 HttpHelper 同坑，`onControllerAttached` 里 `setCustomUserAgent` 解决
  - ❌ ArkWeb 加载 api.2025copy.com 主文档 ERR_CONNECTION_RESET——实锤 **ArkWeb 网络传输层走 netstack**，对 TLS 指纹过滤型站点无效
- [x] **拷贝漫画通道结案（2026-12-04 晚，真机验证通过）**：
  - 调查链：四通道（netstack/ArkWeb/rcp）全灭 → 启动纯 JS TLS 伪造 → PC 建 Python ClientHello 试验台（`Temp/deveco/tls_probe*.py`）→ **查 keiyoushi index.json 发现 Mihon 扩展根本不用 2025copy.com**（homeUrl=www.mangacopy.com，mirrors=copy4000/copy5000/copy20/copymanga.fun）→ 实测 **api.copy4000.com / api.copy5000.com 无指纹过滤**（PC openssl 直连 TLS1.3 通过）
  - 修复：`CopyMangaSource` 切镜像 `api.copy4000.com`（备 `api.copy5000.com`），`cpGet()` 带镜像轮换 + 成功固化下标
  - 真机验证：rcp 打 copy4000 排行接口 `200 请求成功`；用户 UI 验证列表/详情可显示，但章节列表空
- [x] **拷贝漫画 210 风控破解（2026-12-04，version 头升级）**：
  - 症状：列表/详情可显示，章节接口 `code:210`「請到官網更新最新APP...您或您身邊的人曾經下載過破解版本...等待1小時限制會自動解除」
  - 根因：**version 头过旧**。`2023.08.14` 是老 CopyMangaJava 时代的值，被判「破解版」
  - 破案方法：下载 keiyoushi 扩展 APK（tachiyomi-zh.kaobeimanhua-v1.6.1.apk，112KB）→ jadx 反编译（DevEco JBR 提供 JDK25）→ `z0.java:187` 实锤：`headersBuilder().set("platform","1").set("version","2026.10.16").build()`——**正确 version 头是 `2026.10.16`**（日期式递增，非 App 版本号 3.1.1）
  - 官方 App（copymanga.release_20261110_3.1.1.apk，105MB）是 Flutter 壳（libapp.so Dart AOT），里面没有明文 version 头——**别从官方 App 找，直接反编译 keiyoushi 扩展最快**
  - 210 风控特性：按 IP 标记（PC 打错误 version/无 UA 的请求会把整个出口 IP 拉入「1 小时」限制）；ranks 宽松仍 200，comic2/chapters 严格 210；copy4000/copy5000 后端共享风控状态
  - 修复：`cpHeaders()` version 改 `2026.10.16`；待 IP 解封后复测全链路
  - **二次修复（同日）**：version 修复版真机仍「章节空」→ 排查发现 WebBridge PoC 残留 rcp 测试用旧 version 打 ranks，每次 App 启动自动把 IP 重新标记 → 清理 `Index.ets` 的 WebViewHost/pocResult 临时 UI + `WebBridge.ets` 删 rcp 测试（保留桥骨架供 v0.4），产物 abc 验证无 `2023.08.14` 残留
  - 结论：**2025copy.com 只是被指纹墙保护的新域名；遇到「某站连不上」先查上游扩展的真实 baseUrl，再对抗指纹**
### ✅ 已完成（2026-12-04，v0.4 JS 插件图源运行时——真机全链路验证通过）
- [x] **JS 插件运行时落地（方案 A：Web 组件沙箱）**：
  - `rawfile/plugin/runtime.html` 沙箱 shim（`__mohenHost.invoke`/`mochen.http`/`mochen.log`）+ `rawfile/plugin/jiuling.js` 九零漫画插件（fetchPopularLatest/fetchSearch/fetchMangaDetails/fetchChapterList/fetchPageList/fetchPageImage 六方法）
  - `plugin/JSRuntimeHub.ets` 中枢：callId 信封 `{ok,data}`、120s 超时、cookie jar（原生 http 共享）、`javaScriptProxy` 桥往返 ~5-10ms（不含网络）
  - `plugin/JSPluginHost.ets` 宿主：**双 Web 结构**——沙箱 Web（1x1 加载 runtime.html）+ 导航 Web（360x640 透明，供 CF 挑战用）
  - `plugin/JSPluginSourceAdapter.ets` 适配器实现 CatalogueSource；`plugin/PluginManager.ets` 清单挂载（id 100101）
  - Index.ets 挂载 JSPluginHost（Stack Bottom 对齐，随首页常驻）
- [x] **阅读器懒加载改造（Mihon 式，解决整章预取卡死 30-60s+）**：
  - 旧版 `fetchPageList` 整章逐页解析阻塞且退出不取消（叠加 74 请求）→ 改为 fetchPageList 秒回页结构（只抓首个 m. 页拿 `#k_total`+首图），管线逐页「懒解析→下载→刷新」
  - `SourceModels.ets`：`@Observed ReaderPage` + `PageState` 枚举（QUEUE/LOADING/READY/ERROR）+ `state` 字段
  - `CatalogueSource.ets`：新增非抽象 `fetchPageImageUrl(chapter, page)` 默认返回 `page.imageUrl`（内置源零影响）
  - `ReaderScreen.ets`：PAGE_CONCURRENCY=4 管线 + disposed/pipelineSeq 双守卫（退出/切章中止）+ `ReaderPageItem` 子组件（@ObjectLink 逐页重渲染）+ 失败自动重试 3 次（800ms×n 退避）+ 点击重试 + `.interpolation(ImageInterpolation.High)` 超分
- [x] **WebNavChannel（Cloudflare Managed Challenge 回退通道）**：
  - 背景：16:53 时刻 90mh 全站从自定义 403 挑战升级为 CF Managed Challenge（"Just a moment..."，cType managed），原生 http 无法通过
  - `plugin/WebNavChannel.ets`：串行队列；隐藏 Web 真实导航目标 URL，CF 挑战 JS 在 ArkWeb 内执行通过后探测（`document.title + window._cf_chl_opt`，onPageEnd 最多 8 次）→ `encodeURIComponent(outerHTML)` 抽取正文 → `fetchCookieSync` 收 cookie 回灌原生 jar；单请求超时 25s
  - `JSRuntimeHub.execHttp`：`isChallengeBody` 检测（_cf_chl_opt/challenge-platform/403+Just a moment）→ 挑战体自动回退 WebNavChannel
  - 本次手动验证时 CF 已回落为旧版 403 挑战（站点防护动态浮动），通道部署未触发——作为常态化保险留存
- [x] **v0.4 全链路真机验证（手动 uitest 驱动，2026-12-04 晚）**：探索→九零漫画（8s 出真实列表）→详情（标签/简介/131 章）→开始阅读→阅读器多页真实渲染，截图取证（mohen_fixed1/2.jpeg）
- [x] **关键 Bug 修复——fetchPageImage 返回契约不匹配（本轮最深的坑）**：
  - 症状：阅读器仅第 1 页正常（fetchPageList 预解析首图），第 2 页起全部「图片加载失败」；点击重试也无效
  - 根因：jiuling.js `fetchPageImage` 返回**裸字符串 URL**，适配器按 `{imageUrl}` 对象解析 → `doc.imageUrl` 为 undefined → 恒返回 ''——**日志里 78 字节的"成功结果"其实就是真实图片 URL**，被解析层丢弃
  - 定位方法：插桩 `MohenRetry`/`MohenInvoke` hilog（retryPage 入口/processPage 成败/invoke 耗时与长度），一眼看出 `invoke ok in 7ms len=78` + `imageUrl empty` 的矛盾
  - 修复：js 侧统一返回 `{imageUrl}` 对象（空 URL 不写缓存）；适配器侧兼容裸字符串（trimmed.startsWith('"') 分支）
  - 教训：**跨语言桥的返回契约必须有集成验证**（首图走的是另一条路径 fetchPageList 预解析，掩盖了懒解析路径的断裂）；插桩日志比 UI 现象推断可靠得多
- [x] TachiyomiOH（github.com/Twopuding/TachiyomiOH，TachiyomiSY 鸿蒙移植）克隆至 `%TEMP%\deveco\TachiyomiOH` 作参考：无 JS 运行时（每站 ArkTS 原生源）；其 ChapterDownloadService/BackupService(.tachibk JSON)/LibraryUpdateWorkExtension/ReaderMangaImage(超分) 可作 Backlog 实现参考

### ✅ 已完成（2026-12-04，v0.5 离线冲刺：续读/阅读器增强/分类收藏/增量同步/MangaDex 翻页/设置页/图源管理）
**背景**：真机被用户取回，网络/设备依赖项全部搁置；本批为纯离线可完成项，每项独立 build 验证。

- [x] **源清单重构**：删除 DemoSource（文件已删）；SourceManager 顺序改为 [九零(插件), MangaDex, 拷贝漫画, 漫画160]，九零为探索页默认源（真机验证 chips 顺序与默认列表加载正常）
- [x] **拷贝漫画切换 copymanga-copy20 方案**（参考 TachiyomiOH v1.4.80）：弃 kaobeimanhua 头（platform=1 + 日期 version 触发 210「破解版」）；`cpHeaders()` 改 umstring=b4c89ca4104ea9a97750314d791520ac + region=1 + source='' + version=2.3.0 + Windows Chrome UA；`fetchPopularManga` 从 ranks 改 `/api/v3/recs?pos=3200102`（recs 响应 `results.list[].comic` 与 ranks 的 item.comic 同构）——真机 recs 列表已通，**详情章节仍 (0)，待真机继续排查**（copy4000 间歇维护页 + PC IP 被 210 无法辅助）
- [x] **续读跳转**：`loadChapter` 读 `chapter.lastPageRead`，有效（0 < p < 页数）时恢复；webtoon 用 Scroller + List `.onAppear` 时机 `scrollToIndex`（占位高度 560vp 保证恢复位置近似准）、paged 用 Swiper `.index()` 初始页；恢复时 toast「续读第 N 页」
- [x] **页码滑杆**：菜单底部页码文本升级为 `当前页 + Slider(OutSet) + 总页数`；`jumpToPage()` 统一跳页（webtoon scrollToIndex / paged swiperController.changeIndex(i,false)），`onChange` 仅响应 End/Click
- [x] **点击分区翻页（Mihon tap zones）**：内容区 `onClick((event) => onReaderTap(event))`；paged 模式按 `event.windowX` 对比 `display.getDefaultDisplaySync().width` 三分屏——左 1/3 `showPrevious()`、右 1/3 `showNext()`、中间切菜单；webtoon 点击仍切菜单
- [x] **分类/收藏夹**（Repository + 书架 + 详情页三层）：
  - 新增分类 CRUD：`getCategories`/`ensureDefaultCategory`（懒建「默认」）/`insertCategory`（sort_order=max+1）/`renameCategory`/`deleteCategory`（级联清 manga_category，不动漫画）/`getCategoriesForManga`/`setMangaCategories`（覆盖式）；新增事件 `EVENT_CATEGORY_CHANGED`；`setMangaFavorite(false)` 顺带清分类关联
  - 书架页：分类 chips 条（横向滚动，「全部」+ 分类 +「+」新建），点击过滤（`getFavoriteManga(categoryId)` JOIN 过滤）；新建分类用 @CustomDialog 输入弹窗（controller 成员**不初始化**，框架注入）
  - 详情页：「加入书架」改为弹分类选择层（Stack 覆盖层 + Checkbox 多选 + 弹层内即时新建），确认后 setMangaFavorite(true)+setMangaCategories；「已在书架」点击直接移出
- [x] **章节增量同步**：`syncChapters` 从 DO NOTHING 升级为事务式增量——已存在章节 UPDATE 远端元数据（name/scanlator/number/date_upload；user_* 与 remote_order 保留）；上游已移除且**本地未读**的章节删除（已读保留防抽风丢进度，删前清 history 悬空引用）；单事务包 500+ 章；更新 manga.state_chapter_last_update；`throw e` 受 arkts-limited-throw 限制需 `throw new Error(...)`
- [x] **MangaDex feed offset 翻页**：`fetchChapterList` 改循环 `offset += 500` 拉全（`MdChapterListRaw` 补 `total?` 字段判终止；guard 20 页上限 = 1 万章）
- [x] **备份/恢复（JSON，version=1）**：新 `common/BackupService.ets`——导出走 DocumentSavePicker（默认名 mohen-backup-日期.json），导入走 DocumentSelectPicker + `fileIo.statSync(fd)` 定长 + `readSync(fd, buf)` + util.TextDecoder（**readTextSync 只收 path 不收 fd**，fd 读取必须先分配 buffer）；备份内容：分类（按名称关联，跨设备可合并）、收藏漫画全量字段+分类内联、有进度的章节（read/bookmark/lastPageRead）、历史；恢复策略：分类按名 upsert、manga INSERT ON CONFLICT（已有收藏不覆盖 favoriteAt）、章节进度只进不退（max 合并）、历史 max 合并；设置页「备份与恢复」弹层接入（导出/导入/结果 toast）
- [x] **设置页落地 + 图源管理**：
  - Database 补 `source` 表（id + enabled，缺省启用）；`getDisabledSourceIds`/`setSourceEnabled` 入 Repository；新事件 `EVENT_SOURCE_CHANGED`
  - 新页面 `SourceManagePage`（NavDestination，router_map 注册 `sourceManage`）：源列表 + Toggle 启停，即时写库并广播；BrowsePage 监听事件过滤禁用源（选中源被禁用时回落第一个）
  - SettingsPage 重写：图源管理跳转（`pushPathByName` 必须带 param，单参会报 Expected 2-4 arguments）、阅读器设置弹层（默认模式 webtoon/paged，写 AppStorage 即全局生效）、关于弹层；外观主题/下载管理保留占位
- [x] **阅读器增强**（v0.5 第 2 项，见上节）
- [x] **mh160 搜索接入 WebNavChannel（仅代码，待真机验证）**：`fetchSearchManga` 原生 http 先行；403/挑战体（challenge-platform/_cf_chl_opt 探测）时 `WebNavChannel.fetchViaWeb` 隐藏 Web 真实导航回退（挑战引擎内自动通过 + cookie 回灌原生 jar）；通道未挂载（无插件 Web）时抛错，UI 报加载失败——真机上有九零插件即有通道
- 踩坑：本 SDK `Swiper` 构造器是位置参数 `Swiper(controller)` 而非对象字面量；`throw e` 违反 arkts-limited-throw 需包成 `new Error(...)`；@CustomDialog 的 `controller` 成员不初始化（框架注入），初始化为 `new CustomDialogController({})` 反而报 `{}` 不可赋给 CustomDialogControllerOptions

### 🔧 v0.5.1 真机回归修复（网络健壮性）
真机回归发现两类瞬时网络错误会直接打断章节/页面加载，均已修复并真机验证：
- **现象 1**：90mh 源站经 Cloudflare 返回 **502 + Retry-After: 60**（`fetchPageList` 直接抛错 → 阅读器错误页）
- **现象 2**：netstack 抛 **2300999 Internal error / 2300028 Operation timeout**（mochen.http.get reject，此前完全无重试）
- **修复**（jiuling.js `http()`）：状态码重试列表从 403/429/405 扩到 **+502/504**；新增 **网络层异常（reject）退避重试**（3 次，1s/2s/3s）。真机日志实证：`network error retry #1 (2300028)`、`challenge 403 retry #1` 后页面继续 READY
- **诊断补强**：MangaDetailPage/ReaderScreen 的 catch 此前吞错误无日志，现补 `hilog.error`（MohenDetail/MohenReader tag）；syncChapters 抛错保留原始 message
- **调试技巧**：`hdc file recv /data/app/el2/100/database/<bundle>/entry/rdb/*.db` 拉库后用 Python sqlite3 直接查（本次用它定位了「已读徽章 vs 第一个未读」的表面矛盾——实为用户同时在设备上操作）

### 🔧 v0.5.2 真机回归修复（离线优先 + 限流节流）
用户真机走查反馈三类问题，两项修复一项定性：
- **详情页转圈**：`loadDetail` 原来等 `fetchChapterList`（15s 超时 × 4 次重试可达 60s+）才置 `loaded`。改为**离线优先**：先读 DB 缓存章节立即渲染（`loaded=true` 提前），网络刷新拆到 `refreshFromNetwork()` 后台跑，失败 toast 带真实原因（如 `CopyManga API code=210…`）但保留缓存章节
- **90mh 图片 403**：阅读器 4 并发逐页解析图片地址请求过密触发源站限流（403 重试耗尽后该页失败）。jiuling.js 加**全局请求节流**（队列化，≥400ms 间隔），403/挑战退避 700ms→1200ms
- **拷贝漫画 210 定性**：服务端封用户公网 IP（"破解版本"风控，提示 1 小时自动解除），客户端无解；copymanga 章节加载失败现在会在 toast 显示真实原因
- **备份/恢复真机验证通过**（DB 拉取实证：默认分类、收藏+分类关联、7 条进度、15 条历史全部恢复）；**图源管理验证通过**（DB source 表见 MangaDex/漫画160 已被用户禁用，探索页过滤生效）
- 调试技巧补充：RelationalStore 是 WAL 模式，`hdc file recv` 拉库必须连 `-wal`/`-shm` 一起拉，只拉主文件会看到"空库"假象

### 🔧 v0.5.3 拷贝漫画 210 根因修复（copymanga-copy20 smali 逐字段对齐）
用户质疑「Mihon 同网络能用为何我们不能」→ 反编译 copymanga-copy20 扩展 v1.4.57（repo 自带 smali/ 目录，无需 jadx）逐字段对照，**发现我们三处指纹错误**：
- **域名错**：copy20 扩展的 API_DOMAINS 是 8 域（默认 index 0 = **api.mangacopy.com**，其余 copymanga.tv/org/info/net/site、xsskc.com、www.copy20.com），**根本不含 copy4000/copy5000**——我们一直撞官方风控最严的主站
- **多余头**：fork 已把 version/region/platform 头**全部注释掉**（其 setVersion 被改为只设固定 PC Chrome UA），我们却在发 version=2.3.0/region=1/platform=3——「PC UA + 官方 App 头」的自相矛盾组合，哪个真实客户端都不长这样
- **缺头**：fork 恒发 `authorization: Token`（空 token 亦发，OkHttp 会 trim 成 `Token`）与 `source: `（空值）
- 端点 query 一并对齐：搜索 platform=1→**2** 且去 format=json；comic2 去 `?platform=3&format=json`；chapters/chapter2 去 platform 参数（fork 全注释了）
- **cpGet 容错重构**：非 JSON（维护页/CDN 拦截）→ 轮换 8 镜像重试；JSON 但 code!==200（210 风控等服务端明确拒绝）→ **直抛真实 message 不轮换**（与 fork 行为一致，避免轮换火上浇油触发更重风控）

### 🔧 v0.5.4 域名族修正（v0.5.3 上线即双源全挂的教训）
- **v0.5.3 部署后九零+拷贝全挂**。诊断：九零 = www.90mh.cc 源站 502 宕机（PC 同 502，插件已 3 次重试，非我方问题，等站方恢复）；拷贝 = v0.5.3 换的国际服 8 域**在大陆全被掐**（PC curl/schannel/openssl 全 RST，GFW+TLS 指纹双墙），设备 netstack 同样进不去
- **PC 批量探测结论（2026-12-07）**：国际服族（mangacopy.com/copymanga.tv/org/info/net/site/xsskc）全部 000；大陆专线族 api.2026copy/2025copy/manga2025/mapi.copy20 也 000（TLS 指纹墙，仅 OkHttp/浏览器放行——这就是「Mihon 能用我们不能」的真正答案：Mihon 默认走 api.2026copy.com，OkHttp 的 BoringSSL 指纹过墙，netstack 是 curl 系进不去）；**唯一 curl/openssl/netstack 全放行的是 mapi.copy2000.site**
- **但 copy2000 严格端点（comic2/chapters）仍 210**（recs 宽松 200）：copy4000/copy2000 共享后端黑名单仍在，且反复探测可能续期；openssl 指纹交叉验证同样是 210 → **黑名单是 IP 级而非 TLS 指纹级**
- **修复**：CP_API_MIRRORS 改为 `['https://mapi.copy2000.site', 'https://www.copy20.com', 'https://api.mangacopy.com']`（copy2000 唯一可达故首选，后两个兜底）；头方案（v1.4.57 四头）与端点对齐保持不变
- **复验纪律**：对 copy2000 严格端点保持静默 ≥1 小时（每次 210 可能重置计时器），期间 PC/设备都不打 comic2/chapters，然后单次探测验证黑名单解除再真机复验

### 🚧 进行中（v0.6 插件调试器——代码级完成，待真机验证）
- **目标**：Legado 式书源调试器——选插件源跑通全链路（搜索/推荐→详情→章节→页面→图片），实时流式查看运行时埋点与插件日志，为后续插件导入 UI 铺路（用户指定顺序：调试器→导入）
- **架构**：
  - `common/DebugLogHub.ets`（新建）：中心环形缓冲 800 条（always-on，开页前的日志也在）；`DebugLogEntry(seq/time/level/tag/msg)`，seq 单调序号；每条镜像 hilog（保留 hdc 排查手段）；通过 `LocalEventBus.emit(EVENT_DEBUG_LOG)` 推送 UI
  - `EventBus.ets` 加 `EVENT_DEBUG_LOG = 'debug_log'`
  - `plugin/JSRuntimeHub.ets` 埋点：插件桥 `log()`→D 级；`invokePlugin` 开始（→ 方法名）/完成（← 耗时+结果条数）/超时（E）；`execHttp` GET 状态码+耗时+字节数、非 JSON 容错轮换、CF 挑战转 Web 导航、挑战通过；`loadPlugin` 装载成功/失败
  - `rawfile/plugin/jiuling.js` 成功路径日志：list ok N 条有无下页 / detail ok 标题作者状态 / chapters ok N 章 / pages ok N 页 / image ok（前 90 字符）/ image miss —— 此前只有报错日志，成功链路无输出，调试器无法观察中间步骤
- **调试器页面** `pages/DebugConsolePage.ets`（新建，router_map 注册 `debugConsole`）：
  - 源选择 chips（PluginManager.getSources()）；关键词输入 + 「一键调试」按钮（有关键词走搜索、空走推荐，自动链到首图）；单步按钮（推荐/最新/搜索/详情/章节/页面，缺前置时 log W 提示）
  - 链路状态行（lastManga/lastChapter）；实时日志台（List + Scroller 自动滚底 + 清空）；级别五色（D 灰/I 绿/W 橙/E 红/JS 蓝）+ HH:mm:ss.SSS 时间戳
  - 入口：SourceManagePage 插件源行加「调试」按钮（`instanceof JSPluginSourceAdapter` 判断），pushPathByName 传 sourceId 预选
- **踩坑**：`Text` 没有 `.minWidth()`（TextAttribute 上不存在），最小宽度要用 `.constraintSize({ minWidth })`；arkts_check 对 `@arkts.lang.d.ets` 有 6 条 SDK 误报（interface/Retention/const enum），直接忽略看业务文件的错
- **状态**：build SUCCESS + 已部署真机（Smoke PASS），待用户手测一键调试链与实时日志
- **监控联动**：九零 10:59 已恢复（90mh 200）；拷贝 copy2000 comic2 12:19 仍 210，下次 13:21 探测，解除后通知真机复验

### ✅ 已完成（2026-12-07，v0.6 插件调试器 + 双新源 + 插件导入——真机验证通过）
- **插件调试器**：✅ 用户真机验证通过——图源管理 → 插件源「调试」→ 一键调试链 + 实时日志台（DebugLogHub/DebugConsolePage/JSRuntimeHub 埋点，见前节架构）
- **双新源**：✅ 用户真机验证通过——漫画1234（id 100102）/瓜子漫画（id 100103）全链路可用（搜索→详情→章节→阅读全通过，作为拷贝/九零失联期的替代源）
- **插件导入 UI**（代码级完成，待真机验证）：
  - `plugin/ImportedPluginStore.ets`（新建）：导入插件持久化——`{filesDir}/plugin/registry.json` 记录 `[{file,id,name}]`，脚本存 `{id}_{fileName}.js`；`readTextFromUri`（fd 读取，兼容 picker docs URI）、`sanitizeName`（文件名清洗）；损坏 registry 容错返回空表
  - `PluginManager`：`importPlugin(fileName, code)`——沙箱临时 key 试装 → `meta()` 校验取 name（无 name 报「不是墨痕插件」）→ 顺序分配导入 id（**100201+**，避开内置 1001xx/原生 1000xx）→ `reqHeaders()` 采图片头（失败用默认桌面 UA）→ 落盘 → 正式挂载；`removePlugin(id)`（registry 去项+删文件+摘适配器，沙箱残留无害）；`mountImported`（启动时逐条装载，单条失败不影响其余）；manifest 加 `bundled` 标记（rawfile vs filesDir）
  - `SourceManager.invalidate()`：导入/删除后清缓存重建源列表
  - `SourceManagePage`：底部「导入插件 (.js)」按钮（DocumentViewPicker 选文件 → 导入 → toast + 刷新）；导入插件行加红色「删除」按钮（AlertDialog 确认）；新增 `app.color.danger`
  - 验证路径：导入一个 .js 插件文件 → 源列表出现新源 → 可调试/禁用/删除；重启后仍在（registry 持久化）

### 🔧 v0.6 新源调研与双源接入（拷贝/九零双双失联的应对）
- **背景**：用户报告拷贝漫画在 Mihon 上也不能用了（此前 OkHttp/BoringSSL 指纹可过），九零 502 恢复后升级为 CF managed challenge（403 + `cType:'managed'`，www/m 全站，PC Chrome UA+curl 也被挑战，监控的 200 是探测恰好未触发挑战的误报）——两大源同时进入不可用状态，且九零的挑战是 IP/UA 级无法靠减法头方案绕过
- **调研方法**：api.github.com 直连列 keiyoushi/extensions-source `src/zh` 全 111 个中文源；ghfast.top 代理拉 index.json + 扩展源码；PC curl（≈netstack 指纹）做连通矩阵筛选
- **连通矩阵结论**：**大牌站全被 TLS 指纹墙挡**（mangabz/manhuagui/baozimh/dm5/1kkk/dumanwu/liumanhua/mangabz 全 000，与 copymanga 国际服同款 GFW+指纹双墙）；curl 直通的：漫画1234(m.wmh1234.com)、瓜子漫画(guazimanhua.com)、我爱漫画(woimh)、西皮(hipmh)、MHkami(manshen.mikeno.xyz，要 POST)、杂志迷(zazhimi)、vomic、看漫(kanman)、311s 等
- **选定双源**（keiyoushi 契约 + PC 全链路实测均通过，纯 GET 无 CF）：
  - **漫画1234**（`mh1234.js`，id 100102）：人气 `/category/order/hits`、最新 `addtime`、搜索 `/search/{q}`；列表 `article.comic-card`；详情+章节同页（`#mintWorkTitle`/`.mint-work-info p`/`#mintIntroPanel`/`.mint-chapter-grid a`）；**阅读链特殊**：章节页 302 到 `/go/{token}` → 页面 `replace("https://reader.hqread.cc/r/{token}")` 跳独立阅读器域 → `img.reader-image` data-src 带签名 CDN 图全量带回；日漫覆盖好（海贼王/咒术回战/一拳超人均有）；图片 CDN wmh1234.wszwhg.net curl 200 (506KB webp)
  - **瓜子漫画**（`guazi.js`，id 100103）：`/category.php?sort=hits|update[&keyword=Q]&page=N`；列表 `article.card`；详情 `comic.php?id=X`（`.mobile-comic-title` 系列选择器）；章节 `section.mobile-comic-all-chapters .mobile-chapter-grid a`；阅读页 `section[data-reader-images] img` 绝对地址全量带回；海贼王 2193 章、103 页实测；图片 CDN img.guazicdn.com curl 200；**必须 Windows 桌面 UA**（移动 UA 返回 APP 下载页无图）
  - 共性处理：章节网格文档序均为**最新在前**，插件内 reverse 升序；`第N话` 正则提 chapterNumber；fetchPageList 全量解析图片（无懒解析），fetchPageImage 回缓存；300ms 节流 + 5xx/网络错误退避重试
- **注册**：PluginManager 清单加 ENTRY_MH1234/ENTRY_GUAZI（imageHeaders 各带桌面 UA+Referer），SourceManager/调试器/图源管理自动可见
- **状态**：build SUCCESS + 已部署真机（Smoke PASS），待用户用 v0.6 调试器跑「一键调试」验证双源全链路
- **九零遗留**：CF managed challenge 无法靠请求头绕过（需 JS 引擎过挑战，WebNavChannel 理论可过但未验证）；保持插件代码不动，等 CF 策略放松或后续接 Web 通道实测；拷贝漫画等 13:21 监控探测

### ✅ 已完成（2026-12-07，v0.6 全源插件化改造——所有内置源清空，源皆插件）
- **背景**：用户决策——删除全部内置图源，4 个可用源（漫画1234/瓜子/MangaDex/漫画160）全部做成独立 .js 插件文件交付，用户经「导入插件 (.js)」装回，验证「应用只是壳、图源皆插件」闭环（对齐 Mihon/Legado 理念）
- **双原生源插件化**（参照原生 .ets 实现全量移植，两个新 .js 已入 `plugins-dist/`）：
  - **mangadex.js**：MangaDexSource 移植（纯 JSON API，无需鉴权）——列表 `/manga?limit=20&offset&order[followedCount|latestUploadedChapter|relevance]=desc`；详情 `/manga/{id}?includes[]=cover_art&includes[]=author`（relationship 取封面/作者）；章节 `/manga/{id}/feed?limit=500&offset` 循环翻页拉全（guard 20 页）+ zh/zh-hk/en 语言过滤 + externalUrl 过滤；页面 `/at-home/server/{id}` → baseUrl + data|dataSaver；封面 `uploads.mangadex.org/covers/{id}/{file}.256.jpg`；状态映射 ongoing=1/completed=2/hiatus=6/cancelled·rejected=5
  - **mh160.js**：Manga160Source 移植（晴天CMS/qTcms 模板，正则解析）——人气/最新 `m.mh160mh.com/kanmanhua/zaixian_hit|recent.html` 解析 `.itemBox`（单页）；搜索 `www/statics/searchelxt1e1.aspx`（CF 挑战由宿主 `execHttp` 自动转 WebNavChannel，插件无感）；详情 `.mh-date-info-name`/`.mh-date-bgpic`/`作者：<em>`/`状态：<em>`/`#workint`；章节 `ul[id^=mh-chapter-list-ol] li a`（最新在前 reverse 升序）；**页面解密**：`qTcms_S_m_murl_e` base64 → `atob`+`Uint8Array`+`TextDecoder` 解 UTF-8 → `$qingtiandy$` 分隔 → `qTcms_S_p_id>542724` 取 `CDNS[pid%5]` 否则 mhpic6，`/` 开头走 CDN+逐段 `encodePath`，否则 `/statics/pic/?p=` 代理；`+http` 前缀识别下架章；reqHeaders 带 UA+Referer（防盗链关键，导入时采集为图片头）
  - 共性：300ms 节流队列 + 403/429/5xx/网络错误退避重试 3 次；fetchPageList 全量解析图片、fetchPageImage 回缓存
- **注册清空**：
  - `PluginManager.entries` 清空（删除 ENTRY_JIULING/ENTRY_MH1234/ENTRY_GUAZI 常量），`mount()` 的 rawfile 分支保留但无调用方
  - `SourceManager.getSources()` 改为只返回 `PluginManager.getSources()`；MangaDex/CopyManga/Manga160 原生源不再 new（.ets 源文件保留作参照实现，仅源内互引无外部依赖）
  - rawfile/plugin 下 5 个 .js（jiuling/mh1234/guazi/mangadex/mh160）移出至 `E:\HW\Mohen\plugins-dist\`（交付目录），rawfile 仅留 `runtime.html` 沙箱运行时
- **交付**：hdc file send 推 5 个插件到设备 `/storage/media/100/local/files/Docs/` 根目录（**坑：shell 不能 mkdir Docs 子目录（Permission denied），但可直接写根目录**）；用户在 图源管理 →「导入插件 (.js)」→ 文件选择器 Docs 下选 .js 导入
- **验证路径**：依次导入 mh1234/guazi/mangadex/mh160 四个 .js → 源列表出现 4 源（id 100201~100204 顺序分配）→ 各源「调试」一键链验证；jiuling.js 可选导入（站点 CF 挑战，预期调试链失败属正常）
- **影响面**：收藏/历史里旧 sourceId（100002/100003/100004/100101~100103）的 getSourceById 返回 null 已有安全处理（显示占位不崩）；导入后源 id 变为 100201+，旧收藏不会自动挂到新源（预期内，等价于换装扩展）
- **状态**：✅ 用户真机验证通过（2026-12-07）——4 个可用源（漫画1234/瓜子/MangaDex/漫画160）经「导入插件」全部装回，各源调试链/浏览/阅读正常，「应用只是壳、图源皆插件」闭环打通；build SUCCESS + Smoke PASS；零源启动日志干净（runtime booted/ready，无装载报错）；arkts_check 干净

### ✅ 已完成（2026-12-07，v0.7 插件仓库——Gitee 分发，在线安装/更新）
- **背景**：用户决策——仓库用于分发，托管选 Gitee（国内直连可达，零服务器运维）；实现 Mihon ExtensionRepositories/BrowseExtension 对等能力
- **新增文件**：
  - `plugin/PluginRepoStore.ets`：仓库地址持久化（`{filesDir}/plugin/repos.json`，增删去重，http(s):// 校验）
  - `plugin/PluginRepoService.ets`：索引模型（`RepoIndex`/`RepoPluginEntry` 严格解析，坏条目跳过）+ `fetchIndex`/`fetchPluginCode`（复用 HttpHelper 重试）；**地址规则**：以 `.json` 结尾=index 直链（文件取其目录），否则追加 `/index.json`——Gitee raw 目录/GitHub 代理前缀/自建静态目录通吃
  - `pages/PluginRepoPage.ets`：仓库增删（AlertDialog 确认）+ 刷新（单仓库失败不拖垮其余）+ 分仓库插件列表（名称/版本/语言/源名/18+ 标记）+ 安装/更新/已最新状态按钮
- **改造**：
  - `ImportedPluginRecord` 扩展 `repoUrl`/`repoId`/`version` 字段（旧 registry 兼容，缺省 ''/0）
  - `PluginManager`：抽 `validateInSandbox`（meta+reqHeaders 采集）与 `mountNewAdapter`；新增 `installFromRepo`——**三级匹配**：① 同仓库+同插件 id → 原位更新（id 不变收藏/进度不脱链：覆盖脚本文件 + `JSRuntimeHub.loadPlugin` 同 key 重挂（runtime `plugins[pid]=inst` 支持覆盖）+ `adapter.updateMeta` 刷名称/图片头 + 记录新版本）② 本地导入（无仓库绑定）且 meta 名称相同 → **认领**绑定仓库原位更新（旧 4 源平滑迁移）③ 全新安装（100201+ 顺序 id + 仓库元数据）；另加 `getRecords`/`getRepos`/`addRepo`/`removeRepo` 门面（页面不碰 context）
  - `JSPluginSourceAdapter.updateMeta(name, imageHeaders)`：仓库更新后刷新展示名与图片头
  - `SourceManagePage` 底部加「插件仓库」入口按钮；`router_map` 注册 `pluginRepo`
- **索引格式**（keiyoushi 裁剪版，`version` 整数递增驱动更新检测，`nsfw` 标记）：
  `{ "name": "墨痕官方插件库", "plugins": [ { "id": "mh1234", "name": "漫画1234", "version": 1, "lang": "zh", "file": "plugins/mh1234.js", "nsfw": false, "sources": [{...}] } ] }`
- **仓库内容**：本地 `E:\HW\Mohen\mohen-plugins\`（index.json + plugins/5 个 .js + README 含 Gitee 发布指引）；发布后 App 端添加 `https://gitee.com/<user>/mohen-plugins/raw/master/` 即用
- **真机测试通道**：PC `python -m http.server 8000`（serve mohen-plugins）+ `hdc fport tcp:8000 tcp:8000`（设备 127.0.0.1:8000 → PC，绕开无管理员权限加不了的防火墙 Public 入站规则）；App 添加仓库 `http://127.0.0.1:8000`
- **正式发布（Gitee）**：仓库已上线 **https://gitee.com/constantine1/mohen-plugins**（API 建仓 + git 推送，凭据走 Windows credential manager `cmdkey /generic:git:https://gitee.com`，令牌不落盘代码目录）；App 端仓库地址 = `https://gitee.com/constantine1/mohen-plugins/raw/master/`（**注意：必须带 `/raw/master/`，填仓库主页地址会 404**——索引规则是"地址 + index.json"）；raw 为 302 → CDN（@ohos.net.http 自动跟随，PC curl 需 -L）
- **发布踩坑（Gitee 风控两连）**：
  1. 新账号建仓**强制私有**：`private=false` 参数被忽略，PATCH 转公开报「帐号安全评级较低，发布公开内容前请完成 2FA 或绑定第三方帐号（QQ/微信/GitHub 等）」——用户绑定后 PATCH（**必带 name 参数**，否则报 name is missing）成功转公开
  2. Gitee API 用户名与登录名可能不一致（输入 Constantine，API 实际 login=constantine1，仓库路径以 API 返回为准）
- **状态**：build SUCCESS + 已部署真机（Smoke PASS）；arkts_check 干净（修 1 处：`object[]` 不能 typeof 收窄 string，改 `Object[]`）；待用户真机验证仓库流（添加仓库→列表→安装/更新→认领旧 4 源）

### ✅ 已完成（2026-12-07，v0.7.1 智能地址识别——仓库主页地址直接可用，真机验证通过）
- **背景**：用户在 App 里填了仓库**主页**地址（`https://gitee.com/constantine1/mohen-plugins`），v0.7 规则「地址 + /index.json」→ Gitee 仓库页 HTML 被当索引解析失败（404/解析空）。要求：填主页、raw 目录、.json 直链都要能用
- **实现**（`PluginRepoService.ets`）：
  - `indexCandidates(url)` 生成候选探测序列：`.json` 结尾 → 直链本身；`gitee.com|github.com/{owner}/{repo}`（含 `.git` 后缀）→ 依次 `{raw}/master/`、`{raw}/main/`、主页 `+/index.json`；其余 → `url + /index.json`
  - `fetchIndex` 依序探测候选，**首个 200 且解析成功者固化 `baseUrl`**（index 直链取其目录；主页命中时 baseUrl 取探测成功的完整前缀，插件文件相对它取）
  - `fetchPluginCode(baseUrl, file)`：插件文件一律相对固化后的 baseUrl 拉取
- **效果**：用户填仓库主页即可；Gitee raw 302→CDN 系统自动跟随
- **真机验证**：✅ 用户确认「成功加载了」（主页地址 → 列表 5 插件全部可见）

### ✅ 已完成（2026-12-07，v0.7.2 仓库改名 + Keiyoushi 可达源批次移植——4 新插件入仓）
- **仓库改名**：`index.json` name「墨痕官方插件库」→「**墨痕插件库**」（用户版权顾虑：不称官方，当中性普通插件库）
- **移植方法沉淀**（每源固定流程）：① ghfast.top 拉 keiyoushi `.kt` 源码读契约（端点/UA/选择器）→ ② PC curl 全链路实测（列表/搜索/详情/章节/页图逐端点验证）→ ③ 按 .kt 语义写 ES5 插件（节流 300ms + 退避重试 3 次 + fetchPageList 全量带回图片）→ ④ node --check + 入 index.json + push Gitee
- **copymanga.js**（拷贝漫画，200003）：从原生 CopyMangaSource.ets 移植；三镜像轮换（mapi.copy2000.site / www.copy20.com / api.mangacopy.com）+ 尝试上限镜像数×2 + 非 JSON 轮换 / `code!==200` 直抛真实 message 不轮换；cpApiHeaders 四头（Chrome113 UA / umstring / source空 / authorization: Token）；chapters `limit=500` 翻页拉全 + words[] 重排；**当前 copy2000 系处于 IP 黑名单（210），待解封后真机复验**
- **woimh.js**（我爱漫画，200005）：⚠️ 站点已改版，`.kt` 选择器全灭（`#rankList_2`/`p.detail-main-info-title`/`a.chapteritem` 0 命中）——全部按实测新版结构重写：列表 `div.mh-item`（封面为 `p.mh-cover` 的 background-image）、人气 `/rank` 单页按 url 去重、最新 `/booklist?last=1&page=N` 翻页链接判停、详情 `h1` + meta description「漫画简介：」截取、章节 `#detail-list-select a`、页图 `img` src 匹配 `/book/{bid}/{cid}/` 且 http→https
- **zazhimi.js**（杂志迷，200006）：API `android2026.zazhimi.net/api` + 专用 UA `ZaZhiMi_6.0.0`（浏览器 UA 被拒）；一期杂志=一部作品单章，`show.php?a=` 一次带回整本页图（实测 195 页）；**图片 URL 含空格/非 ASCII，必须逐路径段 encodeURIComponent**；搜索结果无封面用 magDate 目录拼 `aazzmpic-l` 缩略图兜底；index/search 的 `p` 参数翻页实测有效（20/10 条每页）
- **kanman.js**（看漫画，200007）：列表 API `getsortlist`（click/date，size=48）；**响应 `total_page` 不可靠**（首页报 1 但第 2/3 页仍有内容）——沿用 .kt「4 个 API 页捆一 app 页掩下架空洞，整捆全空判停」简化版；搜索逐页拉全（关键词列表首空页即止，上限 30 页）；详情走桌面页 `og:novel:*` meta（移动 API 不含付费章节）；章节 `#j_chapter_list li.item`（`lock` class → 🔒 前缀）；页图 `getchapterinfov2`（图片 URL 带 auth_key 签名 1 小时有效）
- **vomic 评估后缓做**：SignInterceptor 签名本身可移植（纯 rotate/xor 位运算），但**章节接口必须登录**（邮箱/密码 POST → Bearer token，401 时 re-login），沙箱仅有 GET 且无 prefs——列入 v0.8（`mochen.http.post` + prefs 一起解锁）
- **发布**：commit `ca08fbb` 推 Gitee；raw 实测 4 个新 js 全 200，index.json 含 9 插件（mh1234/guazi/mangadex/mh160/jiuling/copymanga/woimh/zazhimi/kanman）；同步备份至 `E:\HW\Mohen\plugins-dist\`
- **待真机验证**：App 插件仓库刷新 → 新 4 插件安装 → 各源「调试」跑通（copymanga 预期 210，woimh/zazhimi/kanman 应全通）
- **真机确认**：✅ 用户验证「新装插件没问题没有报错」（2026-12-07）

### ✅ 已完成（2026-12-07，v0.7.3 工程规范化 + 多设备适配 Phase 1——用户 4 项反馈全部落地）
- **工程 git 化**（反馈 1）：主仓库 `git init -b master`，首次提交 `490d3a4`（78 文件）；`.gitignore` 排除 `**/oh_modules`、`/.verify`、嵌套独立仓 `/mohen-plugins`、**签名口令载体 `/build-profile.json5`**（另提供 `build-profile.example.json5` 脱敏模板）；Gitee 凭据只存 Windows 凭据管理器，不落盘
- **LICENSE + README**（反馈 2）：根目录 Apache-2.0 LICENSE（"Copyright 2026 the Mohen Authors"）+ README.md（特性/结构/构建/路线图/致谢）
- **版本对齐**（反馈 3）：app.json5 vendor example→**Mohen**、versionName 跟随 DEVLOG（本版 **0.7.3**）；versionCode 方案固化为 `1000000 + minor*100 + patch`（必须 ≥1000000 且单调递增，低于设备已装版本判降级须卸载重装丢数据）
- **多设备适配 Phase 1**（反馈 4，手机/平板竖横屏/PC 自由窗口）：
  - `common/BreakpointManager.ets`：`UIContext.getMediaQuery().matchMediaSync('(min-width: 600vp / 840vp)')` 懒初始化单例（mediaquery 依赖 UI 上下文，不能在 UIAbility 里启动），sm<600vp / md 600-840 / lg≥840（官方推荐档位）；组件 aboutToAppear register / aboutToDisappear unregister，register 即回 fire 一次当前档
  - 网格自适应：书架/探索 Grid columnsTemplate 动态化（**sm 3 列 / md 6 列 / lg 8 列**）；MangaCard 本就 aspectRatio(0.72) 宽度自适应，无需改
  - 阅读器限宽：webtoon List 与 paged Swiper 宽度 **sm 100% / md 70% / lg 56%**（外层 Stack alignContent Center 居中；点击分区翻页仍按全屏宽计算不受影响）
  - 内容页限宽 720vp 居中：设置/漫画详情/历史/图源管理/插件仓库/调试台 6 页——利用 **Column 默认 HorizontalAlign.Center / Stack 默认 Center** 的容器居中特性，节点静态 `constraintSize({ maxWidth: 720 })` 即自动居中，**无需断点监听**（手机 720>屏宽完全无感，零回归风险）
  - Phase 2（平板双栏 Navigation Split / PC sidebar 导航重构）待用户平板实测后再议
- **真机部署**：0.7.3(1000703) 原地升级数据保留，Smoke PASS；sm 档行为与 0.7.2 完全一致（3 列网格/全宽阅读/全宽内容页不变）

### ✅ 已完成（2026-12-08，v0.8 哔咔(PicACG)登录源——rcp 静态 DNS + httpPost/prefs 桥 + 源设置 UI）
- **协议侦察**（keiyoushi Picacomic .kt 4 文件 + PC 实测全链路定性）：
  - API host `picaapi.picacomic.com` 必须 **init 分流**：`GET http://68.183.234.72/init`（UA okhttp/3.8.1）→ `addresses[0]`（当前 104.19.53.76，会变），**不可 DNS 解析**（污染 199.16.156.71 / SoftLayer 死链）——设备端唯一路径 = rcp 静态 DNS（域名 SNI + init IP 直连），等价官方 OkHttp ChannelDns
  - 签名：`raw=(path+time+nonce+method+apiKey).toLowerCase()`（path 无前导斜杠含 query），HMAC-SHA256 固定密钥 hexdigest；坏签名返回 200/success 不报错，**验证签名唯一方法 = 真实端点打 400/1004**
  - 固定头 11 项（api-key/app-channel=2/app-version=2.2.1.3.3.4/app-uuid=defaultUuid/app-platform=android/app-build-version=44/UA okhttp/3.8.1/accept vnd.picacomic.com.v1+json/image-quality=original/Content-Type）；登录 `auth/sign-in` → data.token；401/1005 未授权
  - 104.19.53.76 证书 CN=picacomic.com（Let's Encrypt，非 CF edge），HTTP 80 不可用（CF 308 强跳），公共 DNS 全污染
- **原生侧三件套**：
  - `plugin/PluginPrefsStore.ets`：插件偏好持久化（`{filesDir}/plugin/prefs/{pluginKey}.json`，内存缓存+写透盘，get/set/getAll/setAll，PrefsValue=string|number|boolean，键名清洗防穿越）；UI 与沙箱共用同一缓存，保存即生效
  - `JSRuntimeHub.ets`：`httpGet` 加 optsJson、新增 `httpPost`/`prefsGet`/`prefsSet` 桥、`execHttp` 分流（`resolve`→`execHttpViaRcp` rcp 静态 DNS + 会话缓存 Map；否则 netstack + cookie jar + CF 挑战回退仅 GET）、`setAppContext`
  - `runtime.html` 重写：`makeMochen(pid)` 按插件隔离（pid 闭包捕获，异步续体不串扰），`mochen.http.get/post(url,body,headers,opts)` + `mochen.prefs.get/set`，共用 onHttpResult 回传通道
- **源设置 UI**（PluginManager 三门面 + SourceManagePage 弹层）：
  - `PluginManager`：`getPrefsSchema`（invoke 'prefsSchema' 严格解析，无声明返回空表）/`getPrefsValues`/`savePrefsValues`；导出 `PrefField {key,title,type}`
  - `SourceManagePage`：JS 插件条目加「设置」入口 → schema 空提示「暂无可配置项」→ 字段编辑弹层（Stack 遮罩 + password 型 InputType.Password）→ setAll 覆写保存
- **bika.js**（哔咔漫画，meta id=200008，~470 行 ES5）：
  - 内嵌纯 JS SHA-256/HMAC-SHA256（RFC4231 TC1/TC2/空串/真实签名与 python 对拍全 PASS，曾修 padding 多压 4 字节 bug）；init 单飞+prefs channelIp 兜底；登录单飞去重、token 存 prefs；401 清 token 强制重登一次；最新=comics/random hasNextPage=true（跟 .kt）；图片 `{fileServer}/static/{path}`；prefsSchema=[username/password]
  - 沙箱契约新增 `prefsSchema` 方法（UI 渲染源设置）
- **node 全链路模拟验证**（bika_sim.js，自定义 lookup 复刻 rcp 行为 + new Function 装载）：
  - ✅ meta/reqHeaders/prefsSchema 输出正确；✅ 无账号 → 「未配置哔咔账号：请到源管理→哔咔漫画→设置填写用户名和密码」清晰报错；✅ 假账密 → init 分流 104.19.53.76 → rcp 直连 → **签名被服务器接受**（HTTP 400 invalid email or password，与 PC 对拍一致）——JS 层全链路成立
- **发布**：index.json 加 bika 条目（id:"bika"，nsfw:true）→ mohen-plugins 推 Gitee（`afd73f8`）→ plugins-dist 同步；版本 0.8.0(1000800)；arkts_check 干净（仅 @arkts.lang.d.ets 6 条固定 SDK 误报）+ build SUCCESS + 真机 Smoke PASS
- **待验证**：真机经插件仓库安装 bika → 设置填 PicACG 账号 → 全链路浏览（**需用户提供 PicACG 账号**；无账号阶段已验到登录报错层）
- **踩坑（本轮）**：hvigor Windows 并行 node 偶发 0xC0000409 崩溃（无实质编译错误，重跑即过）；verify_ui 前必须先 `hdc tconn` 重连（hdc 目标会掉线）；锁屏状态下开发者模式设备无法自动解锁启动 App



### ✅ 已完成（2026-12-08，v0.8.1 源设置增强——select 类型 + 哔咔对齐 Mihon 四设置项）
- **背景**：Mihon 哔咔扩展有图片质量/分流(1,2,3)/自定义 init 地址/屏蔽词四设置，官方 App 登录也让用户选分流路线；v0.8 的 bika.js 全部硬编码默认值（image-quality=original、app-channel=2）。
- **prefsSchema 契约扩展**（原生 + 沙箱两端）：
  - `PrefField` 增 `options: PrefOption[]`（label/value）+ `hint`（弹层小字说明）+ `def`（select 初始选中 / string 占位提示）；`type` 增 `select`
  - `PluginManager.getPrefsSchema` 严格解析（options 仅 select 型收取，label/value 必须 string）
  - `SourceManagePage` 弹层：select 型渲染 chips（Flex wrap，选中 accent 底白字，点击即选）；hint 灰色小字；openPrefs 空值 select 用 def 选中
- **PluginPrefsStore.setAll 覆写→合并**（重要修复）：原全表覆写会把插件内部键（token/channelIp）随 UI 保存抹掉；改合并写入（load→更新传入键→save），UI 只编辑 schema 键、内部键保留
- **bika.js v2**（meta version 2，对齐 Picacomic.kt 设置屏）：
  - 图片质量 select（原图 original/低 low/中 medium/高 high）→ `image-quality` 头每请求动态读 prefs
  - 分流 select（1/2）→ `app-channel` 头 + 路由行为：**1=系统 DNS 直连域名（不带 resolve，对齐 ChannelDns else 分支，国内不可用但保真）；2=init 取 IP 后 opts.resolve 静态 DNS 直连**；init 单飞/会话缓存/channelIp 兜底不变
  - 分流 init 地址 string（def=`http://68.183.234.72/init`，自定义优先，等价 .kt APP_CHANNEL_URL）
  - 屏蔽词列表 string（逗号/中文逗号分隔；过滤对齐 .kt：`genres = tags ?: categories`，人气/最新/搜索三列表入口生效，hitBlocklist 小写归一匹配）
- **node 3 阶段全链路验证**（runtime_bridge_test.js 扩展，真实 runtime.html+bika.js+忠实 mock 桥）：①image-quality=low/app-channel=2/resolve=104.19.53.76 均按 prefs 生效 ②切分流 1 后请求不带 resolve 且 app-channel=1 ③blocklist=「爱情，禁词」3 条 docs 过滤后仅存 1 条（categories 与 tags 各命中一次）——ALL PASS
- **发布**：index.json bika version 1→2（ADR-11：id/file 不变只升版本）→ plugins-dist 同步；版本 0.8.1(1000801)；arkts_check 干净（仅 6 条固定 SDK 误报）+ build SUCCESS + 真机部署 Smoke PASS
- **待真机验证**：插件仓库页 bika 更新（v1→v2）→ 源设置弹层看 6 字段（2 输入框+2 chips 组+2 带占位输入框）→ 切图片质量/分流即时生效

### ✅ 已完成（2026-12-08，v0.8.2 源设置弹层小屏自适应——Pura X Max 16:10 阔屏修复）
- **问题**（用户真机反馈）：哔咔 6 字段设置弹层在 Pura X Max（16:10，纵向 vp 少于常规 20:9 手机）超出屏高，保存按钮截在屏外，只能点空白处关闭丢失编辑
- **修复**（SourceManagePage 弹层重构）：
  - 字段区套 `Scroll`（edgeEffect Fade + scrollBar Auto），高度上限 `constraintSize({ maxHeight })` = 屏高 55%（`display.getDefaultDisplaySync().height` px → `px2vp` 换算，打开弹层时计算，任意分辨率自适应）
  - 取消/保存按钮移出滚动区，常驻卡片底部；卡片整体 `constraintSize({ maxHeight: '80%' })` 兜底
- **发布**：版本 0.8.2(1000802)；arkts_check 干净 + build SUCCESS + 真机部署 Smoke PASS
- **待真机验证**：源管理 → 哔咔 → 设置：6 字段完整可见、字段区可滚、保存按钮可达


### ✅ 已完成（2026-12-08，v0.8.3 探索页转圈修复——`__mochenHost` 回传通道笔误，踩坑 #37 第二例）
- **症状**：用户真机报「点探索一直转圈」；hilog 实证 `[invoke] 超时 p100201.fetchPopularManga (120000ms)`（漫画1234）
- **根因**：v0.8 重写 JSRuntimeHub 时回传注入脚本三处内联复制，`respondBridgeError`/`respondHttp` 误写 `__mochenHost.onHttpResult`（runtime.html 只定义 `__mohenHost`）→ 注入 ReferenceError → 沙箱 pending promise 永不 settle → invoke 120s 超时；**v0.8 起沙箱 http 全通道无法回传**，prefs 走 respondBridgeOk 名字写对故一直正常（迷惑源）
- **修复 + 结构加固**：两处笔误改正；三路回传统一收敛到 `respondHttp` 单一出口（`__mohenHost` 字符串全文件仅一处），respondBridgeOk/Error 只组信封——根治复制型笔误
- **发布**：版本 0.8.3(1000803)；arkts_check 干净 + build SUCCESS + 真机部署 Smoke PASS
- **待真机验证**：探索页各源出列表（≤15s http 超时内必出结果或报错，不再 120s 转圈）；哔咔全链路（登录/浏览/搜索/详情/阅读）

### ✅ 已完成（2026-12-08，v0.9.0 浏览页重构 Phase 1——Mihon 式 图源/插件/迁移 三子页）
- **BrowsePage 重构为三子页 Tabs**（图源 | 插件 | 迁移，对应 Mihon BrowseScreen 三 tab）：
  - **图源子页**：启用源分类列表（最近使用 → 中文 → 其他语言，`getLang().startsWith('zh')` 分组，空组收起）；点源 `pushPathByName('sourceBrowse', id)` 进源浏览页；监听 `EVENT_SOURCE_CHANGED` 自动刷新
  - **插件子页**：已装插件列表 + 禁用/启用开关（Toggle，setSourceEnabled + 事件通知）+ 底部「插件仓库」「源管理」双入口
  - **迁移子页**：占位「即将推出」（Phase 3 实装：书架漫画跨源换绑保收藏进度）
- **新路由 sourceBrowse**（pages/SourceBrowsePage.ets，router_map 第 6 条）：源详情浏览页——热门/最新双 tab（fetchPopularManga/fetchLatestUpdates）+ 搜索（fetchSearchManga）+ 网格翻页（onReachEnd 增量加载）+ 封面带头下载（getImageHeaders 非空走 ImageFetcher.fetchToFile）+ 响应式 3/6/8 列（BreakpointManager）
- **RecentSourceStore**（common/RecentSourceStore.ets）：`{filesDir}/ui/recent_sources.json` 持久化最近使用源（去重置顶、上限 6、内存缓存写透盘）；SourceBrowsePage onReady 时 push，BrowsePage load 时读出分组
- **参数时序**：NavDestination 的 `pathInfo.param` 在 aboutToAppear 时仍为 0，**必须在 onReady 里取参并触发首屏加载**（对齐 MangaDetailPage 模式；本次 SourceBrowsePage 首版把加载放 aboutToAppear 犯了这个错，已改 onNavReady）
- **范围裁剪（用户确认）**：源浏览页筛选标签系统（SortFilter/CategoryFilter 对齐 .kt）留 Phase 2；迁移子页只占位留 Phase 3
- **发布**：版本 0.9.0(1000900)；arkts_check 干净（仅 6 条 @arkts.lang.d.ets SDK 固定误报）+ build SUCCESS + 真机部署 Smoke PASS
- **待真机验证**：浏览三子页切换、图源分组列表、点源进源浏览页（热门/最新/搜索/翻页）、最近使用分组在第二次进入后出现、插件开关即时生效

### ✅ 已完成（2026-12-08，v0.9.1 哔咔图片全挂修复——源级动态 DNS 路由，对齐 ChannelDns）
- **症状**：哔咔主页列表/详情/章节数据全通，但封面、正文页图全部加载失败（其余 5 源正常）
- **根因**（node 四探针实证）：`.kt` 的 `ChannelDns(apiUrl.substringAfter("."))` 劫持**所有** `endsWith("picacomic.com")` 的主机——API 和图片主机一起走分流 IP；而墨痕只有沙箱 `opts.resolve`（rcp StaticDnsRule，仅 picaapi）做了等价，**原生图片通道（ImageFetcher → @ohos.net.http）走系统 DNS**。实测 storage-b.picacomic.com 阿里 DoH 解析被污染到 Facebook IP（31.13.80.54）直连超时 → 图片全挂
- **关键探测结论**（Temp\deveco\probe\bika\img_route_test[1-4].js）：
  - 分流 IP 现为 Cloudflare 节点（104.19.53.76），picaapi 与 storage-b / img.picacomic.com 都在其后
  - 页图直链 `/static/tobs/...` 301 去前缀后 200；封面 imgproxy `/static/tobeimg/...` 301 **跨主机**跳 `img.picacomic.com`（仍在 picacomic.com 域内）
  - 打分流 IP + SNI=storage-b / SNI=img.picacomic.com 均 200 出图 → 域内后缀匹配一条规则即可全闭环
- **修复**（原生 + 插件契约双端）：
  - **新契约方法 `imageResolve(host)`**（插件可选，v3）：返回 `{hostSuffix, ip}`；老插件无此方法优雅降级 null
  - `CatalogueSource.getImageResolve(host)` 基类默认 null；`JSPluginSourceAdapter` 懒调插件方法并按 host 缓存（单飞去重）
  - `JSRuntimeHub.fetchImageViaRcp`：图片专用 rcp 通道，**DynamicDnsRule 回调**（`(host, port) => host.endsWith(hostSuffix) ? [ip] : []`）——比沙箱的 StaticDnsRule 强在**重定向跨主机时回调也会被问到**，storage-b → img.picacomic.com 的 301 链在同一分流 IP 上闭环，完全等价 ChannelDns
  - `ImageFetcher.fetchForSource(url, src)` 统一入口：源声明头→带头下载（原行为）；声明路由→rcp 动态 DNS 下载；均无→直连返回原 URL；替换原 `fetchToFile`（6 处调用点全切换：封面 4 页 + 阅读器管线 processPage 瘦身去 headers/hasHeaders 透传）
  - `ImageResolveRule` 落 `common/HttpResolve.ets`（与沙箱 `HttpResolveRule`{host,ip,port} 区分：图片规则是后缀匹配）
  - bika.js v3 + index.json version 3 + Gitee 已推（f30e14b）
- **真机调参两轮**（v0.9.1 发布过程中的实证结论，rcp 坑点已记 #41/#42）：
  1. **会话级 DynamicDnsRule 回调不生效**：首版把动态回调挂在 `session.requestConfiguration`，真机图片全 16s 连接超时（1007900028），而同会话级的 StaticDnsRule（API 通道）正常——**动态回调必须挂请求级**（`request.configuration`，对齐官方 DnsConfiguration 文档示例）
  2. **autoRedirect 内部重定向丢请求级配置**：请求级修复后页图（storage-b 直链 301 同主机）出图，封面（imgproxy 301 **跨主机** img.picacomic.com）仍 30~38s 超时——rcp 自动跟跳的内部请求不带请求级 DNS 配置，回落污染 DNS。**关 autoRedirect 手动跟跳**（≤5 跳，每跳重建请求挂同一 dnsCb，Location 相对路径 resolveRelative 兜底），封面/页图全部出图
- **发布**：版本 0.9.1(1000901)；arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 真机部署 Smoke PASS
- **真机验证 PASS**（2026-12-08）：哔咔浏览页封面出图、章节页图出图（用户确认「封面和内容都能成功加载」）；imageResolve→动态DNS命中→img redirect→200 全链路日志实证


### ✅ 已完成（2026-12-08，v0.9.2 可靠性批次 + 源筛选标签系统 Phase 1）
- **背景**：发版巡检此前只能逐源手点「一键调试」，站点挂没挂全凭用户反馈；踩坑 #9 的 toast 相关 7 条 WARN 一直挂着未清。同批次落地既定的「Phase 2 筛选标签系统」（见上一快照「下一步」）。
- **「全部源自检」（发版巡检工具）**：`DebugConsolePage` 新增 `runHealthCheck`/`checkOne`——逐源**串行**跑 列表(推荐/搜索)→详情→章节→页面→首图 全链，逐失败点抛错定位；关键词非空时列表步骤换成搜索（**可一并验证 mh160 CF 回退等搜索链路**）；每源一行 `✓ 名字 (耗时)` / `✗ 名字：原因` 摘要报告（可截图），右上角 `可用 N/M` 统计；清空日志同步清报告
- **Toast 统一出口**：新 `common/Toast.ets` `showToast(ui, message)`——showToast 在 UI 未就绪时可能抛 100001，收敛到 try/catch 静默（调用方保持「错误分支 toast + 状态回退」模式不变）；**34 处调用点全部切换**（9 页面文件），构建日志 toast 相关 WARN **清零**（此前 7 条）
- **源筛选标签系统（插件契约扩展 + UI + bika 对齐，向后兼容）**：
  - **契约**：`SourceModels` 新增 `FilterOption`/`FilterDef`（key/title/type/options/def，单选候选组，对齐 Mihon `getFilterList` 精简版）；`CatalogueSource` 三个列表方法加**可选** `filters?: Record<string,string>` 参数 + `getFilterList(): Promise<FilterDef[]>` 默认空表——原生参照源签名（参数少写）与老插件（JS `apply` 多参忽略）**零改动兼容**，runtime.html 零改动
  - **适配层**：`JSPluginSourceAdapter.getFilterList()` 懒调插件 `fetchFilterList` 解析校验（key/title/options 必填，def 缺省空），成功缓存（插件重挂前），失败/无方法 → 空表不缓存下次重试；fetch 透传 filters
  - **UI**：`SourceBrowsePage` 打开源时拉筛选声明 → tab 栏右端「筛选」按钮（有偏离默认项时 `筛选 ●` 高亮）→ `bindSheet` 半屏面板（每组 title + Flex wrap chips 单选 + 重置/应用；`detents [MEDIUM, LARGE]`）；`filterValues` 为 `@State Record`，**整体替换**驱动刷新；应用后 `resetAndLoad`；搜索/热门/最新三条链路都带 filters
  - **bika.js v4**（对齐 .kt SortFilter/CategoryFilter）：`fetchFilterList()` = 分类（`GET categories` 动态拉取、会话缓存 `state.categories`、`{label: title||name, value: name}`，首项「全部」空值）+ 排序（dd 新到旧/da 旧到新/ld 最多喜欢/vd 最多观看，def=dd）；`fetchPopularManga`/`fetchSearchManga` 拼 `&c=分类&s=排序`，advanced-search body 加 `categories` 数组；index.json bika version 3→4（ADR-11：id/file 不变）；plugins-dist/ mohen-plugins/ 双镜像同步，node --check PASS
- **存量 WARN 摸底（重要事实修正）**：全量编译暴露 **314 条** `Function may throw exceptions` WARN——v0.3 的「7 条」是当时快照，此后 v0.4~v0.9 迭代在 MangaRepository（~150 条，relationalStore 裸调用）/BackupService（~90 条，fileIo）/各 Store/部分页面积累；均为 SDK `@throws` API 未 try/catch 的 lint 噪音（构建 SUCCESS，运行时有 Promise 链兜底），**不阻塞发版**；专项清理（数据层收口 try/catch）另立 backlog，暂不做
- **CF 搜索现状确认（无需新机制）**：mh160 搜索已接 WebNavChannel 回退（v0.5，待真机验证）；自检输关键词即可覆盖搜索链路验证
- **发布**：版本 0.9.2(1000902)；arkts_check 干净 + build SUCCESS；**待真机验证**：哔咔源浏览页「筛选」面板（分类 chips 出现/点选刷新）、源自检报告、其余源零回归

### ✅ 已完成（2026-12-08，v0.9.3 筛选系统对齐 Mihon 重构——v0.9.2 用户反馈修复）
- **用户反馈**：「筛选还是有很大的问题，看看 Mihon 的相关源」→ 对照本地参照源（`Temp\deveco\mihon` Mihon 全量克隆 + `Temp\deveco\kt\bika` keiyoushi Picacomic 扩展）逐条比对，定位 v0.9.2 实现与 .kt 的 **4 处偏差**：
  1. **分类动态拉取需登录**（最重）：v4 `fetchFilterList` 用 `GET categories` 动态拉分类 → 依赖 init+token；未登录/token 失效 → 筛选栏直接不出现。而 .kt `Filters.kt` 本就是**静态硬编码 40 分类**，零网络依赖
  2. **缺两个筛选器**：.kt 有四筛选器（SortFilter/CategoryFilter/RankFilter/FavouriteFilter），v4 只做了前两个；契约只有 select 表达不了 checkbox（收藏列表）
  3. **筛选语义错位**：Mihon 里筛选只作用于 Search listing（`Listing.Popular/Latest` 恒空 FilterList，`BrowseSourceViewModel.search()` 应用筛选=切 Search）；v4 把筛选拼进了 popular/latest
  4. **advanced-search body 擅加 categories**：.kt `PicaSearchPayload` 只有 `{keyword, sort}`
- **Mihon 参照要点**（本轮沉淀）：
  - `Filter.kt` 类型分支：Header/Separator/Select/Text/CheckBox/TriState/Group/Sort（`Selection(index, ascending)`）；`SourceFilterDialog.kt` sticky header（重置左/筛选右）+ `FilterItem` 按类型渲染；`SortItem` 支持升降序切换（bika 用 UriPartFilter select 不用 Sort，暂不实现）
  - **`getFilterList` 的静态性是设计不是偷懒**：筛选 UI 必须在无网络/未登录时就绪；动态数据（如哔咔分类列表改动极少）用硬编码 + 版本升级分发
- **契约扩展（`SourceModels.ets` FilterDef）**：`type ∈ select|text|checkbox|header|separator`（对齐 FilterItem 渲染分支精简版）；`def`（select/text 默认值）/`defChecked`（checkbox）/`hint`（text 占位）；filters 值类型 string|boolean（`Record<string, Object>` 过 JSON 桥无损）
- **适配层**（`JSPluginSourceAdapter`）：`getFilterList` 解析按 type 分支（header/separator 免 key；checkbox 取 boolean def；select 必须 options 非空；不认识的 type 丢弃）；解析逻辑抽 `parseFilterDef` 文件级函数
- **UI**（`SourceBrowsePage`，对齐 Mihon 语义）：
  - `filterApplied` 状态：应用筛选=true → fetchPage 走 `fetchSearchManga(page, query, filters)`（Search listing）；切热门/最新 tab 置 false（listing 退出筛选）
  - 面板重构：顶部常驻「重置｜筛选」（对齐 SourceFilterDialog sticky header），条目按类型渲染——select→chips / checkbox→Checkbox 行 / text→TextInput(hint 占位) / header→分组标题 / separator→Divider；重置只归默认不关面板（对齐 onReset）
- **bika.js v5**（meta version 5，index.json 5，Gitee `84701f9` 已推）：
  - `fetchFilterList` 全静态：排序（dd/da/ld/vd，.kt 标签「最多爱心/最多绅士指名」）/ 类型（全部+40 硬编码，Filters.kt 逐字）/ 榜单（无/H24/D7/D30）/ 收藏列表（checkbox）——**零 HTTP**
  - `fetchSearchManga` 对齐 `getSearchMangaList` 四分支：favourite→`users/favourite?page&s`（翻页）/ rank→`comics/leaderboard?tt=X&ct=VC`（数组响应单页）/ 空 q→`comics?page&s[&c=]` / 有 q→`advanced-search {keyword,sort}`
  - popular 固定 `s=dd`、latest 固定 `random`（去 filters 参数，对齐 .kt getPopularMangaList/getLatestMangaList）
  - 新 helper `parseComicArray`（random/leaderboard 数组型响应共用）
- **node 全链路验证**（`probe\bika\filter_v5_test.js`，真实 runtime.html + 真实 bika.js v5 + 忠实 mock 桥，踩坑 #36/#37 模式）：**6/6 PASS**——静态 4 筛选器零 HTTP / 筛选搜索 `s=da&c=全彩` / 收藏 `s=ld` 可翻页 / 榜单 `tt=D7&ct=VC` 单页 / 关键词 body 无 categories / popular 固定 s=dd
- **发布**：版本 0.9.3(1000903)；arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 模拟器部署 Smoke PASS
- **待真机验证**：哔咔源浏览页筛选面板（4 筛选器即开即有，未登录也出现）/ 分类 chips 点选刷新 / 收藏列表勾选切换 / 榜单切换 / 切热门/最新 tab 退出筛选 / 「筛选 ●」高亮

### ✅ 已完成（2026-12-08，v0.9.4 全源筛选落地——9 源 v2 + UI 交互双 Bug 修复）
- **背景**：v0.9.3 只交付了 bika v5；本轮把其余 9 源全部升 v2（对齐各自 keiyoushi .kt `Filters.kt`/`getSearchMangaList`），并修掉 SourceBrowsePage 筛选 UI 的两个交互 Bug（用户反馈「筛选未生效、选中后无法再点」）。
- **keiyoushi 参照全量取得**：`Temp\deveco\ktext` sparse checkout（src/zh/{kanman,woaimanhua,zazhimi,mh1234,guazimanhua,jiulingmanhua,mh160,kaobeimanhua,bikamanhua} + src/all/mangadex + lib-multisrc/sinmh）；关键站点行为全部 curl 实证（mh160 m 站 `/kanmanhua/lianzai/` `#listbody`、jiuling 短横组合 URL 200、zazhimi lists.php 20 条/页、mh1234 /category/ 107 filter-tag 等，fixture 存 `Temp\deveco\probe\`）
- **SourceBrowsePage 双 Bug 修复**：
  1. **筛选点选不刷新**：`filterItemBuilder` @Builder 按值传参不随 `@State` 刷新 → 重构为 `FilterItemView` 子 `@Component`（`@Prop fd` + `@Link values` 整 Record 替换驱动刷新；chips ForEach key 加选中态 `${fd.key}-${opt.value}-${selected}`）
  2. **应用筛选偶发被吞**：`resetAndLoad` 在 loading 中 early-return 静默丢弃 → 加 `pendingReload`（loading 时挂起，finally 补跑）
  3. **筛选面板 ✕ 误触**（用户反馈）：`showClose: true` 内置关闭钮是 overlay 不占布局，盖住 header「筛选」按钮和滚动 chips → `showClose: false`；自绘 ✕ 后用户反馈遮罩点击/下滑已可关闭，✕ 冗余 → 最终移除（踩坑 #40）
  4. **手势下滑关闭面板后「筛选」点不开**（用户反馈）：`bindSheet(isShow)` 单向绑定下，dragBar/detents 手势下滑关闭不回写状态 → `filterSheetVisible` 恒 true，再点筛选 true→true 无变化 → 改 `$$this.filterSheetVisible` 双向绑定（踩坑 #41）
  5. **横向翻页点按分区全部失效**（用户反馈）：`ClickEvent.windowX` 单位是 **vp**、`display.width` 是 **px**，裸比恒 `x < widthPx/3` 成立 → paged 模式任意点击都变「上一页」，中间点永远唤不出菜单；`px2vp()` 换算后修复（踩坑 #42）
- **9 源 v2 筛选契约**（`fetchFilterList` 静态/动态声明 + `fetchSearchManga(page, query, filters)`，meta version 2；筛选只作用于 Search listing，Mihon 语义）：
  | 源 | 筛选器 | 空关键词路径 | 关键词时 |
  |---|---|---|---|
  | kanman | 排序3(def click)+Header「搜索时忽略分类」+分类27 | 无分类=fetchBundle 捆页；有分类=逐页拉全 | search_key 拉全，忽略分类 |
  | woimh | Header+题材18+地区7+进度4(def -1) | /booklist?tag&area&end[&last=1]&page | /search?keyword= 单页，忽略筛选 |
  | zazhimi | Header+分类6(def 6)+品牌19 | lists.php?c&m&p&s=20（hasNext≥20） | search.php?k&p&s=20（≥10） |
  | mh1234 | 题材动态101（首个 .filter-group，失败降级）+状态3+排序3(def id) | /category/tags/{g}/finish/{s}/order/{o}[/page/N] | /search/{q} |
  | guazi | Header+分类24+地区6+受众3+进度3+排序4(def hits) | /category.php?sort&[keyword][&cid&city&audience&is_end]&page（'0' 不传参） | keyword 与筛选共存（.kt 行为） |
  | jiuling | Header+动态分类8组(.filter-nav)+排序6(值含尾斜杠 def post/) | /list/{cat1}-{cat2}-…-{sort}/?page=N（.kt joinTo） | /search/?keywords=&page= |
  | mh160 | 分类68(67 slug+全部分类 def '') | m 站 /kanmanhua/{slug}/（补尾斜杠防 301）解析 #listbody 单页；空分类回落 zaixian_hit.html（.kt 同款） | searchelxt1e1.aspx 不变 |
  | mangadex | 作者text+仅有可用章节checkbox+分级3(def safe,suggestive)+状态5+排序8(def relevance) | /manga?order[...]（作者名经 /author 解析 UUID 精确名优先+缓存→authorOrArtist） | title= 拉全参数 |
  | copymanga | Header「输入关键字搜索时，筛选不会生效」+排序4(符号内嵌 def -datetime_updated)+题材21 | /api/v3/comics?ordering&theme&limit&offset | search/comic?platform=2，筛选不生效 |
- **测试抓出 2 个真 Bug（node 桥测试价值实证）**：
  1. **mh1234 题材 id 提取错**：v2 初版取 href 尾段 → 105 个锚点全取到排序值 hits（.kt `substringAfterLast("/")` 在当前站点同样已失效）；修正为取 `/tags/{id}` 段 + 只解析首个 `.filter-group`（101 项题材组，状态/排序组同 class 混入会污染）
  2. **mh160 空分类回落解析器用错**：zaixian_hit.html 是 .itemBox 页却走了 parseListBody（要 #listbody）→ 永远空列表；修正 `.html` 路径用 parseItemBoxes
- **node 桥测试 9+1 全绿**（`Temp\deveco\probe\filter_v2_tests\`，共享 harness + linkedom DOMParser shim，真实 runtime.html + 真实插件 + fixture 服务）：mangadex 5/5、copymanga 5/5、kanman 4/4、woimh 4/4、zazhimi 4/4、mh1234 5/5、guazi 4/4、jiuling 6/6（含 404 降级）、mh160 5/5；bika v5 回归 6/6
- **分发**：mohen-plugins 全源 version 2（bika 5），Gitee `9eaed6e` 已推；plugins-dist 双镜像同步
- **发布**：版本 0.9.4(1000904)；arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 模拟器部署 Smoke PASS
- **待真机验证**：各源筛选面板出现/点选/应用刷新（重点 mh1234 题材 101 项、jiuling 8 组动态分类、mh160 空分类回落热榜）、应用后切 Search listing、「筛选 ●」高亮、老收藏源浏览零回归

### ✅ 已完成（2026-12-08，v0.9.5 交互优化——浏览页就地管理 + 阅读器菜单对齐 Mihon）
- **背景**：用户反馈两条交互问题——① 浏览页插件子页点插件跳「源管理」页，功能割裂跳来跳去；② 阅读器点出菜单后无法点回全屏（不符合直觉），且菜单缺阅读模式/屏幕方向等设置。
- **浏览页插件子页就地管理（BrowsePage）**：
  - 点插件行（名称区 `.bindMenu`）弹管理菜单：**浏览 / 源设置 / 调试控制台 / 删除**（删除仅导入插件，确认弹窗）——功能合并不再跳源管理页；Toggle 开关保留直切
  - 底部按钮改 **插件仓库 + 导入插件 (.js)**（pickAndImport 从 SourceManagePage 复制过来；「源管理」按钮移除，页面仍可从设置页进）
  - **源设置弹层抽取共享组件** `plugin/SourcePrefsSheet.ets`（@Link @Watch targetId 驱动加载，源名称由 SourceManager 按 id 现查不依赖 @Prop 传值时序；取消/保存后自置 -1 复位可重开同一源）——SourceManagePage 与 BrowsePage 共用，弹层代码从两份收敛为一份
- **阅读器菜单对齐 Mihon（ReaderScreen，参照 ReaderAppBars.kt/ReaderBottomBar.kt/ReadingMode.kt/ReaderOrientation.kt）**：
  - **点回全屏**：菜单覆盖层中部空白加 onClick 收起（此前 menuBuilder 全屏覆盖且无关闭路径，点击永远进不了底层阅读区——这就是「无法回到全屏」的根因）
  - **阅读模式**（ReadingMode 常用子集）：纵向滚动（webtoon）/ 横向翻页（paged）/ **新增垂直翻页 vertical**（Swiper vertical）；原「切换为翻页」按钮移除
  - **屏幕方向**（ReaderOrientation 子集）：跟随系统 / 竖屏 / 横屏——`@StorageLink('readerOrientation')` 持久化，`window.getLastWindow().setPreferredOrientation()` 阅读期间锁方向，退出恢复 UNSPECIFIED
  - 底栏结构：页码滑杆 + 上一章/下一章 + Divider + 阅读模式行 + 屏幕方向行（Mihon ReaderBottomBar 为图标+弹窗，我们用 chips 直切更省一步）
- **配套**：EntryAbility persistProp('readerOrientation','auto')；SettingsPage 阅读器默认设置补「垂直翻页」第三选项
- **发布**：版本 0.9.5(1000905)；arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 模拟器部署 Smoke PASS
- **待真机验证**：插件行点击弹菜单四项、源设置弹层（BrowsePage 内打开/保存/取消后再开）、Toggle 不误触菜单；阅读器点中间出菜单→点空白回全屏、三种阅读模式切换、方向锁定（竖屏/横屏进入生效、退出恢复）、菜单内滑杆/章节导航零回归


### ✅ 已完成（2026-12-08，v0.9.5.1 详情页源信息——来源 + 源内标签展示）
- **背景**：用户反馈详情页缺「源来源」与「源内相关标签」信息（Mihon 详情页有源 chip + genre 标签流）。
- **数据链路（零迁移）**：`manga.sourceId`（DB `source_id`）+ `manga.genre`（DB `remote_genre`，JSON 字符串数组 `'["恋爱","喜剧"]'`，MangaDex/CopyManga/JS 适配器三链路均已落库）——只差 UI 没读。
- **实现（MangaDetailPage）**：
  - `@State sourceName`（SourceManager 按 sourceId 现查，源卸载时显示「已卸载源 #id」）+ `@State tags`（`parseTags()` 解析 genre：JSON 数组为主，parse 失败按逗号分隔文本兜底）
  - 新增 `metaBuilder()`：信息区与操作按钮之间插入——「来源 源名」（accent 色）+ 标签 chips 流（`Flex({ wrap: FlexWrap.Wrap })`，text_secondary/card_bg 圆角小胶囊）
  - `loadDetail` 置初值；`refreshFromNetwork` 详情初始化后重解析（离线 DB 无 genre → 网络刷新后有标签即时上屏）
- **发布**：arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 模拟器部署 Smoke PASS
- **待真机验证**：MangaDex/CopyManga/哔咔详情页来源行 + 标签流渲染；未初始化漫画进详情→标签随网络刷新出现；源卸载场景兜底文案

### ✅ 已完成（2026-12-08，源调整 + 鸿蒙玻璃拟态 UI 改版）
**A. 源结构调整（可达性驱动）**
- **下架三源**（用户网络实测长期不可达，暂时下架）：woimh（我爱漫画）/ copymanga（拷贝漫画）/ mangadex（MangaDex）——仅从 mohen-plugins `index.json` 删条目，`plugins/` 文件保留可随时恢复；**设备端已装的三源需经 浏览页→插件行菜单→删除 手动清理**
- **新增两优质日漫源**（可达性实测入选）：
  - **包子漫画 baozimh.org**（`baozimh.js`，meta id 100104，v2，GoDa 架构）：热门 /hots、最新 /newss、搜索 /s/{q}、37 分类动态筛选（日漫=/manga-genre/jp）；章节 API api-get-v3.mgsearcher.com（3875 章反转实测）；页图混淆串 `J7r…nQ` 三段重排+7字符组奇反转+自定义字母表+base64url 解码管线（75 图全解，node 验证）
  - **漫画狗 dogemanga.com**（`dogemanga.js`，meta id 100105，v1）：/_search JSON 卡片（空占位卡过滤）、服务端游标翻页（逐页缓存+跳页顺序补齐）、偏移搜索 o=(page-1)*24、详情 #site-manga__tab-pane-all 799 章（=issue 731+tankobon 68 合并）
- **桥测试全过**（真实 fixture，harness.js+linkedom）：test_baozimh 8/8、test_dogemanga 6/6（probe/filter_v2_tests）
- **坑**：① baozimh 详情解析须按 GoDa 位置化（parent2.children[1]作者 [2]分类 [3]标签#前缀 [4]P简介），启发式行遍历会混入无关链接；② 解码器 bLen/cLen 与 Kotlin 原序易颠倒（aLen=part3 长=/3，bLen=part1 长，cLen=part2 长余量）——marker kD/W4s 校验是发现错位的关键；③ dogemanga 全页正则数章 1598 是 pane-all(799)+issue(731)+tankobon(68) 三 pane 重复计数，.kt 只取 pane-all
- **mohen-plugins HEAD=`83eb647` 已推 Gitee**

**B. 鸿蒙玻璃拟态 UI 改版（悬浮透明化 + 光感）**
- **主题令牌扩展**（base/dark 双套）：光感三段渐变 `bg_glow_top`（顶部 accent 染色光晕）→`bg_top`→`bg_bottom`；半透明表面 `surface_translucent`（亮 #99FFFFFF / 暗 #59202026）+ 发丝边框 `surface_border` + `chip_bg` + `scrim` + `shadow_soft`
- **共享组件 `components/Glass.ets`**：`pageGlowColors()`（各页根 `.linearGradient({ angle: 180, colors: pageGlowColors() })` 光感背景）+ `GlassModal`（磨砂弹窗：COMPONENT_THICK blur + 发丝边框 + 悬浮投影）
- **Index 悬浮玻璃 Dock**：弃用 Tabs 内置 bar（barHeight=0），自定义胶囊 Dock（磨砂+发丝边框+投影，accent 高亮当前页，支持左右滑切页 onChange 同步）——鸿蒙标志性悬浮造型
- **逐页应用**：列表行/设置行/历史行全部玻璃卡片化（半透明+边框+圆角 16+悬浮投影）；chips 全部令牌化（chip_bg）；弹窗 GlassModal 化（**同时修复深色模式下 Color.White 实底弹窗刺白 bug**）；详情页章节列表升格磨砂面板（surface_translucent + blur + 顶部 20 圆角）；搜索框玻璃胶囊化；MangaCard 圆角 8→12 + 封面悬浮投影；阅读器覆盖层维持白字深底设计不动（图像叠加场景合理）
- **覆盖文件**：Index/Library/History/Settings/Browse/SourceBrowse/MangaDetail/SourceManage/PluginRepo/DebugConsole 十页 + MangaCard/SourcePrefsSheet + 双 color.json
- **发布**：arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS + 模拟器（127.0.0.1:5557，本次串口非 5555）部署 Smoke PASS
- **待真机验证**：Dock 四页切换与滑动联动、玻璃弹窗（阅读器设置/备份/关于/收藏分类）、光感渐变在深色模式表现、各列表玻璃卡滚动流畅度

### ✅ 已完成（2026-12-09，全源实网自检 + woimh 恢复上架）
**A. 全源实网自检（PC 侧 `check_all_sources.js`，链路对齐 App checkOne）**
- 脚本：真实 runtime.html + 真实网络 https + 12 插件全覆盖（meta→列表→详情→章节→页图→首图地址+可达性探测；bika 注入登录 prefs；reqHeaders 合并探测头），存于 `C:\Users\11949\AppData\Local\Temp\deveco\probe\filter_v2_tests\`
- **在架 9 源 9/9 全通**（mh1234/guazi/mh160/jiuling/zazhimi/kanman/bika/baozimh/dogemanga 全链路+首图 200/206）
- **自检脚本两坑（PC 侧误报源）**：① harness 强制 https——bika init 是 `http://68.183.234.72/init`（80 口），被误打到 443 报 ECONNREFUSED；② harness 桥丢第 4 参 `optsJson`（`opts.resolve` 静态 DNS），bika 分流 2 路由失效。修复后 bika 全通（此前两次「哔咔分流不可达」均为脚本 bug 非源故障）
- **适配器传参形态确认**（JSPluginSourceAdapter callRaw）：fetchMangaDetails/fetchChapterList 收完整 SManga 对象、fetchPageList 收 SChapter 对象、fetchPageImage 收 (chapter, page)——PC 复刻脚本须传对象非 url 字符串；runtime `env()` 只做一层 stringify，桥回包 `data` 已是对象勿再 JSON.parse
- 已下架 3 源复查：**woimh 已恢复**（列表/详情/168 章/正章 5 页真图 `tu.petatt.cn` 首图 200；此前失败是章节倒序首取「番外」付费无图）；copymanga 仍死（TLS 证书链验证失败）；mangadex 仍死（API 返回 HTML）
- baozimh 章节偶发 ECONNRESET 为瞬时抖动（重跑即过，与 12-08 桥测试结论一致）

**B. woimh 恢复上架**
- mohen-plugins `index.json` 加回 woimh（我爱漫画，meta id 200005，v2）条目；HEAD=`ab52057` **已推 Gitee**
- 设备端恢复路径：插件仓库刷新 → woimh 插件行「安装」（文件从未删，仅索引条目恢复）

### ✅ 已完成（2026-12-09，插件仓库一键更新 + 三批次 App 体验优化）
**A. 插件仓库一键更新（PluginRepoPage）**
- `updateAll()`：扫描全部仓库 CAN_UPDATE 插件逐个下载安装（失败不中断），完成后 toast 汇总 + statusText 明细（`已更新 x 个 / 失败 y 个`）；与单插件安装互斥（复用 installingKey）；成功后 SourceManager.invalidate + emit EVENT_SOURCE_CHANGED
- 头部按钮态：`一键更新(N)` / 更新中 `x/y`（updatingAll/updatingTrue 计数）

**B. 操作流线（点按层级缩短）**
- 历史页：点击行 **直达阅读器续读**（history.chapter_id push reader，原点击进详情降为长按手势）；行按压 scale 0.97 反馈
- 书架页：卡片 **长按菜单**（bindMenu + MenuElement[]：继续阅读=首未读章直达/查看详情/移出书架 AlertDialog 确认）；空态「去探索」按钮 emit `EVENT_SWITCH_TAB`（新事件，Index 监听切到探索页）
- 详情页：开始阅读按钮文案定位 **`续读：{首个未读章名}`**（refreshReadButton，章名 14 字截断）/ 从头开始 / 开始阅读；章节网络加载失败且无缓存 → 内联错误 + 重试（chapterError 态，替代孤 toast）
- 阅读器 webtoon：List 尾部 **下一章衔接卡**（「本话完 + 下一章：{name}」按钮直达 / 「已是最后一话」）；nextChapterName @State 在 refreshNeighbors 赋值
- 源浏览页：搜索框 **Enter 提交**（EnterKeyType.Search + onSubmit）+ 非空 **✕ 清除**（清词不自动重载，对齐 Mihon）；ForEach key 从 `url-coverFiles.size`（每张封面落盘全网格重建）改为 `url-{该行封面解析结果}`（仅本行重建）

**C. UI 细节**
- **未读角标**：MangaRepository 新增 `getUnreadCounts()`（`user_read=0 GROUP BY manga_id`）→ 书架 MangaCard badge 显示 `N 未读`（accent_soft→accent 底色 badgeAccent），全读显示 `N 话`
- **骨架屏**：新组件 `components/Skeleton.ets`（SkeletonBlock：呼吸动画 opacity 0.45↔1，UIContext.animateTo iterations -1 PlayMode.Alternate；useAspect 封面比例形态）——History 6 行/书架与源浏览 9 宫格占位
- 源浏览页：首屏失败内联重试（loadError 态）；翻页 footer（LoadingProgress 加载中 / 「已经到底啦」）；热门/最新 chips 颜色字重动画
- SourcePrefsSheet 遮罩 rgba 硬编码 → `$r('app.color.scrim')` 令牌

**D. 动画体系（令牌/曲线统一）**
- **Dock 指示器**（Index）：accent_soft 胶囊 25% 宽随 currentTab 滑动（`.translate({ x: 'N%' })` Friction 260ms；**坑：translate 百分比相对自身宽度**，指示器须与 items 行同 padding 的层内才能精确对齐等分）；label 颜色 FastOutSlowIn 渐变
- MangaCard 重写：按压 scale 0.96、封面淡入（@Prop @Watch onCoverChanged 重置 imgLoaded + onComplete/onError）、badgeAccent
- GlassModal 出入场（组件内 transition）：面板 scale 0.92+OPACITY Friction 240ms、遮罩 OPACITY 200ms——所有条件渲染挂载处自动获得
- 阅读器菜单：顶栏 translate y -60 / 底栏 +60 + OPACITY Friction 220ms 滑入滑出（transition 挂在菜单 if 分支内的两栏上）
- Browse 子 tab 下划线：if 硬切 → 常驻渲染宽度 0↔24 动画（Friction 200ms）
- 列表/网格入场：GridItem/ListItem OPACITY 250ms transition
- 新令牌：accent_soft（base `#1A3D5AFE` / dark `#2E7C8CFF`）、dark 补 danger `#FF6B6E`

**E. 坑与结论**
- **Button 无 maxLines/textOverflow 属性**（arkts_check 直接拦截 `Property 'maxLines' does not exist on type 'ButtonAttribute'`）——长文案按钮须代码侧截断字符串（续读/下一章标签 substring+…）
- `.onLongPress` 非通用事件 → 统一 `.gesture(LongPressGesture().onAction())` 或 GridItem `.bindMenu`
- MenuElement 为全局类型无需 import；bindMenu 菜单数组须显式 `const items: MenuElement[]`
- 发布：arkts_check 干净（仅 6 条 SDK 误报）+ build SUCCESS

### ✅ 已完成（2026-12-09，v0.9.6 安全加固三件套——凭证历史清理 / 沙箱 token 绑定 / 插件分发完整性）

**背景**：三项安全问题排查与修复（溯源 → 方案 → 全链路模拟器验证）。

**问题 1：DEVLOG 历史明文哔咔测试账密（已彻底清除）**
- 隐患：DEVLOG.md 旧版本（历史提交）含哔咔登录账密明文，`git log -p` 即可还原
- 修复：正文占位符化（"已脱敏，凭据线下保存"）+ `git filter-branch --tree-filter sed` 重写全部 30 个提交 + 删 `refs/original` + `git reflog expire --expire=now --all` + `git gc --prune=now`；`git log --all -S` / `git grep $(git rev-list --all)` 双重验证为空
- **代价：全部历史提交哈希已变**（主仓无 remote，本地重写安全）

**问题 2：插件沙箱跨插件凭证读取（token 绑定，核心修复）**
- 隐患：`mohenBridge` 为全局 javaScriptProxy，prefsGet/prefsSet 信任 JS 传入的 pluginKey——恶意插件可传他人 pid 直读其偏好（哔咔账密）
- 修复（runtime.html + JSRuntimeHub.ets）：
  - **token 铸发**：`loadPlugin` 时原生生成随机 UUID token（`util.generateRandomUUID()`），随脚本注入 `__mohenHost.loadPlugin(pid, code, token)`；JS 侧 `makeMochen(pid, token)` 闭包捕获，prefs 桥调用**只传 token 不传 pid**
  - **桥层 token→pid 解析**：原生 `tokenToPid` Map 定归属，无效 token → `unauthorized` 拒绝；完全不信任 JS 传入的任何插件标识
  - **invoke 鉴权**：原生每次 invoke 附该 pid 当前 token（`pidToToken` Map），JS 侧比对 `tokenByPid`——防恶意插件经 `__mohenHost.loadPlugin` 调包注册表
  - **桥引用启动期捕获** + `Object.freeze(mohenBridge)` / `Object.freeze(__mohenHost)` + `Object.defineProperty(writable:false, configurable:false)`——防包装/窥探/替换
  - **`FunctionCtor = Function` 启动期捕获**：防恶意插件替换全局 Function 后包装 factory 窃取他插 token
  - **callId 随机化**（`c{seq}_{uuid8}`）：防枚举顺序 id 伪造 onResult 污染调用结果
  - 兜底：旧式全局 `window.mochen` 用固定 token `'__global__'`，原生仅映射空全局作用域
- 残余风险：同 realm 全局污染无法彻底隔离（真隔离需每插件独立 WebView，后置）

**问题 3：插件分发完整性（https + SHA-256 校验）**
- 隐患：index.json 无哈希/签名，`fetchPluginCode` 下载即执行——仓库被投毒/中间人替换 = 任意代码执行
- 修复（PluginRepoService.ets + PluginRepoPage.ets + mohen-plugins）：
  - 仓库地址**强制 https**（addRepo 无协议自动补 https://、明文 http 拒绝；fetchIndex/fetchPluginCode 下载前再校验）
  - index.json 每插件条目新增 **sha256** 字段（10 条全部补齐，`0520a78` 已推 Gitee）
  - 安装/更新下载后 **SHA-256 逐字节校验**（cryptoFramework createMd('SHA256')）；索引缺 sha256 或校验不匹配一律拒绝安装
- 兼容性：旧 App（<0.9.6）忽略 sha256 字段照常工作；新 App 拒绝无哈希索引条目（严格模式）

**验证（模拟器 Mate 90 Pro 全链路）**：
- 修复过程发现并解决一处回归：runtime.html 函数名拼写不一致（`makeMochen` 定义 vs `makeMohen` 调用）导致沙箱 boot 失败（`Uncaught ReferenceError`）——已统一
- 仓库添加（https 强制+sha256 解析）→ 在线安装漫画1234（13182B 下载，SHA-256 匹配 `b84d73f8…`）→ token 装载（`plugin loaded`）→ invoke 鉴权通过（meta/reqHeaders ok）→ 图源页在架显示 ✓
- 工具链：`uitest uiInput click/inputText`（坐标以 `uitest dumpLayout` bounds 为准）、`snapshot_display` + 多模态识别替代肉眼走查

**版本**：0.9.6(1000906)；mohen-plugins HEAD=`0520a78` 已推 Gitee。

### ✅ 已完成（2026-12-09，v0.9.7 用户代码评审九项整改）

**背景**：v0.9.6 后用户对主仓做代码评审，提出 9 项整改（超时/异步/身份/死代码/测试资产/文档/lint/远程备份），本轮全部落地。

1. **invoke 超时分级**（JSRuntimeHub.ets）：一刀切 120s 改为两级——轻调用（meta/reqHeaders/fetchPageImage 等）默认 `INVOKE_TIMEOUT_MS=25s`，重方法（fetchPopularManga/fetchLatestUpdates/fetchSearchManga/fetchMangaDetails/fetchChapterList/fetchPageList/fetchFilterList，列表含逐页 HTTP+解析）`HEAVY_INVOKE_TIMEOUT_MS=45s`（`HEAVY_INVOKE_METHODS` 名单精确匹配）——卡住 UI 转圈 2 分钟不可接受，超时该报错就报错
2. **桥回传 await 化**（JSRuntimeHub.ets）：`respondBridgeOk/respondBridgeError` 改 async + `await respondHttp`；`onBridgePrefsGet/onBridgePrefsSet` 改 async 全链 await（原先 fire-and-forget，`respondHttp` 内 submit 失败静默）；最外层 javaScriptProxy 方法保持 fire-and-forget（桥回调不容 reject，`respondHttp` 内 catch 日志兜底）
3. **图片重定向基址修复**（JSRuntimeHub.ets `fetchImageViaRcp`）：手动跟跳时相对 Location 原先用**初始 url** 解析，多跳后基址已漂移——改为按**每跳 current** 解析；`resolveRelative` 增强支持目录相对路径（`../`/`./` 归并）与协议相对（`//host/…`）
4. **meta.id 参与安装认领**（PluginManager.ets + ImportedPluginStore.ets）：`SandboxCheck`/`ImportedPluginRecord` 增加 `metaId`（registry.json 新字段，load 兼容旧 JSON 缺省 `''`）；`installFromRepo` 认领链改为 **repoUrl+repoId 精确 → metaId（插件自述身份一致即认回原 id，跨仓搬家/改名不断链）→ name（legacy 兜底，仅本地导入无仓库绑定）**；本地导入/仓库安装均持久化 metaId——安装 id 即外键（ADR-11），身份凭证强于名称可防「改名后重装换号 → 书架数据脱链」
5. **死代码删除**：`source/CopyMangaSource.ets`(297)/`MangaDexSource.ets`(192)/`Manga160Source.ets`(134) 三文件删除（v0.6 全源插件化后原生源已无引用，插件替代在架；git 历史可找回）
6. **测试资产入库**：`%TEMP%\deveco\probe\` 全量探针资产（10 源 HTML/JSON 抓取样本、协议探针脚本、filter_v2 测试集等，105 文件 3.77MB）拷入主仓 `tools/probe/`（排除 node_modules）
7. **文档漂移修正**：README 路线图 v0.8/v0.9 实际完成内容标 `[x]`（本地源/WebDAV 顺延至 v0.10）；DEVLOG 第 3 节架构树对齐当前工程结构（plugin/ 全景、common/ 组件清单）；第 9 节对照表修正「内置源×4」等过期描述；文末时间戳更新
8. **数据层 lint 清理**（约定：仅清数据层核心文件）：
   - `devecocli check lint` 修复 Database.ets `await-thenable` Error（可空 `initPromise` 提升为非空局部再 await；CodeLinter 对可空成员不做收窄）
   - 构建期「Function may throw」批量 WARN：MangaRepository(171)/BackupService(98)/Database(1) **全部清零**——SDK 调用统一 try-catch 带上下文重抛 + `rsLong/rsString/rsDouble/closeRs` 安全读取助手（行为不变）；BackupService 顺带修复 `importBackup` 读文件抛错时句柄不关闭的泄漏 + 删除 insertNetworkManga 未使用的 `bucket` 死变量；全项目 318 → 64 条（其余在 plugin/pages 层，见 Backlog）
9. **主仓远程备份**：remote 配 `https://gitee.com/constantine1/mohen.git`（私有仓，与插件仓同账号），`push -u origin master`——代码+历史异地备份；`.gitignore` 已排除 build-profile.json5（签名材料不进 git）

**验证**（模拟器 Mate 90 Pro `127.0.0.1:5557`）：
- arkts_check 干净（仅 6 条 SDK 固定误报）+ `devecocli build` SUCCESS（2 次，含数据层重写后）
- 冷启动自动装载 p100201：`invoke meta ok in 7ms`（token 链路正常）
- 探索 → 漫画1234 浏览：`fetchFilterList ok 1907ms` / `fetchPopularManga ok 3303ms`（重方法 45s 档实测通过，热门列表 12+ 条渲染）
- 书架页（空态）经重写后的 `getFavoriteManga`（rsLong/rsString 助手路径）正常渲染

**版本**：0.9.7(1000907)。

### ✅ 已完成（2026-12-09，v0.9.8 用户代码评审两项根因修复）

**背景**：v0.9.7 后用户复审指出两项比表面更深的设计缺陷（id 复用根因 / 备份恢复空库落不了地），本轮修复。

1. **插件 id 分配高水位**（PluginManager.ets + ImportedPluginStore.ets）：
   - **根因**：`nextImportedId()` 按当前 adapters 取 max——删掉最大 id 插件后再导入一个 **meta.id 和 name 都不同**的新插件会拿到复用 id，旧插件遗留的收藏/进度（`manga.source_id = 旧 id`）串到新插件上（ADR-11 认领链只覆盖「更新/改名」，没覆盖「删除后新装」）
   - **修法**：持久化「已分配 id 高水位」`plugin/id_high_water.json`（分配即写入）；`nextImportedId(ctx)` 取 `max(100201, 水位+1, 适配器现存+1, registry 现存+1)`——删除插件只摘 adapter 不回退水位；水位文件丢失/旧版本升级由 registry 现存 id 兜底不回退；启动时 `mountImported` 水位回填（旧版本分配的 id 在插件仍装着时并入水位，升级后启动一次即受保护）
2. **备份恢复空库落地**（BackupService.ets + MangaRepository.ets）：
   - **根因链**：restore() 章节进度只有 UPDATE 从不 INSERT、历史恢复靠 `JOIN chapter`，而 collect() 只导收藏漫画——清数据/新设备恢复时 chapter 表空，进度 UPDATE 0 行命中、历史 JOIN 0 行命中；之后详情页 syncChapters 以 `user_read=0` 插入章节，备份进度永久丢失
   - **修法**：
     - collect() 补导「读了没收藏」的漫画（`favorite_at 非空 OR 有历史 OR 有章节进度`），章节导出按 `manga_id, id` 排序保证占位序确定性
     - restore() 章节进度 UPDATE → **upsert**：行缺失补「占位章节」（`remote_name=''`、`remote_order` 按备份序），行存在只并进度（read/bookmark 取或、lastPageRead 取 max）；manga upsert 的 `favorite_at=0` 落 NULL（读了没收藏不再被误标收藏）；章节/历史引用但备份缺主记录的漫画补最小 manga 行（旧版备份兼容）；导入前 categories/chapters/history 缺字段归一化
     - syncChapters() ON CONFLICT 分支增加 `remote_order = excluded.remote_order`：占位章节的 0 基序必须靠首次同步刷成正式序号，否则与同步插入的 0 基序混序破坏翻章/续读（user_* 仍原样保留）
   - 备份格式 version 1→2（新增非收藏 manga 语义，恢复侧兼容 v1）

**验证**：
- SQL 语义：sqlite 内存库 10 断言全过（schema DDL 抄自 Database.ets）——空库恢复 manga upsert（favoriteAt=0 → NULL）、章节 upsert 补占位行带进度、历史 JOIN 占位行落地、重复恢复合并（order 不动/read 或/bookmark 或/lpp max）、syncChapters 占位行刷正式序号且 user_* 保留、引用缺失 manga 静默 0 行不崩、collect 新查询语法
- 模拟器（Mate 90 Pro `127.0.0.1:5557`）实证 id 高水位链路：装 v0.9.8 首启（mountImported 回填水位=100201）→ 图源管理删除 p100201 → 插件仓库重装漫画1234 → **安装 id=100202 非复用 100201**（hilog `仓库插件安装成功: 漫画1234 v2 (id=100202)`）
- 回归：冷启动插件就绪（invoke meta 9ms）、p100202 浏览正常（fetchFilterList 1848ms / fetchPopularManga 2962ms，热门列表渲染）、arkts_check 干净（仅 6 条 SDK 误报）、build SUCCESS、数据层 0 条「may throw」WARN（强制重编译验证，仅余 7 条 pages 层弃用告警属 Backlog）

**版本**：0.9.8(1000908)。

### ✅ 已完成（2026-12-09，通用造源探针 CLI）

**背景**：`tools/probe/` 下十几个硬编码站点探针脚本（probe_woimh.js / probe_doge.js / check_bzorg_hots.js …）各自为战——每接一个新源都要复制改一遍。收敛成一个零依赖通用工具。

**实现**（`tools/probe.js`，Node 18+，零第三方依赖）：
- `node tools/probe.js <url> [选项]` 抓取任意 URL / `--file` 离线分析已有 fixture（不联网）
- HTML：轻量正则 DOM（script/style/注释等长空白抹除保 index）→ 候选选择器三档输出——重复结构（≥3 次命中且父签名集中 ≥60%，高可信卡片组）/ 高频 class / id 锚点 / data-* 属性，均带命中数 + 父签名 + 内文样本
- 链接模式：href 按数字归一（`N`/长 hex→`{HEX}`，含查询串 `?page=N`）聚合，翻页/详情路由一目了然
- JSON：顶层字段 + 数组字段路径/长度/首元素 keys（doge「JSON 内嵌 HTML 片段」场景可辨）
- fixture 自动落盘 `tools/probe/out/<slug>/`（已 gitignore）+ `--json/--json-only`（NDJSON 管道友好）+ `-H/--referer/--ua/--timeout/--max` 常用抓取选项

**评审修正（本轮 review 发现）**：链接模式原只取 `URL.pathname`，`?page=N` 查询串翻页信号被折叠丢失（实测复现）——search 一并纳入归一；HTML 注释内标记会污染候选计数——注释等长抹除；`base` 移出循环。

**验证**：离线 fixture（woimh HTML：`.mh-item`×35 卡片 + `/book/mhN`×105 详情路由；doge/kanman JSON 结构）+ 实网抓取 woimh（200，51806B，分析一致）+ 查询串分页/注释污染/坏域名/未知选项四路径单测通过（exit code 正确）。

### ✅ 已完成（2026-12-10，v0.10 下载队列聚合卡重构）
- **架构**：按「进行中/已下载」分组的队列页——组头（封面 + 书名 + 章节数 + 进度 + 组级暂停/继续/取消）+ 可展开行级明细（就地走字）
- **合并刷新**：@Observed 模型 + @ObjectLink 子组件就地变更，ForEach key 只含业务身份（`g-{mangaId}`/`dl-{id}`），彻底避开踩坑 #43 的销毁重建
- **组级操作**：组级暂停一次生效（迭代停止调度而非逐项抢跑）、组级继续、组级取消弹窗（「取消下载/保留/全部取消」三态）、行级暂停/继续/删除弹窗
- **回归全过**（模拟器 1280x2720）：活跃下载期组暂停/继续、展开明细、行内操作、取消弹窗、空队列态、已下载分组
- 已提交 `cc812e1`（3 文件 +750/-251）

### ✅ 已完成（2026-12-10，v0.10.1 P0 措辞红线 + 操作流压缩）
按 NEXT-TASKS 2.1/2.3/2.6 执行，模拟器全流程验证通过：
- **措辞红线（P0）**：README.md「官方维护的插件库」→「本应用不内置、不推荐任何图源仓库」声明；PluginRepoPage 占位符改 `https://example.com/your-repo/raw/master/`；PluginRepoService 注释去「官方」；DebugConsolePage「推荐」→「热门」（与 SourceBrowsePage 术语统一）。App 内已无「官方/推荐源/内置源/精选源」字样
- **2.1 书架卡片直达**：单击卡片 → `continueReading()` 直达阅读器（实测单击进 3877 寻找救援 ✓，返回直回书架 ✓）；长按菜单收敛为「查看详情/移出书架」
- **2.3 收藏自动返回**：详情页确认收藏（选分类）→ toast「已加入书架」+ 自动 pop 回上一页（实测：源浏览页进未收藏详情 → 加入书架 → 自动回源浏览页 ✓）；主次按钮按收藏态切换——未在架「加入书架」accent 主 / 已在架「开始阅读」accent 主 +「已在书架」次 ✓
- **2.6 书架置顶续读卡**：`getLatestFavoriteHistory()`（history JOIN chapter JOIN manga，仅收藏 manga，read_at DESC LIMIT 1）+ EventBus（EVENT_HISTORY_CHANGED）驱动；置顶卡单击共用 continueReading 路径。实测：开 3875 → 返回书架 → 置顶卡即时变「3875 虫军覆灭」（事件刷新路径 ✓，冷启动查询 ✓）
- **踩坑 #45**：置顶卡首版 `recentCardBuilder(this.recent)` 按值传参不刷新（@Builder 调用点固化），改为扁平 @State 原语 + 无参 @Builder 直读 `this.`（详见踩坑记录 #45）

### ✅ 已完成（2026-12-10，v0.10.2 全局搜索 2.2/2.5）
- **探索页顶层入口**（BrowsePage 图源子页顶部）：「搜索全部图源」→ push `globalSearch`（router_map 注册）
- **GlobalSearchPage**：一次关键词并发查询所有**已启用**源 `fetchSearchManga(1, kw, {})`，结果按源分组展示；逐源完成就地更新（先完成先显示），源级状态独立（搜索中转圈 / N 个结果 / 无结果 / 搜索失败）
- **刷新架构沿用队列页定稿**：@Observed `GlobalSearchGroup`（sourceId/status/results）+ @ObjectLink 组子组件；ForEach key `g-{sourceId}-{gen}`，gen 编入 key 防同页改词重搜时旧组组件复用绑定旧模型
- **gen 竞态防护**：`searchOne` 捕获发起时的 gen，迟到的旧结果（gen 不匹配）直接丢弃，防止旧慢源覆盖新查询
- **2.5 结果卡片直接收藏**：卡片带「+ 加入书架」→ `insertNetworkManga → setMangaFavorite` → toast 免弹、就地切「✓ 已在书架」→ 书架即时可见（不进详情、不弹分类）；已收藏项预标记（`getFavoritedKeys()` 一次查询书架 `${sourceId}:${url}` 键集，避免逐条查询）
- **封面**：组视图内 ImageFetcher 按源解析（@Watch 感知 results 填充后触发）
- **模拟器验收**：入口→搜索「武炼」三源并发（7 结果/无结果/30 结果）；包子组已收藏的武炼巅峰预标「✓ 已在书架」✓；点漫画1234 组「+ 加入书架」就地切换 + 书架出现该书 ✓；同页改词重搜 gen 防护 ✓

### ✅ 已完成（2026-12-10，v0.10.3 Phase C 本地源 900001，v0.10 收官）
- **LocalSource**（`source/LocalSource.ets`，id 固定 900001「本地漫画」lang='other'，不参与插件 id 高水位）：根目录 = `DownloadManager.getRootDir()`（filesDir/downloads）；子文件夹=作品（url=目录名），章 url=作品目录/章目录；`.`开头或`.tmp`结尾目录跳过（下载中半成品不进列表）；图片白名单 jpg/jpeg/png/webp/gif/bmp/avif；`cover.*` 不当页；同作品根下散图合并为「散图」章（url 后缀 `::loose`）
- **排序与显示**：`naturalCompare` 自然排序（0001<2<10）保证 pad4 目录序=章序；章节显示名去 `^\d+\s+` 序号前缀（pad4 只保排序不进显示）
- **元数据**：ComicInfo.xml 正则提取 Series/Writer/Summary；封面三级 fallback（cover.{ext}→第一章第一页→空）；dateUpload 简化为 0；CBZ/ZIP 压缩包扫描列为后续增强（本轮只做文件夹版）
- **注册式注入**：`SourceManager.registerLocal(src)`（Index.aboutToAppear 注册）+ `getSources()` = [localSource?].concat(PluginManager.getSources())——规避 LocalSource→DownloadManager→SourceManager 循环 import；下载缓存保持在线源 id（下载缓存≠本地源，两机制共用落盘格式）
- **模拟器验收（下载产物即测试数据，hdc 无法访问应用沙箱，手工放置改为契约同构的已有下载产物）**：探索页「其他语言」组出现「本地漫画」✓；浏览页列出 downloads 全部 3 部作品（武炼巅峰/我的微信连三界/我的微信连三界 (2)）✓；详情页 ComicInfo 作者「噼咔噼, PIKAPI噼咔噼运营」+简介解析 ✓、9 章 ✓；打开 3876 赌命 69 页全 `file:// READY` 零网络渲染 ✓；续读进度独立记录（读 3876 后续读自动变 3875）✓；本地源内搜索过滤（「微信」→2 部）✓；全局搜索含本地源组（1 结果）+ 结果卡片直接收藏「✓ 已在书架」✓；书架显示本地条目（8 未读 badge）✓
- **踩坑 #46/#47**：增量 build 缓存吞掉 BrowsePage 已提交改动（重新 build 恢复）；uitest dumpLayout dump 全部窗口（web 内容混前置，应用节点要 grep）

### ✅ 已完成（2026-12-10，v0.10.4 首启引导 2.7 + 仓库粘贴检测 3.1/3.2/3.3/3.4，PasteButton 授权链路待真机）
- **2.7 首启新手引导（模拟器全链路 PASS）**：
  - `common/AppFlagsStore.ets`（新建）：filesDir/app_flags.json `{"firstLaunchDone":true}`，isFirstLaunchDone/setFirstLaunchDone（沿用 PluginRepoStore 的 fileIo JSON 模式，项目无 Preferences 依赖）
  - `pages/OnboardingPage.ets`（新建）：三屏 Swiper——📚「从添加第一个图源开始 · 你添加什么，就读什么」/ 🔗「添加图源仓库 · 复制链接后到『我的 · 图源管理』粘贴，一键添加」/ 📖「找书 → 加入书架 → 单击继续读」；跳过常驻右上（跳过 = 看完）；圆点指示器 200ms 动画；无「官方/推荐」字样、无预置地址（措辞红线 P0 同源）
  - 集成：Index Navigation 外层 Stack 顶层覆盖（不进路由栈、不被 NavDestination 覆盖）；aboutToAppear 首启判断；设置页「关于墨痕」弹层加「查看新手引导」重看入口（EventBus `EVENT_SHOW_ONBOARDING`）
  - 验收 PASS：首启三屏全渲染 ✓；「下一步」×2 →「开始使用」回书架 ✓；force-stop 冷启不再显示（firstLaunchDone 生效）✓；设置 → 关于 →「查看新手引导」重现引导 ✓
- **3.1 剪贴板检测：方案 A（启动自动检测）受系统权限模型阻断，改粘贴控件方案**：
  - 方案 A 曾完整实现（Index 冷启 getData() → probeRepo → GlassModal 预览确认、clipboardDeclined 会话级防骚扰、三入口共用探测），模拟器实测不弹预览 → 排查确认根因：**`ohos.permission.READ_PASTEBOARD`（API 12+）是 ACL 受限权限**——module.json5 声明后直接安装失败（`install failed due to grant request permissions failed`），第三方应用不可申请，调试自动签名不支持该 ACL（踩坑 #48）；未声明权限时 getData() 静默 reject，表象「检测代码在但永不触发」
  - 合规替代：**PasteButton 系统安全控件**（用户点击即临时授权读剪贴板，无需任何权限声明）；Index 自动检测代码整体移除，module.json5/string.json 权限声明回滚（不在提交内）
  - `PluginRepoPage`：输入框右侧「粘贴」PasteButton → 点击读剪贴板 → `https://` 链接自动填入输入框并探测预览；非完整文本只填入 + toast 提示手动点「添加」；`http://` 拒绝
- **3.2 probeRepo 独立 API + 3.3 预览确认 + 3.4 失败诊断**：
  - `PluginRepoService.probeRepo(url)`：trim + 无协议补 https、明文 http 拒绝、fetchIndex 解析错误包「索引解析失败：」上下文——粘贴/手动输入/将来二维码入口共用
  - `addRepo` 改「先探测后确认」：探测成功 → **页内预览卡**（「探测成功，确认添加？」+ 名称 + 去协议地址 +「含 N 个图源 · M 个带校验信息」+ 取消/确认添加）→ 用户点「确认添加」才入库；探测失败 toast 具体原因；probing 状态防连点（按钮「探测中…」）；重复仓库不重复提示（repos indexOf 查重）
  - **验收状态（模拟器全项 PASS，2026-12-10）**：首启引导全链路 PASS（见上）；PasteButton 渲染 ✓（dump「粘贴」[712,744][992,884]）；手动输入 → 添加 → 探测 → 预览卡渲染 ✓（「探测成功，确认添加？」「含 10 个图源 · 10 个带校验信息」+ 取消/确认添加）；预览卡「取消」→ 不入库 ✓、「确认添加」→ 入库 + 插件列表拉取 ✓、测试后删除恢复原状 ✓；3.4 坏地址 → toast「探测失败: HTTP 404 for …/index.json」（具体状态码 + 完整 URL，无预览卡不入库）✓；**仅余真机项**：PasteButton 真实触摸 → SUCCESS 授权 → 读剪贴板 → 自动探测全链路（uitest 注入点击疑似被安全控件拒绝，SUCCESS 回调未触发）

### ✅ 已完成（2026-12-10，v0.10.5 检查更新 2.4 追更角标，模拟器全项 PASS）
- **`common/LibraryUpdateService.ets`（新建）**：全库检查更新——`getFavoriteManga(0)` 取全部收藏 → **串行**逐本 `fetchChapterList(mangaToSManga(m))`（避免并发打爆源站）；「有更新」判定 = 拉到的章节 url 中存在本地 chapter 表没有的 → `syncChapters` 事务式增量入库（user_* 用户数据保留、上游移除且未读的章节删除、state_chapter_last_update 更新——全部复用既有实现，零数据层改动）；单本失败不中断（failed 计数）；进度经 onProgress 回调驱动书架按钮文案；返回 `LibraryUpdateSummary{checked/updated/failed/updatedTitles}`（标题最多记 3 个）
- **LibraryPage 集成**：头部右侧「检查更新」chip 入口——运行中变「检查中 i/N」（防连点）→ 完成后 toast 分支：有更新「检查完成：N 本有更新（书名、书名）」（>3 本加「等」后缀）并 emit `EVENT_LIBRARY_CHANGED` 刷新书架（新增章节经「N 未读」accent badge 被动呈现）；全失败「检查失败，请检查网络后重试」；否则「已检查 N 本，暂无更新」；书架空态点入口提示「书架空空如也，先去收藏几本吧」
- **设计取舍**：NEXT-TASKS 2.4 原文「加后台定时 fetchMangaDetails 比对」——后台定时刷新（长时任务/Worker 周期轮询）本轮**不做**，只做手动入口：核心价值（发现更新从主动劳动变被动呈现）由「检查更新 + 未读 badge」闭环覆盖，后台定时成本高（continuousTask 配额/电池）列为后续增强；比对对象用 `fetchChapterList` 而非 `fetchMangaDetails`（章节 url 级比对比章节数比对可靠，且复用详情页同一契约）
- **模拟器验收（2026-12-10，全项 PASS）**：
  - 入口渲染 ✓（「检查更新」[929,195][1210,296]）；点击 → 「检查中 1/6」进度文案 ✓ → 完成 toast「已检查 6 本，暂无更新」✓（第二轮复验）
  - 「有更新」路径（受控构造：全局搜索 2.5 结果卡片直接收藏 0 章新书 → 检查更新应检出全部章节）：收藏「斗破苍穹之药老传奇」（漫画1234 源，不进详情页 0 章入库无 badge）→ 检查更新 → toast「检查完成：2 本有更新（依漫·yicomic、斗破苍穹之药老传奇）」✓ → badge 从无到「177 未读」（accent）✓；同法另两本「斗破苍穹」681 未读、「斗破苍穹(旧)」937 未读 ✓
  - 隐蔽 bug 顺带确认：插件源（包子漫畫）走 WebNavChannel 隐藏 WebView 拉章节列表，dump 中混入网站节点属正常（踩坑 #47 同源），检查流程不受影响 ✓
  - 测试数据保留：三本斗破书留在书架作为 2.4 验收活证据（书架本身即测试数据）；长按菜单移出书架的 uitest 长按注入不触发 bindMenu（click 有效/longClick 被 ArkUI 手势识别吞），系 uitest 限制非功能缺陷，留待真机/手工验证



### ✅ 已完成（2026-12-11，v0.10.6 沉浸光感开启 + 选项标签 Select 化，模拟器全项 PASS）
- **应用级沉浸光感（API 26 空间化视觉）**：module.json5 增 metadata `ohos.arkui.UIMaterial.state=enable`——系统组件（Slider/Toggle/**Select**、弹窗/菜单/toast）全页面生效；其余组件仅在 Navigation/NavDestination 标题栏或底部 TabBar 生效。开启后**不建议**再设 barBackgroundColor/barBackgroundBlurStyle（自定义背景会遮挡材质），既有自绘玻璃组件不受影响
- **ReaderScreen 两组选项 Select 化**：阅读模式（纵向滚动/横向翻页/垂直翻页）+ 屏幕方向（跟随系统/竖屏/横屏）由 3-chip 横排胶囊改 `Select` 下拉——修掉窄屏 3-chip 文字截断隐患 + 获得 Select 沉浸光感（应用级开启后 Select 全页面生效，自绘 Text 胶囊则不在保证范围）；`modeIndexOf/modeOfIndex/modeLabelOf` + `orientationIndexOf/orientationOfIndex/orientationLabelOf` 六个映射方法（枚举↔索引↔文案），`onSelect` 回调写 @StorageLink 持久化 + `applyOrientation()`；屏幕方向锁定横屏实测屏幕真旋转（root bounds 1280x2832 → **2832x1280**），选回「跟随系统」恢复竖屏
- **SettingsPage 默认阅读模式 Select 化 + 一行式内联直改（两轮用户反馈后定稿）**：初版沿用「阅读器设置」入口行 → GlassModal 弹窗内 Select（两跳）；用户指出「点开弹窗再下拉」操作流冗余——**砍掉整个弹窗**（删 `readerSettingsVisible`/`readerSettingsBuilder`/「完成」按钮）；再反馈「下拉条改短放标题右边、压扁卡片高度」——定稿为**一行式卡片**：Row 内左「阅读器设置」标题（layoutWeight(1)）+ 右紧凑 Select（`width(150)` + `controlSize(ControlSize.SMALL)` + 字号 13），卡片高度与普通设置行一致（约 100px vs 内联 Column 版 320px），padding 压为上下 10 左右 14；Select 直接绑 `this.readerMode` 无参数传递，初版顺带发现的 subtitle 不联动 bug（踩坑 #45 同族）随弹窗删除一并消解
- **其余自绘 chips 取舍**：LibraryPage 分类条（横向滚动无截断）、SourceBrowsePage 热门/最新、SourcePrefsSheet select 字段 chips **保留自绘**——换 Chip/SegmentButton 不在「文档保证全页面光感」清单内（仅 Slider/Toggle/Select 明确），且会破坏既有 accent/chip_bg 玻璃视觉体系；本轮只把「3 选项横排有截断风险」的组换 Select（收益双份：防截断 + 光感）
- **模拟器验收（2026-12-11，全项 PASS）**：阅读器菜单两组 Select 渲染 ✓（「纵向滚动」「跟随系统」当前值正确）→ 阅读模式下拉 3 项 ✓ 选「横向翻页」值切换 ✓ → 屏幕方向下拉 3 项 ✓ 选「横屏」屏幕旋转 2832x1280 ✓ 选回「跟随系统」恢复 ✓ → 设置页一行式卡片 ✓（「阅读器设置」[106,1046] 左 + Select「纵向滚动」[649,1028] 右同高 ~100px，与普通行一致）→ 列表内直接下拉 3 项 ✓（紧凑宽度 486px 菜单贴 Select 对齐）→ 测试数据还原（阅读模式/默认模式均回「纵向滚动」）✓；横屏菜单布局正常（两组 Select 随窗口宽度自适应）✓

### ✅ 已完成（2026-12-11，v0.10.6 第三轮：UI 审计清单 C/D/E 三项清理 + Select 跨页回显闭环，模拟器抽验 PASS）
- **背景**：`UI-AUDIT.md` 静态审查清单在前两轮修完 A1/A2/A3/B 后遗留 C（热区偏小）/D（字号过小）/E（无障碍标签全缺失）三项 + 一个未验证边角（Select 跨页回显）；用户确认三项全做
- **E 无障碍标签（上架合规项，5 处符号按钮）**：`‹` 返回（ReaderScreen）/ `✕` 清空搜索（SourceBrowsePage）/ `▾▸` 收起·展开（DownloadQueuePage 组头，文案随 expanded 状态切换）/ `✕` 取消下载（DownloadQueuePage 组头）/ `+` 新建分类（LibraryPage）补 `.accessibilityText()`；`›`（settingRowBuilder 行内装饰，行本身有文字语义）不加
- **C 热区扩大（3 处重点，HIG 最小 40vp）**：`▾/▸` 展开 20×28→32×40；`✕` 清空搜索 32×32→40×40（模拟器 dump 实测 140px≈46.7vp ✓）；`新建` Button 36→40（与旁 TextInput 40 等高更齐）
- **D 字号提升（6 处）**：操作/正文类 11→12（全局搜索「✓已在书架」「+加入书架」、下载错误原因）；占位/角标/标签类 10→11（历史占位书名、MangaCard badge、仓库「18+」）；**保留项**：DebugConsole（调试页）、11vp 辅助文字（章节日期/已读/下载角标、prefs hint、插件版本号——HIG 辅助文字合规）
- **Select 跨页回显验证（审计遗留疑问，闭环）**：设置页选「垂直翻页」→ 回书架 → 进阅读器（直接以 vertical 模式打开，AppStorage 全局生效）→ 菜单 Select `.value` 显示「垂直翻页」✓、下拉第三项 `.selected=true` ✓——`.selected(index)+.value(label)` 双常规属性跨页同步正常，「外部改值可能不同步」的理论担忧实测不成立
- **模拟器抽验（PASS）**：书架 badge「N 未读」11vp 渲染正常 ✓；SourceBrowsePage 搜索输入后 `✕` bounds [844,367][984,507]（140px 热区）✓；清空恢复正常 ✓
- `UI-AUDIT.md` 复核表已全部更新，A/B/C/D/E 五类闭环归档

### ✅ 已完成（2026-12-11，v0.10.6 收官：沉浸光感真机验证闭环，配置确认生效）
- **验证动机**：真机 Select 下拉截图多模态分析描述「纯白不透明、未见毛玻璃」，需判定是光感未生效还是材质视觉特征
- **运行时状态验证（权威判据）**：临时在 SettingsPage aboutToAppear 调 `uiMaterial.getMaterialInfo()` 打 hilog → 模拟器返回 `{"state":1,"type":2}` = **MaterialState.ENABLE + MaterialType.IMMERSIVE**——module.json5 应用级配置确认生效（文档钦定的运行时验证 API）；验证完移除临时代码，仓库无残留
- **真机条件确认**：Pura X Max `const.ohos.apiversion`=26（OpenHarmony 7.0.0.130）满足沉浸光感 API 26 要求
- **视觉判定结论**：下拉菜单「纯白/浅色不透明」正是 **THICK 厚材质设计特征**（高模糊近乎不透明，弹窗类组件文档明示用 THICK/ULTRA_THICK 做「内容与背景的清晰视觉分离」），白色 THICK 叠浅色卡片视觉即近纯白——非缺陷；真机（浅底）+ 模拟器（深色漫画底）双截图分析一致
- **文档新知沉淀**：① Select 下拉按钮材质（`systemMaterial`，ENABLE 默认 ULTRA_THIN + interactive + lightEffect 按压光效）与下拉菜单材质（独立 `menuSystemMaterial`，默认 THICK）**相互独立可分别调**；② 组件级优先级高于应用级，关闭用 `uiMaterial.Material.empty`（undefined=恢复默认 ≠ 关闭）；③ ENABLE 自动光感清单比先前记录的更广：Dialog/Toast/AlphabetIndexer/**ChipGroup/Chip**/Select/菜单控制/Toggle/**SegmentButton(V2)**/Slider/SelectionMenu/Navigation/NavDestination + Tabs 悬浮页签——先前「Chip/SegmentButton 不在清单」的记录有误，但自绘 chips 保留决策不变（自绘组件不获自动光感，玻璃视觉体系已定）

### ✅ 已完成（2026-12-11，v0.10.7 lint 收敛批次：30+ 编译警告清零，20 文件 +263/-130，模拟器 7 项关键路径回归 PASS）
- **背景**：`devecocli build` 长期存在 deprecated/may-throw 警告；增量编译只吐改动文件的警告（踩坑 #46 同族），真实总数须 `devecocli build clean` 全量才能看清
- **弃用 API 迁移（静态警告源头消除）**：① `AlertDialog.show` ×10 → `this.getUIContext().showAlertDialog()`（UIContext 无 getAlertDialog，文档「固定样式弹出框」确认正确迁移路径；首批 getAlertDialog 写法编译报 Property does not exist 后修正）；② `getContext(this)` ×3 → `this.getUIContext().getHostContext()` 判空（Index.ets 既有先例模式）；③ 全局 `px2vp` ×2 → `this.getUIContext().px2vp()`
- **may-throw 异常防护 20+ 处（按异常语义分类处理）**：fileIo 五件套（accessSync/mkdirSync/openSync/writeSync/closeSync）遍布 AppFlagsStore/RecentSourceStore/PluginRepoStore/PluginPrefsStore/ImportedPluginStore/DownloadManager/ImageFetcher——**吞掉+日志**（best-effort：目录兜底、封面写盘、deleteCode）/**重抛 Error 带上下文**（关键写路径：saveRecords/writeCode/saveIdHighWater/renameSync「rename 失败=落盘失败由 pumpLoop 标 FAILED」/readTextFromUri）/**空 catch**（close 失败无需恢复）；crypto sha256Hex（createMd/update/digest 包裹重抛「sha256 计算失败」）；rcp.createSession ×2、webview runJavaScript、resourceManager.getRawFileContent 同包裹模式（BackupService 先前批次已全防护，本轮免改）
- **HttpHelper.requestOnce 内联回 getString**：try-finally 无 catch 被 lint 盯上，而 catch-rethrow 又踩 `arkts-limited-throw`（throw 不能接受任意类型值，`throw e as BusinessError` 编译报错）——解法是把 requestOnce 拆回 getString 重试循环内联（req.request 调用点落在 catch 处理域内），destroy 清理用 finally 保持即用即毁，重试语义零变化
- **ReaderScreen 2in1 适配**：`deviceInfo.deviceType === '2in1'` 跳过 setPreferredOrientation（API 对 2in1 不可用，静态警告源于此；判断后仍留一条「unavailable to 2in1」静态提示属编译器无法识别运行时分支，合理保留）
- **合理保留的 5 条警告（不可消除）**：crypto SysCap ×3（createMd/update/digest「not supported on all devices」标注过保守，SHA256 全设备实支持且已 try-catch 护）、2in1 不可用 ×1（见上）、READ_PASTEBOARD 权限提示 ×1（PasteButton 点击授权合规路径的静态误报，申请该权限反而违反上架合规）
- **模拟器回归（7 项 PASS）**：Smoke ✓ / 检查更新（HttpHelper 网络层）✓ / 阅读器单击直达+onReaderTap px2vp 迁移+菜单呼出 ✓ / 浏览页最近使用分组（RecentSourceStore.load）✓ / SourceBrowsePage 打开（push+getHostContext 迁移）✓ / 下载「中奖公告」1 页章（enqueue→rename→done 全链路+长时任务 acquire/release）✓ / 屏幕方向横屏锁定 root 2832×1280 旋转→跟随系统恢复竖屏 ✓
- **新踩坑（#51）**：`arkts-limited-throw`——catch 变量直接 `throw e as BusinessError` 不合法（throw 语句不接受任意类型断言值），须转 `new Error()` 或改变结构让调用点落处理域

### ✅ 已完成（2026-12-11，书架分类频闪修复 + 封面三层自愈：真机/模拟器双验证 PASS，插件 v3 已推）
- **背景一（频闪）**：真机反馈书架分类快速切换「全部/默认」时封面网格反复闪骨架屏。
- **频闪根因与修法（`5c44b50` 已推）**：selectCategory 置 `loading=true` → 骨架屏整格替换 Grid + GridItem 250ms 淡入，快速切换时两组「骨架→内容」动画叠加即频闪；另有旧异步回写串数据风险。修法：**分类切换不再闪骨架**（本地 DB 查询毫秒级完成，骨架语义留给网络加载页）+ `loadGen` 代际防护（过期异步不得回写 mangaList/unreadMap/loading）。取舍：debounce 会引入切换延迟手感差，代际防护保住「最后一次点击立即正确」。
- **背景二（封面空白）**：真机收藏两本狐妖小红娘书架封面空白，15:43 会话无日志无法精确复盘；按三个结构性缺口全面加固（当前会话全链路正常已证，历史失败无法复现属预期）：
  1. **挂载竞态**：冷启 t+0.2s resolveCovers 先于插件挂载执行，`callRaw` 阻塞等 readyPromise，链路任一环瞬断即空白且无重试 → **PluginManager.trackMount**：启动挂载（含失败）全部结束后广播 `EVENT_SOURCE_CHANGED`（pendingMounts 计数，日志「全部插件装载流程结束，广播源就绪」）；LibraryPage 新增 sourceReadyListener 重跑 resolveCovers + loadRecent，只补未解析成功的封面。
  2. **签名 URL 过期无刷新**：mh1234 封面带 `st=...&e=...` 签名（约 3 天有效），过期 + imgcache 被系统清理时远程/缓存双失败永久空白 → **refreshCoverAfterFailure**：resolveCovers 失败 catch → `fetchMangaDetails` 拉最新封面 → 变更则 `updateMangaDetails` 入库 → 重取一次；`coverRefreshTried: Set<number>` 每本每会话限一次防打爆源站；同地址重试覆盖瞬时故障；不 emit 事件防自激。
  3. **失败静默**：空 catch 无日志 → 诊断日志保留为常规日志（cover skip / fetch failed / refreshed / refresh failed + MangaCard cover ok / load error）。
- **插件 v3（mohen-plugins `e937dbb` 已推 Gitee）**：mh1234.js 适配站点详情页改版——封面节点 `img.comic-cover`（已失效）→ `img.mint-work-cover`（id=mintWorkCover），旧选择器保留降级；meta version 2→3 + index.json sha256 同步。模拟器 App 内「插件仓库→更新」走真实分发链路装 v3 成功（sha256 完整性校验通过）。
- **验证闭环**：
  - 真机冷启时序：t+0.35s 远程直连 cover ok → 5 插件就绪 → 「广播源就绪」（新增）→ 重试封面 → file:// 缓存命中（imgcache 2411c0b0a9f5bbb0124.img / 78b122a0c9dabf8661.img），闭环 230ms。
  - 模拟器失败注入端到端：DB 直改 manga 1 封面为 bogus 404 URL（deadbeef404.webp）→ 冷启 `cover load error 410` → `cover fetch failed ×2`（初始+挂载后重试）→ 刷新限频只跑一次 → v3 插件提取新签名 URL（fe/75/7a9a...&e=1797120000）→ `updateMangaDetails` DB 落库（WAL 验证）→ 下载 → `cover ok file://` → 像素确认治愈（57052 uniqueColors / 167 亮度 vs 空白 88 色 / 238）+ 多模态确认所有封面有插画。
  - 频闪回归：模拟器快速交替 全部/默认 双向落点正确 PASS。
- **诊断方法论沉淀**（见新踩坑 #52）：fnv1a 缓存文件名必须按 JS 有符号语义复算；真机/模拟器沙箱 shell 可直读（imgcache/插件/RDB），RDB 拉取须带 `-wal`；失败注入通道 = force-stop → 拉 db+wal → Python 改写 + `wal_checkpoint(TRUNCATE)` → 推回 + 删设备 wal/shm → 冷启观察自愈。
- **遗留**：真机 mh1234 仍 v2（设备 WiFi 掉线未完成在线更新）——设备回来走 App 内插件仓库更新即可，App 侧修复不依赖插件版本；封面诊断日志后续可按需收敛。

### ✅ 已完成（2026-12-14 外观主题实装 + persistProp 时序存量隐患修复，模拟器全项回归 PASS）
- **外观主题**（设置页最后一个「开发中」占位清零）：「外观主题」行改一行式卡片（同阅读器设置款，左标题右紧凑 Select）——跟随系统/浅色/深色三档；切换即 `ApplicationContext.setColorMode`（COLOR_MODE_NOT_SET/LIGHT/DARK）+ AppStorage 持久化；setColorMode 补 try-catch（may-throw 防护）。
- **架构**（官方深色模式 FAQ faqs-arkui-1266 模式）：EntryAbility loadContent 回调内注册 persistProp → 同步读回 AppStorage → setColorMode；设置页 onSelect 即时生效；Index 页不参与（Entry 页属性不能早于 loadContent 回调绑定持久化键，见踩坑 #53）。
- **persistProp 时序存量隐患修复（踩坑 #53）**：v0.2 起 `PersistentStorage.persistProp` 一直错放 `onCreate`——写路径正常、启动回填永不发生：外观主题冷启失效仅是显影剂，**readerMode/readerOrientation 同病**（改阅读模式后冷启静默重置回默认，因默认值即测试值 + 历次验证均为会话内跨页同步而从未暴露）。三个 persistProp 全部迁至 loadContent 回调，回填链路治愈（横向翻页冷启保留验证 PASS）。
- **回归**（模拟器）：深色即时（22.7）/ 浅色即时（239.4）/ 深色冷启持久化（「主题已应用: dark」+ 书架亮度 80.3 vs 浅色 194.6）/ 阅读模式冷启回填 / 三档切换往返 / 环境恢复默认。
- **取舍**：不用 PersistenceV2 globalConnect（官方推荐迁移方向）——保持与存量 readerMode 的 PersistentStorage 体系一致，最小 diff；后续整体迁移时再统一。

### ✅ 已完成（2026-12-14 跨源迁移实装，模拟器端到端验证 PASS）
- **跨源迁移（v0.11 MigrateScreen 对位，探索页第三 Tab 占位清零）**：书架收藏漫画从 A 源换绑到 B 源，保留收藏/分类/进度/历史/下载记录。四步流程（pages/MigratePanel.ets）：收藏列表（源名+章数+未读）→ 选目标源（启用源，排除当前源与本地源 900001）→ 搜索匹配（预填标题、剥离尾部「(N)」去重标记）→ 确认迁移（新旧对照卡 + 章节数 + 说明）。
- **数据层 MangaRepository.migrateManga（单事务换绑）**：目标 (source_id, remote_url) 冲突——已收藏抛用户可读错误（业务错误绕过 dbWrap 原样抛出）、未收藏浏览残留连章清掉让位（下载文件保留磁盘）；UPDATE manga 换绑（user_* 字段不动，收藏/分类自动保留）；删旧章重建（user_read/user_bookmark/user_last_page_read 按 remote_chapter_number 匹配迁移，last_page_read 随已读携带）；history/download 重映射（同目标章保留 read_at/updated_at 最新，其余记录删除、文件保留磁盘）；失败回滚整表，commit 后回查统计（carriedRead/historyKept/downloadKept）供 toast。
- **关键修坑**：
  - **踩坑 #54**：relationalStore `querySql` 在显式事务中读不到本事务未提交写——初版「删旧章→插新章→querySql 查新章 id 建映射」拿到删前旧快照，remap UPDATE 撞 UNIQUE(chapter_id) 报 constraint violation（23ms 失败、Python 复现完全正常）。修法：查 id 折叠进写语句子查询（`UPDATE OR IGNORE ... COALESCE((SELECT id FROM ...), -id)`）+ 末尾统一 `DELETE ... NOT IN (SELECT ...)` 清理 + commit 后再统计。
  - **踩坑 #55**：书架 ForEach key `manga-${id}` 不含 title——换绑改名后 key 不变、卡片标题冻结（徽章正常，混合症状）。修法 key 加 title（`manga-${id}-${title}`）。
- **验证**（模拟器端到端）：包子漫画源「依漫·yicomic」6 章 → 迁移到漫画1234「毒液」12 章——四步 UI 全走通；DB 实证 manga 行换绑 + 12 新章 + num=2 章已读迁移 + 历史重映射（同号保留 read_at 最新、旧日期 12-11 保留在历史页）+ 下载记录清理；书架即时刷新（毒液标题 + 10 未读 + ForEach key 修复）；迁移后阅读新源漫画正常（fetchPageList 渲染实证）；冷启动持久化 PASS；历史页新旧记录并存正常。
- **双向回归 + 两个刷新缺口修复**（2026-12-14 续）：毒液(1234) → 毒素(包子) 反向迁移验证「无匹配章节清理」路径（12 章删、历史 2 条清、悬空 0、hilog `read=0 hist=0`）；毒素(包子) → 毒素(1234·45 章) 验证「有匹配迁移」对称性（read=1 hist=1）；期间发现并修复：① MigratePanel 成功后只 emit EVENT_LIBRARY_CHANGED，补 emit EVENT_HISTORY_CHANGED/EVENT_DOWNLOAD_CHANGED（历史页/下载页陈旧盲区）；② 历史页 ForEach key 只含 historyId，补 mangaTitle+chapterName（踩坑 #56，同 key 行内字段冻结）；修复后未重启即时刷新验证 PASS（历史行「私通」→「第1话」）。
- **测试数据**：模拟器书架现存「毒素」（包子漫画源 dusu-baru，四轮迁移链最终态，h20 历史「第1话 13:34」保留作回归证据）；依漫/毒液/私通各形态已随迁移链更迭不复存在。
- **⚠ 2026-12-14 测试数据回退事故（踩坑 #57）**：验证 RTL 时误在设备端 `rm mohen.db-wal`，`aa force-stop` 强杀不触发 SQLite 关闭 checkpoint（干净退出才会 checkpoint 并删 wal），wal 常驻被我删掉 → 上批迁移链最终态（毒素换绑/第1话章节/历史）全部丢失，DB 回退到最后 checkpoint 态「依漫·yicomic」6 章（迁移链起点形态）。书库其余 manga（元尊/斗破/微信连三界等）无损。教训：设备端 db 三件套**只 recv 绝不 rm**。

### ✅ 已完成（2026-12-14 阅读方向 LTR/RTL 实装，模拟器验证 PASS）
- **阅读方向（日漫右开本标配，Mihon ReadingDirection 子集）**：阅读器菜单新增「阅读方向」组（从左到右/从右到左），仅 `readerMode === 'paged'` 时显示（webtoon/vertical 纵向滚动无左右概念），持久化键 `readerDirection` 经 persistProp 注册（EntryAbility loadContent 回调，#53 规范），全局生效（与 readerOrientation 同策略，不进设置页）。
- **RTL = 完整物理反转（非仅点击分区对调）**：`pagedRtlBuilder` 以页序反转副本渲染（`reversedPages()`，第 1 页在最右），滑动手势自然右开（向右滑=前进）；`currentPageIndex`/滑杆/页码/`user_last_page_read` 全链统一保持「阅读顺序页码」语义，与 Swiper 物理索引经 `toSwiperIndex`/`toPageIndex` 双向映射隔离（`isRtlPaged()` 守卫：仅 paged+rtl 生效，方向残留到 vertical 时映射自动失效）；tap zones 反转（左 1/3 前进、右 1/3 后退，边界判断按阅读顺序）；`jumpToPage` 的 `changeIndex` 经映射；ltrim 分支与 RTL 分支独立 Swiper（分支切换整树重建，规避 ForEach 同 key 不重排的不确定性）。
- **验证**（模拟器，依漫·yicomic 64P 章）：菜单组显隐随模式切换 ✓；RTL 左 1/3 点击前进（1→2/54）、右 1/3 后退 ✓；`uitest uiInput swipe` 向右滑前进、向左滑后退 ✓（注意 `drag` 指令注入 Swiper 无效须用 `swipe`）；冷启动（force-stop 重启）横向翻页+从右到左持久回填 ✓；翻页进度落库 `user_last_page_read=1`（读序语义，db+wal 一并拉取验证）✓；恢复默认（纵向滚动+从左到右）后方向组自动隐藏 ✓。

### ✅ 已完成（2026-12-15 造源工坊一期实装，模拟器真实站点端到端 PASS）
- **造源工坊（v0.11 四步流程落地，人工点选为主、启发式辅助）**：图源管理底部新入口「造源工坊」→ `pages/SourceWorkshopPage.ets` 四步状态机——① 抓取：输入列表页 URL（+可改 UA，默认桌面 UA）→ 沙箱 `wsFetch` 抓页 → DOM 先序摊开为扁平节点树（协议 i/p/d/t/id/cls/txt/attrs/nc，上限 3000 节点、文本截 80、svg/canvas 叶化、script/style 跳过）；② 点选映射：可折叠树（默认展开 d<3，glyph/行分区点击——glyph 折叠、行赋角色）+ 四角色 chips（容器/标题/链接必选、封面可选，点选自动推进下一未选角色，已选节点行尾 badge 标记）；③ 预览：`wsAnalyze` 启发式推导四选择器 + 全容器提取预览（统计 total/missTitle/missLink/missCover + 前 30 条目）；④ 安装：命名（默认页面标题）→ `buildSkeleton` 生成骨架 .js → `PluginManager.importPlugin` 正式导入链（试装校验/水位 id/落盘/挂载）。
- **工坊沙箱会话零协议改动复用 JSRuntimeHub**：工坊脚本 `rawfile/plugin/workshop.js` 以独立 key `__workshop__` loadPlugin（非源插件，factory 闭包顶层 `var wsDoc/wsRefs` 跨 invoke 持久——DOM 引用与文档缓存无需回传）；`plugin/WorkshopSession.ets` 负责 rawfile 装载（幂等）+ invoke 封装 + 严格类型解析（WsNode/WsEntry/WsAnalyzeResult 显式类，JSON 单次 cast 后逐字段 typeof 校验）+ 骨架模板生成（JSON.stringify 内插防注入，骨架内无模板字符串/反引号规避 ArkTS 模板字面量冲突）。
- **选择器启发式（workshop.js）**：容器——从示例卡片向上找最近祖先使 `:scope > sig` 命中 ≥2（兄弟重复组），祖先可锚定（pathOf：≤4 级、遇文档内唯一 #id 截断）则 `path > sig`，否则全局 `sig` 兜底，结果须含示例卡片；标题/链接/封面——`relCandidates` 从选中元素向上到卡片边界生成候选链（短→长），`bestRel` 取卡片内第一个命中（最短优先，泛化优先）；提取函数 `extractEntry`（resolveLink：a 直取/closest 上溯/下探 a；resolveCover：img 直取/下探 img/懒加载属性；toAbs 相对转绝对）在 workshop.js 与生成的骨架中**逐字一致**——预览命中即安装所得。
- **骨架插件（列表链路即刻可用）**：meta（id=`ws-<ts>` 字符串身份供仓库认领链、name、version 1）+ reqHeaders（UA/Referer/Accept-Language）+ fetchList（CONTAINER_SEL→TITLE_SEL/LINK_SEL/COVER_SEL 提取，hasNextPage=false）+ fetchPopularManga/fetchLatestUpdates/fetchSearchManga 共用 + fetchMangaDetails 透传 + fetchChapterList/fetchPageList/fetchPageImage 空 stub + 顶部 TODO 注释清单（搜索参数/翻页/详情/章节/页面）。冷启经 mountImported 正常回挂。
- **SourceManagePage 增强**：底部改三按钮（插件仓库/造源工坊/导入插件）；新增 EVENT_SOURCE_CHANGED 监听刷新列表——修复工坊/仓库安装返回本页时列表陈旧（NavDestination 栈内常驻不重走 aboutToAppear）。
- **验证**（模拟器真实站点 guazimanhua.com 全流程）：入口→输入 `https://www.guazimanhua.com/category.php?sort=hits`→抓取摊开（nav.category-topic-entries/section.filter-card/section.grid/article.card 等真实结构）；展开 section.grid→点选 article.card（容器 badge）→h3（标题）→a.cover-wrap（链接）→img.cover（封面）四角色自动推进全 ✓；预览命中 **36 条、标题/链接/封面零缺失**，选择器 article.card/h3/a.cover-wrap/img.cover；命名「工坊测试源」→安装成功 **id=100205**（水位分配）→返回列表即时刷新（事件监听生效）；探索→图源→浏览该源：骨架 fetchList 实际拉取 36 部真实漫画渲染网格（从姑获鸟开始/原来她们才是主角/…与预览逐条一致），hasNextPage=false「已经到底啦」；**中途 app 退出冷启后源仍在**（registry 持久 + mountImported 回挂）✓。uitest 盲区无新坑：TextInput 空栏 inputText 追加即输入（UA 预填栏不碰）、树行为可 dump 全量定位。
- **测试数据**：模拟器新增「工坊测试源」id=100205（瓜子站 category 页骨架，浏览正常，可经图源管理删除）；其余数据无变动。

### ✅ 已完成（2026-12-15 本地漫画文件夹导入实装，模拟器端到端 PASS）
- **导入入口与链路**（图源管理→本地漫画行「导入漫画」）：`pages/SourceManagePage.ets` 行内 Text 入口（accent 色、防重入禁用、进度文案流转「导入漫画/选择文件夹…/扫描中…/导入中 N/M」），`pickAndImportLocal()` 调 `LocalImportService.importFromFolder(ctx.filesDir, onProgress)`，单作品 toast「已导入「标题」：N 章 M 页」、批量 toast 汇总、用户取消静默。
- **新文件 `common/LocalImportService.ets`**：① picker——`DocumentViewPicker` FOLDER 模式 maxSelectNumber=1（免权限），resolveBase 双形式解析（path 形式 `file://docs` 剥离优先走 fs 全接口、`file://docs` URI 形式 openSync 兜底，双失败抛「无法访问所选文件夹」）；② 结构判定（确定性优先，对齐 LocalSource 契约）——所选文件夹直接子目录含图或散图 = 单作品（子目录=章节、散图拷作品根由本地源合并「散图」章、cover.* 拷作品根为封面）；直接层级无内容降一级探测每个子目录 = 批量导入；章节目录无图但子目录含图 = 卷层扁平化（只降一层，更深跳过 hilog.warn）；两级无图抛「所选文件夹中未发现图片文件」；③ 拷贝——copyFileSync 优先 fd 1MB 缓冲兜底、每 5 文件 setTimeout(0) 让出主线程刷进度、失败 removeTree 清理半成品、ComicInfo.xml 源有沿用无则写最小 Series、作品名 sanitize（去路径分隔/非法字符/前导点/限 80）+ 同名「 (2)」去重；④ 导出 `LocalImportResult{title,chapters,pages}`。
- **#58 修复（随本批发现随修）**：picker 被系统中断（其他 ability 挤占）时 `select()` 永不 settle，若在 picker 阶段就置防重入标志会卡死入口直到重启——改为 picker 阶段只切文案不禁用（picker 全屏覆盖无重入风险），`onProgress` 首次回调（扫描阶段，select 已返回）才置 `importingLocal` 防重入；行内 Text 直接绑 label（原三元条件会吞 picker 阶段文案）。中断后入口可再点、重开 picker 自愈，新 build 复现场景验证通过。
- **验证**（模拟器端到端全链路）：测试数据注入走浏览器下载通道（踩坑 #59）——`hdc rport` 反向端口 + 主机 HTTP `Content-Disposition: attachment` 强制下载 4 张测试 PNG 落盘 用户文件 `Download/浏览器/`（001-003 散图 + cover.png）；导入全链路：入口→FOLDER picker→浏览→我的手机→Download→多选勾选「浏览器」文件夹→✓确认→沙箱 `downloads/com.huawei.hmos.browser/` 生成（散图 3 张进作品根、cover.png、ComicInfo.xml Series=com.huawei.hmos.browser 逐项核对）✓；本地源浏览页热门 tab 出现新作品且 hasNextPage=false「已经到底啦」✓；详情页「散图」章合并（章节目录 (1)、来源本地漫画、续读按钮）✓；阅读器 3 页全部渲染（纯色测试图红/蓝，无裂图占位，滑动第 3 页懒加载出现）✓；同名二次导入去重「 (2)」✓（验证后清理）；picker X 关闭取消路径 label 复位 ✓；#58 中断场景（picker 开着被浏览器 ability 挤掉→回 app 入口可再点、重开 picker）修复后验证 ✓。未覆盖：章节目录结构（第1话/第2话）导入、批量导入分支、卷层扁平化、无图报错 toast——模拟器无法向用户文件注入文件夹结构（仅浏览器单层目录可达），代码评审过 + 留待真机。
- **测试数据**：模拟器用户文件 `Download/浏览器/` 新增 4 张测试 PNG（001/002/003/cover.png，各 150B 纯色）；沙箱 `downloads/com.huawei.hmos.browser/`（导入产物，浏览/阅读正常，可保留作回归或经文件管理删除源目录后在 app 内无删除入口——本地源作品随目录存在）。其余数据无变动。

### ✅ 已完成（2026-12-16 真机回归 + 非 ASCII 文件夹名导入 bug 修复）
- **真机回归全 PASS**（Pura X Max / OpenHarmony 7.0，v0.11.1 包）：mh1234 插件 v2→v3 真机一键更新（registry 验证 version:3、id 100201 原位保留、一键更新计数归零）✓；历批回归——书架渲染（狐妖小红娘数据完好）✓、阅读器续读（Swiper+全屏 Image、截图 27.7 万 uniqueColors 非空白）✓、paged 菜单组（阅读模式=横向翻页/阅读方向=从左到右/屏幕方向=跟随系统——#53 persistProp 安装后回填正常）✓、造源工坊抓取（瓜子站 category 页真实网络抓取→步骤 2 节点树渲染）✓。
- **「无图报错」分支真机闭环**（模拟器未覆盖分支）：真机选 ROM 文件夹→子目录火红先行版_v0.32 无图→降一级无内容→toast「未发现图片文件」1.7s→按钮复位 ✓，hilog 三条日志逐条对上。
- **真机发现并修复非 ASCII 文件夹名导入失败**（踩坑 #60）：选「相机」picker 返回 `file://docs/.../Download/%E7%9B%B8%E6%9C%BA`——path 形式按编码字面量匹配 ENOENT、URI 形式 listFileSync 不支持 docs URI，双失败误报「无法访问所选文件夹」（ASCII 名如 ROM 不受影响，模拟器测试目录恰为 ASCII 从未暴露）。修法：`resolveBase` path 形式失败后 `decodeURIComponent` 解码重试（三级：path 原始→解码 path→URI 兜底），依据 listFileSync 输出的中文子路径（火红先行版_v0.32）可正常访问证明解码中文路径 fs 域可用。修复后真机复验：相机（内含 .NEF RAW 非白名单）正确走「所选文件夹中未发现图片文件」用户可读分支，ROM 无回归。
- **真机 picker 形态差异记录**（踩坑 #61）：手机版半屏 Sheet 点行=直接选中（浮动卡显示「已选中 X」）、右上 ✓ 确认、浮动卡遮挡列表尾部行、picker 记住滚动与选中（首次默认预选 Download 勿直接 ✓）；真机 filesDir `/data/app/el2/100/base/<bundle>/haps/entry/files/`（多 haps/entry 层级）、RDB `/data/app/el2/100/database/<bundle>/entry/rdb/`。
- **happy path 图片拷贝真机闭环（2026-12-16 用户辅助测试数据）**：用户在 Download 建测试文件夹放 4 张 jpg（1.0-2.3MB），真机全链路：picker 选「text」（ASCII 名 path 形式直接成功，无解码/URI 兜底日志）→ 沙箱 `downloads/text/` 生成（4 张 jpg 字节数与源一致 + ComicInfo.xml 88B）→ 本地源浏览页热门 tab 即时出现「text」+「已经到底啦」（hasNextPage=false）→ 详情页「散图」章合并 + 续读按钮 → 阅读器 4 页全渲染（截图 10 万 uniqueColors、翻页 meanDiff 22.1 图像区变化、菜单页码 2/4、阅读模式/方向/屏幕方向 persistProp 回填正常）。
- **章节目录结构导入真机闭环（2026-12-16 用户辅助测试数据）**：用户建 `text1/第一章（1 jpg）/第二章（3 jpg）` 层级，真机全链路：picker 选 text1（picker 记住用户上次停在 text1/第二章——已选中芯片为「第二章」，点 text1 行改选）→ 沙箱 `downloads/text1/` 生成（第一章/第二章 子目录结构保留、4 张 jpg 字节数与源一致 + ComicInfo.xml 89B）→ 本地源热门 tab「text」+「text1」并列 → 详情页章节目录 (2) 第一章/第二章（最早在前）+ 续读：第一章 → 阅读器第一章 1/1 渲染（25.4 万 uniqueColors）→ 菜单「下一章」切换成功（两章截图 meanDiff 19.2，图像区变化）。
- **批量导入 + 卷层扁平化真机闭环（2026-12-16，测试树全由文件管理 UI 自动化构造，shell 对用户文件只读）**：因真机 shell 无用户文件写通道且用户未手工备层级，改走文件管理 App UI 自动化构造测试数据——新建文件夹（长按输入框→编辑菜单全选→`uitest uiInput text` 替换预填「新建文件夹」→确定，踩坑 #64）逐层建 `batch/workA/volA1/chA1`、`batch/workB/volB1/chB1`、`volwork/volW1/chW1`+`chW2`（全部 shell ls 验证），4 次多选→复制→「选择路径」树选目标→右上 ✓（踩坑 #62：底部长条是信息条不是确认键、树行两段式点击、悬浮条遮挡底行）注入图片（ls -la 字节级验证）。**批量导入分支**：picker 选 batch → hilog `dir without pages skipped: workA/workB`（顶层降级预期路径）→ 沙箱 `downloads/workA/chA1/`（2 jpg）+ `downloads/workB/chB1/`（1 jpg）+ 各 ComicInfo.xml；**卷层扁平化分支**：picker 选 volwork → 沙箱 `downloads/volwork/` 直接含 chW1（1 jpg）+ chW2（1 jpg）+ ComicInfo.xml——volW1 卷层被正确扁平化。UI 验证：本地源列表 5 部全显（text/text1/workA/workB/volwork）、workB 详情章节目录 (1) chB1 + 续读、volwork 详情章节目录 (2) chW1+chW2 + 续读：chW1、阅读器渲染 25.1 万 uniqueColors。
- **真机本地导入六分支全部覆盖完毕**：散图合并（text）、章节目录（text1）、批量导入（batch→workA/workB）、卷层扁平化（volwork）、无图报错（ROM）、非 ASCII 解码链（相机）——模拟器+真机两平台端到端闭环，v0.11.1 本地导入收官。

### ✅ 已完成（2026-12-16 v0.13 五项功能批次：图片缓存 / 自动更新 / CBZ-ZIP / WebDAV / Legado，代码级构建 PASS）

- **本批取舍（用户拍板）**：① 后台定时检查更新 → 选「前台自动检查」——WorkSchedulerExtensionAbility 独立扩展进程无 WebView 沙箱，插件源跑不了，故改前台触发+周期节流；② SMB → 选「WebDAV 覆盖 NAS」——ArkTS 零三方无 SMB 协议栈，多数 NAS 自带 WebDAV；③ Legado → 先做「CSS 选择器子集」，v0.14 已扩展为 CSS/XPath/JSONPath 三合一（@js/java 脚本仍跳过）。
- **① 图片预加载/缓存优化**：`ImageFetcher.fetchForSource` 从「仅带头源缓存、无头直连返回原 URL」改为**全源统一落盘**（file:// 直读、缓存命中跳过、in-flight 去重保留）；加 512MB 上限 + FIFO 淘汰（每 16 次写入 stat 全目录，超限按 mtime 升序删到 80%）；新增 `preload()`（失败静默）/`clearCache()`。`ReaderScreen` 管线改为邻近页优先顺序 `pageOrder`（当前→后3→前1→全量，Set 去重），`onPageChanged` 触发 `prefetchAround` 对懒解析页（imageUrl 空）提前 `fetchPageImageUrl`+预热，一次性带回 URL 的源跳过。
- **② 前台自动检查更新**：新 `AutoUpdateService`（`filesDir/auto_update.json` = enabled/intervalHours/lastCheckAt，默认关闭/12h；判间隔、先写时间后检查防退出重试、静默跑 LibraryUpdateService）；`EventBus` 加 `EVENT_APP_FOREGROUND`；`EntryAbility.onForeground` 广播，`Index` 冷启动兜底+回前台监听（服务内节流去重）；设置页加一行式 Select（关闭/6/12/24h）。设计边界：结果不弹窗，仅日志+书架未读角标被动呈现。
- **③ CBZ/ZIP 导入**：新 `ArchiveImportService`（picker `.cbz/.zip` → 复制进 `filesDir/archive_tmp/import_{ts}.zip`（decompressFile 强制 .zip 后缀）→ `zlib.decompressFile`（`@kit.BasicServicesKit`，Promise 版 API9+，沙箱路径、中文需 UTF-8）解到 `out_{ts}` → `LocalImportService.importFromExtracted` → finally 清理）。`LocalImportService` 抽出公共入口 `importFromExtracted(base, rawTitle, filesDir, onProgress)`（复用 scanWork/importOne，同款单作品/批量降级判定）；加 `BusinessError` import。图源管理页本地源行加「导入 ZIP」入口。
- **④ WebDAV 源**：新 `WebDAVSource extends CatalogueSource`（纯 http 模块 `customMethod: 'PROPFIND'` + `Depth:1`，正则解析 multistatus response 块取 href/resourcetype/getcontentlength，href 规范绝对 URL（拼 origin），目录约定同本地源，图片 getImageHeaders 带 Basic 认证，目录列表 5 分钟缓存）；新 `WebDAVStore`（`webdav/servers.json` + `id_water.json`，id 900002 起只增不减防复用串档）；`SourceManager.setWebDavSources()` 整体替换，`Index` 启动加载注册；新 `WebDAVManagePage`（router_map `webdavManage`，增删改即时重挂 + EVENT_SOURCE_CHANGED）；图源管理页加「WebDAV 服务器」入口。
- **⑤ Legado 源导入器**：新 `LegadoImportService`（picker .json 单源或数组 → 解析 `@css:选择器@属性`（末个 @ 分 selector/attr）→ 生成墨痕 JS 插件源码（DOMParser 执行器 + 九方法 source 对象，规则以 JSON 内插）→ `PluginManager.importPlugin` 正式链走沙箱校验落盘挂载）；不兼容规则（xpath:/json:/@js:）记入 `skippedRules` 跳过；新 `CssRule`/`LegadoConfig` class（ArkTS 显式类型，null 规则转空 CssRule）；图源管理页加「导入 Legado 源」入口。
- **验证与修复**：`devecocli build --build-mode debug` 初报 11 处 ArkTS 严格类型错误——① CssRule|null 不能赋 Object（7 处）→ 规则 cfg 改显式 class + `?? new CssRule()`；② 无类型对象字面量（cfg/Map 值）→ `LegadoConfig`/`ListCacheEntry` class；③ PROPFIND href 相对路径缺 host（运行时隐患，非编译错）→ 解析时统一拼 origin 成绝对 URL + sameUrl 改去协议去尾斜杠比较。修复后 BUILD SUCCESSFUL；lint 无新增（仍 7 条既有性能 warn）。
- **待真机 e2e（低优先，代码级完成）**：WebDAV 连真实 NAS / CBZ 中文名多章 / Legado 真源拉列表 / 自动更新短间隔观察节流。

### ✅ 已完成（2026-12-17 v0.14 Legado 导入器规则扩展：CSS 子集 → CSS/XPath/JSONPath 声明式三合一）
- **背景**：调研 `harmony-book-source-engine`（GPL-3.0 书源内核）后定案「借鉴不集成」——墨痕 Apache-2.0、漫画九方法契约与内核小说书源不同层，直接链接有授权风险；但内核的 Legado 全语法兼容 + coverDecode/imageDecode + QuickJS 受限执行思路值得自研复用，首个落地即扩展导入器规则覆盖。
- **规则模型泛化**：`CssRule` → `SourceRule{t,e,a}`（t=css|xpath|json，e=表达式，a=CSS 属性）；`parseOne` 识别 `@css:`/`css:`/裸 `选择器@属性`、`@xpath:`/`xpath:`/`//` `./` `/` 开头、`@json:`/`json:`/`$.` `$[` 开头；`@js:`/`<js>`/`java:`/`{{}}`/正则替换仍跳过记 `skippedRules`。字段值支持字符串/字符串数组/`A||B` 候选（首个可解析胜出）。列表规则从必填 `bookList+bookUrl` 放宽为仅必填 `bookList`（其余规则缺省走 DOM href/标签兜底）。
- **生成插件执行器**（模板内置，随插件源码交付）：CSS → `querySelector(All)`（属性 text/textNodes/html/outerHtml/href/src/`a.href` 子元素属性）；XPath → `document.evaluate`（节点集/text()/@attr/相对路径，含 `@attr` 末尾容错 retype）；JSONPath → 自研精简求值器 `jpTokens`/`jpQuery`/`jpFirst`（`$ .key ['key'] [n] [*] ..key`，深度 32 + tokens 64 上限防失控）。三类规则可交叉组合（XPath 列表 + CSS 字段、JSON 列表 + XPath 字段等）；`selectList`/`pickVal` 用共享 `ref{html,json,doc}` 避免重复 parse。
- **验证**：新 `tools/verify_legado_rules.js`（Node 零依赖）——从 ETS 提取模板注入三种 CFG，mini DOM + mock mochen 装载生成插件，跑通 CSS/XPath/JSONPath 四组用例共 26 项断言（搜索/详情/章节/图片全链路 + 相对路径 + JSON 括号语法）**26/26 PASS**；`DEVECO_SDK_HOME` 显式注入 + hvigorw `--no-daemon` 编译，`CompileArkTS` 通过（仅 3 条 readUri 既有 warn，非新增）；最终 `PackageHap` 因环境缺 Java（`spawn java ENOENT`）失败，与代码无关。
- **待办**：真机导入含 XPath/JSONPath 的 Legado 真源跑全链路（Node mini DOM 仅验证逻辑，不覆盖真机 ArkWeb evaluate 与真实站点）；XPath 高级语法（轴/函数/谓词表达式）、JSONPath 过滤（`[?()]`）仍未覆盖，遇真源再按样本补。

### ✅ 已完成（2026-12-17 桥测试 harness onResult 假 ✗ 批量修复：v0.9.6 安全加固后遗症）
- **根因**：`runtime.html` v0.9.6 安全加固在 boot 期执行 `bridgeOnResult = mohenBridge.onResult.bind(mohenBridge)`（:26）后 `Object.freeze(mohenBridge)`（:29），内部一律调 boot 时捕获的绑定引用。而 PC 侧 6 个桥测试脚本仍用旧写法——每次 `invoke()` 里 `mohenBridge.onResult = (cid,payload)=>res(...)` 重设：冻结后赋值静默失败、且 runtime 持有的是旧空函数引用 → 所有 invoke 永不 resolve → 干等 `SRC_TIMEOUT`(180s) 超时 → **假 ✗ 误报源故障**（此前 v0.9.3 之前写的脚本，加固后集体失效但无人察觉）。
- **修法**：onResult 改为 boot 前固定的 dispatcher（`resultWaiters[callId]` → resolver，按 callId 精确派发 + 用完即删防串扰），invoke 只往 waiter 表注册，不再重设桥属性。涉及脚本 6 个：`tools/probe/filter_v2_tests/{check_all_sources,harness,probe_woimh}.js`、`tools/probe/bika/{filter_v5_test,mini_plugin_test,runtime_bridge_test}.js`。
- **验证**：新 `tools/probe/filter_v2_tests/verify_harness.js`（复用被测 harness + 假插件，加载真实 runtime.html）5/5 PASS——单次 resolve / 并发 3 路不串扰 / 插件异常 / 方法不存在 / 插件未装载四类异常路径均返回错误对象而非挂起；反向复现旧写法 2s 即 TIMEOUT 证明 bug 真实存在。`check_all_sources.js` 加 `module.exports` + `require.main` 守卫可离线复用，`harness.js` 6 脚本 `node --check` 全通过；`mini_plugin_test.js` 修复后立即出结果（修复前永久挂起）。bika 两测试仍 FAIL 或缺账号凭据（环境未注入）、或 prefs mock 与现插件 pid 映射不匹配——均属历史遗留、与 onResult 通道无关（prefs 走 onHttpResult 通道）。
- **实网全源自检（2026-12-17 补齐，两轮）**：harness 修复后跑完整 12 源实网，在架 **7/9 可用**——mh1234 / guazi / mh160 / zazhimi / kanman / baozimh / dogemanga 全链路（列表→详情→章节→页图→首图）打通；失败 2 源均非代码问题：`jiuling` 站点 HTTP 520（服务端故障）、`bika` 未注入 BIKA_USER/BIKA_PASS 账号（凭据脱敏设计，预期）。已下架 3 源 copymanga（证书）/ woimh（付费章节无图）/ mangadex（站点返回 HTML）仍不可用，符合预期。首图偶发 ECONNRESET / mangadex socket hang up 为网络抖动，不影响链路判定。
- **附带修复（同轮暴露）**：首轮实网 `bika` 报 `bridge prefsGet failed: TypeError: Cannot read properties of undefined (reading 'replace')`——v0.9.6 后 `bridgePrefsGet(id, token, key, def)` 第二参是 token（桥层只认 token→pid 映射），旧 harness 的 `prefsGet(callId, pid, ...)` 当 pid 用致 `pid.replace` 崩溃，且 `loadPlugin`/`invoke` 均未传 token 靠 `undefined===undefined` 侥幸过鉴权。`check_all_sources.js` 补齐 token→pid 双向映射（loadPlugin 分配 token、invoke 传 token、prefsGet/Set 按 token 反查 pid）；`verify_harness.js` 加 prefs.set/get 往返用例 → **6/6 PASS**。修复后 bika 由 TypeError 变为真实提示"未配置哔咔账号"，harness 结论可信。
- **首图探测偶发 ECONNRESET 优化（2026-12-17）**：`probeImage` 三处稳健化——① 原拿到 status 即 `req.destroy()` 硬断会对服务端发 RST 反招 ECONNRESET，改 `res.resume()` 把 1KB Range 数据自然流干、连接正常关闭；② 瞬时错误（ECONNRESET/socket hang up/ETIMEDOUT/ECONNREFUSED/EPIPE/EAI_AGAIN…）指数退避重试最多 3 次（150/300ms），永久错误（证书/DNS）不重试；③ 协议自适应 http/https（原写死 https）。新增 `verify_probe_image.js`（本地服务精确模拟前 2 次 RST 第 3 次成功 / 全程失败耗尽）**3/3 PASS**；导出 `probeImage` 供离线复用。实网复跑验证：ECONRESET 全消失、所有源首图均返回明确状态码（206/200/403），jiuling 站点当轮恢复 520→通畅，在架升 **8/9**（仅 bika 缺凭据）；首图 403 为站点防盗链、探针正确标注异常非 bug。
- **bika 凭据持久化 + 单源复验 PASS（2026-12-17）**：解决"凭据给过却找不到"——凭据脱敏设计原本只认环境变量 `BIKA_USER/BIKA_PASS`，用完即失。新增本地兜底文件 `tools/probe/filter_v2_tests/.local-credentials.json`（含明文账号密码，`.gitignore` 规则 `**/.local-credentials.json` 确保绝不入库），读取优先级：环境变量 > 本地文件 > 留空（给"未配置账号"业务提示）。`check_all_sources.js` 增加可选单源参数（`node check_all_sources.js bika` 只跑指定源，省去全源 ~4min），汇总/计数按过滤后的源集计算。带凭据复验 bika **PASS（1/1，50.9s）**：列表 20 条→详情→章节→页图 27 页全链路打通，仅首图探测 timeout（该站图片 CDN 超时，信息项不影响链路）。至此 bika 实网验证闭环，凭据本地持久化不再每次重发。

### ✅ 已完成（2026-12-17 无痕浏览：阅读不写历史/进度/已读，构建 PASS）

- **语义定稿**：无痕浏览只作用于阅读链路——开启后不写阅读历史、不累计阅读时长、不更新 `user_last_page_read`、不标记章节已读；同时不读取旧续读进度，每次进入从第 1 页开始。浏览产生的 manga 主记录（详情/阅读依赖）与「最近使用图源」不在本功能范围内，避免破坏现有数据链。
- **持久化与同步**：`EntryAbility.loadContent` 回调内新增 `PersistentStorage.persistProp('incognitoMode', false)`（沿用 persistProp 必须晚于 UI 初始化的既定时序）；`ReaderScreen` 用 `@StorageLink('incognitoMode') @Watch('onIncognitoChanged')` 即时感知开关；新增 `EventBus.EVENT_INCOGNITO_CHANGED`，阅读器菜单切换后广播，设置页监听刷新自身 @State（设置页沿用「@State + aboutToAppear 读 AppStorage」模式，规避入口早于 persistProp 回填的坑）。
- **ReaderScreen 改动**：`loadChapter` 的 `restore` 在无痕时固定 0；章节加载完成后跳过 `markChapterRead` / `upsertHistory` / `EVENT_HISTORY_CHANGED`，并将 `chapterOpenAt` 置 0；`flushReadDuration` 首行无痕守卫（切章/退出零落库）；`onPageChanged` 跳过 `updateLastPageRead`。中途切换：开启即丢弃未落库时长并清续读恢复点；关闭时**仅从当前时刻重新计时，不追溯补记无痕期间读过的章节（含当前章）**——保持"无痕期间读的所有章节都不落历史/进度/已读"语义一致，关闭后的翻页/切章/退出走既有链路正常写入。（2026-12-17 复核修订：原实现关闭时会补记当前章已读+历史，导致无痕期间只有最后停留章留痕、行为不一致，按用户拍板"从关闭无痕开始"改为不补记。）
- **UI 入口**：设置页「外观主题」下方新增一行式「无痕浏览」开关（副标题「阅读不写入历史、进度与已读状态」）；阅读器菜单底部新增同款快捷开关，菜单头部在开启时显示「无痕浏览中」提示。
- **验证**：`arkts_check` 对改动的 4 个 `.ets` 文件 0 错误；`devecocli build` BUILD SUCCESSFUL（仅余 WebDAV 存量 warn）。未做真机/模拟器 UI 走查，开关体感与历史/进度不落库行为待设备端复验。README 特性清单已同步一行。

### ✅ 已完成（2026-12-17 v0.16 取消首启三页教程 → 原生「使用说明」+ 空态轻提示，编译 PASS）

- **动机与取舍（用户提出）**：首启强制三页教程（OnboardingPage）用处不大，改为一份通俗易懂的说明文档放进软件。评估后确认方向对但要配套——三页教程原本承担"告诉新用户这是空壳、第一步要加图源"的认知功能，直接删会让新用户更懵。定稿 = 取消强制首启弹窗 + 随时可查的说明页 + 空状态轻引导（用户选「原生说明页」+「空态轻提示」两推荐项）。
- **新增 `pages/HelpPage.ets`**：NavDestination（router_map 注册 `help` → `HelpBuilder`），6 段卡片式通俗说明——①墨痕是什么（不自带内容，空壳正常）②第一步加图源（仓库粘贴 / 导入 .js，明确不内置不推荐仓库）③找书收藏阅读（三模式 / LTR-RTL）④本地保存（下载 / 文件夹·CBZ 导入 / WebDAV）⑤实用功能（全局搜索 / 无痕 / 跨源迁移 / 备份）⑥FAQ。纯 ArkTS 原生排版跟随深浅主题、离线可用；踩坑：`alignSelf` 在 Row 内须用 `ItemAlign.Start` 而非 `VerticalAlign.Top`（否则 10505001 编译错）。
- **入口与首启清理**：设置「关于」原「查看新手引导」按钮改「使用说明」走 `navPathStack.pushPathByName('help','')`；Index 移除首启 `onboardingVisible` 触发 / `EVENT_SHOW_ONBOARDING` 监听 / `OnboardingPage` 覆盖层 / `AppFlagsStore` 读写；删除死代码 `OnboardingPage.ets`、`AppFlagsStore.ets` 与 EventBus 常量 `EVENT_SHOW_ONBOARDING`（全项目引用已清零）。
- **空态轻提示**：BrowsePage 图源子页加 `hasContentSource`（启用源中排除本地源 900001，WebDAV 算内容源）——无内容源时显示引导卡「添加图源 / 使用说明」双按钮；LibraryPage 空态在无内容源时补同款双按钮（有图源仅没收藏时保留原「去探索」）。
- **验证**：CompileArkTS PASS（8.3s 实编，先暴露 `alignSelf` 类型错已修）；打包仍 spawn java ENOENT（环境缺 Java，与码无关）。未做真机 UI 走查——说明页排版、空态按钮跳转、首启不再弹窗待设备端复验。README 特性清单「首启引导」行改「使用说明」+ 路线图 v0.16 条目。

### ✅ 已完成（2026-12-16 v0.12 沉浸光感批次：底部导航迁系统悬浮页签栏 + 内容区标签迁系统 ChipGroup，模拟器验证 PASS）
- **目标**：用户要求的「手碰标签后膨胀粘滞在手指且泛蓝」= `uiMaterial.ImmersiveMaterial` 的 `interactive: true`（按压弹性形变）+ `lightEffect: {color}`（点光源流光跟随），生效范围铁律：弹窗类全页面、**其他组件仅 Navigation/NavDestination 标题栏或横向 Tabs 底部 TabBar**（FAQ 日志特征 `Material inactive: out of scope`）。
- **Index.ets 底部 Dock 迁系统悬浮页签栏**（官方 ui-design-hds-tabs-bar-floating 三件套）：`barPosition(BarPosition.End)` + `barMode(BarMode.Fixed)` + `barHeight(56)` + **`barOverlap(true)`（悬浮必需，缺省即常规满宽栏）** + `barFloatingStyle({adaptToHandedness: true, systemMaterial: new uiMaterial.ImmersiveMaterial({style: ULTRA_THIN, interactive: true, lightEffect: {color: $r('app.color.accent')}})})`；tabBar 用自定义 @Builder 四文字页签（选中 accent 加粗），删除自绘 dockBuilder/dockItems/胶囊指示器。barOverlap(true) 后内容延伸到栏底 → 书架/浏览/历史/我的四页根容器统一 `padding({bottom: 72})` 让位。
- **内容区标签迁系统 ChipGroup**（有界容器内）：SourceBrowsePage 热门/最新双 chip（selectedFontColor accent 保持原下划线式视觉）、SourceWorkshopPage 点选角色 chips（含已选 ✓ 标记）、SourcePrefsSheet select 字段（去掉原横向 Scroll 改直排）；**LibraryPage 分类条保留自绘**——分类条需横向滚动，ChipGroup 在横向 Scroll 无限宽约束下高度塌陷不可用（踩坑 #65），BrowsePage 三 Tab 下划线式按既定决策保留。
- **验证（模拟器 Pura X Max 1264x1848）**：悬浮胶囊 TabBar 渲染完美（两端留空 bounds x=181..1083、未贴底、书架选中蓝色加粗、四页签齐全）；**无任何 `Material inactive: out of scope` 日志——TabBar 沉浸材质在生效范围内**；热门/最新 ChipGroup 渲染 144x77px 完美（本地漫画源实机 dump 验证）；四页切页 dump 全 PASS（历史标题/我的设置行均在页签栏上方无遮挡）；书架分类条自绘回退后与 v0.11.1 逐字节一致（git diff 仅注释差异，居中为横向 Scroll 既有行为非回归）。**interactive 膨胀形变 + lightEffect 蓝光跟手需真机手指体感——挂账用户验证**（模拟器无法注入真实触摸压感）。
- **过程记录**：devecocli run 一次 smoke FAIL_CRASH 误报（hilog 显示进程自启动起一直存活、完整走完 DB/runtime 初始化链，`aa start` 幂等拉前台后 ps 确认同 pid 存活）——smoke 判定与实际进程状态偶发脱节，以 hilog/ps 双证据为准；UI 自动化点悬浮 TabBar 页签须按 dumpLayout 实际 TabBar bounds 取坐标（两端留空后「我的」item 中心 x=945 而非屏宽四等分的 1095，踩坑 #66）。
- **真机体感收官（2026-12-16 用户确认）**：v0.12 包真机手指体验无问题——interactive 膨胀形变 + lightEffect 蓝光流光体感 PASS，沉浸光感批次完整闭环；DEVLOG/STATUS 挂账清除。

### ✅ 已完成（2026-12-16 v0.12.1 造源工坊拆出为独立网页工具，模拟器端到端全闭环 PASS）
- **动机与形态**（用户决策）：造源工坊不再集成在 App 内，拆出为可执行的单文件 HTML 网页工具——浏览器同源策略使网页无法直接 fetch 任意漫画站（CORS），定案方案 A：由用户保存目标列表页 HTML（右键「另存为 → 网页，仅 HTML」；脚本渲染站点改存「网页，全部」或 DevTools 复制 outerHTML）拖入/粘贴分析，零基建零依赖、`file://` 本地直接打开。
- **mohen-plugins/workshop.html 新建（单文件 ~34KB）**：四步流程（载入页面 → 点选映射 → 命中预览 → 生成下载）；分析逻辑（walk/sigOf/pathOf/bestRel/wsAnalyze）与骨架模板（buildSkeleton）从 App 内置版**逐字移植**——预览命中即安装所得不变；拖入文件走 ArrayBuffer + charset 嗅探（meta charset → TextDecoder，gbk 站点不乱码）+ 粘贴源码兜底；URL/UA 输入用于 toAbs 补全与骨架 LIST_URL/BASE/DIR；产物 Blob 下载 `.js`；内置 `?selftest=1` 夹具自测（headless `--dump-dom` 可验，24/24 PASS）；真实站点 e2e：瓜子网 category 页 36 条、article.card/h3/a.cover-wrap/img.cover、标题/链接/封面零缺失——与内置版 v0.11 验证结果一致；生成骨架 `node --check` 语法 PASS（ws- meta id 正常）。
- **App 侧拆除**：删 `pages/SourceWorkshopPage.ets`、`plugin/WorkshopSession.ets`、`rawfile/plugin/workshop.js`；router_map.json 移除 sourceWorkshop 条目；SourceManagePage 底部三按钮改两按钮（插件仓库 / 导入插件 (.js)）。
- **端到端验证（模拟器 Pura X Max 1264x1848）**：构建 SUCCESS（仅剩 5 条已知合理告警）+ Smoke PASS；图源管理页两按钮 dump 正常（插件仓库 [44,1618][618,1734] + 导入插件(.js) [646,1618][1220,1734]）；**网页产物全链路闭环**：网页工坊生成瓜子骨架 → 模拟器浏览器经 `hdc rport` + attachment 头下载 guazi_web.js（落点「下载与接收/下载管理器」，踩坑 #68）→ App「导入插件」picker 浏览 tab → 下载与接收 → 下载管理器 → 选中 → 「瓜子网页工坊源」ID 100201 上架 → 探索 → 图源 → 浏览：热门 tab 真实渲染瓜子站条目（从姑获鸟开始/原来，她们才是主角/高武进化：从觉醒怪兽之王开始）+「已经到底啦」（hasNextPage=false 预期）——**网页工具 → 下载 → 导入 → 沙箱运行时真实拉取列表全链路闭环**，测试源保留作回归证据。
- **无头浏览器验证配方沉淀**：本机 Edge `--headless=new --dump-dom "file:///...?selftest=1"` 直接输出自测结果；拼装真实站点 e2e 页须 `LastIndexOf('</body>')` 精确插入（正则首匹配会命中 JS 字符串里的 `'</body></html>'` 夹具字面量）且 JSON 内嵌页面源码须 `.Replace('</','<\/')`（否则 `</script>` 截断脚本块，踩坑 #67）。
- **README 双仓同步**：主仓特性/路线图改为「造源工坊（网页版）」并补 v0.12 条目；mohen-plugins README 增仓库结构 workshop.html 条目 + 造源工坊使用章节（保存页面 → 拖入 → 点选 → 下载 → 导入插件）。

### ✅ 已完成（2026-12-16 v0.12.2 造源工坊二期：六步全链路映射，模拟器端到端到阅读器出图 PASS）
- **目标**：一期工坊只映射列表页（详情/章节/阅读留 TODO 桩），二期扩为六步全链路——载入页面 → 点选映射 → 命中预览 → 章节映射 → 阅读页映射 → 生成插件；五步映射齐全后骨架四链路（列表/详情/章节/阅读）全部实现。
- **workshop.html 六步版（~59KB，selftest 58/58 PASS）**：
  - **detail/read 页签独立 session**：stashCur/switchPage 快照恢复（切页签不丢已载入页面），gotoStep 隐式切页；每步可跳过。
  - **repeatFind 通用发现算法（章节/图片共用）**：点击元素向上 ≤8 层，每层候选 `[sigOfClass0(首类), sigOf(全类≤3), 裸标签]`；anchor=最近含 ≥2 个 `:scope > sig` 子元素的父级；sel=chainFrom(anchor)+' > '+sig；校验 clicked∈matches 且有效率 ≥50%（valid*2>=total）；**命中多者胜、同数取首类签名**——规避 is-collapsed/is-active 状态类混入选择器（瓜子站改版实战：全类签名含 is-collapsed 会漏 3 章 a.new、图片首图多 is-active 类）。chainFrom 链段用 sigOfClass0、根固定裸 body；pathOf（一期列表老链路）不动防回归。
  - **章节倒序 checkbox**：reverseSuggest（最新在前自动勾选）；章节页发现退化兜底（a.new 排除后取剩余 341→夹具 5 验证）。
  - **buildSkeleton 条件模板（hasCh/hasPg）**：常量 CHAPTER_SEL/CHAPTER_REVERSE/IMG_SEL；helpers metaContent/chapterNumOf/resolveImg 条件注入；fetchMangaDetails og:title→h1 兜底、og:description→meta[name=description]、og:image→toAbs；fetchChapterList chapterNumOf（第X话/前缀数字，num>0 才带 chapterNumber）+ CHAPTER_REVERSE 时 reverse()；fetchPageList 空图 throw `'阅读页无图片: '+chapter.url`；fetchPageImage 直返 page.imageUrl；**7 参调用向后兼容**（未映射步骤保持一期 TODO 桩）。
  - **真实站 e2e（瓜子站 2026-12-10 改版后结构）**：list 36 sel=article.card；chapters 341 sel=`#chapters > div.all-chapter-grid > a`（倒序勾选）；pages 93 sel=`body > main.reader-shell > section.comic-page-stream > img.reading-image`（多行 img 标签单行正则会漏）；骨架 8.4KB `node --check` PASS。
- **踩坑 #69（e2e harness URL 错位）**：首轮骨架上设备列表空（`MohenDebug: list ok: 0 条`，invoke 2516ms 正常返回空）——build_e2e.ps1 驱动里 loadSource 喂的是分类页样本（article.card x36），但 buildSkeleton 第二参传了首页 URL，两个 URL 各自独立：生成 LIST_URL=首页 + CONTAINER_SEL=article.card（分类页选择器），设备抓首页 0 命中。**harness 驱动的 loadSource URL 与 buildSkeleton url 参数必须同源**；顺带发现瓜子站首页模板又轮换（article.card→comic-card/update-card/mobile-comic-card 多套并存），分类页稳定得多——列表样本选分类/排行页而非首页。
- **踩坑 #70（aa start 拉起系统浏览器）**：`-a com.huawei.hmos.browser.MainAbility` 报 10104001 ability does not exist；正确姿势 `aa start -b com.huawei.hmos.browser -U '<url>'` 隐式拉起——首启弹「选择打开方式」（浏览器/极简浏览），点「浏览器」后同包名再拉直达。
- **踩坑 #71（PowerShell 下载落盘）**：`[IO.File]::WriteAllBytes` 传 string 抛 FormatException（要 byte[]）；宿主机抓样本用 `Invoke-WebRequest -OutFile`。
- **rport 陈旧注册**：`hdc kill` 后 fport ls 仍显示 [Reverse] 条目但设备侧连接 RESET（ERR_CONNECTION_RESET）；须 kill/start + `tconn 127.0.0.1:5555` + 重新 rport 才恢复。
- **设备端 e2e 全闭环（模拟器 Pura X Max）**：浏览器经 rport 下载 guazi_web (2).js 8.46KB → 导入插件 → 「瓜子漫画」ID 100203 → 探索浏览列表 36 条真实渲染 → 详情页 meta 描述 + 章节目录 (341) + 「最早在前」（CHAPTER_REVERSE 倒序生效）+ 章节号 001/002/003（无号章按原名）→ 进第 1 话阅读器 **94 页全部 READY**（MohenRetry 逐页 remote CDN URL）→ `snapshot_display` 截图多模态判读确认扉页实际渲染（标题美术字「从姑获鸟开始」+ 编绘/责编信息 + 出品方 Logo 行，非空白/占位）——**网页工坊六步产物 → 下载 → 导入 → 沙箱四链路 → 阅读器出图，全链 PASS**。
- **源处置**：首轮 URL 错位坏源 ID 100202（列表空）已删（顺带验证删除插件确认弹窗链路）；旧一期源 100201 保留作对照；瓜子站 ship 插件 guazi.js 因站点改版选择器失效（mobile-comic-*），修复另行批次。
- **工具链落点**：e2e 资产均在 `.deveco/tmp/`（build_e2e.ps1 / serve_skeleton.py:8931 / 三样本 / guazi_web_skeleton.js / harness），不提交。

### 📦 历史状态块（2026-12-08 快照 / 待真机回归 / 旧 Backlog）



### 📦 历史状态块（已归档）

> 2026-12-08 的状态快照、待真机回归清单、旧 Backlog 三块已移至文末「归档」节保留佐证。
> 其中的「无 remote」「v0.9.1」「下载排期定盘」等均为当时状态，**请勿当作现状读取**。
> **当前状态见 `STATUS.md`**。

### 🔭 JS 插件图源技术预案（v0.4 方向，待用户确认后细化）
**定位**：Mihon 的插件生态（APK 扩展）无法移植到鸿蒙（无 DEX/JVM），JS 插件是对其「应用只是壳、图源皆插件」理念的对等替代；参考 Legado（阅读）的 JS 书源生态证明该模式在中文社区可行。
**候选运行时（二选一或组合）**：
- **A. Web 组件运行时（推荐先做）**：隐藏 Web 实例执行插件 JS，`javaScriptProxy` 暴露宿主 API（`mohen.http.get` / `mohen.storage` 等），`runJavaScript` 驱动调用。优点：无需 C++ 原生模块；Web 的 fetch 走浏览器 TLS 指纹 → **直接解决拷贝漫画 CDN 过滤**；沙箱天然隔离。缺点：常驻 Web 实例内存开销（数十 MB 级）、生命周期管理复杂
- **B. JSVM Kit 运行时**：NDK C API，引擎创建/销毁/JS 执行/C++ 交互均有稳定接口，可运行时执行动态加载 JS。优点：轻量、可控。缺点：需写 C++ 原生桥接模块；无内置网络，宿主 API 全靠 C++ 注册；走宿主网络 = netstack 指纹，**不解决 TLS 过滤问题**
**结论倾向**：A 先行（同时解决 #2 拷贝漫画），插件规范按宿主无关设计（`export const source = {...}` 契约与 CatalogueSource 对齐），后续性能瓶颈再评估 B。

**APK 扩展生态 vs JS 书源生态对比**（决定 Mohen 插件形态的参照）：
- APK 生态（Mihon）：扩展仓库一键装 APK；写源要 Kotlin+AS+签名，门槛高；质量高但贡献者少；APK 是任意代码、权限大风险高；Android 14 后动态加载 DEX 受限，越来越别扭
- JS 书源生态（Legado）：一个文本文件粘贴/导入/扫码即装；文本编辑器热改热用；**宿主内置书源调试器**（实时看规则命中/失败日志）是生态能自我维持的核心；沙箱只调宿主 API，安全可控；社区论坛分享、数量巨大，但站点改版即集体失效、靠社区抢修
- Mohen 取两家之长：体验抄 Legado（导入即用 + 调试器必做），工程抄 Mihon（pkgName/version/minAppVersion 元数据 + 仓库索引，避免满天飞文本的混乱）

**存量生态移植路径评估**：
1. ❌ 直接加载 APK：无 JVM/DEX，不可能
2. ⚠️ Kotlin→JS 自动转译：扩展全依赖 JVM 库（OkHttp/Jsoup），每个源都要人工换网络/解析层，工作量≈手写，不做
3. ✅ 手写移植（现行做法）：读公开扩展源码（keiyoushi/extensions），复用契约知识（端点/请求头/解析规则）用 JS 重写；MangaDex/拷贝漫画即此路径
4. ✅ 兼容 Legado 书源格式（v0.5+ 评估）：实现其规则引擎子集（JSONPath/XPath/正则/内嵌 JS）即可导入社区数千现成书源；注意 Legado 以小说站为主、漫画源占比低
5. ✅ Suwayomi 服务器桥接（v0.5+ 候选）：用户在 PC/NAS/云跑 JVM 服务器加载真正的 Mihon APK 扩展（公开 HTTP/GraphQL API），Mohen 做客户端——**唯一原封不动用存量插件的路**，App 端成本低，适合有 NAS 的重度用户

### 已知问题 / 功能缺口
- **verify_ui 工具当前不可用**（ScasReject 基础设施故障，踩坑 #25），UI 验证用 uitest 手动驱动替代（踩坑 #26）
- **拷贝漫画详情章节仍 (0)**：v0.5.3 已修复根因（域名/头/端点全面对齐 copy20 v1.4.57 smali，见踩坑 #30），待真机复验
- **漫画160 搜索**：✅ 已接 WebNavChannel 回退（v0.5，代码完成）；此前搜索接口被 Cloudflare 挑战拦截（403，踩坑 #23），真机回归验证
- 漫画160 旧章节（p_id≤542724）走 mhpic6 CDN，未实测是否仍有效
- 90mh m 站偶发 2300028 Operation timeout / 2300999 Internal error / 源站 502（Cloudflare Retry-After 60），✅ v0.5.1 插件 http() 已覆盖：状态码 502/504 + 网络层异常均 3 次退避重试 + 点击重试兜底
- MangaDex 链路丢包偶发失败已缓解（HttpHelper 自动重试 v0.3.1），极端丢包仍可能 3 连败，待真机观察
- ~~MangaDex 章节列表 500 条上限未翻页~~ ✅ v0.5 offset 翻页拉全
- ~~阅读器无续读：重开章节从第 0 页开始~~ ✅ v0.5 已实现续读跳转（user_last_page_read → 恢复页 + toast）
- ImageFetcher 缓存无 LRU 淘汰（cacheDir 低存储时系统可回收，暂够用）；~~阅读整章预取首屏等待偏长~~ ✅ 已由 v0.4 懒加载改造解决
- ReaderScreen 插桩日志（MohenRetry/MohenInvoke）与 JSRuntimeHub invoke 耗时日志为排障期产物，链路稳定后可降级为 warn 级或移除
- ~~设置页所有条目点击均为"开发中"占位~~ ✅ v0.5 图源管理/阅读器设置/备份恢复/关于已落地；外观主题、下载管理仍占位
- 书架封面无本地缓存，全部走在线 URL（无头源）

## 6. 技术决策记录（ADR）

| # | 决策 | 理由 |
|---|---|---|
| ADR-1 | 不用 Kotlin/KMP，纯 ArkTS 重写 | 鸿蒙 NEXT 无 JVM，KMP 无官方鸿蒙 target |
| ADR-2 | 图源 = ArkTS 抽象类（近期待），远期 JS 插件 | DEX 加载在鸿蒙不可行；JSVM 可执行运行时 JS |
| ADR-3 | DB 用 RelationalStore 而非 Preferences/分布式对象 | 与上游同为 SQLite，schema 可平移，SQL 技能可复用 |
| ADR-4 | category 表 `order` 列改名 `sort_order` | SQL 关键字冲突，转义麻烦 |
| ADR-5 | 状态管理统一 V1（@State 系），不用 V2 | 团队/生态示例以 V1 为主，避免混用事故 |
| ADR-6 | 跨页刷新用自研轻量 EventBus 而非 AppStorage | 类型安全、不依赖字符串 key 的全局可变状态 |
| ADR-7 | 导航用系统路由表 router_map 而非手写 navDestination | 支持后续多目的地扩展、避免链式覆盖陷阱 |
| ADR-8 | 网络层先用 @ohos.net.http，预留升级 rcp | http 满足 MVP；拦截器需求（CF 绕过）出现后再迁 rcp |
| ADR-9 | MangaDex 源 id 用 100002 而非上游真实 id 2499283573021220253 | 上游 id 超出 Number.MAX_SAFE_INTEGER，ArkTS number 存不下；内置源用 1000xx 段自增 |
| ADR-10 | 第一个真实源选 MangaDex（JSON API）而非 HTML 站 | 免 HTML 解析即可验证网络层全链路；HTML 解析工具另立待办 |
| ADR-11 | **插件源 id 三层不可变**：仓库 index.json 的 `id`/`file`、插件 meta() 内 200xxx、App 安装 id（registry.json 的 100201+）一经发布/分配永不更改；更新只换内容、只升 version，下架插件 id 永不复用 | `sourceId` 是 DB 外键（收藏/进度/历史全挂它上），id 变 = 用户书架整批脱链不可恢复；v0.6 全源插件化已断过一次（1000xx→100201），立此为硬性规则防再犯 |

## 7. 踩坑记录（持续更新）

1. **router_map.json 字段名是 `buildFunction`，不是 `buildMethod`**（2026-12-03）
   hvigor 对路由表有 JSON Schema 校验，允许字段为 `name/pageSourceFile/buildFunction/data/customData`。写错直接 BUILD FAILED，错误信息会打印允许值列表。
2. **`LoadingProgress().size(36)` 不合法**（2026-12-03）
   `size()` 参数是 `SizeOptions`（对象），不接受裸数字。统一改 `.width(36).height(36)`。
3. **`NavDestinationContext.pathInfo.param` 类型是 unknown**（2026-12-03）
   不能 `const p = ctx.pathInfo.param` 推断（触发 arkts-no-any-unknown），需 `typeof ctx.pathInfo.param === 'number'` 内联收窄。
4. **`@arkts.lang.d.ets` 的 6 条报错是 SDK 声明文件误报**（2026-12-03）
   arkts_check 会扫描到 DevEco SDK 自带声明文件的报错，与业务代码无关，忽略即可（构建不受影响）。
5. **SQL 关键字**：上游 `category.order`、`chapter.remote_order` 这类命名，前者必须改名，后者作为值安全（我们 DDL 里 `remote_order` 不冲突）。
6. **Tabs 切回书架页数据不刷新问题**：TabContent 切换不销毁子组件，`aboutToAppear` 不会再触发。从详情页返回书架后数据是旧的 → 用 EventBus（EVENT_LIBRARY_CHANGED）解决，详情页收藏变更后 emit。
7. **模型类与页面组件命名冲突预防**（2026-12-04）：模型类 `ReaderPage`（对应上游 source-api 的 Page）与阅读器页面组件同名会撞 ArkTS 顶层声明合并限制 → 约定：**模型类保留 Mihon 原名，页面组件在可能冲突时用 `Screen` 后缀**（如 `ReaderScreen`，文件名 ReaderScreen.ets）。
8. **跨组件状态持久化**：阅读模式用 `PersistentStorage.persistProp('readerMode', 'webtoon')`（EntryAbility onCreate 中调用一次）+ 页面内 `@StorageLink('readerMode')`，写入即持久化，无需手动 save。
9. **`getUIContext().getPromptAction().showToast(...)` 在 async 方法里调用会告警**（2026-12-04，v0.3）：构建产生 `Function may throw exceptions. Special handling is required.` WARN（非 ERROR，构建通过）。模式统一为错误分支 toast + 状态回退（清列表/显示错误态），不做 try/catch 包裹。
10. **MangaDex 反爬：伪装浏览器 UA 会被 302 到 JS 挑战页**（2026-12-04 真机排障）：手机 Chrome UA → 302 `mangadex.org/edge/challenge`（2026 字节 HTML），@ohos.net.http 拿回 HTML 后 JSON.parse 失败，表象为「没有找到漫画」。修复：UA 用应用身份 `Mohen/0.3 (HarmonyOS)`，非浏览器 UA 直接放行。**排查利器：hilog 里 NETSTACK 模块的 LogHttpInfo 会记录 response_code/content_type/size/redirect_count，先看它再看业务日志**
11. **拷贝漫画 CDN 按 TLS 指纹（JA3）过滤**（2026-12-04）：openssl/curl/netstack 的 ClientHello 被直接 RST（手机电脑皆然），浏览器/OkHttp 放行——所以「Mihon 能通、curl 不通」不是网络差异而是客户端 TLS 指纹差异。同一 Wi-Fi 无代理下 Mihon（OkHttp）可访问 api.2025copy.com。App 内表现为 `2300999 Internal error`。绕行方案候选：WebView fetch 通道（浏览器指纹）、rcp 调研。
12. **netstack 瞬时错误**：MangaDex 链路丢包时偶发 `2300016 Error in the HTTP2 framing layer`（HTTP/2 帧层错误）与超时，重试即可恢复；HttpHelper 待加自动重试。
13. **GitHub 直连不稳时的取源码姿势**（2026-12-04）：`ghfast.top` 等 gh 代理镜像可用但限速（连续请求会被掐，单发+间隔 3~4 秒最稳）；也可用 `api.github.com` 的 contents/tree API 定位文件后走代理拉 raw。
14. **ArkWeb ≠ 浏览器网络栈**（2026-12-04，v0.4 真机实锤）：Web 组件的 UA 是浏览器 UA（会被 MangaDex 302 挑战），但**网络传输层走 netstack**——加载被 TLS 指纹过滤的站点（拷贝漫画）直接 `ERR_CONNECTION_RESET`。「WebView = 浏览器指纹」的直觉是错的，只能指望它过 JS 挑战/Cookie 墙，不能过 TLS 指纹墙。
15. **rcp 也是 curl 系指纹**（2026-12-04）：Remote Communication Kit 独立于 netstack/http，但拷贝漫画 CDN 同样不放行（`1007900035 SSL connect error`）。至此 netstack/ArkWeb/rcp 三通道全灭，指纹过滤型站点在鸿蒙上只能走中继。
16. **`runJavaScript` 注入时机**（2026-12-04）：页面未完成导航（about:blank/挑战页跳转中）时注入的相对路径 fetch 会报 `Failed to parse URL`；必须以 `onPageEnd` 为注入时机，定时器兜底要留足余量（mangadex 冷加载可超 10s）。桥回传（javaScriptProxy）不受影响，始终可用。
17. **「某站连不上」先查上游扩展的真实 baseUrl 再对抗指纹**（2026-12-04，拷贝漫画结案）：api.2025copy.com 是被 TLS 指纹墙保护的新域名（netstack/ArkWeb/rcp/openssl/SChannel 全被掐），但 keiyoushi index.json 显示 Mihon 扩展用的是镜像系（homeUrl=www.mangacopy.com，mirrors=copy4000/copy5000/copy20/copymanga.fun），其中 **api.copy4000.com/api.copy5000.com 完全无指纹过滤**（PC openssl 直连 TLS1.3 + curl 打 API 直接 200）。换了域名一行不用伪造。查法：`index.json`（1.7MB 完整版，非 765B 的 min 版）里搜扩展名，看 sources[].homeUrl/mirrorUrls。
18. **手搓 TLS ClientHello 必做对照实验**（2026-12-04）：自构造 ClientHello 打目标站全部报 alert 时，先打一个已知正常的服务器（MangaDex/百度）排除自身 bug——本轮漏写 handshake header（type 0x01 + u24 长度）导致所有蓝本报 unexpected_message/illegal_parameter，对照实验 10 分钟定位。正确结构：`record(0x16 0x0301 u16len) + handshake(0x01 u24len) + ClientHelloBody`。
19. **拷贝漫画 210 风控三层结构**（2026-12-04）：① version 头过旧（`2023.08.14`）→ 触发；② 风控按 IP 标记，PC 上 curl 无 UA + 乱试 version 会把出口 IP 拉黑 1 小时（期间 comic2/chapters 全 210，ranks 仍 200 可当探针）；③ copy4000/copy5000 后端共享风控状态，换镜像无效。正确 version 从 keiyoushi 扩展反编译获得（`2026.10.16`，随上游更新递增，`z0.java` 的 `d()` 方法）。**诊断口诀：ranks 通 + 内容接口 210 = version 头过期，别怀疑网络**。
    - **补充（同日二踩）**：宽松接口（ranks）上的旧 version 请求**同样触发 IP 重标记**——version 修复版部署后仍「章节空」，根因是 App 启动时 WebBridge PoC 的 rcp 测试还在用 `2023.08.14` 打 ranks，每次启动自动把 IP 打回黑名单。**修复验证时务必确认产物里没有任何残留旧头值**（解压 HAP 搜 modules.abc 字节串），临时代码验证完立刻删。
20. **反编译 keiyoushi 扩展是获取图源真实请求头的最快路径**（2026-12-04）：扩展 APK 只有 ~112KB，`ghfast.top` 代理从 GitHub releases 下载，jadx（`ghfast.top` 下载 zip，用 DevEco JBR 的 JDK25 跑 `jadx.bat --no-res -d out dir`）30 秒出源码；官方 App 是 105MB Flutter 壳且 libapp.so（Dart AOT）里找不到明文头——**优先反编译扩展而非官方 App**。
21. **mh160 图片防盗链：无 Referer 必 404/403，且校验 Referer 值**（2026-12-04）：mhpic*.tgmhfc.uk 正文图不带 Referer 404、带百度 Referer 也 404，必须带 mh160 域 Referer；p.miyeye.cn 封面不带 Referer 403。ArkUI `Image` 组件不支持自定义请求头 → 通用解法是 `CatalogueSource.getImageHeaders()` + ImageFetcher 带头下载转 `file://`（对应 Mihon 的 Coil+headersBuilder）。**调研新源时先 curl 无头测一下图片域，有防盗链就早做 ImageFetcher 方案，别等写完源才发现封面全挂**。
22. **jadx 方法被跳过时用 `--show-bad-code --comments-level debug`**（2026-12-04）：默认 jadx 对混淆协程状态机方法常打印 "Method dump skipped"；加这两个参数可拿到 smali 风格寄存器 dump，人工读出逻辑（mh160 的 getPageList 即此法还原：base64 解码 → p_id 阈值选 CDN → `$qingtiandy$` 分隔）。**别相信一次反编译的完整性**。
 23. **mh160 搜索被 Cloudflare 挑战拦截（403）**（2026-12-04）：www/m 两域的搜索接口（searchelxt1e1.aspx / search.aspx）均返回 CF「Just a moment」挑战页，但普通列表/详情/正文页完全无挑战——**CF 保护可以是端点级的**，搜索这类易被滥用的接口单独设防。Mihon 生态靠 App 内 WebView 过挑战；我们待 v0.4 WebView 通道复用 WebBridge 骨架解决。
 24. **90mh 的防护是动态浮动的（自定义 403 ↔ CF Managed Challenge）**（2026-12-04）：15:45 设备还能过老版自定义 403 挑战（403 + window.location 跳转，带 cookie 重试即过）；15:53 全站升级 CF Managed Challenge（"Just a moment...", `_cf_chl_opt`, cType managed），此时原生 http 全灭；约 25 分钟后又回落。**挑战等级随时会变，运行时必须同时具备「cookie 重试过旧挑战」+「Web 导航过 CF」双通道**（JSRuntimeHub 前者 + WebNavChannel 后者，isChallengeBody 自动切换）。PC 端则被硬封（128B 裸 403），无法 PC 复现，只能真机验证。
 25. **verify_ui 基础设施故障：ScasReject**（2026-12-04）：连续两次返回 "我无法回答该问题。我是HarmonyOS智能助手 code 405"——与测试计划内容无关（中性计划同样被拒）。**且注意：被拒的尝试实际已在设备上执行了测试计划**（设备上 App 状态被改变），"Internal error" 只是汇总模型拒绝，不能据此认为没跑。verify_ui 不可用时的替代方案见踩坑 #26 的 uitest 手动驱动。
 26. **真机手动 UI 驱动（verify_ui 替代方案）**（2026-12-04）：
     - 布局树：`hdc shell "uitest dumpLayout -p /data/local/tmp/ui.json"` + `hdc file recv` + python 解析（递归找 bundleName==app.mohen.reader 后打印 text/type/clickable/bounds；控制台 GBK 乱码但坐标结构可读，加 `-X utf8` + `reconfigure` 更稳）
     - 点击/滑动：`hdc shell "uitest uiInput click X Y"` / `swipe x1 y1 x2 y2 dur`——对 onClick 组件（非 clickable=true 节点）同样有效
     - 截图：`hdc shell snapshot_display -f /data/local/tmp/x.jpeg`（jpeg 快且小）
     - 坐标参考（Pura X Max 1264x2784）：底部 tab 书架(114-202)/探索(430-518)/历史(746-834)/我的(1062-1150) y≈1671-1723；探索页源 chips 第 5 个九零漫画 [988,405][1197,479]；详情页「开始阅读」[649,723][1221,833]
     - **List 离屏节点不出现在布局树**：webtoon 阅读器只能看到可视区的 1-2 页，要验证第 N 页必须先 swipe
 27. **PowerShell Start-Job 后台抓 hilog 是陷阱**（2026-12-04）：`Start-Job { hdc shell hilog -x > file }` 的管道在作业启动后很快断开（FinishShellProc），只落了启动瞬间的缓冲内容，后续实时输出全丢。**改用事后 `hdc shell hilog -x` 拉缓冲区**（约保留近 10 分钟），或清 buffer（`hilog -r`）后操作期间分多段前台抓。
 28. **跨语言桥的返回契约必须有集成验证**（2026-12-04，v0.4 最深的坑）：jiuling.js `fetchPageImage` 返回裸字符串 URL，ArkTS 适配器按 `{imageUrl}` 对象解析 → `doc.imageUrl` undefined → 恒 ''，表象是「第 2 页起全部失败、重试也无效」。**只有第 1 页正常**（首图走 fetchPageList 预解析的另一条路径），掩盖了懒解析路径的断裂。78 字节的"成功结果"其实就是被丢弃的真实 URL。教训：① 多路径实现同一功能时，验证必须覆盖每条路径；② 排查「UI 现象与日志矛盾」时先插桩（MohenRetry/MohenInvoke hilog：入口参数/成败/耗时/长度），比推断可靠；③ 契约改动要两侧同步改，适配器对裸字符串/对象做双兼容是廉价保险。
 29. **子组件回调成员不能 private**（2026-12-04）：`@Component` 子组件的回调成员（如 `onRetry: () => void`）声明为 private 时，父组件构造注入会被编译器告警并静默忽略，回调变成空操作、点击无反应——去掉 private 即正常。
 30. **拷贝漫画 210 结案：仿官方指纹的关键是「减法」不是「加法」**（2026-12-07，v0.5.3）：我们此前思路是「把官方 App 的头都凑齐」（version/region/platform 全带上），结果 210；反编译 copymanga-copy20 v1.4.57（repo 自带 `smali/1.4.55-copy20/` 目录，`api.github.com` trees API 定位 + `ghfast.top` 拉 raw，无需下载 APK）发现 fork 恰恰相反——**version/region/platform 头全注释掉**，只发 4 个头（PC Chrome UA / umstring / source空 / authorization: Token空），域名用独立的 api.mangacopy.com 系（8 域，不含 copy4000）。三个教训：① 「PC UA + 官方 App 头」的自相矛盾组合是最差解，服务端按「头组合是否匹配已知真实客户端」判定；② 扩展 repo 自带反编译产物的（如 copymanga-copy20 的 smali/ 目录），先翻目录再动手反编译；③ 210 消息里「下载正版等 1 小时」针对的是**触发风控的那个后端**（copy4000 系），换独立后端（mangacopy 系）立即可用，无需干等。
  31. **反编译参照系要选「与你网络环境相同」的版本**（2026-12-07，v0.5.4 血泪）：照抄 copy20 repo 里 v1.4.55/1.4.57 的 smali（默认 api.mangacopy.com 国际服）上线即全挂——那 8 域在大陆全被 GFW/TLS 墙掐死；而 TachiyomiOH 打包的 **v1.4.80** 域名表完全不同（大陆专线族，默认 api.2026copy.com，含 mapi.copy2000.site）。同一扩展两个版本域名策略天差地别，**老版本的「正确答案」在新网络环境下可能是全错的**；且 curl/openssl/schannel 全 000 的域≠宕机，先想 TLS 指纹墙（netstack 是 curl 系同样进不去；Mihon 能用是因为 OkHttp/BoringSSL 指纹过墙——这是「同 IP 同头为什么他能用我不能」的最终答案）。**域名族可用性必须从本机实测**（批量 curl + 严格端点单点验证），不能从别处的参照实现推断。
  32. **上游 .kt 的选择器是「快照」不是「契约」，站点改版即全灭**（2026-12-07，woimh 移植）：Woaimanhua.kt 的 `#rankList_2`、`p.detail-main-info-title`、`a.chapteritem` 在当前 www.woimh.com 上全部 0 命中——站点已改版。**移植 HTML 站源前必须先 curl 实测每个选择器**，把 .kt 当「端点 + 字段语义」的线索而非可照抄的选择器表；实测中还需注意 rank 页 143 个书籍链接仅 38 个唯一 id（多榜单重复引用同一批书），按 url 去重才是有效列表。
  33. **图片 URL 含空格/非 ASCII 必须逐路径段编码**（2026-12-07，zazhimi 移植）：`show.php` 返回的 `magPic` 形如 `https://img2020.zazhimi.net/aazzmpic/2701/LDK the Beauty 27-0105-CN/001.jpg`——空格直接进请求行非法，图片必挂。方案：scheme/host 保留，路径按 `/` 分段后逐段 `encodeURIComponent` 再拼接（空格→`%20`，非 ASCII 同步转义）。凡站点用「杂志名/期刊名」做图片目录的都要预设此坑。
   34. **API 自报的分页元数据可能是垃圾，端点行为要实测到「尽头」**（2026-12-07，kanman 移植）：`getsortlist` 响应里 `total_page` 恒为 1，但 `page=2/3` 仍有 17/7 条内容——自报总页数不可信；且下架作品留下空洞导致 `count` 逐页漂移（33→17→7）。原扩展用「站内 HTML 分页找真实末页 + 4 页一捆掩洞」，但站内分页也已 JS 渲化（`div.J_pages` 消失）。落地简化版：捆内判空代替全列表末页探测（整捆 4 页全空 = 末页），接受「深翻页偶尔提前见底」的折损——**当参照实现的复杂度是为已消失的站点特性服务时，按现状重新实测再决定抄多少**。
    35. **`UIContext.getMediaQuery()` 的返回类型未导出，显式标注会编译错**（2026-12-07，v0.7.3 多设备适配）：`MediaQuery` 接口在 @ohos.mediaquery 的 .d.ts 里存在但**未从命名空间导出**，`const mq: mediaquery.MediaQuery = ui.getMediaQuery()` 报 "Namespace has no exported member 'MediaQuery'"。正确写法：链式调用只标注叶子类型 `const l: mediaquery.MediaQueryListener = ui.getMediaQuery().matchMediaSync(...)`。另两条同场教训：① 类静态属性赋值后 TS 不收窄（`BreakpointManager.instance` 判空分支里直接用仍报 possibly null），先存局部变量再解引用；② **Column 默认 alignItems 是 HorizontalAlign.Center、Stack 默认 alignContent 是 Center**——内容页限宽居中（constraintSize maxWidth + 容器默认对齐）根本不需要断点监听，手机上无感、大屏自动居中。
    36. **`mohen` vs `mochen` 一字之差：工厂参数名写错，插件静默落到全局兜底实例**（2026-12-08，v0.8 哔咔 prefs 排障）：runtime.html 里插件 API 对象叫 `mochen`，但 `loadPlugin` 的工厂参数写成了 `new Function('mohen', code)`——插件代码里的 `mochen` 解析不到工厂参数，**静默 fall through 到 `window.mochen`（pid='__global__' 的全局兜底实例）**。9 个老插件全都没暴雷：它们只用 http（pid 只影响 prefs 键，不影响请求），所以「一切正常」掩盖了按插件隔离从未生效；哔咔是首个 prefs 用户，读 `__global_` 键得到空表 → 「未配置哔咔账号」（UI 侧 p100207.json 实证账密已保存，设备 prefs 目录无 __global_.json 成为突破口）。三点教训：① **兜底路径是排障盲区**——「全局 fallback 让错误静默成功」比直接报错危险得多，兜底实例应该 log 警告；② **相似命名对（应用名 Mohen / API 名 mochen）是高频笔误源**，涉及处写完 byte 级复核（`s.match(/mohen(?!Bridge)/g)` 逐处确认）；③ node 模拟器 mock 的是注入后的对象（`new Function('mochen', code)`），**绕过了 runtime.html 的真实装载代码**，装载层 bug 必须「跑真实 runtime.html + 真实插件代码 + 忠实 mock 桥」才能抓到（runtime_bridge_test.js 模式，本次 15 分钟定位）。


     37. **`__mochenHost` 一字之差（第二例）：http 回传通道全断，探索页转圈 120s**（2026-12-08，v0.8.3 排障）：用户报「点探索一直转圈」，hilog 抓到 `[invoke] 超时 p100201.fetchPopularManga (120000ms)`。根因：v0.8 重写 JSRuntimeHub 时把回传方法抽成 `respondBridgeOk/respondBridgeError/respondHttp` 三份，各自内联注入脚本，其中 **respondBridgeError 和 respondHttp 写成了 `__mochenHost.onHttpResult(...)`**（runtime.html 只定义 `__mohenHost`）→ 注入脚本 ReferenceError → 沙箱 pending promise 永不 settle → invoke 120s 超时。覆盖面：**所有 http 结果（rcp/netstack、成功/失败）都走 respondHttp**——即 v0.8 起沙箱 http 请求 100% 无法回传；prefs 走 respondBridgeOk（名字写对）所以一直正常，这让「prefs 好的、http 挂的」症状极具迷惑性。教训：① **同一注入脚本三处复制是笔误温床**——修复后统一为 respondHttp 单一出口（`__mohenHost` 字符串全文件仅此一处），respondBridgeOk/Error 只组信封；② node 探针（runtime_bridge_test.js）再次没抓到：它**手写复刻**原生回传（直接调 `window.__mohenHost.onHttpResult`），写的自然是「意图中的正确名字」——**手写复刻永远测不出被复刻源码里的笔误**，只有真机日志（hilog 超时行）能暴露；③ mohen/mochen 命名对已两连坑（#36 工厂参数、#37 回传通道），结构性防御优先于「小心复核」：让易错字符串只出现一次。

     38. **`.kt` 的 `substringAfterLast("/")` 会把排序/状态值当题材 id**（2026-12-08，v0.9.4 mh1234）：mh1234 站 `/category/` 页 107 个 `.filter-tag` 锚点共用同一 class，题材组 href 是 `/category/tags/{id}/...`、状态组是 `/category/finish/{v}/...`、排序组是 `/category/order/{v}/...`；.kt 用 `attr("href").substringAfterLast("/").substringBefore("/")` 取段——**但当前站点 href 尾部无斜杠时 substringAfterLast 全取错段**（初版 JS 照此逻辑 105 个锚点全取到 'hits'）。且「全部题材」锚点尾段是 'hits' 而非空，导致首项值也错。修正：题材 id 只从**首个 `.filter-group`**（题材组容器，含 101 项）里取 `/tags/([^/?#]+)/` 段；状态/排序组同 class 锚点混入会污染选项表，**动态抓取筛选列表时按容器分组解析，不能全页同 class 一把抓**。教训：.kt 选择器逻辑是快照（呼应 #32），node 桥测试对每个声明的 options 做「值非空 + 不重复」断言可当场抓出。

     39. **空分类回落页和分类页是两套 DOM，解析器不能共用**（2026-12-08，v0.9.4 mh160）：mh160 分类页（`m.160mh.com/kanmanhua/{slug}/`）是 `#listbody` 列表，但空分类回落页 `zaixian_hit.html`（在线热度榜）是 `.itemBox` 卡片页——初版回落复用了 parseListBody（找 `#listbody`）→ 恒空列表。.kt 之所以没踩坑：它两个页面各用各的解析器（`parseListBody` vs `parseItemBoxes`）。教训：**「同一 feature 的不同入口页面」要在移植清单里显式列为独立路径**，各自 curl 实测 DOM 结构；node 测试对回落路径单独写用例（fixture `zaixian_hit.html` 解析 12 条）。

     40. **`bindSheet` 的 `showClose` 叉是浮层，会盖住自定义 header 和滚动内容**（2026-12-08，v0.9.4 用户反馈）：`showClose: true` 时系统在 sheet 右上角画一个关闭 ✕，**不占布局空间**——自定义「重置|筛选」header 行和滚动的筛选 chips 都从它底下穿过，右上角区域极易误触关闭。教训：bindSheet 的内置装饰（关闭钮/dragBar）都是 overlay 不是布局节点，**sheet 内容自定义 header 时不用内置 showClose**；但也别急着自绘 ✕——半模态 sheet 本身就有**遮罩点击关闭 + dragBar 下滑关闭**两条自然关闭路径（配合 #41 的 `$$` 双向绑定状态都会正确回写），除非产品要求显式关闭钮，否则不需要任何 ✕（自绘版上线即被用户要求移除：冗余且挤占 header）。

     41. **`bindSheet(isShow)` 单向绑定：手势下滑关闭后状态不同步，「筛选」按钮永久失灵**（2026-12-08，v0.9.4 用户反馈）：bindSheet 的 isShow 若用普通 `this.xxx` 传参，**dragBar/detents 手势下滑关闭（以及半模态点击遮罩等框架侧关闭路径）不会回写状态变量**——`filterSheetVisible` 停留 true，后续点击「筛选」只是 true→true 赋值，状态无变化不触发弹窗，表象是「多次开关后筛选点不开」。SDK d.ts 明确 isShow 自 API 10 支持 `$$` 双向绑定：改 `$$this.filterSheetVisible` 后框架在关闭时自动回写 false。教训：**bindSheet/bindContentCover 的 isShow 一律用 `$$` 双向绑定**（代码评审见 `bindSheet(this.` 即视为 bug）；自绘关闭按钮的 `= false` 赋值只是单条路径的补丁，覆盖不了手势关闭——两条路径看似都正常，直到用户用第三种方式（下滑）关闭才暴雷。

     42. **`ClickEvent` 坐标是 vp、`display` 尺寸是 px：单位混用让 tap zones 全灭**（2026-12-08，v0.9.5 用户反馈）：阅读器 paged 模式点按分区（左 1/3 上一页 / 右 1/3 下一页 / 中间菜单）自 v0.5 就写着 `event.windowX < display.getDefaultDisplaySync().width / 3`——**ClickEvent.x/windowX 全系 vp，display.width/height 全系 px**，3x 密度设备上 px 宽 ≈ 3× vp 宽，比较恒成立 → 任意位置点击都判成左区「上一页」，中间菜单永远唤不出，右区形同虚设。为什么 v0.5「点击分区翻页 ✅」没抓到：当时的验证只点了左/右区翻页成功（恒走 showPrevious 恰好「看起来对」），没验证「中间点出菜单」这条反向用例。教训：① **坐标比较先统一单位**（`px2vp(display.width)` 或全程 vp），vp/px 混用是静默逻辑错误，不报错、只表现「分区不对」；② 交互分区类功能的验证用例必须覆盖**每个分区的期望行为**（含反向：中间不该翻页），单分区验证会给单位错误开绿灯。

     43. **ForEach key 含高频变化字段 = 每秒销毁重建组件 N 次，点击被静默吞掉**（2026-12-10，v0.10 队列页聚合卡）：把「进度/页数」这类每秒变化多次的字段编进 ForEach key，ArkUI 会把 key 变化视为「旧节点删除 + 新节点插入」——整卡（含子树全部按钮状态）**销毁重建 2-3 次/秒**，用户点击恰好落在重建窗口时事件直接丢失（实测组级「暂停」连点 2 次均无响应，hilog 无任何 handler 触达记录）；而反向操作——把 key 写得「太稳」（只含 length 等低频字段）——又会使 @State 数据变化时 key 不变、卡片不重渲染，状态冻结。**正解是 key 只含业务身份（`g-{mangaId}`），刷新走 @Observed + @ObjectLink 就地变更**：数据变化 → 对象身份不变 → 组件不重建、仅对应属性重渲染；增删走 key diff。两条铁律：① ForEach key 里禁止出现任何「随时间高频变化」的字段（进度/计数/时间戳）；② 需要高频就地刷新的列表，一开始就上 @Observed 模型 + @ObjectLink 子组件，不要靠 key 换代「假装」刷新。

      44. **AlertDialog 等 overlay 不出现在 uitest dumpLayout 里（工具盲区），弹窗验证必须走截图**（2026-12-10，v0.10 队列页）：`uitest dumpLayout` 只 dump 页面组件树，AlertDialog/菜单等系统 overlay 层完全不可见——弹窗已弹出但布局树还是底层页面，据此判断「弹窗没弹出」会误诊。验证弹窗的正确姿势：`hdc shell snapshot_display -f ...` 截图 + 多模态识别（或 PIL 按钮色定位）确认标题/按钮文字，再回布局树验证弹窗关闭后的页面终态。（2026-12-10 补充细化：盲区仅限**系统 AlertDialog**；bindSheet 半模态 sheet（如详情页收藏分类弹层）实测**可以**被 dumpLayout 抓到——「默认/新建/确认收藏」节点全在布局树里，可直接坐标点击，无需截图。**系统 toast 也实测可 dump**（v0.10.4 「探测失败: HTTP 404 …」toast 节点在布局树里 [91,2227][1188,2454]），只是时序窗口窄（弹出时机依赖前置网络请求耗时 + 显示仅 ~2.5s），dump 太早没弹、太晚已消失——抓 toast 要按「前置操作完成时刻 + 0.5~2s」掐点。）

      45. **@Builder 按值传参是「快照」：@State 对象整体替换后，@Builder 内部 UI 不刷新**（2026-12-10，v0.10 书架置顶卡）：`recentCardBuilder(this.recent)` 的参数是**调用时刻的值拷贝**——`this.recent`（`HistoryItem | null`）整体换成新对象后，`build()` 里 `if (this.recent !== null)` 分支根本不重建（@Builder 不是响应式函数，外层 if 条件依赖的 @State 变了但 @Builder 调用点已固化），卡片内部 Text 停留在旧章节名（实测 DB 已有新记录、冷启动查询正确，唯独事件刷新路径不生效——`this.recent = r` 赋值语句对 UI 零效果）。根因是 V1 机制：**@Builder 传参走「值传递 + 调用点固化」，不是 @Component 子组件的引用观察**。正解二选一：① **扁平化**——把对象拆成多个 @State 原语（recentPresent/recentTitle/…），@Builder 改无参、内部直接绑 `this.xxx`，每个原语各自触发精确刷新（本轮采用）；② 抽成真正的 @Component 子组件 + @Prop/@ObjectLink。判别口诀：**@Builder 需要随 @State 刷新的内容，一律通过 `this.` 在 @Builder 体内直读，绝不走参数传入**；参数只用于「渲染时已定、不再变化」的静态数据。

      46. **增量 build 缓存吞掉已提交的页面改动：部署产物比源码旧**（2026-12-10，v0.10.3 验收）：全局搜索入口卡（f2f5ca0 已提交、源码在、此前验收过）在 Phase C 部署后从探索页消失——源码 git diff 干净、路由/代码全在，唯独运行时不渲染；同一 hap 里 Phase C 新文件（LocalSource）却正常出现，极具迷惑性。`devecocli build`（增量）SUCCESS + Smoke PASS 都不能证明产物含最新源码。教训：① **「已验收功能回归消失」且源码无改动时，第一反应是产物陈旧而非代码 bug**——直接重新 build + 部署对照（本轮 30 秒恢复）；② 跨批次验收（中间隔多次 build/部署）时，上一批已验收的入口性 UI 当作 smoke 断言点（本轮若有「入口卡存在」断言，Phase C 部署当场就能发现产物问题，而不是验收全局搜索回归时才撞上）；③ 涉及多文件联动的新功能，部署后先验证「新功能入口可见」再走深链路。

      47. **uitest dumpLayout dump 的是全部窗口，plugin runtime 的 Web 内容会混在输出前部**（2026-12-10，v0.10.3 验收）：应用启动后 plugin runtime.html（隐藏 Web 实例，包子漫画站点 DOM）先出现在 dump 前部（`about:blank` / `logo 包子漫畫` 等节点），应用原生节点在后面——`Get-Content -First N` 只看前 N 行会误判「当前是网页/页面不对」，实际原生 UI 节点全在（书架/探索 tab 的节点一个不少，连非激活 TabContent 的隐藏节点都会 dump 出来）。教训：① **dump 后按文本 grep 应用节点（作品名/按钮文字），不要按行号顺序看**；② Tabs 非激活 TabContent 的节点也在树里（不可见但存在），坐标点击会落在激活 tab 的实际内容上——**用「激活 tab 特有文本」锚定当前页**再定坐标（本轮两次误诊：一次把书架网格当探索页，一次把 Web DOM 当应用页面）。

      48. **`ohos.permission.READ_PASTEBOARD` 是 ACL 受限权限：声明即安装失败，剪贴板读取只能走 PasteButton 安全控件**（2026-12-10，v0.10.4）：设计「启动自动检测剪贴板仓库链接」时给 getData() 补权限——module.json5 声明 READ_PASTEBOARD（reason/usedScene 配齐后过编译）**安装直接失败**（`install failed due to grant request permissions failed`）：该权限 API 12+ 属受限开放（需 AGC 平台申请 ACL + Profile），第三方应用拿不到，DevEco 自动签名不支持。两条排障线索：① 未声明权限时 getData() **静默 reject**（catch 后拿空串），表象「检测代码在但永不触发」，与逻辑 bug 极易混淆——剪贴板类「代码无错但不生效」先查权限模型再查逻辑；② 曾怀疑 aboutToAppear 时机太早（窗口未显示系统拒绝读剪贴板）并把检测挪到 onPageShow——无效，权限缺失才是根因，时机不是。合规替代：**PasteButton 系统安全控件**（`开发指南/安全/程序访问控制/使用安全控件/使用粘贴控件`），onClick 第二参数 `PasteButtonOnClickResult.SUCCESS` 时临时授权（持续到灭屏/切后台），无需任何权限声明。另注：安全控件疑似校验点击真实性——uitest 注入点击不触发 SUCCESS 回调（待真机确认），安全控件交互只能真实触摸验证。

       49. **uitest 的 longClick / 同点 swipe 长按注入不触发 bindMenu（click 有效、长按被手势识别吞）**（2026-12-10，v0.10.5 验收）：书架卡片长按菜单（GridItem.bindMenu）自动化验收时，`uitest uiInput longClick x y` 与 `uiInput swipe x y x y 1500`（同点滑动模拟长按）反复注入均零响应——连续多次 dump 字节级相同、menu 节点不出现；同会话 `uiInput click` 全部正常（弹窗、切 tab、点按钮样样灵），排除「输入通道挂了」。即 uitest 能注入 down→up 瞬时序列，但**注入的长按时长/触摸特征不被 ArkUI 长按手势（LongPress）识别**（推测：注入序列无真实按压持续特征或被滚动容器手势仲裁吞掉）。教训：① 依赖长按的功能（bindMenu/长按删除等）**不能用 uitest 自动化验收**，要么改交互设计（显式按钮入口），要么真机/手工验证，要么提前用可 click 的替代入口测底层链路（本轮移出书架走不通即放弃清理，改为保留测试数据）；② 验收方案设计阶段先确认「目标交互是否可注入」，长按类交互直接排除在自动化用例外。

        50. **全屏无文本页面的纯文本 dump 极具迷惑性：阅读器 dump 只剩状态栏文字，两次误诊「应用退出」**（2026-12-11，v0.10.6 验收）：点「继续读」进阅读器后 dump，parse 输出只有 6 行——「联系人」（状态栏 QuickBack 胶囊文案 QuickBackText，GBK 显示乱码）+ 时钟 + 电量，像极了「app 崩溃回到系统界面」，且两次点击两次都这样（时间在走证明非旧文件）。实际 app 完全正常：walk 原始 JSON 树可见 root 是 `EntryAbility | app.mohen.reader`，子树 Navigation→NavDestination→List→两个全宽 Image（webtoon 双图）——**全屏图片页本来就零应用文本节点**，文本 dump 只剩系统状态栏属正常形态。教训：① **文本 dump「看起来像系统界面」时先 walk 树验证 root 的 bundleName/abilityName**（本轮新增 walk_ui.py：type/text/key/abilityName/bundleName/bounds 全量输出），别按文本臆断；② 状态栏（sceneboard WindowScene 子树）常驻任何页面的 dump，其中 QuickBackText（QuickBack 胶囊文案，如「联系人」）+ 时钟 + 电量是「页面无文本」时的固定残留三件套，见到即可判定「当前页面无文本节点」而非「退出了应用」；③ 阅读器/图片浏览类页面验收改用**结构锚定**（List/Swiper/Image 节点 + bounds），文本锚定只适用于文本密集页。另注（工具链）：真机 + 模拟器同时连接时 `hdc shell` 报 `need connect-key`，一切 hdc 命令须 `hdc -t 127.0.0.1:5555` 显式指定目标。

        51. **`arkts-limited-throw`：catch 变量不能 `throw e as BusinessError` 重抛**（2026-12-11，v0.10.7 lint 收敛）：try-finally 无 catch 的结构被 lint 盯上（may-throw 防护要求），而给 catch 补「捕获后原样重抛」时 `throw e as BusinessError` 编译报错——ArkTS 限定 throw 语句只能抛出受限类型，**as 断言的任意类型值不在此列**。合法写法二选一：① `throw new Error('上下文说明')`（丢失原始错误对象但换上下文）；② 改结构让底层调用点自然落在 catch 处理域内（本轮 HttpHelper.requestOnce 拆回 getString 重试循环内联即此法，重试语义零变化）。判别口诀：**catch 分支里出现 `throw e`（带任何 as）先停**——要么 new Error 带上下文，要么把 try 范围缩小到真正能处理的语句上。

        52. **fnv1a 在 JS/ArkTS 里是「有符号语义」：Python 精确整数复算对不上设备缓存文件名**（2026-12-11，封面自愈批次）：ImageFetcher.fileName 用双重 fnv1a（`fnv1a(url, 0x811c9dc5) + fnv1a(url, 0x9747b28c) + len + '.img'`）生成 imgcache 文件名，离线核对设备缓存时用 Python 按教科书 32 位 FNV-1a（无符号、精确整数乘法）复算，**结果与设备文件名对不上**。根因是 JS 语义链：① `h ^= c` 的 `^` 产生**有符号 int32**（可为负）；② `h * 16777619` 中负数 int32 被 ToNumber 转成负 float64，乘法在 float64 域进行，**乘积 >2^53 时精度舍入**（教科书算法无此舍入）；③ 末尾 `>>> 0` 再转回无符号 uint32。Python 精确复现须逐步模拟：`to_int32(h ^ c)` → `float(h) * 16777619.0`（float64 舍入）→ `int(p) % 2**32`，任何一步用 Python 原生大整数运算都会偏离。教训：① **跨语言复现 JS 数值算法，先审计每步的隐式类型转换**（位运算截断/符号化、Number 乘法舍入、`>>>0`），不能按数学定义直译；② 需要预判/核对 imgcache 文件名时用本条的模拟链，或干脆枚举设备目录比对 len 后缀反查；③ fnv1a 双盐 + len 的组合本意是防碰撞，但「可离线复算」也是缓存诊断的刚需——若未来重构，优先选定义即无歧义的哈希（sha256 截断）并保留旧文件名兼容读。

         53. **`PersistentStorage.persistProp` 放 onCreate：「写路径正常、启动回填永不发生」的静默半失效**（2026-12-14，外观主题批次）：外观主题冷启失效排查——`persistent_storage` 文件里明确是 `dark`，loadContent 回调里 `AppStorage.get('appTheme')` 却恒读回默认 `system`。根因是官方指南限制条件：**PersistentStorage 与 UI 实例绑定，persistProp 必须在 UI 实例初始化成功后（loadContent 回调被调用时）调用，早于该时机（onCreate/onWindowStageCreate 里 loadContent 之前）调用会「持久化失败」**——但这个「失败」是极其隐蔽的半失效：**写路径完好**（AppStorage 变更照常落盘，文件内容正确），**唯独启动时磁盘→AppStorage 的回填链路整个不存在**（persistProp 压根没注册成功）。危害在于三层迷惑：① 看文件以为持久化正常；② 会话内跨页同步全好（走 AppStorage，与持久化无关）；③ 冷启重置回默认在「默认值=常用值」的功能上毫无感知（本项目 readerMode/readerOrientation 自 v0.2 带病至今：用户改了阅读模式，冷启静默重置，因默认 webtoon/auto 即多数人用法而从未暴露）。正确写法：persistProp 全部放 `loadContent` 回调内（err 检查后），persistProp 内部**同步**回填，回调内紧跟着 `AppStorage.get` 读到的就是磁盘值；Entry 页组件**不要**用 `@StorageProp/@StorageLink` 绑持久化键——页面 build 早于回调，@StorageProp 会用本地默认值创建 AppStorage 属性，若 persistProp 晚于它注册，还会按「AppStorage 已存在该属性→AppStorage 值写盘」语义**用默认值反向覆盖磁盘持久值**。教训：① persistProp 的调用位置是硬约束，入 EntryAbility 必须进 loadContent 回调；② 「写成功 + 读失败」型半失效，验证持久化必须**冷启后读**，文件内容与会话内同步都不能作数；③ 默认值掩盖病态——持久化修复的回归用例必须显式改成非默认值再冷启。

         54. **relationalStore 的 `querySql` 在显式事务中读不到本事务未提交的写：「写后读」拿到删前旧快照**（2026-12-14，跨源迁移批次）：迁移事务里「删旧章 → 插 12 新章 → `querySql` 查新章 id 建映射」——查询结果竟返回**删除前的旧章行**（映射表 size=1、值是旧章 id），用它去 UPDATE history 直接撞 UNIQUE(chapter_id) 约束（SQLITE_CONSTRAINT，OHOS 侧报「SQLite: Abort due to constraint violation」无细节）。Python sqlite3 同一 DB 同一 SQL 序列完全正常——OHOS relationalStore 的 `querySql` 与 `executeSql` 在显式事务中**不共享数据视图**（写连接的事务状态对 querySql 不可见，querySql 读的是已提交快照）。危害结构：快照读发生在写之前（如各 SELECT 快照）一切正常，**一旦「写 → 读 → 再写」交错，中间那次读必错**且无任何报错——读到「看似合理」的旧数据比抛错更危险。规避铁律：① 事务内「查 id 再改」的模式一律改写为**把子查询折叠进写语句**（`UPDATE OR IGNORE t SET fk = COALESCE((SELECT id FROM ... WHERE ...), -id) WHERE ...`），子查询随写语句走写连接、天然可见未提交写；② 无匹配时的 NULL 用 `COALESCE(..., -id)` 兜底（自 id 取负保证非 NULL、互不 UNIQUE 冲突），冲突用 `UPDATE OR IGNORE` 吸收，末尾统一 `DELETE ... WHERE fk NOT IN (SELECT ...)` 清理；③ 确需「读计算结果」的统计类查询放 `commit()` 之后做（事务外已提交可见）；④ 排障手法：细粒度 hilog 打点每个阶段 + 对比 Python 本地复现，23ms 内失败的 constraint violation 靠日志时序锁定在 remap 阶段、靠 map size=1 锁定数据源是旧快照。

         55. **ForEach key 只含 id：换绑改名后书架卡「标题冻结」——踩坑 #43「key 写得太稳」的实战暴雷**（2026-12-14，跨源迁移批次）：书架网格 ForEach key 一直是 `manga-${m.id}`，跨源迁移把 manga id=10 从「依漫·yicomic」改名「毒液」——id 不变 → key 不变 → EVENT_LIBRARY_CHANGED 刷新 mangaList 后**卡片标题纹丝不动**（未读徽章等其余状态表现正常，混合症状极具迷惑性：徽章是 MangaCard @Prop 随其他路径更新，唯独 title 系列冻结）。这正是 #43 预言的「key 太稳→状态冻结」分支首次实战显影：**同一数据行发生「非身份字段变化」时，key 必须包含会被用户感知的字段**（本轮修法 `manga-${m.id}-${m.title}`），否则依赖 ForEach diff 的 UI 永远停在首次渲染。判别口诀：**ForEach 渲染的数据一旦允许「就地改名/改绑」而非只有增删，key 里就要带上改名字段**；只有「身份 + 增删」语义的列表（下载队列、搜索结果）才允许 key 只含 id。

         56. **「UI 陈旧」三层解耦定位法 + 历史页同 key 行内字段冻结（#55 的隐蔽变种）**（2026-12-14，跨源迁移批次）：迁移完成后历史页显示旧章名「第1话」而 DB 已是新章名「私通」——「UI 陈旧」≠「事件没到」≠「数据没换」，是三个独立层，须逐层对照实验定位：① **DB 层**（拉 db+wal 看真实数据）——本例 DB 已新，排除数据层；② **事件链层**（emit→listener→loadHistory 代码走查 + hilog）——本例 EVENT_HISTORY_CHANGED 链路完整（本批刚补上 emit，此前 MigratePanel 只 emit EVENT_LIBRARY_CHANGED，历史页/下载页两个陈旧盲区是真实缺口）；③ **渲染 diff 层**（ForEach key）——本例真凶：历史页 ForEach key `his-${item.historyId}`，迁移重映射后 historyId 不变 → 同 key 复用行组件、**itemGenerator 不重新执行**，`Text(item.chapterName)` 停在旧值——**即使 @State historyList 已整体替换成新数组**。#55 是「卡片标题冻结」，本例是「同 id 行内字段冻结」，同根因两形态。判别实验：**冷启对照**——冷启后组件首次渲染走 itemGenerator，若显示新值（本例冷启显示「私通」）则数据链通、锁定 ForEach key；若冷启仍旧值则数据/事件层断。修法：key 编入会变字段 `his-${historyId}-${mangaTitle}-${chapterName}`。验证闭环：再迁移（1234→包子），未重启未重进页面，历史行即时从「私通」变回「第1话」。附带工具盲区：**uitest 无法清空/替换 TextInput**（`uitest uiInput inputText` 是追加语义，双击/三击均不全选；`uinput -K` backspace 状态机易卡死「not release/please press first」死锁）——需改搜索词的 UI 场景只能真机手工验证或流程绕行（回上一步重走，搜索框会重新预填）。

          57. **设备端 rm wal = 不可逆数据回退（强杀不 checkpoint，wal 常驻）**（2026-12-14，RTL 验证批次自伤事故）：为「让 cp 只拷主库」在设备端执行了 `rm mohen.db-wal`——SQLite WAL 模式下「最后一个连接**干净**关闭才 checkpoint 并删除 wal 文件」，而应用经 `aa force-stop` 强杀（SIGKILL，非干净退出）后 wal **原样常驻**且承载着上次 checkpoint 以来的全部未落盘写入（上批跨源迁移链最终态：manga 换绑 UPDATE、新章 INSERT、历史重映射全在 wal 里）。rm 后 SQLite 回退到主库最后 checkpoint 态——迁移链最终态整体蒸发，DB 退回迁移起点「依漫·yicomic」。更迷惑的是应用进程未重启时书架/阅读器 UI 仍显示内存残影（LibraryPage 列表数据早于 rm 加载），UI 与 DB 短暂分裂，重启后对齐。教训三条：① 设备端 db 三件套（db/-wal/-shm）**只 recv 绝不 rm/清空**，「拉 db 必带 wal」的正解是连带拉取而非删除；② 校验数据时效性优先用「写入→立即拉取对比」而非清理现场；③ 发现 UI 与 DB 矛盾时先核对操作时间线里有无 wal/强杀动作再下结论（本例一度怀疑 rowid 复用/内存缓存，时间线复盘后锁定 rm）。

          58. **DocumentViewPicker 被系统中断后 `select()` 永不 settle：防重入标志卡死入口直到重启**（2026-12-15，本地导入批次）：picker 打开期间被其他 ability 挤占（本例 `aa start` 浏览器拉起）——picker 窗口销毁但 select() 的 Promise **既不 resolve 也不 reject**（用户主动取消/选完/X 关闭都会正常 settle，唯独「被杀」悬空），若在进入 picker 前就置防重入标志（`importingLocal = true` + `.enabled(!flag)`），该标志永远等不到 finally 复位——入口禁用到 app 重启，表象「导入按钮点不动」。修法（状态分层）：**picker 等待阶段只切文案不禁用入口**（picker 全屏模态覆盖，宿主页面点不到，本就无重入窗口）；`onProgress` 首次回调时机 = select 已返回进入扫描/拷贝阶段，在此才置防重入标志——被中断场景悬空的只剩文案（下次点击自愈重置），入口始终可用。判别口诀：**所有「打开系统 picker/模态后 await」的流程，防重入锁要设在 await 返回之后能保证到达的代码路径上，不能设在 await 之前**——await 悬空时锁前的代码已执行、锁后的复位永远不到。

           59. **模拟器用户文件目录无任何 shell 写通道；测试数据注入走「浏览器下载」；FOLDER picker 的正确选择路径是 ⋮→多选→✓**（2026-12-15，本地导入批次）：① 模拟器用户文件根 `/storage/cloud/100/files/Docs` 属 hmdfs 云视图（属主 user_data_rw、drwxrwx--x），shell(2000) 与 hdcd（实测同样 uid 2000）mkdir/ls/touch 全 Permission denied，无 su、SELinux Enforcing、`hdc file send` 同拒——**模拟器无法向用户文件直接推送测试数据**。可行注入通道：**浏览器下载**——`hdc rport tcp:PORT tcp:PORT` 建反向端口（设备 127.0.0.1:PORT → 主机 PORT）+ 主机起 HTTP 服务对文件加 `Content-Disposition: attachment` 头强制下载（否则浏览器内联打开图片），浏览器输入 `http://127.0.0.1:PORT/` 逐个点链接→「立即下载」，落盘位置实测为 用户文件 `Download/<来源应用显示名>/`（本例 Download/浏览器/，文件管理显示的应用名与真实目录名 com.huawei.hmos.browser 不同，以 picker/文件管理 breadcrumb 为准）；无法注入**文件夹层级**（浏览器只能下到固定单层目录），故章节目录/批量导入分支留待真机。② **DocumentViewPicker FOLDER 模式的选择交互**（易踩）：点文件夹 tile/缩略图 = **导航进入**（非选择）；正确选择路径 = 标题栏 ⋮ 菜单→「多选」→勾选目标（Checkbox 在 tile 右下角，**uitest 注入点击 Checkbox 会被 tile 导航拦截**——注入的点击序列不被 Checkbox 命中，稳妥用「全选」按钮勾选当前目录唯一项）→**右上角 ✓ 确认**提交（注意右上角两个图标：靠外是 X 关闭=取消语义（select 正常 settle、label 复位），靠内是 ⋮ 菜单；多选模式下 X 位置变 ✓ 确认）。底部「已选 (N)/完成」栏只在初始 sheet（最近/浏览 tab）出现，进入位置浏览后消失，不要按初始形态找完成按钮。

           60. **DocumentViewPicker 返回非 ASCII 目录名是百分号编码 URI：path 形式按编码字面量匹配必失败，须 decodeURIComponent 解码重试**（2026-12-16，真机本地导入批次）：真机选「相机」返回 `file://docs/storage/Users/currentUser/Download/%E7%9B%B8%E6%9C%BA`——resolveBase path 形式剥离 scheme 后得 `/storage/.../%E7%9C...` 是**编码字面量**，磁盘真实目录名是解码后的「相机」，`listFileSync` 必 ENOENT；URI 形式兜底 `listFileSync(docs URI)` 亦失败（openSync 支持 docs URI、listFileSync 不支持）→ 双失败误报「无法访问所选文件夹」，而用户明明合法选中了文件夹。迷惑性三层：① ASCII 名（ROM）path 形式直接成功——同一 picker 同一会话表现分裂；② 模拟器 E2E 用的目录名恰是 ASCII（com.huawei.hmos.browser），从未暴露；③ listFileSync 输出的中文子路径（如 ROM 下的火红先行版_v0.32）可正常 stat/list——证明**解码后的中文路径在 fs 域完全可用**，缺的只是「编码 URI → 解码 path」这一步转换。修法：path 形式失败后 `decodeURIComponent(pathForm)` 解码重试（解码结果 ≠ 原串才试），仍失败再落 URI 兜底。判别口诀：**picker URI 进 fs path 域必须先过 decodeURIComponent——编码字面量与磁盘名是两个世界，URI 域靠服务端解码、path 域靠调用方解码**。真机复验：修复后「相机」（内含 .NEF RAW 非白名单）正确走「所选文件夹中未发现图片文件」用户可读分支（修前是「无法访问」误报），ROM 无回归。

           61. **真机与模拟器 FOLDER picker 形态完全不同（Sheet vs 全屏）：真机点行=选择、模拟器点 tile=导航**（2026-12-16，真机本地导入批次）：真机（Pura X Max / OpenHarmony 7.0）DocumentViewPicker FOLDER 是**手机版半屏 Sheet**（ModalPage→UIExtensionComponent→SheetWrapper），交互与 #59 记录的模拟器全屏形态完全不同：① **点文件夹行=直接选中**（底部浮动卡即时显示「已选中 X」并预览缩略图），非导航——模拟器点 tile 是导航进目录；② 确认在**标题栏右上 ✓**（dialog_confirm），取消在左上返回钮；③ 浮动选中卡（[44,~1507][1220,~1672]）**遮挡列表尾部行**，被遮行点按无响应（误诊为「点不动」），须先上滑列表让目标行露出卡外再点；④ picker **记住上次滚动位置与选中项**（重开仍选中上次文件夹，首次默认预选 Download——直接点 ✓ 会误导入整个 Download，须先改选）；⑤ 中文目录名走 #60 编码链。跨设备 picker 交互不可假设，dump walk（找 SheetWrapper/dialog_confirm/PathSelectTreeScroll 键）是定位交互的唯一可靠手段。附带：真机 filesDir 路径为 `/data/app/el2/100/base/<bundle>/haps/entry/files/`（多 haps/entry 层级，模拟器无此层），RDB 在 `/data/app/el2/100/database/<bundle>/entry/rdb/`；真机沙箱 shell 可读写（含推送/删除文件），用户文件 Download 子目录 shell 只读（mkdir 拒绝）。

           62. **文件管理「复制到选择路径」sheet：底部「复制 X 项到 Y」是信息条不是按钮，确认键在右上 ✓；树行两段式点击；两处悬浮条遮挡**（2026-12-16，真机批量导入/卷层扁平化批次）：通过文件管理 UI 为真机构造测试树时（shell 对用户文件只读，见 #61），多选→复制弹出的「选择路径」sheet 与 Mohen 的 FOLDER picker（#61）共用系统 PathSelect 组件但交互有三处暗坑：① **底部「复制 X 项到 Y」长条是 dialog_title 语义信息条，不可点击**——真正执行键是**右上 ✓**（dialog_confirm Button，约 (1168,225)），误把底部长条当确认键会反复点击无效；② **树行点击是两段式**：第 1 点设为目标（底栏文字更新为该路径），第 2 点才展开子级；展开后行坐标整体下移，**每点一次必须重新 dump**，用旧坐标连点会点错行；③ 树底部靠近悬浮信息条（[44,1639][1220,1771]）的行点击会被拦截无响应——先上滑树列表让目标行露出条外再点（与 #61 ③ 同病）。另外 Download 列表视图底部有常驻悬浮条（新建文件夹/排序/网格切换 (1165,1705)）遮挡列表尾行，**切网格视图**（list_or_grid）后点瓦片图标区进入可绕过。操作配方沉淀：多选 (1011,184)→勾选行→复制 (550,1736)→树选行→右上 ✓。

           63. **dumpLayout dump 的不是视觉前台：运营弹窗可劫持点击而 dump 树纹丝不动——tap 无响应时先 snapshot_display 核实真实前台**（2026-12-16，真机批量导入批次）：真机连点文件管理坐标全部无响应、dumpLayout 输出的却仍是文件管理完整树——一切「正常」。实际是哔哩哔哩运营弹窗（「探索日志」「恭喜获得」全屏活动页）盖在文件管理之上劫持了触摸，而 **uitest dumpLayout 绑定的是组件树视图不是视觉合成层**，被覆盖的 App 树照常 dump（与 #50 全屏无文本页 dump 误诊、#46 dumpLayout 混窗口同族但机理不同：那次是 dump 漏内容，这次是 dump 内容真实存在但已被视觉覆盖）。判别口诀：**坐标点击连续多次无响应且 dump 无变化时，唯一可信证据是 snapshot_display 截图**（视觉合成层），树 dump 无法证伪「前台被劫持」；运营弹窗须 Back 逐个关闭，弹出 App 本体再 Back 一次出「再按一次退出」后用 aa start 拉回目标 App。附带：aa start 重新拉起文件管理后其内部状态（列表视图、选中态）可保留，不必从头导航。

            64. **文件管理新建文件夹输入框预填名无法用 keyEvent 退格清除：长按输入框→编辑菜单「全选」→uiInput text 选中态替换**（2026-12-16，真机批量导入批次）：文件管理「新建文件夹」对话框输入框预填「新建文件夹」且自动全选态已被输入法吞掉，`uitest uiInput keyEvent 67`（退格）完全无效——HarmonyOS 输入法的退格画在键盘 Canvas 上无节点、按键注入到不了输入框文本域（与 #49 uitest 长按注入不触发 bindMenu 同族：**uitest 事件注入与真实触摸在部分组件上不等价**）。可行配方：**长按输入框 (632,690) 900ms** 弹出系统编辑菜单（粘贴/全选/自动填充/拍摄输入/小艺帮写）→ 点「全选」(258,592) → `uitest uiInput text <名称>`——输入框已有选区时 text 注入是**替换语义**而非追加，一步完成清空+输入 →「确定」。判别口诀：**预填文本清不掉时先造选区再输入，选区是 text 注入替换语义的开关**；keyEvent 退格在系统对话框输入框上不可依赖。

            65. **ChipGroup 在横向 Scroll（无限宽主轴约束）下高度塌陷至 1px；通用属性 .height() 挂 __Common__ 完全不生效——ChipGroup 只能放有界容器**（2026-12-16，v0.12 沉浸光感批次）：把书架分类条自绘 chips 迁 ChipGroup，放入 `Scroll(horizontal) > Row > ChipGroup` 后 chip 渲染成 66x1px 细线、文字 1px 高——横向 Scroll 给子组件的主轴约束是无限宽，ChipGroup 内部布局在该约束下高度计算塌陷；尝试 `.height(36)` 补救，挂出的属性节点是 `__Common__` 且 bounds 分毫不动（与官方文档「不建议对 ChipGroup 设置通用属性」警告吻合，实测不是「不建议」而是**不生效**）。换有界容器（Row width 100% 无 Scroll）同代码完美渲染（144x77px）。判别口诀：**ChipGroup 的容器必须有界——需要横向滚动的标签条别迁 ChipGroup，保留自绘；能改成有界直排的（如筛选 sheet）去掉横向 Scroll 即可用**。附带：多选模式 selectedIndexes 传空数组会默认选中第 0 项（无法全不选），初始化须显式传目标索引；单选 onChange 回调参数也是 `Array<number>`。

            66. **悬浮页签栏三件套 barPosition(End)+barOverlap(true)+barFloatingStyle 缺一不可；悬浮后 TabBar 两端留空，UI 自动化点击坐标必须按 dumpLayout 实测 bounds 取，不能按屏宽等分估**（2026-12-16，v0.12 沉浸光感批次）：① `barFloatingStyle` 单独配 `barPosition(End)` 不悬浮——实测变常规满宽底部栏（贴边、无两端留空）；官方 ui-design-hds-tabs-bar-floating 明确约束三件套：`barPosition(BarPosition.End)` + vertical=false + **`barOverlap(true)`**，初定 false 踩坑后纠正。② barOverlap(true) 语义是内容**延伸到栏底**（TabBar 悬浮盖在内容上），四页根容器需 `padding({bottom: 72})` 让位，否则列表尾行被栏遮挡。③ 悬浮后 TabBar 实际 bounds 收窄（Pura X Max 1264 宽：x=181..1083，两端各留空 ~181px，四页签 item 各 209px）——自动化按「屏宽四等分」估坐标全点空（「我的」tab 中心 x=945 而非 1095），**点 TabBar 必须先 dump 取 TabBar 节点 bounds 再算 item 中心**；悬浮栏视觉核验用两端留空+未贴底两特征。④ immersive material 生效范围铁律：其他组件仅 Navigation/NavDestination 标题栏+底部 TabBar（本批实测零 `Material inactive: out of scope` 日志），内容区组件配 material 只出日志不出效果。

            67. **PowerShell 拼装 e2e 测试页两连坑：`-replace '</body>'` 首匹配会命中 JS 夹具字符串里的 `'</body></html>'` 字面量插错位置；JSON 内嵌页面源码必须 `.Replace('</','<\/')` 否则 `</script>` 截断脚本块**（2026-12-16，v0.12.1 网页工坊批次）：给 workshop.html 拼真实站点 e2e harness 时，workshop.html 自测夹具里含字符串常量 `'</body></html>'`——用 `-replace '</body>'` 注入 harness 脚本命中了**主脚本中间**那个字面量，页面加载即 `loadSource is not defined`（脚本被拦腰截断）。正确配方：`$ws.LastIndexOf('</body>')` 取真闭合标签索引 + `Substring` 拼接；且 JSON 序列化的页面源码若含 `</script>`（内嵌 script 的保存页），必须把 `</` 转义成 `<\/`（JSON 合法、JS 解析后还原）再内嵌，否则浏览器在字符串中间提前闭合脚本块。判别口诀：**HTML 里注入脚本找闭合标签一律用 LastIndexOf 不用正则首匹配；内嵌任何 HTML 字符串先转义 `</`**。附带：dump-dom 抽取 textarea 内容须反转义 `&lt;`/`&gt;`/`&amp;` 三者（Node 里 jsdom/手写 replace 均可）。

            68. **模拟器浏览器下载落点会漂移：同为内置浏览器下载 .js，「下载与接收/下载管理器/」与「Download/浏览器/」两种落点都出现过——验证下载落盘不要凭上批路径直奔，先在文件管理 dump 实测**（2026-12-16，v0.12.1 网页工坊批次）：#59（v0.11 批次）实测浏览器下载落在 `用户文件 Download/浏览器/`（文件管理路径「浏览→浏览器」），本批同一条下载链路（rport + attachment 头 + 立即下载按钮）产物 guazi_web.js 却落在「浏览→下载与接收→下载管理器」，直奔上批路径只见空目录。正确姿势：App「导入插件」picker 的**浏览 tab 本身就是现成的文件管理**——从「位置→我的手机」层级树逐层 dump 找（4 项分组：蓝牙/华为分享/下载管理器/WLAN），比另开文件管理 App 少一步。判别口诀：**跨批次自动化别信任上批的落盘路径，picker 浏览 tab 层级树逐层 dump 才是实况**。




## 8. 环境与构建

```powershell
# 静态检查（改了 .ets 后、构建前跑一次）
# 注意：arkts_check 需列出本轮改动的所有文件
devecocli build              # 构建（当前已通过，产物 entry/build/default/outputs/default/*.hap）
devecocli run                # 构建+装机运行（需已配置签名与设备）
```

- 构建已验证通过（2026-12-04 v0.3，hvigor BUILD SUCCESSFUL，无签名配置仅出未签名 HAP；仅剩 toast 相关 7 条 WARN，见踩坑 #9）
- 依赖：当前零三方依赖（oh-package 无额外包），后续 protobuf 等引入时更新本节

## 9. 上游模块 → 墨痕文件对照表

| Mihon 模块/文件 | 墨痕对应物 | 状态 |
|---|---|---|
| `source-api/` (SManga, SChapter, Page, MangasPage) | `model/SourceModels.ets` | ✅ 简化版 |
| `source-api/` CatalogueSource/HttpSource | `source/CatalogueSource.ets` | ✅ 抽象类（Http 拆到 HttpHelper） |
| `core/common/` NetworkHelper (OkHttp) | `source/HttpHelper.ets` | ✅ 最小实现 |
| `data/` *Repository + .sq schema | `data/Database.ets` + `data/MangaRepository.ets` | ✅ 核心 CRUD |
| `domain/` interactors | 暂未独立（逻辑并入 Repository） | ⏸ |
| `app/.../extension/` ExtensionManager | `plugin/PluginManager.ets`（SourceManager 仅注册中心；v0.6 起内置源清空、全源插件化） | ✅ JS 插件运行时（v0.4）+ 仓库分发（v0.7）+ token 安全（v0.9.6） |
| keiyoushi/extensions 扩展 APK | `mohen-plugins` 仓库 `.js` 插件 + `plugin/JSRuntimeHub/JSPluginHost/JSPluginSourceAdapter.ets` | ✅ JS 沙箱运行时（v0.4 起，插件仓库 10 源在架） |
| keiyoushi/extensions MangaDex 扩展 | 仓库插件 mangadex.js（原生 MangaDexSource.ets 已随 v0.6 全源插件化删除） | ⚠️ 已下架（源站返回 HTML 挑战页，不可解析） |
| `presentation-core/` Theme | `resources/*/element/color.json` | ✅ 基础双色 |
| LibraryScreen | `pages/LibraryPage.ets` | ✅ 收藏网格 + 分类过滤/新建（v0.5） |
| BrowseScreen/SourcesScreen | `pages/BrowsePage.ets` | ✅ 骨架 |
| HistoryScreen | `pages/HistoryPage.ets` | ✅ 骨架 |
| MoreScreen(设置) | `pages/SettingsPage.ets` + `pages/SourceManagePage.ets` | ✅ 图源管理/阅读器设置/备份恢复(BackupService)/关于（v0.5） |
| MangaScreen | `pages/MangaDetailPage.ets` | ✅ 骨架 |
| ReaderActivity + reader 模块 | `pages/ReaderScreen.ets` | ✅ 双模式 + 懒加载管线（v0.4：秒开占位/4 并发逐页/重试/切章中止） |
| 下载/追踪/备份/更新检查 | `common/LibraryUpdateService.ets` | 🔄 更新检查已落地（2.4 手动全库检查，后台定时未做）；追踪/备份未开始 |

---

## 10. 归档（历史状态快照，勿当现状读）

> 以下三块从进度看板移出，仅作历史佐证。**当前状态见 `STATUS.md`**。

### 📌 当前工作状态快照（2026-12-08，IDE 重启前存档）

- **v0.9.1 已全部完成并真机验证 PASS**：哔咔封面 + 章节页图出图（用户确认）；rcp 两个真机坑已修（细节见 v0.9.1 节）
- **git 状态**：主仓 master HEAD=`6e1e8ad`（**当时无 remote**，现已推 Gitee）；mohen-plugins HEAD=`f30e14b` 已推 Gitee（bika v3 已发布）
- **版本**：0.9.1(1000901) 已构建成功，真机已部署验证
- **正在做的事（被 IDE 重启打断）**：模拟器 `127.0.0.1:5555` 联网恢复，测试策略改为模拟器先行，部署被中断
- **下一步（当时）**：模拟器部署 + 回归浏览三子页 / 哔咔封面页图 / 其余 5 源；Phase 2 筛选标签系统
- **环境要点（当时）**：真机 HUAWEI Pura X Max `10.6.103.121:46255`；模拟器 `127.0.0.1:5555`；探针脚本在 Temp 目录

### 🚧 进行中（v0.5 待真机回归清单，历史）

真机回归时按序验证（v0.5 离线冲刺全部为代码级完成，未经真机验证）：
- [ ] **续读跳转**：重开已读过的章节应跳到上次位置并 toast「续读第 N 页」
- [x] **页码滑杆**：✅ 真机验证通过
- [ ] **分区翻页**：paged 模式左/右 1/3 点击翻页、中间切菜单（webtoon 已验证，paged 待测）
- [ ] **分类/收藏夹**：详情页收藏弹分类选择，书架分类 chips 过滤与「+」新建
- [ ] **章节增量同步**：重复打开详情页章节列表不重复/不丢进度（初验：131 章无重复无丢失）
- [ ] **MangaDex 翻页**：超 500 章漫画章节拉全
- [x] **图源管理 + 探索过滤**：✅ 用户真机验证通过
- [x] **备份导出/导入**：✅ 用户真机验证通过（导出→清数据→导入，DB 实证完整恢复）
- [ ] **mh160 搜索**：观察 CF 挑战是否经 Web 通道自动通过
- [x] **阅读器渲染与加载链路**：✅ 真机验证通过
- [ ] 阅读器失败页点击重试复验
- [ ] 拷贝漫画详情章节：v0.5.3 已按 copy20 v1.4.57 smali 逐字段对齐，待真机复验

### 📋 待办 Backlog（2026-12-08 版，历史）

1. **JS 插件图源**：✅ 核心/调试器/插件导入 UI/全源插件化均已落地
2. **拷贝漫画通道**：✅ recs 已通；剩详情章节 (0) 待真机排查
3. **阅读器增强**：✅ 续读跳转 / 页码滑杆 / 点击分区翻页；剩 LTR/RTL 方向、图片预加载/缓存
4. **章节增量同步**：✅ v0.5 已完成（事务式 upsert + 未读章节清理）
5. **MangaDex feed 翻页**：✅ v0.5 已完成（offset 循环拉全）
6. **分类/收藏夹**：✅ v0.5 已完成
7. **设置页落地**：✅ v0.5 已完成；外观主题（当时占位）、下载管理（v0.10 已完成）
8. **下载离线阅读**：✅ v0.10 已完成（下载管理 + 本地源 900001）；WebDAV 顺延
9. **备份/恢复**：✅ v0.5 已完成（JSON v1 导入导出）
10. **追踪器**（AniList/Bangumi 等，靠后，未做）
11. **插件仓库/在线安装更新**：✅ v0.7 已完成；剩仓库插件搜索过滤、多语言筛选
12. **AppGallery 上架合规**（远期）：隐私声明、内容审核风险评估
13. **lint 清理余项**：v0.9.7 已清数据层 270 条；余 plugin 层「Function may throw」约 64 条 + 7 条 performance WARN + 若干弃用告警

---

*最新批次：2026-12-17 · v0.16 取消首启强制三页教程 → 原生「使用说明」页（HelpPage NavDestination，6 段通俗卡片：框架定位/加图源/找书阅读/本地与 WebDAV/实用功能/FAQ）+ 浏览页·书架空态「添加图源/使用说明」轻引导，删除 OnboardingPage/AppFlagsStore/EVENT_SHOW_ONBOARDING 死代码；CompileArkTS PASS（踩坑 alignSelf 须 ItemAlign），真机 UI 待走查；v0.15 无痕浏览（设置页「外观主题」下方 + 阅读器菜单双入口，@StorageLink('incognitoMode') + EVENT_INCOGNITO_CHANGED 双页同步；开启后阅读不写历史/进度/已读/时长、续读从第 1 页起，四写库点全守卫；关闭时仅从当前时刻重新计时、不追溯补记无痕期间章节——用户拍板"从关闭无痕开始"；CompileArkTS PASS，真机 UI 走查挂账）；v0.14 Legado 导入器规则扩展 CSS 子集→CSS/XPath/JSONPath 声明式三合一（规则模型 SourceRule{t,e,a} + 生成插件内置 document.evaluate XPath 与自研精简 JSONPath 求值器，verify_legado_rules.js 26/26 PASS，CompileArkTS 通过）；同日 PC 桥测试 harness 安全加固适配三连——onResult 冻结后重设致假 ✗（6 脚本批量改固定 dispatcher + callId 派发）、bika prefsGet TypeError（token→pid 双向映射）、probeImage 偶发 ECONNRESET（res.resume 自然流干 + 瞬时错误指数退避重试 + http/https 自适应），verify_harness 6/6 + verify_probe_image 3/3 PASS；全源实网自检 12 源在架 8/9（失败均站点 520 / 未注入凭据，非代码）——见「5. 进度看板」v0.14 及各工具修复条目；v0.12.2 造源工坊二期六步全链路（selftest 58/58 + 模拟器设备端到端阅读器出图 PASS）见同节条目。*
*最后更新：2026-12-16 · v0.12.1 造源工坊拆出为独立网页工具批次（mohen-plugins/workshop.html 单文件零依赖：浏览器 CORS 限制下定案用户拖入保存的页面 HTML——右键另存「网页，仅 HTML」或 DevTools 复制 outerHTML，file:// 本地直接打开；四步流程载入页面→点选映射→命中预览→生成下载 .js，分析与骨架模板从 App 内置版逐字移植、charset 嗅探 gbk 不乱码、?selftest=1 自测 24/24 PASS、真实站点 e2e 瓜子网 36 条零缺失与内置版 v0.11 结果一致、产物 node --check 语法 OK；App 侧拆除内置工坊：删 SourceWorkshopPage.ets/WorkshopSession.ets/rawfile workshop.js、router_map 移除 sourceWorkshop、SourceManagePage 底部三按钮改两按钮（插件仓库/导入插件 .js）；模拟器端到端全闭环：网页生成骨架→浏览器经 rport+attachment 头下载 guazi_web.js（落「下载与接收/下载管理器」，踩坑 #68 浏览器下载落点跨批漂移、别凭上批路径直奔，picker 浏览 tab 层级树逐层 dump 才是实况）→导入插件 picker 选中→瓜子网页工坊源 ID 100201 上架→探索图源浏览热门 tab 真实渲染瓜子站条目（从姑获鸟开始/原来，她们才是主角/高武进化）+已经到底啦——网页工具→下载→导入→沙箱运行时真实拉取全链路 PASS，测试源保留作回归证据；踩坑 #67 PowerShell 拼装 e2e 页注入脚本须 LastIndexOf('</body>') 不用正则首匹配（自测夹具含 '</body></html>' 字面量、-replace 命中主脚本中间致 loadSource is not defined）+JSON 内嵌 HTML 须转义 </ 为 <\/ 否则 </script> 截断脚本块+dump-dom 抽取 textarea 须反转义三实体；README 双仓同步：主仓特性/路线图改「造源工坊（网页版）」、插件仓增结构行+使用章节）；v0.12 沉浸光感落地批次（底部自绘 Dock 迁系统悬浮页签栏：barPosition(End)+barOverlap(true)+barFloatingStyle 三件套，ImmersiveMaterial ULTRA_THIN+interactive+lightEffect(accent)——按压膨胀形变+点光源蓝光流光，官方约束仅标题栏/TabBar 生效，模拟器实测零 out of scope 日志、悬浮胶囊 bounds x=181..1083 两端留空、四页签选中蓝加粗；内容区标签迁系统 ChipGroup 三处：SourceBrowsePage 热门/最新、SourceWorkshopPage 角色 chips、SourcePrefsSheet select 直排（去横向 Scroll），选中态 accent；LibraryPage 分类条回退自绘——踩坑 #65 ChipGroup 在横向 Scroll 无限宽约束下高度塌陷 1px、.height() 挂 __Common__ 完全不生效，只能有界容器；四页根容器 padding bottom 72 让位悬浮栏；踩坑 #66 悬浮三件套缺 barOverlap(true) 即常规满宽栏、悬浮后 TabBar bounds 收窄自动化点击坐标必须按 dump 实测不能屏宽等分估（「我的」x=945 非 1095）；interactive/lightEffect 体感需真机手指——挂账用户验证清单（PasteButton 授权/书架长按 bindMenu/沉浸光感体感/本地导入真实文件夹）；四页切页 dump 全 PASS、热门/最新 ChipGroup 144x77px 完美、分类条自绘与 v0.11.1 逐字节一致非回归；devecocli run smoke 一次 FAIL_CRASH 误报（进程实际存活 hilog 佐证））；真机本地导入全分支收官批次（v0.11.1 六分支两平台全闭环：happy path 散图合并——用户辅助 Download/text 4 jpg→沙箱 downloads/text/ 4 jpg 字节一致+ComicInfo.xml→热门 tab 即时新作品→详情页散图章合并+续读→阅读器 4 页 10 万 uniqueColors/翻页 meanDiff 22.1/页码 2/4（ed3713b）；章节目录——text1/第一章（1 jpg）/第二章（3 jpg）→沙箱结构保留→详情页章节目录 (2)+续读→阅读器 25.4 万 uniqueColors+切章 meanDiff 19.2（aeecdf4）；批量导入+卷层扁平化——测试树全由文件管理 UI 自动化构造（shell 对用户文件只读，长按输入框→全选→uiInput text 替换法建文件夹层级+多选→复制→选择路径树→右上 ✓ 注入图片，batch/workA/volA1/chA1、batch/workB/volB1/chB1、volwork/volW1/chW1+chW2 全 ls 验证）；批量分支 picker 选 batch→hilog dir without pages skipped: workA/workB 顶层降级预期路径→沙箱 workA/chA1（2 图）+workB/chB1（1 图）+各 ComicInfo.xml；卷层分支 picker 选 volwork→沙箱 volwork/ 直接含 chW1+chW2——volW1 卷层正确扁平化；UI 验证本地源列表 5 部全显（text/text1/workA/workB/volwork）+workB 详情章节目录 (1)+volwork 详情章节目录 (2)+阅读器 25.1 万 uniqueColors；踩坑 #62 文件管理复制「选择路径」sheet——底部「复制 X 项到 Y」长条是 dialog_title 信息条非按钮、真正确认键在右上 ✓（dialog_confirm）、树行两段式点击（1 点设目标 2 点展开、坐标随展开漂移须逐次 dump）、树底悬浮条与 Download 底部常驻条两处遮挡（切网格视图绕过）；踩坑 #63 dumpLayout dump 的是组件树非视觉前台——B 站运营弹窗劫持点击而 dump 树纹丝不动，tap 连续无响应先 snapshot_display 截图核实真实前台，运营弹窗 Back 逐关+aa start 拉回；踩坑 #64 系统对话框预填输入框 keyEvent 67 退格无效（键盘 Canvas 无节点、注入到不了文本域），长按输入框→编辑菜单「全选」→uiInput text 选区替换语义一步清填——选区是 text 注入替换语义的开关；至此真机+模拟器两平台端到端全部 PASS，本地导入 v0.11.1 收官）；真机回归批次（v0.11.1 真机历批回归全 PASS：mh1234 v2→v3 一键更新（registry version:3/id 100201 原位）、书架/阅读器续读/paged 菜单组（#53 persistProp 回填）/造源工坊真机抓取；「无图报错」分支真机闭环（ROM→火红先行版_v0.32→toast 复位）；真机发现并修复非 ASCII 文件夹名导入失败——踩坑 #60 picker 返回中文目录名是百分号编码 URI（%E7%9B%B8%E6%9C%BA），path 形式按编码字面量匹配 ENOENT、URI 形式 listFileSync 不支持 docs URI 双失败误报「无法访问」，修法 resolveBase 三级解析（path 原始→decodeURIComponent 解码→URI 兜底），修复后相机（.NEF 非白名单）正确走「未发现图片文件」分支；踩坑 #61 真机 FOLDER picker 是手机版半屏 Sheet（点行=选中、右上 ✓、浮动卡遮挡列表尾行、记住滚动与选中、默认预选 Download），与模拟器全屏形态交互完全不同；真机回归时未覆盖：happy path 图片拷贝/章节目录/批量导入/卷层扁平化（真机 shell 同样无用户文件写通道）——均已在后续批次补齐闭环（见上方收官批次））