#!/usr/bin/env node
/**
 * 墨痕 Mohen - 通用造源探针 CLI
 *
 * 把 tools/probe/ 下十几个硬编码站点脚本收敛成一个工具：
 *   node tools/probe.js <url> [options]     抓取并分析任意 URL
 *   node tools/probe.js --file <path>       离线分析已有 fixture（不联网）
 *
 * 输出：fixture 落盘（相对路径）+ 候选重复结构/高频 class/id/data 属性/分页模式 + 命中数。
 * 零第三方依赖，Node 18+ 可用（fetch / AbortSignal.timeout 内置）。
 *
 * 选项：
 *   --file <path>        从本地文件分析（可重复）
 *   --out <dir>          fixture 输出根（默认脚本旁 tools/probe/out）
 *   --name <slug>        指定输出子目录名（默认由 URL host+path 推导）
 *   --ua <string>        自定义 User-Agent
 *   -H, --header "K: V"  附加请求头（可重复）
 *   --referer <url>      Referer 头
 *   --timeout <ms>       请求超时（默认 20000）
 *   --max <n>            每类候选最多输出条数（默认 15）
 *   --json               额外写出 report.json（含完整候选数据）
 *   --json-only          仅输出 JSON 到 stdout（便于管道处理）
 *   --no-save            不落 fixture 盘
 *   -h, --help           帮助
 */

'use strict';

const fs = require('fs');
const path = require('path');

const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
const VOID_TAGS = new Set(['img', 'br', 'hr', 'input', 'meta', 'link', 'source', 'area', 'base', 'col', 'embed', 'param', 'track', 'wbr']);

// ---------------------------------------------------------------- args

function parseArgs(argv) {
  const o = {
    files: [], urls: [], out: '', name: '', ua: DEFAULT_UA, headers: {},
    referer: '', timeout: 20000, max: 15, json: false, jsonOnly: false,
    noSave: false, help: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`缺少参数值: ${a}`);
      return argv[++i];
    };
    if (a === '-h' || a === '--help') o.help = true;
    else if (a === '--file') o.files.push(next());
    else if (a === '--out') o.out = next();
    else if (a === '--name') o.name = next();
    else if (a === '--ua') o.ua = next();
    else if (a === '--referer') o.referer = next();
    else if (a === '--timeout') o.timeout = Number(next());
    else if (a === '--max') o.max = Number(next());
    else if (a === '--json') o.json = true;
    else if (a === '--json-only') { o.json = true; o.jsonOnly = true; }
    else if (a === '--no-save') o.noSave = true;
    else if (a === '-H' || a === '--header') {
      const raw = next();
      const k = raw.indexOf(':');
      if (k <= 0) throw new Error(`请求头格式应为 "K: V": ${raw}`);
      o.headers[raw.slice(0, k).trim()] = raw.slice(k + 1).trim();
    } else if (a.startsWith('-')) throw new Error(`未知选项: ${a}`);
    else o.urls.push(a);
  }
  return o;
}

function printHelp() {
  console.log(`墨痕通用造源探针 CLI

用法:
  node tools/probe.js <url> [options]
  node tools/probe.js --file tools/probe/woimh_booklist.html --name woimh

示例:
  node tools/probe.js https://www.woimh.com/ --name woimh
  node tools/probe.js https://baozimh.org/hots/page/1 \\
    -H "Accept-Language: zh-TW,zh;q=0.9" --max 20
  node tools/probe.js --file tools/probe/bzorg_hots.html --json

输出: fixture 写到 tools/probe/out/<slug>/ ，控制台打印候选选择器与命中数。
      --json 时同目录生成 report.json。
`);
}

// ---------------------------------------------------------------- fetch

async function grab(url, o) {
  const headers = { 'User-Agent': o.ua, 'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8' };
  Object.assign(headers, o.headers);
  if (o.referer) headers['Referer'] = o.referer;
  const res = await fetch(url, {
    headers,
    redirect: 'follow',
    signal: AbortSignal.timeout(o.timeout),
  });
  const body = await res.text();
  return { status: res.status, body, finalUrl: res.url, headers };
}

function slugFromUrl(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.replace(/^www\./, '').replace(/[^a-z0-9.-]/gi, '_');
    const seg = u.pathname.split('/').filter(Boolean).slice(0, 2)
      .map(s => s.replace(/[^a-zA-Z0-9_-]/g, '_').slice(0, 24)).join('_');
    return `${host}${seg ? '_' + seg : ''}`.slice(0, 80);
  } catch (e) {
    return 'probe_' + Date.now();
  }
}

function bodyExt(body) {
  const t = body.trimStart();
  if (t.startsWith('{') || t.startsWith('[')) return 'json';
  return 'html';
}

// ---------------------------------------------------------------- DOM（轻量）

function parseAttrs(s) {
  const out = {};
  const re = /([:\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g;
  let m;
  while ((m = re.exec(s)) !== null) {
    out[m[1].toLowerCase()] = m[2] !== undefined ? m[2] : (m[3] !== undefined ? m[3] : m[4]);
  }
  return out;
}

/** 用等长空白抹掉 script/style/注释内容，避免其中的 '<' 干扰 tag 扫描（保留 index） */
function maskRawText(html) {
  return html
    .replace(/<!--[\s\S]*?-->/g, (full) => ' '.repeat(full.length))
    .replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi, (full) => {
      const open = full.indexOf('>') + 1;
      const close = full.lastIndexOf('</');
      return full.slice(0, open) + ' '.repeat(Math.max(0, close - open)) + full.slice(close);
    });
}

function buildTree(html) {
  const masked = maskRawText(html);
  const root = { tag: '#root', attrs: {}, children: [], parent: null, start: -1 };
  const stack = [root];
  const re = /<\/?([a-zA-Z][\w-]*)([^>]*)>/g;
  let m;
  while ((m = re.exec(masked)) !== null) {
    const raw = m[0];
    const tag = m[1].toLowerCase();
    if (raw.startsWith('</')) {
      for (let i = stack.length - 1; i > 0; i--) {
        if (stack[i].tag === tag) { stack.length = i; break; }
      }
    } else if (!VOID_TAGS.has(tag) && !raw.endsWith('/>')) {
      const el = {
        tag, attrs: parseAttrs(m[2]), children: [],
        parent: stack[stack.length - 1], start: m.index,
      };
      stack[stack.length - 1].children.push(el);
      stack.push(el);
    }
  }
  return root;
}

function parentSig(el) {
  const p = el.parent;
  if (!p || !p.tag || p.tag === '#root') return '#root';
  const cls = p.attrs.class ? '.' + p.attrs.class.trim().split(/\s+/).filter(Boolean).join('.') : '';
  return p.tag + cls;
}

function collect(root) {
  const byClass = new Map();
  const byId = new Map();
  const dataAttrs = new Map();
  (function walk(el) {
    if (el.attrs.class) {
      for (const c of el.attrs.class.trim().split(/\s+/).filter(Boolean)) {
        if (!byClass.has(c)) byClass.set(c, []);
        byClass.get(c).push({ el, ps: parentSig(el) });
      }
    }
    if (el.attrs.id) {
      if (!byId.has(el.attrs.id)) byId.set(el.attrs.id, []);
      byId.get(el.attrs.id).push({ el, ps: parentSig(el) });
    }
    for (const k of Object.keys(el.attrs)) {
      if (k.startsWith('data-')) {
        if (!dataAttrs.has(k)) dataAttrs.set(k, []);
        dataAttrs.get(k).push(el);
      }
    }
    for (const ch of el.children) walk(ch);
  })(root);
  return { byClass, byId, dataAttrs };
}

function innerHtml(html, el) {
  const openEnd = html.indexOf('>', el.start) + 1;
  if (openEnd <= 0) return '';
  const re = new RegExp(`<(/?)(${el.tag})\\b[^>]*>`, 'gi');
  re.lastIndex = openEnd;
  let depth = 1;
  let m;
  while ((m = re.exec(html)) !== null) {
    if (m[1]) depth--; else depth++;
    if (depth === 0) return html.slice(openEnd, m.index);
  }
  return html.slice(openEnd, openEnd + 500);
}

function cleanText(s) {
  return s.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 72);
}

function topCount(entries) {
  const m = new Map();
  for (const e of entries) m.set(e, (m.get(e) || 0) + 1);
  return [...m.entries()].sort((a, b) => b[1] - a[1]);
}

/** 候选选择器：class 出现 >=2；出现 >=3 且父签名集中 => 判为重复卡片组 */
function candidatesFromHtml(html, max) {
  const root = buildTree(html);
  const { byClass, byId, dataAttrs } = collect(root);
  const repeats = [];
  const frequent = [];
  for (const [cls, hits] of byClass) {
    if (hits.length < 2) continue;
    const parents = topCount(hits.map(h => h.ps));
    const top = parents[0];
    const sample = cleanText(innerHtml(html, hits[0].el));
    const entry = {
      selector: '.' + cls,
      count: hits.length,
      parent: top[0],
      parentRatio: Number((top[1] / hits.length).toFixed(2)),
      sample,
    };
    if (hits.length >= 3 && top[1] / hits.length >= 0.6) repeats.push(entry);
    else frequent.push(entry);
  }
  repeats.sort((a, b) => b.count - a.count);
  frequent.sort((a, b) => b.count - a.count);
  const ids = [...byId.entries()]
    .map(([id, hits]) => ({ selector: '#' + id, count: hits.length, parent: parentSig(hits[0].el), sample: cleanText(innerHtml(html, hits[0].el)) }))
    .sort((a, b) => b.count - a.count);
  const attrs = [...dataAttrs.entries()]
    .map(([k, els]) => ({ selector: `[${k}]`, count: els.length, parent: parentSig(els[0]), sample: cleanText(innerHtml(html, els[0])) }))
    .sort((a, b) => b.count - a.count);
  return {
    repeats: repeats.slice(0, max),
    frequent: frequent.slice(0, max),
    ids: ids.slice(0, max),
    dataAttrs: attrs.slice(0, max),
    stats: { tags: (html.match(/<[a-zA-Z]/g) || []).length, scripts: (html.match(/<script\b/gi) || []).length },
  };
}

/** 分页/详情链接模式：把数字归一成 N（含查询串），按模式聚合 */
function linkPatterns(html, baseUrl, max) {
  const out = new Map();
  const re = /href\s*=\s*["']([^"'#]+)["']/gi;
  // 统一用假想 http 基址解析：避免 --file 模式下 file:// 盘符污染相对路径
  let base = 'http://probe.local/';
  try { if (baseUrl && /^https?:\/\//i.test(baseUrl)) base = baseUrl; } catch (e) { /* keep default */ }
  let m;
  while ((m = re.exec(html)) !== null) {
    const href = m[1].trim();
    if (/^(javascript|mailto|tel):/i.test(href)) continue;
    let u;
    try { u = new URL(href, base); } catch (e) { continue; }
    // 查询串一并纳入模式：?page=N 这类翻页信号不能丢
    const raw = u.pathname + u.search;
    const norm = raw.replace(/[0-9a-f]{16,}/gi, '{HEX}').replace(/\d+/g, 'N');
    if (!out.has(norm)) out.set(norm, { pattern: norm, count: 0, sample: raw });
    out.get(norm).count++;
  }
  return [...out.values()].filter(x => x.count >= 2).sort((a, b) => b.count - a.count).slice(0, max);
}

/** JSON：顶层字段 + 数组字段长度/首元素字段 */
function analyzeJson(body) {
  const data = JSON.parse(body);
  const arrays = [];
  (function walk(node, prefix, depth) {
    if (depth > 3 || node === null || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      arrays.push({
        path: prefix, length: node.length,
        firstKeys: node[0] && typeof node[0] === 'object' ? Object.keys(node[0]).slice(0, 12) : [],
        sample: typeof node[0] === 'string' ? node[0].slice(0, 60) : '',
      });
      return;
    }
    for (const [k, v] of Object.entries(node)) {
      const p = prefix ? `${prefix}.${k}` : k;
      if (Array.isArray(v)) {
        arrays.push({
          path: p, length: v.length,
          firstKeys: v[0] && typeof v[0] === 'object' ? Object.keys(v[0]).slice(0, 12) : [],
          sample: typeof v[0] === 'string' ? v[0].slice(0, 60) : '',
        });
      } else if (v && typeof v === 'object' && depth < 3) walk(v, p, depth + 1);
    }
  })(data, '', 0);
  return { topKeys: Object.keys(data), arrays: arrays.slice(0, 20) };
}

// ---------------------------------------------------------------- report

function section(title) {
  console.log(`\n=== ${title} ===`);
}

function printList(title, rows) {
  if (!rows.length) return;
  section(title);
  for (const r of rows) {
    const rel = r.parentRatio !== undefined ? `  父 ${r.parent} (${Math.round(r.parentRatio * 100)}%)` : (r.parent ? `  父 ${r.parent}` : '');
    console.log(`  ${String(r.count).padStart(4)}x  ${r.selector.padEnd(34)}${rel}${r.sample ? '  样本: ' + r.sample : ''}`);
  }
}

function report(label, source, body, o) {
  const ext = bodyExt(body);
  const result = { label, source, ext, bytes: Buffer.byteLength(body) };
  if (ext === 'json') {
    try {
      result.json = analyzeJson(body);
    } catch (e) {
      result.jsonError = e.message;
    }
  } else {
    result.html = candidatesFromHtml(body, o.max);
    result.links = linkPatterns(body, source, o.max);
    const title = (body.match(/<title[^>]*>([\s\S]*?)<\/title>/i) || [])[1];
    result.title = title ? cleanText(title) : '';
  }
  if (o.jsonOnly) {
    console.log(JSON.stringify(result));
    return result;
  }
  console.log(`\n──────── ${label} ────────`);
  console.log(`来源: ${source}`);
  console.log(`形态: ${ext}  ${result.bytes}B` + (result.title ? `  title: ${result.title}` : ''));
  if (result.jsonError) console.log(`JSON 解析失败: ${result.jsonError}`);
  if (result.json) {
    section('JSON 顶层字段');
    console.log('  ' + result.json.topKeys.join(', '));
    printList('JSON 数组字段', result.json.arrays.map(a => ({
      selector: a.path, count: a.length, sample: a.firstKeys.join(',') || a.sample,
    })));
  }
  if (result.html) {
    printList('重复结构（高可信 · 优先用这些）', result.html.repeats);
    printList('高频 class（可能是容器/状态类）', result.html.frequent);
    printList('id 锚点', result.html.ids);
    printList('data-* 属性', result.html.dataAttrs);
    printList('链接模式（数字归一为 N）', result.links.map(x => ({
      selector: x.pattern, count: x.count, sample: '例: ' + x.sample,
    })));
  }
  return result;
}

// ---------------------------------------------------------------- main

async function main() {
  const o = parseArgs(process.argv.slice(2));
  if (o.help || (!o.urls.length && !o.files.length)) { printHelp(); return; }
  const outRoot = o.out ? path.resolve(o.out) : path.join(__dirname, 'probe', 'out');
  const reports = [];

  for (const file of o.files) {
    const body = fs.readFileSync(path.resolve(file), 'utf8');
    const label = o.name || path.basename(file, path.extname(file));
    reports.push(report(label, `file://${path.resolve(file)}`, body, o));
  }

  for (const url of o.urls) {
    let r;
    try {
      r = await grab(url, o);
    } catch (e) {
      console.error(`!! 抓取失败 ${url}: ${e.message}`);
      process.exitCode = 1;
      continue;
    }
    const slug = o.name || slugFromUrl(url);
    const dir = path.join(outRoot, slug);
    if (!o.noSave) {
      fs.mkdirSync(dir, { recursive: true });
      const file = path.join(dir, `index.${bodyExt(r.body)}`);
      fs.writeFileSync(file, r.body, 'utf8');
      console.log(`fixture: ${path.relative(process.cwd(), file)}  [${r.status}] ${r.finalUrl === url ? '' : '→ ' + r.finalUrl}`);
    }
    reports.push(report(slug, url, r.body, o));
  }

  if (o.json && !o.jsonOnly) {
    const dir = path.join(outRoot, o.name || (o.urls[0] ? slugFromUrl(o.urls[0]) : 'offline'));
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, 'report.json');
    fs.writeFileSync(file, JSON.stringify(reports, null, 2), 'utf8');
    console.log(`\n报告: ${path.relative(process.cwd(), file)}`);
  }
}

main().catch(e => {
  console.error('!! ' + e.stack);
  process.exit(1);
});
