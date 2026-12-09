/** 直接从插件文件提取 decodeImages 调试 */
const fs = require('fs');
const code = fs.readFileSync('E:/HW/Mohen/plugins-dist/baozimh.js', 'utf8');
// 提取 decodeImages 函数及其依赖（DEC_* 常量 + atob/TextDecoder stub）
const m = code.match(/var DEC_STD[\s\S]*?function decodeImages\(input\) \{[\s\S]*?\n\}/);
if (!m) { console.log('!! 未匹配到 decodeImages'); process.exit(1); }
const atob = (b64) => Buffer.from(b64, 'base64').toString('binary');
globalThis.atob = atob;
globalThis.TextDecoder = require('util').TextDecoder;
eval(m[0]);
const raw = JSON.parse(fs.readFileSync('../bzorg_pages.json', 'utf8'));
const obf = raw.data.info.images.images;
try {
  const json = decodeImages(obf);
  const imgs = JSON.parse(json);
  console.log('decoded:', imgs.length, 'first:', JSON.stringify(imgs[0]).substring(0, 90));
} catch (e) {
  console.log('!! decodeImages failed:', e.message);
  // 逐步调试
  const body = obf.slice(3, obf.length - 2);
  const payloadLen = body.length - 2 - 3;
  const bLen = Math.floor(payloadLen / 3);
  const cLen = Math.floor((payloadLen - bLen) / 2);
  console.log('body.len:', body.length, 'payloadLen:', payloadLen, 'bLen:', bLen, 'cLen:', cLen);
  console.log('marker1:', JSON.stringify(body.slice(bLen, bLen + 2)));
  console.log('marker2:', JSON.stringify(body.slice(bLen + 2 + cLen, bLen + 2 + cLen + 3)));
  console.log('part3.len:', body.slice(bLen + 2 + cLen + 3).length, 'expect:', payloadLen - bLen - cLen);
}
