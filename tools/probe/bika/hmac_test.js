// HMAC 验证：RFC 4231 向量 + 与 Python hmac 对拍哔咔真实签名串
var h = require('./hmac_impl.js');

// RFC 4231 TC1: key = 0x0b x 20, data = "Hi There"
var k1 = [];
for (var i = 0; i < 20; i++) k1.push(0x0b);
var t1 = h.bytesToHex(require('./hmac_impl.js').sha256Bytes && '') || '';
// 直接用底层字节接口算 TC1
function bytesOfStr(s) { return h.utf8Bytes(s); }
var tc1 = h.bytesToHex(
  require('./hmac_impl.js') && ''
);
// 简化：用 hex 接口只测字符串向量；TC1 用字节级 hmac
var crypto = require('crypto');
var H = require('./hmac_impl.js');
var hmacBytes = null;
// 重新引入字节级 hmac —— hmac_impl 未导出 hmacSha256Bytes，改经 sha256 组合验证
function hmacBytesLocal(keyBytes, msgBytes) {
  var key = keyBytes.slice();
  if (key.length > 64) { key = H.sha256Bytes(key); }
  while (key.length < 64) { key.push(0); }
  var iKey = [], oKey = [];
  for (var i = 0; i < 64; i++) { iKey.push(key[i] ^ 0x36); oKey.push(key[i] ^ 0x5c); }
  return H.sha256Bytes(oKey.concat(H.sha256Bytes(iKey.concat(msgBytes))));
}
var tc1Hex = H.bytesToHex(hmacBytesLocal(k1, H.utf8Bytes('Hi There')));
console.log('TC1  got:', tc1Hex);
console.log('TC1  exp: b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
console.log('TC1  PASS:', tc1Hex === 'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');

// RFC 4231 TC2: key = "Jefe", data = "what do ya want for nothing?"
var tc2 = h.hmacSha256Hex('Jefe', 'what do ya want for nothing?');
console.log('TC2  got:', tc2);
console.log('TC2  exp: 5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');
console.log('TC2  PASS:', tc2 === '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');

// SHA-256 空串向量
var empty = H.bytesToHex(H.sha256Bytes([]));
console.log('SHA256("") PASS:', empty === 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');

// 哔咔真实签名串对拍（与 python hmac 比对）
var SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';
var API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
var raw = ('comics?page=1&s=dd' + '1765000000' + 'abcdefghijklmnopqrstuvwx12345678' + 'GET' + API_KEY).toLowerCase();
var jsSig = h.hmacSha256Hex(SECRET, raw);
var pySig = require('child_process').execSync('python ' + JSON.stringify(__dirname + '\\sig_ref.py'), { encoding: 'utf8' }).trim();
console.log('BIKA js :', jsSig);
console.log('BIKA py :', pySig);
console.log('BIKA PASS:', jsSig === pySig);
