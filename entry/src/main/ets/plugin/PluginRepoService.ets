/**
 * 墨痕 Mohen - 插件仓库服务（v0.7；v0.9.6 完整性校验）
 * 拉取仓库 index.json 并解析为严格模型；下载插件 .js 文件。
 * 索引格式（对齐 keiyoushi index.min.json 的裁剪版 + sha256）：
 * {
 *   "name": "墨痕插件库",
 *   "plugins": [
 *     { "id": "mh1234", "name": "漫画1234", "version": 1, "lang": "zh",
 *       "file": "plugins/mh1234.js", "sha256": "<文件 SHA-256 hex>", "nsfw": false,
 *       "sources": [{ "name": "漫画1234", "lang": "zh" }] }
 *   ]
 * }
 * 仓库地址识别（v0.7.1 智能化，用户可直接粘贴仓库主页）：
 *  - 以 .json 结尾：index 直链，插件文件取其所在目录
 *  - gitee.com/{owner}/{repo}[.git]：自动试 raw/master、raw/main
 *  - github.com/{owner}/{repo}[.git]：自动试 raw.githubusercontent.com 的 master、main
 *  - 其余（raw 目录 / 自建静态目录 / 代理前缀）：追加 /index.json
 * 候选地址按序探测，第一个成功的作为插件文件解析基准（baseUrl）。
 * 安全（v0.9.6）：
 *  - 仓库地址必须 https（明文 http 可被中间人替换插件代码 → 任意代码执行）
 *  - 插件下载后按索引 sha256 校验文件完整性；索引缺 sha256 拒绝安装
 * 网络：复用 HttpHelper（自动重试）。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { buffer, util } from '@kit.ArkTS';
import { HttpHelper } from '../source/HttpHelper';

/** 仓库索引中的单个插件条目 */
export class RepoPluginEntry {
  public repoUrl: string = '';
  /** 探测成功的文件基准地址（fetchPluginCode 用） */
  public baseUrl: string = '';
  public id: string = '';
  public name: string = '';
  public version: number = 0;
  public lang: string = '';
  public file: string = '';
  /** 插件文件 SHA-256（hex，小写）；空 = 索引未提供 → 安装拒绝 */
  public sha256: string = '';
  public nsfw: boolean = false;
  public sourceNames: string[] = [];
}

/** 一个仓库的索引（解析结果） */
export class RepoIndex {
  /** 用户添加的原始仓库地址（registry 匹配键） */
  public repoUrl: string = '';
  /** 探测成功的文件基准地址 */
  public baseUrl: string = '';
  public name: string = '';
  public plugins: RepoPluginEntry[] = [];
}

/** 一个候选入口（index 地址 + 成功后的文件基准） */
interface IndexCandidate {
  indexUrl: string;
  baseUrl: string;
}

export class PluginRepoService {
  /** 探测仓库（不写入 registry）：trim + 自动补 https；明文 http 拒绝。
   *  剪贴板智能检测 / 手动输入 / 将来二维码入口共用此方法，保证行为一致（3.2）。
   *  失败抛具体原因（404 / 解析失败 / plugins 非数组等，见 3.4）。 */
  public static async probeRepo(url: string): Promise<RepoIndex> {
    const trimmed: string = url.trim();
    if (trimmed === '') {
      throw new Error('地址为空');
    }
    if (trimmed.startsWith('http://')) {
      throw new Error('仓库地址必须为 https（明文通道可被篡改）');
    }
    const withProto: string = trimmed.startsWith('https://') ? trimmed : `https://${trimmed}`;
    return await PluginRepoService.fetchIndex(withProto);
  }

  /** 拉取并解析仓库索引；候选地址按序探测，全部失败抛最后一个错误。
   *  安全：仓库地址必须 https——明文通道下 index 与插件均可被中间人替换。 */
  public static async fetchIndex(repoUrl: string): Promise<RepoIndex> {
    const trimmedRepo: string = repoUrl.trim();
    if (trimmedRepo !== '' && !trimmedRepo.startsWith('https://')) {
      throw new Error('仓库地址必须为 https');
    }
    const candidates: IndexCandidate[] = PluginRepoService.indexCandidates(trimmedRepo);
    if (candidates.length === 0) {
      throw new Error('仓库地址无效');
    }
    let lastErr: Error | null = null;
    for (const candidate of candidates) {
      try {
        const raw: string = await HttpHelper.getString(candidate.indexUrl, {
          'User-Agent': 'Mohen/0.7 (HarmonyOS)'
        });
        let index: RepoIndex;
        try {
          index = PluginRepoService.parseIndex(repoUrl, raw);
        } catch (pe) {
          /** 3.4 失败诊断：解析错误带上下文（JSON 坏 / plugins 非数组） */
          throw new Error(`索引解析失败: ${(pe as Error).message}`);
        }
        index.baseUrl = candidate.baseUrl;
        for (const p of index.plugins) {
          p.baseUrl = candidate.baseUrl;
        }
        return index;
      } catch (e) {
        lastErr = e as Error;
      }
    }
    throw lastErr ?? new Error('仓库拉取失败');
  }

  /** 下载插件 .js 源码（baseUrl 为探测成功的基准地址）。
   *  安全（v0.9.6）：最终地址强制 https；下载内容按索引 sha256 逐字节校验，
   *  索引未提供 sha256 或校验不通过一律拒绝（防投毒/中间人替换 → 任意代码执行）。 */
  public static async fetchPluginCode(baseUrl: string, file: string, sha256: string): Promise<string> {
    if (sha256.trim() === '') {
      throw new Error('索引缺少完整性校验信息（sha256），已拒绝安装');
    }
    const base: string = baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;
    const url: string = file.startsWith('/') ? `${base}${file.substring(1)}` : `${base}${file}`;
    if (!url.startsWith('https://')) {
      throw new Error('插件下载地址必须为 https');
    }
    const code: string = await HttpHelper.getString(url, {
      'User-Agent': 'Mohen/0.7 (HarmonyOS)'
    });
    const actual: string = await PluginRepoService.sha256Hex(code);
    if (actual !== sha256.trim().toLowerCase()) {
      throw new Error('插件完整性校验失败（sha256 不匹配），可能被篡改');
    }
    return code;
  }

  /** 文本 SHA-256（UTF-8 编码 → 小写 hex） */
  public static async sha256Hex(data: string): Promise<string> {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
      const bytes: Uint8Array = new Uint8Array(buffer.from(data, 'utf-8').buffer);
      await md.update({ data: bytes });
      const digest: cryptoFramework.DataBlob = await md.digest();
      let hex: string = '';
      for (let i: number = 0; i < digest.data.length; i++) {
        hex += (digest.data[i] & 0xff).toString(16).padStart(2, '0');
      }
      return hex;
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`sha256 计算失败: ${err.message}`);
    }
  }

  /**
   * 仓库地址 → 候选入口列表（按优先级）：
   * 1. .js 直链规则：以 .json 结尾 = index 直链（基准取目录）
   * 2. Gitee/GitHub 仓库主页：自动展开 raw 地址（master 优先，再 main）
   * 3. 兜底：地址本身当静态目录，追加 /index.json
   */
  private static indexCandidates(repoUrl: string): IndexCandidate[] {
    const trimmed: string = repoUrl.trim().replace(/\/+$/, '');
    if (trimmed === '') {
      return [];
    }
    if (trimmed.endsWith('.json')) {
      const slash: number = trimmed.lastIndexOf('/');
      const dir: string = slash > 8 ? trimmed.substring(0, slash + 1) : `${trimmed}/`;
      return [{ indexUrl: trimmed, baseUrl: dir }];
    }
    const gitRepo: string[] | null = PluginRepoService.gitRepoPathOf(trimmed);
    if (gitRepo !== null) {
      const host: string = gitRepo[0];
      const owner: string = gitRepo[1];
      const repo: string = gitRepo[2];
      const out: IndexCandidate[] = [];
      if (host === 'gitee.com') {
        const base1: string = `https://gitee.com/${owner}/${repo}/raw/master/`;
        const base2: string = `https://gitee.com/${owner}/${repo}/raw/main/`;
        out.push({ indexUrl: `${base1}index.json`, baseUrl: base1 });
        out.push({ indexUrl: `${base2}index.json`, baseUrl: base2 });
      } else {
        const base1: string = `https://raw.githubusercontent.com/${owner}/${repo}/master/`;
        const base2: string = `https://raw.githubusercontent.com/${owner}/${repo}/main/`;
        out.push({ indexUrl: `${base1}index.json`, baseUrl: base1 });
        out.push({ indexUrl: `${base2}index.json`, baseUrl: base2 });
      }
      return out;
    }
    const base: string = `${trimmed}/`;
    return [{ indexUrl: `${base}index.json`, baseUrl: base }];
  }

  /** 匹配 gitee/github 仓库主页：返回 [host, owner, repo]；不匹配返回 null */
  private static gitRepoPathOf(url: string): string[] | null {
    const prefix: string = 'https://';
    if (!url.startsWith(prefix)) {
      return null;
    }
    const rest: string = url.substring(prefix.length);
    const slash: number = rest.indexOf('/');
    if (slash < 0) {
      return null;
    }
    const host: string = rest.substring(0, slash);
    const path: string = rest.substring(slash + 1);
    if (host !== 'gitee.com' && host !== 'github.com') {
      return null;
    }
    const segs: string[] = path.split('/');
    if (segs.length !== 2) {
      return null;
    }
    const owner: string = segs[0].trim();
    let repo: string = segs[1].trim();
    if (repo.endsWith('.git')) {
      repo = repo.substring(0, repo.length - 4);
    }
    if (owner === '' || repo === '') {
      return null;
    }
    return [host, owner, repo];
  }

  /** 索引 JSON → RepoIndex（逐字段校验，坏条目跳过不拖垮整个仓库） */
  public static parseIndex(repoUrl: string, raw: string): RepoIndex {
    const doc: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const index: RepoIndex = new RepoIndex();
    index.repoUrl = repoUrl.trim();
    const name: Object | undefined = doc['name'];
    index.name = typeof name === 'string' && name.trim() !== '' ? name.trim() : repoUrl.trim();
    const pluginsRaw: Object | undefined = doc['plugins'];
    if (!Array.isArray(pluginsRaw)) {
      throw new Error('索引缺少 plugins 数组');
    }
    const arr: object[] = pluginsRaw as object[];
    for (const item of arr) {
      const rec: Record<string, Object> = item as Record<string, Object>;
      const id: Object | undefined = rec['id'];
      const pName: Object | undefined = rec['name'];
      const file: Object | undefined = rec['file'];
      if (typeof id !== 'string' || id.trim() === '' ||
        typeof pName !== 'string' || pName.trim() === '' ||
        typeof file !== 'string' || file.trim() === '') {
        continue;
      }
      const entry: RepoPluginEntry = new RepoPluginEntry();
      entry.repoUrl = index.repoUrl;
      entry.id = id.trim();
      entry.name = pName.trim();
      entry.file = file.trim();
      const sha: Object | undefined = rec['sha256'];
      entry.sha256 = typeof sha === 'string' ? sha.trim().toLowerCase() : '';
      const version: Object | undefined = rec['version'];
      entry.version = typeof version === 'number' ? version : 0;
      const lang: Object | undefined = rec['lang'];
      entry.lang = typeof lang === 'string' ? lang : '';
      entry.nsfw = rec['nsfw'] === true;
      const sourcesRaw: Object | undefined = rec['sources'];
      if (Array.isArray(sourcesRaw)) {
        const sources: object[] = sourcesRaw as object[];
        for (const s of sources) {
          const sRec: Record<string, Object> = s as Record<string, Object>;
          const sName: Object | undefined = sRec['name'];
          if (typeof sName === 'string' && sName.trim() !== '') {
            entry.sourceNames.push(sName.trim());
          }
        }
      }
      index.plugins.push(entry);
    }
    return index;
  }
}
