import json,sys
def strip(b): n=int.from_bytes(b[-2:],'big'); return b[:-(n+2)]
art,fx=sys.argv[1:]
j=json.load(open(art));b=bytearray.fromhex(j['deployedBytecode']['object'][2:]);e=bytearray.fromhex(open(fx).read()[2:])
im=[(r['start'],r['length']) for v in j['deployedBytecode'].get('immutableReferences',{}).values() for r in v]
b,e=strip(b),strip(e)
for s,l in im: b[s:s+l]=bytes(l); e[s:s+l]=bytes(l)
print(art,len(b),len(e),'immutables',len(im),'MATCH' if b==e else 'DIFFERENT')
sys.exit(b!=e)
