#!/usr/bin/env python3
"""WCAG 对比度验收器：读取 contrast-spec.json，逐项实测相对亮度对比度。
退出码 0=全部达标 / 1=存在未达标项 / 2=spec 不合法。"""
import json, sys, re

def srgb(c):
    c = c / 255.0
    return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4

def luminance(hexs):
    h = hexs.lstrip('#')
    if len(h) == 3:
        h = ''.join(ch * 2 for ch in h)
    if len(h) != 6 or not re.fullmatch('[0-9a-fA-F]{6}', h):
        raise ValueError('bad hex: ' + hexs)
    r, g, b = (int(h[i:i + 2], 16) for i in (0, 2, 4))
    return 0.2126 * srgb(r) + 0.7152 * srgb(g) + 0.0722 * srgb(b)

def contrast(a, b):
    la, lb = luminance(a), luminance(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)

def main():
    if '--selftest' in sys.argv:
        return selftest()
    if len(sys.argv) < 2:
        print('usage: check_contrast.py <contrast-spec.json> | --selftest', file=sys.stderr)
        return 2
    try:
        with open(sys.argv[1], encoding='utf-8-sig') as fh:
            spec = json.load(fh)
    except Exception as exc:
        print('SPEC_ERROR ' + str(exc), file=sys.stderr)
        return 2
    tokens = spec.get('tokens', {})
    pairs = spec.get('pairs', [])
    problems, rows = [], []
    for p in pairs:
        name = p.get('name', '?')
        try:
            fg = tokens.get(p['fg'], p['fg'])
            bg = tokens.get(p['bg'], p['bg'])
            r = contrast(fg, bg)
        except Exception as exc:
            problems.append('%s: %s' % (name, exc)); continue
        need = float(p.get('min', 4.5))
        good = r + 1e-9 >= need
        if not good:
            problems.append('%s actual %.2f required %.2f (%s on %s)'
                            % (name, r, need, fg, bg))
        rows.append((name, fg, bg, round(r, 2), need, good))
    for name, fg, bg, r, need, good in rows:
        print('%s %-34s %-8s on %-8s %6.2f (min %.2f)'
              % ('PASS' if good else 'FAIL', name, fg, bg, r, need))
    print('TOTAL %d  FAILED %d' % (len(rows), len(problems)))
    for p in problems:
        print('  - ' + p)
    return 1 if problems else 0

def selftest():
    cases = [('#FFFFFF', '#000000', 21.0), ('#767676', '#FFFFFF', 4.54),
             ('#B3261E', '#FFFFFF', 6.54), ('#14181D', '#FFFFFF', 17.82)]
    bad = []
    for fg, bg, exp in cases:
        got = contrast(fg, bg)
        if abs(got - exp) > 0.02:
            bad.append('%s/%s got %.2f want %.2f' % (fg, bg, got, exp))
    print('SELFTEST cases=%d bad=%d' % (len(cases), len(bad)))
    for b in bad: print('  - ' + b)
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main())
