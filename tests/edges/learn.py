#!/usr/bin/python3
"""How the patterns in PhotoEdges.swift were learned.

Round a door run a dozen parallel lines: the leaf, the gap, the stop, the jamb, three or four
lines of the casing. Which one is the side? Made-up rooms know. For every place a side could
be, this counts the lines at each distance from it (on the wall's face, or deeper; brighter or
darker outwards; how much of the height shows them; how bold) and finds the weights that give
the true place the best odds (a conditional logit, held back by a plain square penalty).

    tests/edges.test.sh make  FOLDER FIRST LAST    made-up rooms with photos, FOLDER/rN
    tests/edges.test.sh lines FOLDER FIRST LAST    the lines found in them, FOLDER/rN/lines.json
    learn.py FOLDER/r*/lines.json                  prints the tables for PhotoEdges.swift
    learn.py --check FOLDER/r*/lines.json          how far off they are on rooms they did not learn from (five-fold)

The tables in use come from rooms 1 to 40 and 401 to 520. The test uses rooms from 2001 on.

Needs numpy and scipy. The app and the tests do not need this file.
"""
import base64, json, sys
import numpy as np
from scipy.ndimage import convolve1d
from scipy.optimize import minimize

STEP = .001
BINS = np.array([-130, -95, -60, -38, -25, -18, -14.5, -11.5, -8.5, -6, -4, -2, 0, 2, 4, 6, 8.5, 12, 17, 24, 34, 48, 66, 95]) / 1000
NB = len(BINS) - 1
FRAMES, BOXES = ('door', 'window', 'opening'), ('fridge', 'oven', 'dishwasher')
UNIT = .05                      # one step of a stored weight


def whole(v, start, a, b, ends, piece=.03):
    """How completely a line runs from a to b: the same sum as Work.whole in PhotoEdges.swift."""
    s = seen = gap = worst = every = 0.; first = [0., 0.]; last = [0., 0.]
    for p, x in enumerate(v):
        c = start + (p + .5) * piece
        if not a < c < b: continue
        every += 1
        if x < 0: continue
        k = max(0, min(1, (x - .12) / .45)); s += k; seen += 1
        if k < .3: gap += piece; worst = max(worst, gap)
        else: gap = 0
        if c < a + ends: first[0] += k; first[1] += 1
        if c > b - ends: last[0] += k; last[1] += 1
    if every == 0 or seen / every <= .3: return 0
    end = lambda e: .8 if e[1] < 1 else min(1, .15 + e[0] / e[1] / .6)
    return s / seen * min(1, .6 + seen / every) * end(first) * end(last) * max(.25, min(1, 1.45 - worst / .2))


def features(q, lines, out, J, start, a, b, ends):
    F, B, kind = q['front'], q['back'], q['kind']; box = kind in BOXES; deep = box or F - B > .018; n = 4 * NB; Phi = np.zeros((len(J), 3 * n))
    if box: B = F - .035
    for l in lines:
        w = whole(l['v'], start, a, b, ends) * min(1, l['sup'] / .6)
        if l['n'] < 2: w *= .6
        if l['e'] > .006: w *= .006 / l['e']
        if w < .12 or l['str'] < .8: continue
        bold = min(1, np.log2(max(1, l['str'])) / 4); dz = min(l['deep'], .03)
        sf = np.sqrt(.007 ** 2 + dz ** 2 + min(.012, q['frontSure']) ** 2); sb = np.sqrt(.007 ** 2 + dz ** 2 + (.016 if box else min(.02 if kind == 'opening' else .012, q['backSure'])) ** 2)
        pf = np.exp(-.5 * ((l['z'] - F - .004) / sf) ** 2); pb = np.exp(-.5 * ((l['z'] - B - .004) / sb) ** 2) if deep else 0
        if deep and pf + pb > 1: pf, pb = pf / (pf + pb), pb / (pf + pb)
        k = np.searchsorted(BINS, (l['at'] - J) * out) - 1; idx = np.where((k >= 0) & (k < NB))[0]; k = k[idx]; dark = 2 * NB if l['sign'] * out < 0 else 0
        for c, p in ((1 if deep else 0, pf), (2, pb)):
            if p >= .02: Phi[idx, c * n + 2 * k + dark] += w * p; Phi[idx, c * n + 2 * k + dark + 1] += w * p * bold
    g = np.exp(-.5 * (np.arange(-8, 9) / 2.5) ** 2)
    return convolve1d(Phi, g / g.sum(), axis=0, mode='nearest')


def sample(q, part, L=None, R=None, T=None, B=None):
    """One place to find: (grid, features, prior, truth, outwards)."""
    L = q['tl'] if L is None else L; R = q['tr'] if R is None else R; frame = q['kind'] in FRAMES; footed = q['low'] < .15
    T = (q['tb'][1] if frame else q['high']) if T is None else T; B = (q['floor'] if footed else q['tb'][0]) if B is None else B
    if part in ('left', 'right'):
        out, J0, t = (-1, q['left'], q['tl']) if part == 'left' else (1, q['right'], q['tr'])
        J = J0 + (np.arange(290) - 145) * STEP; a, b, ends = (B + .015, T - .01, .095) if frame else (q['floor'] + .135, T - .07, .06)
        return J, features(q, q['ls' if out < 0 else 'rs'], out, J, q['low'] - .03, a, b, ends), -.5 * ((J - J0) / .045) ** 2, t, out
    out, J0, t, lo, c, s = (1, q['high'], q['tb'][1], 220, -.05, .06) if part == 'top' else (-1, q['low'], q['tb'][0], 145, 0, .05)
    J = J0 + (np.arange(290) - lo) * STEP
    return J, features(q, q['ts' if out > 0 else 'bs'], out, J, q['left'] - .24, L + .004, R - .004, .055), -.5 * ((J - J0 - c) / s) ** 2, t, out


def fit(S, hold=1., soft=.0035):
    P = np.stack([s[1] for s in S]).astype(np.float32); n, m, k = P.shape; Q = P.reshape(-1, k); prior = np.stack([s[2] for s in S]).astype(np.float32)
    Y = np.stack([np.exp(-.5 * ((s[0] - s[3]) / soft) ** 2) for s in S]); Y /= Y.sum(1, keepdims=True)
    def f(w):
        z = (Q @ w.astype(np.float32)).reshape(n, m) + prior; top = z.max(1, keepdims=True); e = np.exp(z - top); s = e.sum(1, keepdims=True)
        return float(.5 * hold * w @ w - (Y * (z - top - np.log(s))).sum()), (hold * w - Q.T @ (Y - e / s).reshape(-1).astype(np.float32)).astype(float)
    return minimize(f, np.zeros(k), jac=True, method='L-BFGS-B', options=dict(maxiter=200)).x


PARTS = {'door side': ('door', ('left', 'right')), 'door top': ('door', ('top',)), 'window side': ('window', ('left', 'right')), 'window top': ('window', ('top',)), 'window sill': ('window', ('bottom',)),
         'opening side': ('opening', ('left', 'right')), 'opening top': ('opening', ('top',)), 'fridge side': ('fridge', ('left', 'right')), 'fridge top': ('fridge', ('top',)), 'oven side': ('oven', ('left', 'right')), 'dishwasher side': ('dishwasher', ('left', 'right'))}


def learn(faces):
    out = {}
    for name, (kind, parts) in PARTS.items():
        S = [sample(q, p) for q in faces if q['kind'] == kind for p in parts]; S = [s for s in S if s[0][0] < s[3] < s[0][-1]]
        out[name] = np.clip(np.round(fit(S) / UNIT), -127, 127) * UNIT
    return out


if __name__ == '__main__':
    files = [f for f in sys.argv[1:] if not f.startswith('--')]; faces = [dict(q, file=i) for i, f in enumerate(files) for q in json.load(open(f))]
    if '--check' in sys.argv:
        from collections import defaultdict
        off = defaultdict(list)
        for fold in range(5):
            W = learn([q for q in faces if q['file'] % 5 != fold])
            for q in faces:
                if q['file'] % 5 != fold: continue
                for name, (kind, parts) in PARTS.items():
                    if q['kind'] != kind: continue
                    for p in parts:
                        J, P, prior, t, o = sample(q, p); z = P @ W[name] + prior; e = np.exp(z - z.max()); e /= e.sum(); m = J[e.argmax()]; near = abs(J - m) < .012; off[name].append((e[near] @ J[near]) / e[near].sum() - t)
        for name, v in off.items(): v = abs(np.array(v)) * 1000; print('%-16s %4d places, off by %.1f mm (middle), %.0f %% within 8 mm, %.0f %% within 12 mm' % (name, len(v), np.median(v), 100 * np.mean(v < 8), 100 * np.mean(v < 12)))
    else:
        for name, w in learn(faces).items(): print('        "%s": "%s",' % (name, base64.b64encode(np.round(w / UNIT).astype(np.int8).tobytes()).decode()))
