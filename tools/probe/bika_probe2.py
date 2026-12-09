# -*- coding: utf-8 -*-
# bika probe round 2: curl with --resolve to real IP + old api host
import hashlib, hmac, time, random, string, json, subprocess

API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B'
HMAC_KEY = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn'

def sig_headers(path, method):
    t = str(int(time.time()))
    nonce = ''.join(random.choices(string.ascii_letters + string.digits, k=32))
    raw = (path + t + nonce + method + API_KEY).lower()
    s = hmac.new(HMAC_KEY.encode(), raw.encode(), hashlib.sha256).hexdigest()
    return {
        'api-key': API_KEY, 'app-channel': '2', 'app-version': '2.2.1.3.3.4',
        'app-uuid': 'defaultUuid', 'app-platform': 'android', 'app-build-version': '44',
        'User-Agent': 'okhttp/3.8.1', 'accept': 'application/vnd.picacomic.com.v1+json',
        'image-quality': 'original', 'Content-Type': 'application/json; charset=UTF-8',
        'time': t, 'nonce': nonce, 'signature': s,
    }

def curl(url, headers, body=None, resolve=None, timeout=25):
    cmd = ['curl.exe', '-s', '--max-time', str(timeout), '-X', 'POST' if body else 'GET',
           '-w', '\n[HTTP %{http_code}]']
    if resolve:
        cmd += ['--resolve', resolve]
    for k, v in headers.items():
        cmd += ['-H', f'{k}: {v}']
    if body is not None:
        cmd += ['-d', body]
    cmd.append(url)
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout + 10)
    return (r.stdout or '')[:500] or r.stderr[:300]

body = json.dumps({'email': 'nonsense_probe_user', 'password': 'wrongpw'})
h = sig_headers('auth/sign-in', 'POST')

print('== A) picaapi.picacomic.com via real IP 74.86.12.173 (--resolve) ==')
print(curl('https://picaapi.picacomic.com/auth/sign-in', h, body,
           'picaapi.picacomic.com:443:74.86.12.173'))

print('== B) old host api.picaapi.com (system DNS, AWS) ==')
print(curl('https://api.picaapi.com/auth/sign-in', h, body))

print('== C) GET comics via real IP (no token, expect 401 json) ==')
h2 = sig_headers('comics?page=1&s=dd', 'GET')
print(curl('https://picaapi.picacomic.com/comics?page=1&s=dd', h2, None,
           'picaapi.picacomic.com:443:74.86.12.173'))
