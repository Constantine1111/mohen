import hmac, hashlib, json, sys
SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn'
API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B'
raw = ('comics?page=1&s=dd' + '1765000000' + 'abcdefghijklmnopqrstuvwx12345678' + 'GET' + API_KEY).lower()
print(hmac.new(SECRET.encode(), raw.encode(), hashlib.sha256).hexdigest())
