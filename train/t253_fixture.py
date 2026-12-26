# T253: 12/26 기록의 짧은 구간 3개를 Dart 시험 자료로 뽑는다(좌표·사진 없음). 기대값은 파이썬 재생
# (주 폴더 train/crossing_t253/replay.py, "앞에 횡단보도" 간격은 앱과 같은 20초)이 낸 것이다.
# 실행: PYTHONIOENCODING=utf-8 python train/t253_fixture.py C:/vibecoding/crossWalk/train/crossing_t253
import sys, json, os
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import replay as R
E = R.load('1226'); P = dict(R.P, Q=20)
F = R.frames(E); C = {e['t']: e for e in E if e['ev'] == 'cls'}
out = []
for name, a, b in (('curb_wait', '17:26:12', '17:27:04'), ('crossing', '17:27:36', '17:28:42'), ('side_road', '17:39:05', '17:39:29')):
    A, B = R.ms('1226', a), R.ms('1226', b)
    S = [x for x in F if A <= x[0] <= B]; t0 = S[0][0]
    ent, crs, seg, ahead = R.replay(S, P)
    old = R.replay(S)
    out.append(dict(name=name, start=a,
        frames=[[x[0] - t0, C[x[0]]['best'], int(x[1] is not None), C[x[0]]['avg'], C[x[0]]['probs'][5], x[5]] for x in S],
        entry=[t - t0 for t in ent], crossed=[t - t0 for t in crs], ahead=[t - t0 for t in ahead],
        crossing=[[x - t0, y - t0] for x, y in seg], oldEntry=[t - t0 for t in old[0]]))
    print(name, len(S), {k: v for k, v in out[-1].items() if k not in ('frames', 'name')})
p = os.path.join(os.path.dirname(__file__), '../crosswalk_app/test/fixtures'); os.makedirs(p, exist_ok=True)
with open(p + '/t253_1226.json', 'w', encoding='utf-8', newline='\n') as fh:
    fh.write('[\n' + ',\n'.join(json.dumps(o, separators=(',', ':')) for o in out) + '\n]\n')
