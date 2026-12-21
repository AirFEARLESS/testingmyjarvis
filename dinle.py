import sys,threading; sys.path.insert(0,'pc'); import core
l=core.PhoneLink(sys.argv[1]); e=threading.Event(); threading.Timer(150,e.set).start()
l.listen(e,lambda k,t:(print("PC: ISTEK",k,t,flush=True),"hazir")[1],lambda c:print("PC: dinleme",c,flush=True))
