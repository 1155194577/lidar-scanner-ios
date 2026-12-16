#!/usr/bin/env python3
import json, os, sys, urllib.request
path=sys.argv[1]
rows=[json.loads(l) for l in open(path) if l.strip()]
slim=[]
for i,r in enumerate(rows):
    pose=r.get('pose') or []
    slim.append({'f':i,'t':round(r.get('elapsedSeconds',0),3),
      'pos':[round(pose[12],3),round(pose[13],3),round(pose[14],3)] if len(pose)==16 else None,
      'track':r.get('trackingState'),'map':r.get('worldMapping'),
      'planes':[p.get('classification') for p in r.get('planes') or []],
      'feat_ids':(r.get('featurePoints') or {}).get('ids') or [],
      'iso':r.get('iso'),'exp':r.get('exposureDurationSeconds'),'locked':r.get('exposureLocked'),
      'wb':r.get('whiteBalanceGains'),'mesh':r.get('meshAnchorCount')})
data=json.dumps(slim,separators=(',',':'))
print('slim chars',len(data),flush=True)
qs="""1. How many frames, over how many seconds, did tracking ever leave normal? Cite frames.
2. Which plane classifications appear, first frame each, which persist to final frame?
3. Camera trajectory: start/end, total path length, bounding box in metres.
4. Were exposure/WB locked whole scan? ISO and exposure ranges, any breaking frame?
5. How many unique feature-point IDs total, which frame has most?
6. Short accessibility scene summary for blind user, mark unsupported, do not invent objects."""
prompt=f"You are given slim per-frame metadata of one LiDAR room scan (GPS removed). Answer from data only, cite frame indices.\nQUESTIONS\n{qs}\nDATA\n{data}"
body=json.dumps({'model':'subq-savant-latest','messages':[{'role':'user','content':prompt}]}).encode()
req=urllib.request.Request('https://api.subq.ai/v1/chat/completions',data=body,headers={'Authorization':f"Bearer {os.environ['SUBQ_API_KEY']}",'Content-Type':'application/json'})
with urllib.request.urlopen(req,timeout=600) as resp:
    d=json.loads(resp.read())
    print(d['choices'][0]['message']['content'])
    print('USAGE',d.get('usage'))
