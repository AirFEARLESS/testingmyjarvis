import sys,time,threading; sys.path.insert(0,'pc'); import core
l=core.PhoneLink(sys.argv[1],on_status=lambda t:print("PC:",t,flush=True))
print("SONUC",l.call_and_track("Deneme"),flush=True)
import requests
for t in(l.topic,l.topic+"-durum"):
    r=requests.get(f"https://ntfy.sh/{t}/json",params={"poll":1,"since":"10m"},timeout=15); print("NTFY",r.status_code,r.headers.get("content-type"),[l.open(__import__('json').loads(x).get("message","")) for x in r.text.splitlines()])
