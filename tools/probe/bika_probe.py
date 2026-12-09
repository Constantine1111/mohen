# -*- coding: utf-8 -*-
# PicACG (bika) API protocol probe
# 1) /init channel address  2) /auth/sign-in with dummy creds -> expect credential error (signature accepted)
import hashlib, hmac, time, random, string, json, sys, ssl
import urllib.request

API = 'https://picaapi.picacomic.com'
API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B'
HMAC_KEY = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn'

def pica_headers(path, method, token=''):
    t = str(int(time.time()))
    nonce = ''.join(random.choices(string.ascii_letters + string.digits, k=32))
    raw = (path + t + nonce + method + API_KEY).lower()
    sig = hmac.new(HMAC_KEY.encode('utf-8'), raw.encode('utf-8'), hashlib.sha256).hexdigest()
    h = {
        'api-key': API_KEY,
        'app-channel': '2',
        'app-version': '2.2.1.3.3.4',
        'app-uuid': 'defaultUuid',
        'app-platform': 'android',
        'app-build-version': '44',
        'User-Agent': 'okhttp/3.8.1',
        'accept': 'application/vnd.picacomic.com.v1+json',
        'image-quality': 'original',
        'Content-Type': 'application/json; charset=UTF-8',
        'time': t,
        'nonce': nonce,
        'signature': sig,
        'authorization': token,
    }
    return h

def req(url, method='GET', body=None, headers=None, timeout=25):
    data = json.dumps(body).encode('utf-8') if body is not None else None
    r = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        resp = urllib.request.urlopen(r, timeout=timeout)
        return resp.status, resp.read().decode('utf-8', 'replace')[:600]
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode('utf-8', 'replace')[:600]
    except Exception as e:
        return -1, repr(e)

print('== 1) init endpoint ==')
print(req('http://68.183.234.72/init'))

print('== 2) sign-in (dummy creds, expect credential error if signature OK) ==')
h = pica_headers('auth/sign-in', 'POST')
print(req(API + '/auth/sign-in', 'POST', {'email': 'nonsense_probe_user', 'password': 'wrongpw'}, h))

print('== 3) sign-in (BAD signature on purpose, expect signature/401 error) ==')
h2 = dict(h)
h2['signature'] = '0' * 64
print(req(API + '/auth/sign-in', 'POST', {'email': 'nonsense_probe_user', 'password': 'wrongpw'}, h2))

print('== 4) comics without token (expect 401 unauthorized = signature accepted) ==')
h3 = pica_headers('comics?page=1&s=dd', 'GET')
print(req(API + '/comics?page=1&s=dd', 'GET', None, h3))
