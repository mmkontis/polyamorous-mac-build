import sys,re,glob,json,collections,os
name,log,stats=sys.argv[1:4]
t=collections.Counter(); n=0
for f in glob.glob(stats+"/*.json"):
    try: d=json.loads(re.sub(r"\bnan\b|\binf\b","0",open(f,errors="replace").read()))
    except Exception as e: print("CT unreadable",os.path.basename(f)[:60],e); continue
    if "swift-frontend" in os.path.basename(f) or "frontend" in f: n+=1
    for k,v in d.items():
        if k.startswith("time.swift.") and isinstance(v,(int,float)): t[k[11:]]+=v
print(f"CT {name}: {n} compiler processes with timers")
for k,v in t.most_common(60):
    if v>=1: print(f"CT {name} phase {v:9.1f} s  {k}")
line=re.compile(r"^\s*([\d.]+)ms\t(\S+?\.swift):(\d+):(\d+)(?:\t(.*))?$")
fn=[];ex=[]; pf=collections.Counter(); pe=collections.Counter()
for l in open(log,errors="replace"):
    m=line.match(l)
    if not m: continue
    ms=float(m[1]); f=os.path.basename(m[2])
    if m[5]: fn.append((ms,f,int(m[3]),m[5][:110])); pf[f]+=ms
    else: ex.append((ms,f,int(m[3]))); pe[f]+=ms
if fn:
    fn=list({(a[1],a[2],a[3]):a for a in fn}.values()); fn.sort(reverse=True); ex.sort(reverse=True); s=sum(a[0] for a in fn)/1000
    print(f"CT {name} functions: {len(fn)}, {s:.1f} s in all; the slowest 10 {sum(a[0] for a in fn[:10])/1000:.1f} s, 50 {sum(a[0] for a in fn[:50])/1000:.1f} s")
    for a in fn[:30]: print(f"CT {name} function {a[0]:9.0f} ms  {a[1]}:{a[2]}  {a[3]}")
    for f,v in pf.most_common(30): print(f"CT {name} file {v/1000:8.1f} s  {f}")
    print(f"CT {name} expressions: {len(ex)}, {sum(a[0] for a in ex)/1000:.1f} s")
    for a in ex[:20]: print(f"CT {name} expression {a[0]:9.0f} ms  {a[1]}:{a[2]}")
