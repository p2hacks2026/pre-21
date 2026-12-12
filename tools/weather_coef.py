"""Weather coefficient estimation for しかどこ (deer roadkill x AMeDAS daily).

Usage: python3 analyze.py <jma_combined.csv> <deer_st.csv> <station_order.txt> [out_dir]

- jma_combined.csv: several JMA obsdl daily CSV blocks concatenated (Shift_JIS),
  each block = 6 stations in the order given by station_order.txt.
- deer_st.csv: y,m,d,pst,pkm,tst,tkm (nearest precip station / nearest temp station).
Records are found dates; the exposure window is D-1..D (Monday: D-3..D).
"""
import csv, sys, io, math, datetime as dt, collections, json
import numpy as np

RAIN_MM = 1.0


def parse_jma(path, order):
    raw = open(path, 'rb').read().decode('cp932', errors='replace')
    blocks = [b for b in raw.split('ダウンロードした時刻') if b.strip()]
    data = {}  # stid -> {date: dict}
    bi = 0
    for b in blocks:
        lines = [l for l in b.splitlines()]
        rows = list(csv.reader(lines[2:]))  # skip time line + blank
        names, elems, _, sub = rows[0], rows[1], rows[2], rows[3]
        ids = order[bi * 6:(bi + 1) * 6]
        bi += 1
        # station name sequence -> id by order of first appearance
        seq = []
        for n in names[1:]:
            if n and (not seq or seq[-1] != n):
                seq.append(n)
        name2id = dict(zip(seq, ids))
        cols = {}  # (stid, elem) -> (value col, nophen col, quality col)
        for j in range(1, len(names)):
            if sub[j] == '' and names[j]:
                key = (name2id[names[j]], elems[j].split('(')[0])
                q = nop = None
                k = j + 1
                while k < len(sub) and sub[k] != '':
                    if sub[k] == '品質情報':
                        q = k
                    if sub[k] == '現象なし情報':
                        nop = k
                    k += 1
                cols[key] = (j, nop, q)
        for r in rows[4:]:
            if not r or not r[0]:
                continue
            y, m, d = map(int, r[0].split('/'))
            day = dt.date(y, m, d)
            for (sid, el), (j, nop, q) in cols.items():
                v = r[j]
                qual = int(r[q]) if q is not None and r[q] else 0
                if qual < 5:
                    continue
                if v == '' and nop is not None and r[nop] == '1':
                    v = '0'
                if v == '':
                    continue
                data.setdefault(sid, {}).setdefault(day, {})[el] = float(v)
    return data


def wetbulb(t, rh):  # Stull (2011)
    return (t * math.atan(0.151977 * math.sqrt(rh + 8.313659)) + math.atan(t + rh)
            - math.atan(rh - 1.676331) + 0.00391838 * rh ** 1.5 * math.atan(0.023101 * rh)
            - 4.686035)


def day_class(p, t):
    """p: precip station day dict, t: temp station day dict -> 'dry'|'rain'|'snow'|None"""
    if p is None or '降水量の合計' not in p:
        return None
    if p['降水量の合計'] < RAIN_MM:
        return 'dry'
    sf = p.get('降雪量合計')
    if sf is None and t is not None:
        sf = t.get('降雪量合計')
    if sf is not None:
        return 'snow' if sf >= 1 else 'rain'
    src = t if (t and '平均気温' in t) else p
    if '平均気温' not in src:
        return None
    tm = src['平均気温']
    if '平均湿度' in src:
        return 'snow' if wetbulb(tm, src['平均湿度']) <= 1.0 else 'rain'
    return 'snow' if tm <= 1.5 else 'rain'


def window(day):
    n = 3 if day.weekday() == 0 else 1
    return [day - dt.timedelta(days=k) for k in range(n, -1, -1)]


def win_class(data, pst, tst, day):
    cs = []
    for d in window(day):
        c = day_class(data.get(pst, {}).get(d), data.get(tst, {}).get(d))
        if c is None:
            return None
        cs.append(c)
    if 'snow' in cs:
        return 'snow'
    if 'rain' in cs:
        return 'rain'
    return 'dry'


def referents(day):
    out = []
    d = dt.date(day.year, day.month, 1)
    while d.month == day.month:
        if d.weekday() == day.weekday():
            out.append(d)
        d += dt.timedelta(days=1)
    return out


def clogit(strata, iters=50):
    """strata: list of (X matrix [n,k], case index). Returns beta, se, loglik."""
    k = strata[0][0].shape[1]
    b = np.zeros(k)
    for _ in range(iters):
        g = np.zeros(k); H = np.zeros((k, k)); ll = 0.0
        for X, c in strata:
            e = X @ b
            e -= e.max()
            w = np.exp(e); w /= w.sum()
            mu = w @ X
            g += X[c] - mu
            H -= (X.T * w) @ X - np.outer(mu, mu)
            ll += math.log(w[c])
        step = np.linalg.solve(H, g)
        b -= step
        if np.abs(step).max() < 1e-8:
            break
    se = np.sqrt(np.diag(np.linalg.inv(-H)))
    return b, se, ll


def loglik(strata, b):
    ll = 0.0
    for X, c in strata:
        e = X @ b; e -= e.max(); w = np.exp(e); w /= w.sum(); ll += math.log(w[c])
    return ll


def main():
    jma, deer, orderf = sys.argv[1:4]
    out = sys.argv[4] if len(sys.argv) > 4 else '.'
    order = open(orderf).read().split(',')
    data = parse_jma(jma, [o.strip() for o in order])
    recs = list(csv.DictReader(open(deer)))
    cats = ['rain', 'snow']
    strata = {}  # key -> list
    skipped = collections.Counter()
    ratio = collections.defaultdict(lambda: [0, 0.0])  # (month, cat) -> [obs, expected]
    nmonth = collections.Counter()
    for r in recs:
        day = dt.date(int(r['y']), int(r['m']), int(r['d']))
        refs = referents(day)
        cl = [win_class(data, r['pst'], r['tst'], d) for d in refs]
        ci = refs.index(day)
        if cl[ci] is None:
            skipped['case_missing'] += 1
            continue
        keep = [i for i, c in enumerate(cl) if c is not None]
        if len(keep) < 2:
            skipped['few_refs'] += 1
            continue
        X = np.array([[1.0 if cl[i] == c else 0.0 for c in cats] for i in keep])
        c_idx = keep.index(ci)
        strata.setdefault(day.year, []).append((X, c_idx, day.month))
        nmonth[day.month] += 1
        for c in cats:
            ratio[(day.month, c)][0] += cl[ci] == c
            ratio[(day.month, c)][1] += sum(cl[i] == c for i in keep) / len(keep)
    res = {'n_used': sum(len(v) for v in strata.values()), 'skipped': dict(skipped)}
    allS = [(X, c) for v in strata.values() for X, c, _ in v]
    b, se, ll = clogit(allS)
    ll0 = loglik(allS, np.zeros(len(cats)))
    res['all'] = {c: [round(math.exp(b[i]), 3), round(math.exp(b[i] - 1.96 * se[i]), 3),
                      round(math.exp(b[i] + 1.96 * se[i]), 3)] for i, c in enumerate(cats)}
    res['all_lr_chi2'] = round(2 * (ll - ll0), 2)
    # season split (snow months vs others)
    for name, months in [('apr_nov', set(range(4, 12))), ('dec_mar', {12, 1, 2, 3})]:
        S = [(X, c) for v in strata.values() for X, c, m in v if m in months]
        cols = [0] if name == 'apr_nov' else [0, 1]
        S2 = [(X[:, cols], c) for X, c in S]
        bb, ss, _ = clogit(S2)
        res[name] = {cats[j]: [round(math.exp(bb[i]), 3), round(math.exp(bb[i] - 1.96 * ss[i]), 3),
                               round(math.exp(bb[i] + 1.96 * ss[i]), 3)] for i, j in enumerate(cols)}
        res[name]['n'] = len(S)
    # holdout: train 2019-2022, test 2023-2024
    tr = [(X, c) for y, v in strata.items() if y <= 2022 for X, c, _ in v]
    te = [(X, c) for y, v in strata.items() if y >= 2023 for X, c, _ in v]
    bt, st, _ = clogit(tr)
    bte, ste, _ = clogit(te)
    res['train'] = {c: [round(math.exp(bt[i]), 3), round(math.exp(bt[i] - 1.96 * st[i]), 3),
                        round(math.exp(bt[i] + 1.96 * st[i]), 3)] for i, c in enumerate(cats)}
    res['test_refit'] = {c: [round(math.exp(bte[i]), 3), round(math.exp(bte[i] - 1.96 * ste[i]), 3),
                             round(math.exp(bte[i] + 1.96 * ste[i]), 3)] for i, c in enumerate(cats)}
    cur = np.log(np.array([1.2, 1.3]))
    res['test_ll_gain_vs_none'] = {
        'trained': round(loglik(te, bt) - loglik(te, np.zeros(2)), 2),
        'current_1.2_1.3': round(loglik(te, cur) - loglik(te, np.zeros(2)), 2),
        'n_test': len(te)}
    # bootstrap-free significance for test gain: compare via LR on test with fixed beta (df=0)
    res['ratio_by_month'] = {m: {c: (round(ratio[(m, c)][0] / ratio[(m, c)][1], 3)
                                     if ratio[(m, c)][1] > 5 else None) for c in cats}
                             for m in sorted(nmonth)}
    res['n_by_month'] = dict(sorted(nmonth.items()))
    # window sensitivity: day D only
    print(json.dumps(res, ensure_ascii=False, indent=1))
    json.dump(res, open(out + '/weather_coef_result.json', 'w'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
