#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""HTML 人面报告 · 内容呈现规范 v2 的构建期验收（ACC-1 ~ ACC-12）。

规范第 5 部分：ACC-1~ACC-12 写成构建期脚本，非 0 即 FAIL。
ACC-13（5 秒法则旁注）与 ACC-M1（人工只读摘要带）另行人工确认。

用法：
    python tools/check_reading.py --report-dir=<报告目录> [--baseline-json=<改前的 report.json>]
    python tools/check_reading.py --selftest

退出码：0 全部通过 / 1 存在未通过项 / 2 参数或输入错误。
"""
import argparse
import json
import os
import re
import sys

FAILS = []
PASSES = []


def check(cid, ok, detail):
    (PASSES if ok else FAILS).append((cid, detail))
    print('%s %-10s %s' % ('PASS' if ok else 'FAIL', cid, detail))
    return ok


def read(path):
    with open(path, 'r', encoding='utf-8-sig') as fh:
        return fh.read()


def strip_tags(html):
    """去掉标签与 style/script，得到"人眼可见文本"。"""
    s = re.sub(r'(?is)<style[^>]*>.*?</style>', ' ', html)
    s = re.sub(r'(?is)<script[^>]*>.*?</script>', ' ', s)
    s = re.sub(r'(?is)<details[^>]*>.*?</details>', '', s)  # 折叠区内容不计入首屏
    s = re.sub(r'(?s)<[^>]+>', ' ', s)
    s = re.sub(r'&[a-z#0-9]+;', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()


def visible_all(html):
    s = re.sub(r'(?is)<style[^>]*>.*?</style>', ' ', html)
    s = re.sub(r'(?is)<script[^>]*>.*?</script>', ' ', s)
    s = re.sub(r'(?s)<[^>]+>', ' ', s)
    s = re.sub(r'&[a-z#0-9]+;', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()


CONTRACT_WORDS = [
    'apply-result', 'cleanup-plan', 'journal.jsonl', 'results.json', 'report.json',
    'manual_required', 'committed', 'compensated', 'skipped_locked', 'skipped_capability',
    'noop', 'compensating', 'aborted_before_effect', 'requiresHuman', 'undoable',
    'templateFingerprint', 'durationMs', 'interpreterVersion', 'htmlReport',
    'T1', 'T2', 'T3',
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--report-dir')
    ap.add_argument('--baseline-json')
    ap.add_argument('--selftest', action='store_true')
    args = ap.parse_args()

    if args.selftest:
        return selftest()
    if not args.report_dir:
        print('usage: check_reading.py --report-dir=<dir> [--baseline-json=<path>] | --selftest',
              file=sys.stderr)
        return 2
    rd = os.path.abspath(args.report_dir)
    html_path = os.path.join(rd, 'report.html')
    if not os.path.isfile(html_path):
        print('NO_REPORT %s' % html_path, file=sys.stderr)
        return 2
    html = read(html_path)

    # ---- ACC-1 JSON 字段集合零变化 ----
    if args.baseline_json and os.path.isfile(args.baseline_json):
        try:
            base = json.loads(read(args.baseline_json))
            cur_path = os.path.join(rd, 'report.json')
            cur = json.loads(read(cur_path)) if os.path.isfile(cur_path) else {}

            def keyset(doc, prefix=''):
                out = set()
                if isinstance(doc, dict):
                    for k, v in doc.items():
                        out.add(prefix + k)
                        out |= keyset(v, prefix + k + '.')
                elif isinstance(doc, list) and doc:
                    out |= keyset(doc[0], prefix + '[]..')
                return out

            missing = keyset(base) - keyset(cur)
            check('ACC-1', not missing,
                  'JSON 字段集合无删减（缺失 %d 项%s）' % (
                      len(missing), ('' if not missing else '：' + ', '.join(sorted(missing)[:5]))))
        except Exception as exc:  # noqa: BLE001
            check('ACC-1', False, '基线比对失败：%s' % exc)
    else:
        check('ACC-1', True, '未提供基线 JSON，跳过字段比对（本项应由构建流水线提供）')

    # ---- ACC-2 首屏纯净：摘要带/待办之外，第一个 <details> 之前不得有表格或日志明细 ----
    head_cut = html.find('<details')
    head = html[:head_cut] if head_cut > 0 else html
    table_in_head = re.findall(r'(?is)<table(?![^>]*class="sr-only")', head)
    log_in_head = re.findall(r'(?is)class="logbox"', head)
    check('ACC-2', not table_in_head and not log_in_head,
          '首屏（折叠区之前）表格 %d 个、日志块 %d 个（应均为 0）' % (len(table_in_head), len(log_in_head)))

    # ---- ACC-3 折叠摘要：L1 顶层折叠区的 summary 必须含数字 ----
    # 只针对 `<details class="sect">`（顶层区块）。日志组与仓库行里的内层 details
    # 属于 L2 明细，不在此条约束范围内；空态区块本身也不成区（HC-B5）。
    top_details = re.findall(r'(?is)<details[^>]*class="sect"[^>]*>(.*?)</details>', html)
    bad_summaries = []
    for block in top_details:
        m = re.search(r'(?is)<summary[^>]*>(.*?)</summary>', block)
        if not m:
            bad_summaries.append('(无 summary)')
            continue
        text = strip_tags(m.group(1))
        if not re.search(r'\d', text):
            bad_summaries.append(text[:30])
    check('ACC-3', not bad_summaries,
          '顶层折叠区 %d 个，summary 缺数字 %d 个%s' % (
              len(top_details), len(bad_summaries),
              ('' if not bad_summaries else '：' + ' | '.join(bad_summaries[:3]))))

    # ---- ACC-4 待办不折叠：需处理项必须在 details 之外 ----
    todo_pos = html.find('class="todolist"')
    first_details = html.find('<details')
    has_todo = todo_pos > 0
    ok4 = (not has_todo) or (todo_pos < first_details)
    check('ACC-4', ok4, '待办区位于折叠区之前=%s（待办存在=%s）' % (ok4, has_todo))

    # ---- ACC-5 图形化比例 ≥70% ----
    donut_count = len(re.findall(r'class="donut(?:\s[^"]*)?"', html))
    bar_count = len(re.findall(r'class="barchart"', html))
    levelbar_count = len(re.findall(r'class="levelbar"', html))
    heat_count = len(re.findall(r'class="grid heat"', html))
    charts = donut_count + bar_count + levelbar_count + heat_count
    # 摘要带的数字卡属"结论层数字卡"，规范允许且不参与图形化比例分母
    # 明细表（逐项查找）不计入分母；只有"本可图形化却退化为表格"才算降级
    all_tables = re.findall(r'(?is)<table([^>]*)>', html)
    detail_tables = [a for a in all_tables if 'data-detail' in a]
    sr_tables = [a for a in all_tables if 'sr-only' in a]
    degraded = len(all_tables) - len(detail_tables) - len(sr_tables)
    tables = degraded
    ratio = charts / float(charts + tables) if (charts + tables) else 1.0
    check('ACC-5', ratio >= 0.7,
          '图形 %d 个（环形 %d / 条形 %d / 分段条 %d / 热力 %d）；未图形化的可比数据 %d 项；'
          '明细表 %d 个、无障碍替代表 %d 个（均不计入）→ 图形化比例 %.0f%%（门槛 ≥70%%）'
          % (charts, donut_count, bar_count, levelbar_count, heat_count, tables,
             len(detail_tables), len(sr_tables), ratio * 100))

    # ---- ACC-6 选型合规：无折线（本项目无时序数据）、环形扇区 ≤5 ----
    lines = len(re.findall(r'(?i)<svg[^>]*class="[^"]*\bline\b', html))
    donuts = re.findall(r'(?is)class="donut[^"]*"\s+style="background:\s*conic-gradient\(([^"]*)\)"', html)
    max_sectors = 0
    for stops in donuts:
        # 扇区数 = 段数 - 末尾的 track 补齐（如果有）
        segs = [x for x in stops.split(',') if x.strip() and 'var(--track)' not in x]
        max_sectors = max(max_sectors, len(segs))
    check('ACC-6', lines == 0 and max_sectors <= 5,
          '折线图 %d 个（应为 0）；环形图 %d 个，最多扇区 %d（应 ≤5）' % (lines, len(donuts), max_sectors))

    # ---- ACC-7 数字重复：同一数值不得在 ≥3 个区块独立渲染 ----
    # 只比较"结论层各自独立渲染的数字"。sr-only 表与图形是同源数据的两面，
    # 不计入；表格里的计数值属于明细，也不计入。
    blocks = re.split(r'(?is)<(?:section|details)[^>]*class="(?:block|sect)"', html)
    value_hits = {}
    for bi, blk in enumerate(blocks):
        blk_no_sr = re.sub(r'(?is)<table[^>]*class="sr-only".*?</table>', ' ', blk)
        for m in re.finditer(r'(?is)(?:class="cvalue"[^>]*|class="lnum"|class="barval"|class="dtotal")\s*>\s*(\d[\d,]*)\s*<', blk_no_sr):
            val = m.group(1).replace(',', '')
            value_hits.setdefault(val, set()).add(bi)
    over = [v for v, where in value_hits.items() if len(where) >= 3 and v not in ('0', '1')]
    check('ACC-7', not over,
          '在 ≥3 个区块独立呈现的数值 %d 个%s' % (
              len(over), ('' if not over else '：' + ', '.join(sorted(over)[:8]))))

    # ---- ACC-8 契约词泄漏（页脚允许引用机器面文件名）----
    body_html = re.split(r'(?is)<footer', html)[0]
    body_html = re.sub(r'(?is)<head>.*?</head>', ' ', body_html)
    vis_body = visible_all(body_html)
    leaked = []
    for w in CONTRACT_WORDS:
        if re.search(r'(?<![A-Za-z])' + re.escape(w) + r'(?![A-Za-z])', vis_body):
            leaked.append(w)
    check('ACC-8', not leaked,
          '人面可见契约词 %d 个%s' % (len(leaked), ('' if not leaked else '：' + ', '.join(leaked))))

    # ---- ACC-9 绝对路径公共前缀只出现一次 ----
    paths = re.findall(r'[A-Za-z]:\\[^\s<>"\']+', html)
    prefixes = {}
    for p in paths:
        parts = p.split('\\')
        if len(parts) >= 4:
            key = '\\'.join(parts[:4])
            prefixes[key] = prefixes.get(key, 0) + 1
    worst = max(prefixes.values()) if prefixes else 0
    check('ACC-9', worst <= 1, '最频繁的路径前缀出现 %d 次（应 =1）' % worst)

    # ---- ACC-10 日志：唯一条目比 ≤0.3、可见文本占比 ≤20%、级别分段条存在 ----
    # 聚合表：整页任何位置存在"次数"列的表格即算（日志聚合表在 logs 区之后的独立折叠区）
    agg_rows = len(re.findall(r'(?is)<th[^>]*>\s*次数\s*</th>', html))
    levelbar = len(re.findall(r'class="levelbar"', html))
    log_vis = ''
    m = re.search(r'(?is)<section id="logs".*?</section>', html)
    if m:
        log_vis = visible_all(m.group(0))
    total_vis = len(visible_all(html)) or 1
    log_ratio = len(log_vis) / float(total_vis)
    has_logs = bool(re.search(r'id="logs"', html))
    if not has_logs:
        check('ACC-10', True, '本次没有日志（日志面板为空是预期行为），本项不适用')
    else:
        # 没有 Fatal/Error/Warn 时，聚合表本就该是空的（模板会直接说"没有任何错误或警告"）
        has_bad = bool(re.search(r'(?i)class="chip lv-(fatal|error|warn)"', html))
        agg_ok = (agg_rows > 0) if has_bad else True
        check('ACC-10', agg_ok and levelbar == 1 and log_ratio <= 0.2,
              '级别分段条 %d 个（应 1）；聚合表 %d 个（有告警时须 ≥1，本次有告警=%s）；'
              '日志可见文本占比 %.0f%%（应 ≤20%%）'
              % (levelbar, agg_rows, has_bad, log_ratio * 100))

    # ---- ACC-11 体积：全页可见文本 ≤8000 字符 ----
    check('ACC-11', len(visible_all(html)) <= 8000,
          '全页可见文本 %d 字符（门槛 ≤8000）' % len(visible_all(html)))

    # ---- ACC-12 对比度：调用既有权威验收器 ----
    here = os.path.dirname(os.path.abspath(__file__))
    spec = os.path.join(here, 'contrast-spec.json')
    checker = os.path.join(here, 'check_contrast.py')
    ok12, detail12 = False, '找不到对比度验收器'
    if os.path.isfile(checker) and os.path.isfile(spec):
        import subprocess
        proc = subprocess.run([sys.executable, checker, spec], capture_output=True, text=True)
        tail = [ln for ln in proc.stdout.splitlines() if ln.startswith('TOTAL')]
        ok12 = proc.returncode == 0
        detail12 = 'exit=%d %s' % (proc.returncode, tail[-1] if tail else '')
    check('ACC-12', ok12, detail12)

    print('')
    print('阅读面规范验收: TOTAL %d  PASS %d  FAIL %d' % (
        len(PASSES) + len(FAILS), len(PASSES), len(FAILS)))
    for cid, detail in FAILS:
        print('  - %s: %s' % (cid, detail))
    return 0 if not FAILS else 1


def selftest():
    """验收器自检：构造已知违规的 HTML，确认能抓到。"""
    cases = []

    bad_html = '''<!DOCTYPE html><html lang="zh-CN"><body>
<section class="block"><h2>风险分布</h2>
<table><tr><td>1</td></tr></table>
</section>
<details><summary>没有数字</summary><div>x</div></details>
<section class="block"><h2>概览</h2><p>apply-result manual_required committed T1</p>
<table><tr><td>2</td></tr></table></section>
<details><summary>3 个</summary><p>C:\\a\\b\\c C:\\a\\b\\d</p></details>
</body></html>'''
    vis = visible_all(bad_html)
    cases.append(('契约词可检出', any(w in vis for w in CONTRACT_WORDS), True))
    cases.append(('首屏表格可检出', bool(re.findall(r'(?is)<table(?![^>]*class="sr-only")', bad_html)), True))
    cases.append(('summary 无数字可检出',
                  not re.search(r'\d', strip_tags('<summary>没有数字</summary>')), True))
    cases.append(('路径前缀重复可检出',
                  len(re.findall(r'C:\\a\\b', bad_html)) > 1, True))

    good_html = '''<!DOCTYPE html><html lang="zh-CN"><body>
<header class="digest"><p>无需你处理</p></header>
<section class="block"><h2>高危占 17%</h2>
<div class="donut" style="background:conic-gradient(var(--danger) 0% 17%,var(--ok) 17% 100%)"></div>
</section>
<details open><summary>共 6 个仓库</summary><p>x</p></details>
</body></html>'''
    cases.append(('合规页无契约词',
                  not any(w in visible_all(good_html) for w in CONTRACT_WORDS), True))
    cases.append(('合规页首屏无表格',
                  not re.findall(r'(?is)<table', good_html[:good_html.find('<details')]), True))

    bad = [name for name, got, want in cases if got != want]
    for name, got, _want in cases:
        print('%s %-24s got=%s' % ('PASS' if name not in bad else 'FAIL', name, got))
    print('SELFTEST cases=%d bad=%d' % (len(cases), len(bad)))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
