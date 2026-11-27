#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""视图模型层（Presentation Model）。

《HTML 报告内容呈现规范 v2》的落地点：**只削减呈现，不削减数据**。

本层读全量 JSON，输出"为展示准备好的对象"：
  * 结论层（摘要带）：总体判断、数字卡、待办计数、扫描根（全路径唯一一次）；
  * 图形层：维度命中横向条形、风险构成环形、执行结果环形、热力矩阵、日志级别分段条；
  * 明细层（默认折叠）：仓库明细、清理计划、补偿明细、日志聚合表；
  * 人话映射（HC-W4/W5/W6）：契约词与内部编号在此翻译，实现理由不进入人面。

硬规则：
  * 每个图形的同源数据同时给出 `srRows`（读屏器与黑白打印用的无障碍替代表，HC-C6）；
  * 每个图形给出 `purpose`（一句话说明它要让人在 5 秒内得出什么结论，ACC-13）；
  * 色阶一律走 `var(--token)`，本层不产生任何 `#hex`（HC-C8 / T-NO-RAW-HEX）；
  * 同一数字只在一个区块权威呈现（HC-A6），其余位置为引用式提及。

不读 skill 包外路径、不写文件、不调 git。
"""
import glob
import json
import os
import re
import time

# ---------------------------------------------------------------------------
# 人话映射（HC-W4：契约字段名 / 状态机标识 / 内部编号一律翻译）
# ---------------------------------------------------------------------------
RISK = {
    'High':    {'label': '高危', 'cls': 'b-danger',  'sym': '▲', 'tone': 'danger'},
    'Medium':  {'label': '中危', 'cls': 'b-warn',    'sym': '◆', 'tone': 'warn'},
    'Low':     {'label': '低危', 'cls': 'b-ok',      'sym': '●', 'tone': 'ok'},
    'Unknown': {'label': '未评级', 'cls': 'b-neutral', 'sym': '?', 'tone': 'neutral'},
}

SEVERITY = {
    'high':   {'label': '高', 'cls': 'b-danger',  'sym': '▲'},
    'medium': {'label': '中', 'cls': 'b-warn',    'sym': '◆'},
    'low':    {'label': '低', 'cls': 'b-ok',      'sym': '●'},
    'info':   {'label': '提示', 'cls': 'b-info',  'sym': 'ℹ'},
}

# 状态机 → 人话（HC-W4）。键是机器面标识，值才是人面文字。
STATES = {
    'pending':               {'label': '待处理',       'cls': 'b-neutral', 'sym': '○'},
    'preparing':             {'label': '准备中',       'cls': 'b-info',    'sym': '◐'},
    'applied':               {'label': '已应用',       'cls': 'b-info',    'sym': '◑'},
    'committed':             {'label': '已提交',       'cls': 'b-ok',      'sym': '●'},
    'failed':                {'label': '失败',         'cls': 'b-danger',  'sym': '✕'},
    'compensating':          {'label': '回滚中',       'cls': 'b-warn',    'sym': '↻'},
    'compensated':           {'label': '已自动回滚',   'cls': 'b-warn',    'sym': '↺'},
    'retrying':              {'label': '重试中',       'cls': 'b-warn',    'sym': '⟳'},
    'manual_required':       {'label': '需人工处理',   'cls': 'b-danger',  'sym': '!'},
    'locked':                {'label': '被占用',       'cls': 'b-neutral', 'sym': '⊘'},
    'skipped':               {'label': '已跳过',       'cls': 'b-neutral', 'sym': '–'},
    'noop':                  {'label': '无需改动',     'cls': 'b-ok',      'sym': '='},
    'skipped_locked':        {'label': '被占用跳过',   'cls': 'b-neutral', 'sym': '⊘'},
    'skipped_capability':    {'label': '条件不足跳过', 'cls': 'b-neutral', 'sym': '–'},
    'skipped_after_failure': {'label': '失败后跳过',   'cls': 'b-neutral', 'sym': '–'},
    'aborted_before_effect': {'label': '未生效中止',   'cls': 'b-neutral', 'sym': '○'},
    'drift':                 {'label': '现场已变化',   'cls': 'b-danger',  'sym': '✕'},
    'recovering':            {'label': '恢复中',       'cls': 'b-warn',    'sym': '⟳'},
    'ok':                    {'label': '正常',         'cls': 'b-one',     'sym': '●'},
}

LOG_LEVELS = {
    'Fatal': {'label': '致命', 'cls': 'lv-fatal', 'icon': '✖', 'rank': 0},
    'Error': {'label': '错误', 'cls': 'lv-error', 'icon': '✕', 'rank': 1},
    'Warn':  {'label': '警告', 'cls': 'lv-warn',  'icon': '◆', 'rank': 2},
    'Info':  {'label': '信息', 'cls': 'lv-info',  'icon': 'ℹ', 'rank': 3},
    'Debug': {'label': '调试', 'cls': 'lv-debug', 'icon': '·', 'rank': 4},
}

# T1/T2/T3 → 低/中/高风险（HC-W4）
TIER = {
    'T1': {'label': '低风险', 'hint': '可直接执行', 'cls': 'tier-3', 'order': 1},
    'T2': {'label': '中风险', 'hint': '需显式授权', 'cls': 'tier-2', 'order': 2},
    'T3': {'label': '高风险', 'hint': '需人工口令', 'cls': 'tier-1', 'order': 3},
}

# 任务编号 → 人话名称（HC-W4 / HC-T1：表头只写人话）
TASK_LABEL = {
    'PruneGoneRefs': '清理失效的远程引用',
    'RemoveMergedBranches': '删除已合并的旧分支',
    'ReattachDetachedHead': '修复游离 HEAD',
    'SubmoduleSync': '同步子模块地址',
    'LfsFetch': '补齐 LFS 对象',
    'IndexLockRemove': '清理残留的锁文件',
    'QuarantineHooks': '隔离可疑的钩子',
    'StashToBundle': '归档暂存内容',
    'RedactUrlCredential': '抹掉地址里的明文口令',
    'GcUnreachable': '清理不可达对象',
}

_LOG_RE = re.compile(
    r'^(?P<time>\d{4}-\d{2}-\d{2}T[0-9:.+\-]+)\s+\[(?P<level>[A-Za-z]+)\]\s+\[(?P<scope>[^\]]+)\]\s?(?P<msg>.*)$')


# ---------------------------------------------------------------------------
# 读取与格式化
# ---------------------------------------------------------------------------
def _read_json(path):
    with open(path, 'r', encoding='utf-8-sig') as fh:
        return json.load(fh)


def _read_text(path):
    with open(path, 'r', encoding='utf-8-sig', errors='replace') as fh:
        return fh.read()


def _latest(report_dir, pattern):
    hits = [(os.path.getmtime(p), p) for p in glob.glob(os.path.join(report_dir, pattern))
            if os.path.isfile(p)]
    if not hits:
        return None
    hits.sort()
    return hits[-1][1]


def _num(v, default=0):
    try:
        if v is None or v == '':
            return default
        return float(v)
    except (TypeError, ValueError):
        return default


def _fmt_int(v):
    try:
        return '{:,}'.format(int(v))
    except (TypeError, ValueError):
        return '—'


def _short(text, limit):
    s = '' if text is None else str(text)
    if limit and len(s) > limit:
        return s[:limit - 1] + '…'
    return s


def _pct(part, whole):
    if not whole:
        return 0.0
    return round(100.0 * part / whole, 1)


def _width(part, whole, minimum=0.0):
    if not whole:
        return 0.0
    return max(minimum, round(100.0 * part / whole, 1))


def _common_prefix(paths):
    """求绝对路径的公共前缀（HC-W6：前缀只出现一次）。

    只在目录分隔符处截断，不会把 `repo-a`/`repo-ab` 切成半个名字。
    """
    clean = [str(p).replace('/', os.sep).rstrip(os.sep) for p in paths if p]
    if not clean:
        return ''
    split = [p.split(os.sep) for p in clean]
    out = []
    for parts in zip(*split):
        if len(set(parts)) != 1:
            break
        out.append(parts[0])
    prefix = os.sep.join(out)
    if prefix and not prefix.endswith(os.sep):
        prefix += os.sep
    return prefix


def _tail(path, prefix):
    """把绝对路径裁成相对尾段（HC-W6：公共前缀只出现一次）。

    前缀之外的路径也压成最后一段，避免第二处再出现完整绝对路径。
    """
    if not path:
        return ''
    p = str(path).replace('/', os.sep)
    if prefix and p.lower().startswith(prefix.lower()):
        return p[len(prefix):].lstrip(os.sep)
    parts = [x for x in p.split(os.sep) if x]
    if len(parts) > 2:
        return os.sep.join(parts[-2:])
    return p


def _conic(stops):
    """用设计 token 拼 conic-gradient（HC-C8：不产生硬编码色值）。

    stops = [(var(--token), 百分比小数), ...]，最后一个补齐到 100%。
    """
    if not stops:
        return 'conic-gradient(var(--track) 0 100%)'
    parts = []
    acc = 0.0
    for token, share in stops:
        nxt = min(100.0, acc + share * 100.0)
        if nxt <= acc:
            continue
        parts.append('%s %.2f%% %.2f%%' % (token, acc, nxt))
        acc = nxt
    if acc < 99.99:
        parts.append('var(--track) %.2f%% 100%%' % acc)
    return 'conic-gradient(%s)' % ', '.join(parts)


# ---------------------------------------------------------------------------
# 结论层：摘要带（HC-A1/A2）
# ---------------------------------------------------------------------------
def _digest(report, plan, apply_res, html_report, prefix, roots_text):
    summary = (report or {}).get('summary') or {}
    risk = summary.get('riskCounts') or {}
    total = int(summary.get('total') or 0)
    high = int(risk.get('High') or 0)
    medium = int(risk.get('Medium') or 0)
    low = int(risk.get('Low') or 0)
    skipped = int(summary.get('skipped') or 0)
    failed = int(summary.get('failedCount') or 0)

    a_sum = (apply_res or {}).get('summary') or {}
    committed = int(a_sum.get('committed') or 0)
    noop = int(a_sum.get('noop') or 0)
    manual = int(a_sum.get('manualRequired') or 0)
    compensated = int(a_sum.get('compensated') or 0)
    afailed = int(a_sum.get('failed') or 0)
    planned = int(((plan or {}).get('totals') or {}).get('actions') or 0)

    # 待办：需人工处理（L0，禁止折叠，HC-B2）
    todo = []
    for r in (apply_res or {}).get('repos') or []:
        rid = str(r.get('repoId') or r.get('repo') or '')
        for a in (r.get('actions') or []):
            astate = str(a.get('state'))
            if astate not in ('manual_required', 'failed'):
                continue
            steps = '；'.join([str(x) for x in (a.get('manualSteps') or [])])
            err = a.get('error') if isinstance(a.get('error'), dict) else {}
            task = TASK_LABEL.get(str(a.get('taskId')), str(a.get('taskId') or '清理动作'))
            if astate == 'manual_required':
                todo.append({
                    'repo': _tail(r.get('repo') or '', prefix) or rid,
                    'repoId': rid,
                    'what': task,
                    'badgeLabel': '需人工处理',
                    'badgeCls': 'b-danger',
                    'badgeSym': '!',
                    'why': _humanize_why(err.get('msg')),
                    'action': steps or _suggest_action(err.get('msg')),
                })
            else:
                todo.append({
                    'repo': _tail(r.get('repo') or '', prefix) or rid,
                    'repoId': rid,
                    'what': task,
                    'badgeLabel': '清理失败',
                    'badgeCls': 'b-warn',
                    'badgeSym': '✕',
                    'why': _humanize_why(err.get('msg')),
                    'action': steps or _suggest_action(err.get('msg')),
                })
    for it in (report or {}).get('repositories') or []:
        if str(it.get('status')) == 'partial':
            todo.append({
                'repo': _tail(it.get('path') or '', prefix) or str(it.get('name') or ''),
                'repoId': str(it.get('name') or ''),
                'what': '部分检查未完成',
                'badgeLabel': '检查不全',
                'badgeCls': 'b-warn',
                'badgeSym': '◆',
                'why': _humanize_why('；'.join([str(x) for x in (it.get('errors') or [])])) or '该仓库部分检查项失败',
                'action': '确认该仓库可正常读取后重跑，结论才完整',
            })
      # 最多在首屏列 5 条，其余折叠但仍计数（HC-B2：计数在摘要带）
    todo_l0 = todo[:5]
    todo_rest = todo[5:]

    # 数字卡：≤6 张（HC-C1）。这 6 个数字是它们的唯一权威呈现位（HC-A6）。
    def card(cid, label, value, unit, tone, icon):
        return {'id': cid, 'dataKpi': cid, 'label': label,
                'value': _fmt_int(value), 'unit': unit, 'tone': tone, 'icon': icon}

    cards = [
        card('total', '仓库总数', total, '个', 'neutral', '▤'),
        card('high', '高危仓库', high, '个', 'danger', '▲'),
        card('medium', '中危仓库', medium, '个', 'warn', '◆'),
        card('low', '低危仓库', low, '个', 'ok', '●'),
        card('skipped', '未能检查', skipped, '个', 'neutral', '–'),
        card('manual', '需你处理', len(todo), '项',
             'danger' if any(t['badgeCls'] == 'b-danger' for t in todo)
             else ('warn' if todo else 'ok'), '!'),
    ]

    # 一句话总体判断（HC-A2：只读这一句就能回答"要不要我处理"）
    if todo:
        strict = len([t for t in todo if t['badgeCls'] == 'b-danger'])
        if strict:
            verdict = '有 %d 项需要你处理，其余仓库无需人工介入。' % strict
            verdict_tone = 'danger'
        else:
            verdict = '无需你立刻处理，但有 %d 项没自动化完成，建议看一眼。' % len(todo)
            verdict_tone = 'warn'
        verdict_icon = '!'
    elif total == 0:
        verdict = '本次没有扫描到可检查的仓库，可能扫描路径为空。'
        verdict_tone = 'warn'
        verdict_icon = '◆'
    elif high:
        verdict = '无需你处理，但有 %d 个高危仓库值得先看。' % high
        verdict_tone = 'warn'
        verdict_icon = '▲'
    elif committed or noop:
        verdict = '无需你处理，已自动完成 %d 项清理。' % (committed + noop)
        verdict_tone = 'ok'
        verdict_icon = '●'
    elif failed:
        verdict = '无需你处理，但有 %d 个仓库的检查没跑完。' % failed
        verdict_tone = 'warn'
        verdict_icon = '◆'
    else:
        verdict = '全部 %d 个仓库检查完毕，无需你处理。' % total
        verdict_tone = 'ok'
        verdict_icon = '●'

    # 状态行：空态合并到这里，不单独成折叠区（HC-B5）
    status_bits = []
    if skipped:
        status_bits.append('%d 个仓库未能检查' % skipped)
    if failed:
        status_bits.append('%d 个仓库部分检查失败' % failed)
    if compensated:
        status_bits.append('%d 项已自动回滚' % compensated)
    if html_report and str(html_report.get('status')) != 'ok':
        status_bits.append('本次人面报告生成不完整')
    if not status_bits:
        status_bits.append('检查全部执行完成')

    cleanup_line = ''
    if apply_res:
        cleanup_line = '已执行 %d 项清理，成功 %d 项，无需改动 %d 项。' % (
            int(a_sum.get('actions') or 0), committed, noop)
    elif plan:
        cleanup_line = '已生成 %d 项清理计划，尚未执行。' % planned

    return {
        'verdict': verdict,
        'verdictTone': verdict_tone,
        'verdictIcon': verdict_icon,
        'cards': cards,
        'cardCount': len(cards),
        'todo': todo_l0,
        'todoRest': todo_rest,
        'todoCount': len(todo),
        'todoCountText': _fmt_int(len(todo)),
        'hasTodo': len(todo) > 0,
        'hasTodoRest': len(todo_rest) > 0,
        'todoRestText': _fmt_int(len(todo_rest)),
        'todoHeadline': ('需要你处理的事项（%d 项）' % len(todo)) if todo else '没有需要你处理的事项',
        'statusLine': '；'.join(status_bits),
        'cleanupLine': cleanup_line,
        'hasCleanupLine': bool(cleanup_line),
        'scanRoot': roots_text,
        'scanRootLabel': '扫描根目录',
        'generatedAt': str(((report or {}).get('meta') or {}).get('generatedAt') or ''),
    }


# ---------------------------------------------------------------------------
# 图形层（HC-C 系列）
# ---------------------------------------------------------------------------
def _risk_donut(report):
    summary = (report or {}).get('summary') or {}
    risk = summary.get('riskCounts') or {}
    total = int(summary.get('total') or 0)
    order = ('High', 'Medium', 'Low', 'Unknown')
    items, stops = [], []
    for key in order:
        spec = RISK[key]
        cnt = int(risk.get(key) or 0)
        if cnt == 0:
            continue
        items.append({
            'key': key, 'label': spec['label'], 'count': cnt,
            'pctText': '%.1f%%' % _pct(cnt, total),
            'cls': spec['cls'], 'sym': spec['sym'], 'tone': spec['tone'],
        })
        stops.append(('var(--%s)' % spec['tone'], _pct(cnt, total) / 100.0))
    # 扇区数 ≤5 断言（HC-C3：超限必须 fail-closed，不得静默渲染）
    stop_tokens = []
    for key in order:
        cnt = int(risk.get(key) or 0)
        if cnt == 0:
            continue
        stop_tokens.append(('var(--%s)' % RISK[key]['tone'], _pct(cnt, total) / 100.0))
    if len(stop_tokens) > 5:
        raise ValueError('风险构成扇区超过 5 个，必须合并为"其他"或改条形（HC-C3）')
    return {
        'total': total,
        'totalText': _fmt_int(total),
        'items': items,
        'hasAny': total > 0,
        'donutStyle': _conic(stop_tokens),
        'purpose': '看清 %d 个仓库里高风险占多大比重' % total if total else '本次没有可统计的仓库',
        'headline': ('高危占 %s，共 %d 个仓库' % (
            ('%.1f%%' % _pct(int(risk.get('High') or 0), total)), total)) if total else '本次没有可统计的仓库',
        'srRows': [{'label': i['label'], 'value': '%d 个（%s）' % (i['count'], i['pctText'])} for i in items]
                   + [{'label': '合计', 'value': '%d 个' % total}],
    }


def _dim_bars(report):
    """24 维命中 → 横向条形（HC-C5）；只画命中 >0，未命中折成一行摘要。"""
    summary = (report or {}).get('summary') or {}
    cov = list(summary.get('dimensionCoverage') or [])
    legend = {str(d.get('id')): d for d in ((report or {}).get('dimensionLegend') or [])}
    hit_items, zero_items, unrun_items = [], [], []
    for c in cov:
        did = str(c.get('id') or '')
        name = legend.get(did, {}).get('name') or str(c.get('name') or '')
        covered = int(c.get('covered') or 0)
        hits = int(c.get('hits') or 0)
        rec = {'id': did, 'name': name, 'hits': hits, 'covered': covered,
               'label': '%d/%d' % (hits, covered)}
        if covered == 0:
            unrun_items.append(rec)
        elif hits == 0:
            zero_items.append(rec)
        else:
            hit_items.append(rec)
    hit_items.sort(key=lambda x: (-x['hits'], x['id']))
    # 条长 = 命中数 / 被检查对象数（真实占比），横向可比且不会夸大。
    bars = []
    for i in hit_items:
        share = _width(i['hits'], i['covered'], minimum=2.0)
        share_pct = _pct(i['hits'], i['covered'])
        bars.append({
            'id': i['id'], 'name': i['name'], 'label': i['label'],
            'widthPct': share,
            # HC-C7：只有"普遍命中"（≥50%）才标数值，其余靠条长传达
            'shareText': ('%.0f%%' % share_pct) if share_pct >= 50 else '',
            'hasShare': share_pct >= 50,
            'aria': '%s：%d 个仓库命中，占被检查的 %d 个仓库的 %.0f%%'
                    % (i['name'], i['hits'], i['covered'], _pct(i['hits'], i['covered'])),
        })
    total = len(cov)
    zero_text = '，'.join(['%s %s' % (z['id'], z['name']) for z in zero_items]) or '无'
    unrun_text = '，'.join(['%s %s' % (z['id'], z['name']) for z in unrun_items]) or '无'
    headline = ('%d 个维度发现过问题，最集中的是 %s' % (len(hit_items), bars[0]['name'])) if bars \
        else ('24 个维度全部未发现问题' if not unrun_items else '已运行的维度全部未发现问题')
    return {
        'bars': bars,
        'hasBars': len(bars) > 0,
        'hitCount': len(hit_items),
        'zeroCount': len(zero_items),
        'unrunCount': len(unrun_items),
        'zeroText': zero_text,
        'unrunText': unrun_text,
        'hasZero': len(zero_items) > 0,
        'hasUnrun': len(unrun_items) > 0,
        'totalText': _fmt_int(total),
        'headline': headline,
        'purpose': '看问题集中在哪几个检查维度，按命中仓库数比较',
        'srRows': [{'label': '%s %s' % (b['id'], b['name']), 'value': b['label']} for b in bars]
                  + [{'label': '未命中维度', 'value': '共 %d 个' % len(zero_items)}]
                  + ([{'label': '未运行维度', 'value': '共 %d 个' % len(unrun_items)}] if unrun_items else []),
    }


def _apply_donut(apply_res):
    """执行结果三态构成（环形，≤5 扇区）。"""
    if not apply_res:
        return {'hasApply': False, 'hasAny': False, 'items': [], 'srRows': [],
                'donutStyle': _conic([]), 'committedText': '0',
                'headline': '本次没有执行清理', 'purpose': '本次没有执行清理，无可视结果'}
    s = apply_res.get('summary') or {}
    committed = int(s.get('committed') or 0)
    noop = int(s.get('noop') or 0)
    bad = int(s.get('manualRequired') or 0) + int(s.get('failed') or 0) + int(s.get('compensated') or 0)
    total = committed + noop + bad
    segs = [
        ('已提交', committed, 'ok', '●', 'var(--ok)'),
        ('无需改动', noop, 'neutral', '=', 'var(--text-3)'),
        ('未完成', bad, 'danger', '!', 'var(--danger)'),
    ]
    items, tokens = [], []
    for label, cnt, tone, sym, token in segs:
        if cnt == 0:
            continue
        items.append({'label': label, 'count': cnt, 'pctText': '%.1f%%' % _pct(cnt, total),
                      'cls': 'b-%s' % tone, 'sym': sym})
        tokens.append((token, _pct(cnt, total) / 100.0))
    if len(tokens) > 5:
        raise ValueError('执行结果扇区超过 5 个（HC-C3）')
    return {
        'hasApply': True,
        'hasAny': total > 0,
        'items': items,
        'donutStyle': _conic(tokens),
        'committedText': _fmt_int(committed),
        'totalText': _fmt_int(total),
        'headline': ('%d 项已生效，%d 项未完成' % (committed, bad)) if bad
                    else ('%d 项动作全部生效' % committed if total else '本次没有可执行的动作'),
        'purpose': '看这轮清理有多少真的生效、多少需要人工兜底',
        'srRows': [{'label': i['label'], 'value': '%d 项（%s）' % (i['count'], i['pctText'])} for i in items],
    }


def _log_bar(logs):
    """日志级别分段条（HC-L1）：日志在人面的主形态是"先看构成"，不是先看行。"""
    if not logs.get('hasLogs'):
        return {'hasBar': False, 'segments': [], 'donutStyle': _conic([]),
                'headline': '本次没有日志', 'purpose': '本次没有日志',
                'srRows': [], 'totalText': '0'}
    total = sum(g['count'] for g in logs['groups'])
    segs, tokens = [], []
    for g in logs['groups']:
        if g['count'] <= 0:
            continue
        tokens.append(('var(--log-%s)' % g['level'].lower(), g['count'] / float(total or 1)))
        segs.append({'level': g['level'], 'label': g['levelLabel'], 'count': g['count'],
                     'countText': g['countText'], 'pctText': '%.1f%%' % _pct(g['count'], total),
                     'cls': g['levelCls'], 'icon': g['icon']})
    bad = sum(g['count'] for g in logs['groups'] if g['level'] in ('Fatal', 'Error'))
    warn = sum(g['count'] for g in logs['groups'] if g['level'] == 'Warn')
    headline = ('共 %s 行，其中 %d 行错误、%d 行警告' % (logs['totalLinesText'], bad, warn)) if (bad or warn) \
        else ('共 %s 行，无错误与警告' % logs['totalLinesText'])
    return {
        'hasBar': True,
        'segments': segs,
        'barStyle': 'background:linear-gradient(90deg,%s)' % ', '.join(
            ['%s %.2f%% %.2f%%' % (t, sum(s for _, s in tokens[:i]) * 100, sum(s for _, s in tokens[:i + 1]) * 100)
             for i, (t, _) in enumerate(tokens)]) if tokens else '',
        'donutStyle': _conic(tokens),
        'headline': headline,
        'purpose': '一眼看出日志里错误与警告占多少，判断要不要细看',
        'totalText': logs['totalLinesText'],
        'srRows': [{'label': s['label'], 'value': '%s 行（%s）' % (s['countText'], s['pctText'])} for s in segs],
    }


# ---------------------------------------------------------------------------
# 既有区块（保留字段契约，改为"先结论后图表"）
# ---------------------------------------------------------------------------
def _banner(report, html_report):
    meta = (report or {}).get('meta') or {}
    rt = meta.get('runtime') or {}
    git = meta.get('git') or {}
    ps = str(rt.get('psVersion') or '')
    degs = []
    for d in (meta.get('degradations') or []):
        degs.append({'code': str(d.get('code') or '降级'), 'detail': str(d.get('detail') or '')})
    st = str((html_report or {}).get('status') or 'unknown')
    return {
        'runtimeText': ('PowerShell ' + ps) if ps else '未知宿主',
        'gitText': str(git.get('version') or '未知').replace('git version ', ''),
        'longPathsText': '已启用' if rt.get('longPaths') else '未启用',
        'concurrencyText': str(meta.get('concurrency') or '—'),
        'encodingText': str(rt.get('encoding') or 'utf-8'),
        'elapsedText': str(meta.get('elapsedSec') or '—'),
        'degradations': degs,
        'hasDegradations': len(degs) > 0,
        'degradationCount': _fmt_int(len(degs)),
        'html': {
            'status': st,
            'ok': st == 'ok',
            'statusText': {'ok': '正常生成', 'skipped': '已跳过', 'failed': '生成失败'}.get(st, st),
            'reason': str((html_report or {}).get('reason') or ''),
            'fingerprint': str((html_report or {}).get('templateFingerprint') or '—'),
            'interpreterVersion': str((html_report or {}).get('interpreterVersion') or ''),
        },
    }


def _dimensions(report):
    """保留原有 24 维明细（供旧验收与 sr-only 使用），但人面主形态改用 _dim_bars。"""
    bars = _dim_bars(report)
    items = []
    for b in bars['bars']:
        items.append({'id': b['id'], 'name': b['name'], 'hitsText': b['label'],
                      'coveredText': b['label'], 'aria': b['aria']})
    return {
        'items': bars['srRows'],
        'count': len(bars['srRows']),
        'uncovered': [],
        'hasUncovered': bars['hasUnrun'],
        'uncoveredCount': _fmt_int(bars['unrunCount']),
        'coveredText': _fmt_int(bars['hitCount']),
        'totalText': bars['totalText'],
    }


def _heat(report, prefix):
    repos = list((report or {}).get('repositories') or [])
    legend = [str(d.get('id')) for d in ((report or {}).get('dimensionLegend') or [])]
    if not legend:
        legend = sorted({str(k) for r in repos for k in (r.get('dimensions') or {}).keys()})
    considered = [r for r in repos if r.get('status') != 'skipped']
    considered.sort(key=lambda r: (-_num(r.get('riskScore')), str(r.get('name') or '')))
    limit = 40
    rows = []
    for r in considered[:limit]:
        cells = []
        for did in legend:
            dv = (r.get('dimensions') or {}).get(did) or {}
            n = len(dv.get('issues') or [])
            if not dv.get('ran'):
                dot_cls, sym = 'dn', ''
            elif n == 0:
                dot_cls, sym = 'd0', '·'
            elif n == 1:
                dot_cls, sym = 'd1', ''
            elif n == 2:
                dot_cls, sym = 'd2', ''
            else:
                dot_cls, sym = 'd3', ''
            cells.append({'dotCls': dot_cls, 'sym': sym, 'count': n,
                          'ara': '%s 在 %s 命中 %d 项%s' % (
                              str(r.get('name') or ''), did, n, '' if dv.get('ran') else '（该项未运行）')})
        spec = RISK.get(str(r.get('riskLevel') or 'Unknown'), RISK['Unknown'])
        rows.append({
            'issueTotalText': _fmt_int(sum(c['count'] for c in cells)),
            'repoId': str(r.get('name') or ''),
            'repoPath': _tail(r.get('path') or '', prefix),
            'riskCls': spec['cls'], 'riskSym': spec['sym'], 'riskLabel': spec['label'],
            'score': str(r.get('riskScore') if r.get('riskScore') is not None else '—'),
            'cells': cells,
        })
    # HC-A6：热力矩阵与"仓库问题数条形"信息重叠，只保留图形形态；
    # 明细逐仓库展开交给下方仓库明细表（L1），不与矩阵并列。
    bars = []
    top = max([sum(c['count'] for c in r['cells']) for r in rows] or [0])
    for r in rows:
        total = sum(c['count'] for c in r['cells'])
        if total <= 0:
            continue
        bars.append({
            'repoId': r['repoId'],
            'widthPct': _width(total, top, minimum=3.0),
            'label': '%d 项' % total,
            'riskCls': r['riskCls'],
            'riskSym': r['riskSym'],
            'riskLabel': r['riskLabel'],
            'aria': '%s：共 %d 项问题，风险等级%s' % (r['repoId'], total, r['riskLabel']),
        })
    bars.sort(key=lambda x: -int(x['label'].split()[0]))
    return {
        'open': False,
        'limit': limit,
        'hasBars': len(bars) > 0,
        'bars': bars,
        'barCount': len(bars),
        'hasRows': len(rows) > 0,
        'rows': rows,
        'dims': [{'id': d, 'short': d} for d in legend],
        'dimCount': len(legend),
        'shownCount': len(rows),
        'totalCount': len(considered),
        'truncated': len(considered) > len(rows),
        'hiddenCount': max(0, len(considered) - len(rows)),
        'hiddenText': _fmt_int(max(0, len(considered) - len(rows))),
        'summaryLine': '%d 个仓库有命中的问题，最多的是 %s' % (
            len(bars), bars[0]['repoId']) if bars else '所有仓库都没有命中问题',
        'purpose': '看哪些仓库在哪些维度成片命中，找系统性问题的落点',
        'srRows': [{'label': r['repoId'], 'value': '%s 项问题' % r['issueTotalText']} for r in rows],
        'legend': [
            {'cls': 'd0', 'sym': '·', 'label': '未命中'},
            {'cls': 'd1', 'sym': '', 'label': '1 项'},
            {'cls': 'd2', 'sym': '', 'label': '2 项'},
            {'cls': 'd3', 'sym': '', 'label': '≥3 项'},
            {'cls': 'dn', 'sym': '', 'label': '未运行'},
        ],
    }


def _repos(report, prefix):
    rows = []
    for r in ((report or {}).get('repositories') or []):
        spec = RISK.get(str(r.get('riskLevel') or 'Unknown'), RISK['Unknown'])
        st = str(r.get('status') or 'ok')
        issues = []
        for it in (r.get('issues') or []):
            sev = SEVERITY.get(str(it.get('severity') or 'info').lower(), SEVERITY['info'])
            issues.append({
                'dimension': str(it.get('dimension') or ''),
                'message': str(it.get('message') or ''),
                'severityLabel': sev['label'],
                'severityCls': sev['cls'],
                'severitySym': sev['sym'],
            })
        rows.append({
            'name': str(r.get('name') or ''),
            'path': _tail(r.get('path') or '', prefix),
            'riskLabel': spec['label'], 'riskCls': spec['cls'], 'riskSym': spec['sym'],
            'score': _fmt_int(r.get('riskScore')) if r.get('riskScore') is not None else '—',
            'issueCount': len(issues),
            'issueCountText': _fmt_int(len(issues)),
            'issues': issues,
            'hasIssues': len(issues) > 0,
            'warnings': [str(x) for x in (r.get('warnings') or [])],
            'errors': [str(x) for x in (r.get('errors') or [])],
            'statusLabel': {'ok': '正常', 'partial': '部分检查失败', 'skipped': '已跳过'}.get(st, st),
            'statusCls': 'b-ok' if st == 'ok' else ('b-danger' if st == 'partial' else 'b-neutral'),
            'statusSym': '●' if st == 'ok' else ('✕' if st == 'partial' else '–'),
            'cacheText': '复用上次结果' if r.get('fromCache') else '本次实扫',
            'elapsedText': ('%s 毫秒' % _fmt_int(r.get('elapsedMs'))) if r.get('elapsedMs') is not None else '—',
            'skipReason': str(r.get('skipReason') or ''),
        })
    # HC-T4：需处理项置顶
    rows.sort(key=lambda x: (0 if x['statusCls'] == 'b-danger' else 1,
                             -int(x['score'].replace(',', '')) if x['score'].replace(',', '').isdigit() else 0,
                             x['name']))
    bad = len([r for r in rows if r['statusCls'] == 'b-danger'])
    return {
        'open': False,
        'rows': rows,
        'count': len(rows),
        'countText': _fmt_int(len(rows)),
        'hasRows': len(rows) > 0,
        'badCount': bad,
        'badText': _fmt_int(bad),
        'headline': '共 %d 个仓库，%d 个检查不完整' % (len(rows), bad) if bad else '共 %d 个仓库，检查均已完成' % len(rows),
        'purpose': '按风险分排序找需要优先处理的仓库，可展开看每条问题',
        'srRows': [{'label': r['name'], 'value': '%s，%d 个问题' % (r['riskLabel'], r['issueCount'])} for r in rows],
        'summaryLine': '共 %d 个仓库，%d 个检查不完整' % (len(rows), bad),
    }


def _cleanup(plan_path, plan):
    if not plan:
        return {'hasPlan': False, 'open': False, 'headline': '本次没有生成清理计划',
                'summaryLine': '本次没有生成清理计划', 'batches': [], 'rejected': []}
    totals = plan.get('totals') or {}
    policy = plan.get('policy') or {}
    enabled_ids = set([str(x) for x in (policy.get('enabled') or []) if x])
    batches = []
    for b in (plan.get('batches') or []):
        task_id = str(b.get('taskId') or '')
        tier = str(b.get('tier') or 'T1')
        spec = TIER.get(tier, {'label': tier, 'hint': '', 'cls': 'tier-1'})
        actions = []
        for a in (b.get('actions') or []):
            actions.append({
                'repoId': str(a.get('repoId') or ''),
                # 人面不展示命令原文（含绝对路径与内部工具名，HC-W6 / HC-L4）
                'actionText': TASK_LABEL.get(task_id, task_id),
                'undoableLabel': '可回滚' if a.get('undoable') else '不可回滚',
                'riskText': '%s → %s' % (str(a.get('riskBefore') or 0), str(a.get('riskAfter') or 0)),
            })
        batches.append({
            'taskId': task_id,
            'taskLabel': TASK_LABEL.get(task_id, task_id),
            'tierLabel': spec['label'],
            'tierHint': spec['hint'],
            'tierCls': spec['cls'],
            'actionCount': int(b.get('actionCount') or len(actions)),
            'actionCountText': _fmt_int(b.get('actionCount') or len(actions)),
            'enabled': task_id in enabled_ids,
            'enabledText': '已批准' if task_id in enabled_ids else '已否决',
            'sym': '✔' if task_id in enabled_ids else '✕',
            'actions': actions,
            'hasActions': len(actions) > 0,
        })
    # 单表呈现：所有批次的动作汇总成一张表，批次信息压进行内（避免每批次一张表）
    flat_actions = []
    for b in batches:
        for a in b['actions']:
            flat_actions.append({
                'repoId': a['repoId'],
                'taskLabel': b['taskLabel'],
                'tierLabel': b['tierLabel'],
                'tierCls': b['tierCls'],
                'actionText': a['actionText'],
                'undoableLabel': a['undoableLabel'],
                'riskText': a['riskText'],
                'enabled': b['enabled'],
            })
    approved = len([b for b in batches if b['enabled']])
    rejected_batches = len([b for b in batches if not b['enabled']])
    # 人面不引用 tier 门禁的原话（HC-W5：实现理由不进 UI），统一成人话
    rejected = [{'taskLabel': TASK_LABEL.get(str(rj.get('taskId')), str(rj.get('taskId') or '')),
                 'reason': '风险等级超出本次授权范围，未纳入本次计划'}
                for rj in (plan.get('rejected') or []) if rj]
    actions = int(totals.get('actions') or 0)
    undoable = int(totals.get('undoable') or 0)
    return {
        'open': False,
        'hasPlan': True,
        'dryRun': bool(policy.get('dryRun')),
        'headline': ('待执行 %d 项，%d 项可回滚' % (actions, undoable)) if policy.get('dryRun')
                    else ('已执行 %d 项，%d 项可回滚' % (actions, undoable)),
        'summaryLine': '批准 %d 批 / 否决 %d 批，共 %d 个动作' % (approved, rejected_batches, actions),
        'approvedText': _fmt_int(approved),
        'rejectedText': _fmt_int(len(rejected)),
        'actionText': _fmt_int(actions),
        'undoableText': _fmt_int(undoable),
        'manualText': _fmt_int(totals.get('manualRequired')),
        'batches': batches,
        'batchCount': len(batches),
        'hasBatches': len(batches) > 0,
        'actions': flat_actions,
        'actionRows': len(flat_actions),
        'actionRowsText': _fmt_int(len(flat_actions)),
        'rejected': rejected,
        'hasRejected': len(rejected) > 0,
    }


def _apply_exit(res):
    s = res.get('summary') or {}
    if res.get('circuitTripped'):
        return 3, '中途停止'
    if int(_num(s.get('failed'))) > 0 or int(_num(s.get('manualRequired'))) > 0 or int(_num(s.get('compensated'))) > 0:
        return 2, '部分完成'
    return 0, '全部完成'


def _apply(apply_path, res, prefix):
    if not res:
        return {'hasApply': False, 'open': False, 'headline': '本次没有执行清理',
                'summaryLine': '本次没有执行清理', 'repos': []}
    s = res.get('summary') or {}
    code, code_text = _apply_exit(res)
    repos = []
    manual_items = []
    for r in (res.get('repos') or []):
        state = str(r.get('state') or 'unknown')
        spec = STATES.get(state, {'label': state, 'cls': 'b-neutral', 'sym': '?'})
        acts = []
        for a in (r.get('actions') or []):
            astate = str(a.get('state') or 'unknown')
            a_spec = STATES.get(astate, {'label': astate, 'cls': 'b-neutral', 'sym': '?'})
            err = a.get('error') if isinstance(a.get('error'), dict) else {}
            steps = [str(x) for x in (a.get('manualSteps') or [])]
            acts.append({
                'taskLabel': TASK_LABEL.get(str(a.get('taskId')), str(a.get('taskId') or '')),
                'stateLabel': a_spec['label'], 'stateCls': a_spec['cls'], 'stateSym': a_spec['sym'],
                'errorText': _humanize_why(err.get('msg')) if err.get('msg') else '',
                'manualStepsText': '；'.join(steps),
                'hasManual': len(steps) > 0,
            })
            if astate == 'manual_required':
                manual_items.append(str(a.get('taskId') or ''))
        restored = [str(x) for x in (r.get('restored') or [])]
        repos.append({
            'repoId': str(r.get('repoId') or ''),
            'repoPath': _tail(r.get('repo') or '', prefix),
            'stateLabel': spec['label'], 'stateCls': spec['cls'], 'stateSym': spec['sym'],
            'restoredText': _fmt_int(len(restored)),
            'hasRestored': len(restored) > 0,
            'actions': acts,
            'hasActions': len(acts) > 0,
        })
    flat_repo_actions = []
    for r in repos:
        for a in r['actions']:
            flat_repo_actions.append({
                'repoId': r['repoId'],
                'taskLabel': a['taskLabel'],
                'stateLabel': a['stateLabel'],
                'stateCls': a['stateCls'],
                'stateSym': a['stateSym'],
                'errorText': a['errorText'],
                'manualStepsText': a['manualStepsText'],
                'hasManual': a['hasManual'],
            })
    quarantine = res.get('quarantine') or {}
    rollback = res.get('rollback') or {}
    return {
        'open': False,
        'hasApply': True,
        'flatActions': flat_repo_actions,
        'flatActionRows': len(flat_repo_actions),
        'flatActionRowsText': _fmt_int(len(flat_repo_actions)),
        'repoSummary': '、'.join([r['repoId'] for r in repos]) or '—',
        'headline': '已提交 %d 项，未完成 %d 项' % (
            int(s.get('committed') or 0) + int(s.get('noop') or 0),
            int(s.get('manualRequired') or 0) + int(s.get('failed') or 0) + int(s.get('compensated') or 0)),
        'summaryLine': '涉及 %d 个仓库' % len(repos),
        'exitCode': code,
        'exitCodeText': code_text,
        'repos': repos,
        'repoCount': len(repos),
        'hasRepos': len(repos) > 0,
        'manualCount': len(manual_items),
        'quarantineDir': _tail(quarantine.get('dir') or '', prefix) or str(quarantine.get('dir') or '—'),
        'retentionDays': str(quarantine.get('retentionDays') or '—'),
        'rollbackScript': str(rollback.get('script') or '—'),
        'rollbackCount': _fmt_int(len(rollback.get('actions') or [])),
        'srRows': [{'label': r['repoId'] or r['repoPath'], 'value': r['stateLabel']} for r in repos],
    }


_WHY_RULES = (
    # (匹配正则, 人话归因, 建议动作)
    (r'submodule',
     '子模块的远程地址取不到内容',
     '确认子模块地址可访问后重跑，或把该仓库加入排除'),
    (r'CONNECT tunnel failed|CONNECT after 50|proxy|Failed to connect',
     '无法连接到远程仓库（网络或代理不通）',
     '确认网络可用后重跑；纯本地清理可忽略该项'),
    (r'Repository not found|not found|403|401|Authentication failed',
     '没有访问该远程仓库的权限',
     '确认凭据或仓库地址正确后重跑'),
    (r'index\.lock|another git process',
     '仓库正被其他 git 进程占用',
     '等该进程结束后重跑这一项即可'),
    (r'Permission denied|EACCES|拒绝访问',
     '没有读写该文件的权限',
     '以有权限的账号运行，或把该仓库加入排除'),
    (r'timed out|timeout|超时',
     '操作超时未完成',
     '单独重跑该仓库，或调大超时时间'),
)


def _humanize_why(raw):
    """把机器面的报错原文翻译成一句人话（HC-L4：原文归 agent 面）。"""
    text = str(raw or '')
    for pattern, why, _action in _WHY_RULES:
        if re.search(pattern, text, re.IGNORECASE):
            return why
    head = _strip_paths(text).strip()
    head = re.split(r'[\n。；;]', head)[0] if head else ''
    # HC-L4 兜底：没命中任何规则时，也只留"动作 + 失败"这个骨架，
    # 绝不把带 URL / 引号 / 括号上下文的原始报错贴到人面。
    head = _PAREN_RE.sub('', head)
    head = re.sub(r'https?://\S+', '', head)
    head = re.sub(r"'[^']*'", '', head)
    head = re.sub(r'\s{2,}', ' ', head).strip(' ：:，,。;；')
    if not head or len(head) < 4:
        return '该动作未能完成'
    return _short(head, 54)


def _suggest_action(raw):
    text = str(raw or '')
    for pattern, _why, action in _WHY_RULES:
        if re.search(pattern, text, re.IGNORECASE):
            return action
    return '查看日志定位原因后重跑'


_PATH_RE = re.compile(r'[A-Za-z]:\\[^\s\'"（）：:，,；;]+|\\\\[^\s\'"（）：:，,；;]+|(?:~|/)[^\s\'"（）：:，,；;]+')
_PAREN_RE = re.compile(r'[（(][^（）()]{0,240}[）)]')


def _strip_paths(text):
    """抹掉文本里的绝对路径（HC-W6：路径不进人面正文）。"""
    if not text:
        return ''
    return _PATH_RE.sub('<路径>', str(text))


def _anomaly_kind(message):
    """把一条日志消息归一化成"异常类型"。

    例：
      `Test-CleanupApplicability 异常（PruneGoneRefs @ C:\...\dirty-stash）：在此对象上找不到属性"Count"。`
      → `Test-CleanupApplicability 异常：在此对象上找不到属性"Count"。`
    括号里的上下文（组件 + 仓库路径）与数字都被抹掉，只保留能表达"这是什么毛病"的骨架。
    """
    s = str(message or '')
    s = _PAREN_RE.sub('', s)          # 去掉括号上下文
    s = _PATH_RE.sub('', s)           # 去掉残留路径
    s = re.sub(r'\s{2,}', ' ', s).strip(' ：:，,。;；')
    s = re.sub(r'\d+', 'N', s)        # 数字归一
    return s[:160] or '(未归类异常)'


def _logs(report_dir, max_lines, log_disabled):
    empty = {'open': False, 'hasLogs': False, 'notWritten': log_disabled, 'files': [], 'groups': [],
             'levelCounts': [], 'totalLines': 0, 'omittedCount': 0, 'shownCount': 0,
             'filesText': '', 'fileCount': 0, 'truncated': False, 'totalLinesText': '0',
             'shownCountText': '0', 'omittedText': '0', 'maxLines': max_lines,
             'aggregates': [], 'hasAggregates': False, 'uniqueRatio': 0.0, 'uniqueRatioText': '0%',
             'kindCount': 0, 'kindCountText': '0', 'summaryLine': '本次没有日志'}
    if log_disabled:
        return empty
    files = sorted(glob.glob(os.path.join(report_dir, '*.log')))
    entries = []
    for p in files:
        base = os.path.basename(p)
        source = '清理' if base.startswith(('apply', 'error')) else ('计划' if base.startswith('plan') else '审计')
        try:
            text = _read_text(p)
        except OSError:
            continue
        for line in text.splitlines():
            if not line.strip():
                continue
            m = _LOG_RE.match(line)
            if m:
                lvl = m.group('level').capitalize()
                entries.append({'time': m.group('time'), 'level': lvl if lvl in LOG_LEVELS else 'Info',
                                'scope': m.group('scope'), 'message': m.group('msg'), 'source': source})
            else:
                entries.append({'time': '', 'level': 'Info', 'scope': '-', 'message': line, 'source': source})
    total = len(entries)
    omitted = 0
    if max_lines and total > max_lines:
        head_n = min(200, max_lines)
        tail_n = min(800, max(0, max_lines - head_n))
        omitted = total - head_n - tail_n
        entries = entries[:head_n] + (entries[-tail_n:] if tail_n else [])
    groups, counts = [], []
    for lvl in ('Fatal', 'Error', 'Warn', 'Info', 'Debug'):
        spec = LOG_LEVELS[lvl]
        items = [e for e in entries if e['level'] == lvl]
        for e in items:
            e['levelCls'] = spec['cls']
            e['levelIcon'] = spec['icon']
        counts.append({'level': lvl, 'label': spec['label'], 'count': len(items),
                       'countText': _fmt_int(len(items)), 'cls': spec['cls'], 'icon': spec['icon']})
        groups.append({'level': lvl, 'levelLabel': spec['label'], 'levelCls': spec['cls'],
                       'icon': spec['icon'], 'count': len(items), 'countText': _fmt_int(len(items)),
                       'defaultOpen': lvl in ('Fatal', 'Error'), 'hasEntries': len(items) > 0,
                       'entries': items})
    # HC-L2：同类异常聚合（异常类型 × 次数 × 覆盖范围），避免逐条刷屏。
    # 归一化必须抹掉"上下文"只留"类型骨架"：路径、仓库名、数字都不该参与区分，
    # 否则每个仓库各一条，聚合形同虚设。
    agg = {}
    for e in entries:
        if e['level'] not in ('Fatal', 'Error', 'Warn'):
            continue
        kind = _anomaly_kind(e['message'])
        slot = agg.setdefault(kind, {
            'kind': kind, 'level': e['level'], 'count': 0,
            'cls': LOG_LEVELS[e['level']]['cls'],
            'icon': LOG_LEVELS[e['level']]['icon'],
            'label': LOG_LEVELS[e['level']]['label'],
            'scopes': set(),
            'sample': _short(_strip_paths(e['message']), 120),
        })
        slot['count'] += 1
        if e.get('scope'):
            slot['scopes'].add(str(e['scope']))
    aggregates = []
    for slot in agg.values():
        slot['scopeText'] = '、'.join(sorted(slot['scopes'])) if slot['scopes'] else '—'
        # message 是给人看的一行异常描述（已去路径、已截断，HC-L4 原文不进人面）
        # 人面展示用归一化后的类型骨架（已去括号上下文与路径），
        # 原文留给 agent 面的日志文件（HC-L4）。
        slot['message'] = kind
        slot['countText'] = _fmt_int(slot['count'])
        slot['repeatText'] = ('重复 %s 次' % slot['countText']) if slot['count'] > 1 else '1 次'
        slot.pop('scopes', None)
        aggregates.append(slot)
    aggregates.sort(key=lambda x: (-x['count'], x['kind']))
    unique = len(agg)
    ratio = round(unique / float(total), 2) if total else 0.0
    names = [os.path.basename(p) for p in files]
    return {
        'open': False,
        'hasLogs': total > 0,
        'notWritten': False,
        'fileCount': len(files),
        'files': names,
        'filesText': '、'.join(names) if names else '（无日志文件）',
        'groups': groups,
        'levelCounts': counts,
        'totalLines': total,
        'totalLinesText': _fmt_int(total),
        'shownCount': len(entries),
        'shownCountText': _fmt_int(len(entries)),
        'omittedCount': omitted,
        'omittedText': _fmt_int(omitted),
        'truncated': omitted > 0,
        'maxLines': max_lines,
        'aggregates': aggregates,
        'hasAggregates': len(aggregates) > 0,
        'kindCount': len(aggregates),
        'kindCountText': _fmt_int(len(aggregates)),
        'uniqueRatio': ratio,
        'uniqueRatioText': '%.0f%%' % (ratio * 100),
        'summaryLine': '共 %s 行，%d 类异常需要关注' % (_fmt_int(total), len(aggregates)) if aggregates
                       else '共 %s 行，无异常' % _fmt_int(total),
    }


def _skipped(report, skipped_doc, prefix):
    """跳过清单：空态合并进摘要带（HC-B5），非空才折叠成区。"""
    src = (skipped_doc or {}).get('skipped')
    if src is None and report:
        src = report.get('skipped')
    items = [{'path': _tail(s.get('path') or '', prefix),
              'reason': str(s.get('reason') or '(未说明)')} for s in (src or [])]
    return {'open': False, 'count': len(items), 'countText': _fmt_int(len(items)),
            'items': items, 'hasItems': len(items) > 0,
            'summaryLine': '共 %d 项未能检查，原因见下' % len(items)}


def _errors(report, html_report):
    """错误面板：只留「发生了什么 + 建议动作」，原文归 agent 面（HC-L4）。"""
    items = []
    meta = (report or {}).get('meta') or {}
    degrade_text = {
        'REMOTE_CHECK_OFF': ('“默认分支是否漂移”这一项没有联网核对，因此该项未作判断',
                             '需要这项结论时加 -CheckRemoteHead 重跑；其余检查不受影响'),
        'PS51_NO_LONGPATH': ('当前宿主不支持超长路径，很深的目录可能被跳过',
                             '改用 PowerShell 7 重跑可覆盖这些目录'),
        'PS51_HOST': ('当前用的是旧版 PowerShell，速度较慢且能力受限',
                      '改用 PowerShell 7 重跑即可'),
        'GIT_BELOW_2_15': ('Git 版本偏旧，少了一层防污染保护',
                           '升级 Git 到 2.15 以上后重跑'),
        'DISCOVERY_TRUNCATED': ('要检查的目录太多被截断，报告不完整',
                                '缩小扫描范围或提高上限后重跑'),
    }
    for d in (meta.get('degradations') or []):
        code = str(d.get('code') or '')
        detail, suggestion = degrade_text.get(
            code, (str(d.get('detail') or '部分能力不可用'), '按日志提示修好后重跑；当前报告其余部分仍然有效。'))
        items.append({'title': '部分检查能力不可用', 'detail': detail,
                      'suggestion': suggestion, 'cls': 'warn', 'sym': '◆'})
    st = str((html_report or {}).get('status') or '')
    if st in ('skipped', 'failed'):
        items.append({
            'title': '本次人面报告没有完整生成',
            'detail': '机器面（JSON 与日志）不受影响，诊断结论仍然有效。',
            'suggestion': {
                'no-interpreter': '安装 Python 3 后重跑即可生成报告；纯 JSON 模式是受支持形态。',
                'store-stub': '当前 python 是应用商店占位程序，请安装真实 Python 3 或用 -Python 指定。',
                'script-missing': '渲染器文件缺失，请重新安装 skill。',
                'template-missing': '模板文件缺失，请重新安装 skill。',
                'render-error': '模板疑似被改坏，运行 render_report.py --check 定位。',
                'render-timeout': '模板可能递归过深，检查 partial 引用后重跑。',
                'user-disabled': '本次显式关闭了 HTML，需要时去掉 -NoHtml。',
            }.get(str((html_report or {}).get('reason') or ''), '查看日志后重跑。'),
            'cls': 'warn' if st == 'skipped' else 'danger', 'sym': '✕',
        })
    if (meta.get('discovery') or {}).get('truncated'):
        items.append({'title': '仓库发现被截断', 'detail': '目录数达到上限，本次报告不完整。',
                      'suggestion': '缩小扫描范围或提高上限后重跑。', 'cls': 'warn', 'sym': '◆'})
    return {'open': False, 'items': items, 'count': len(items), 'countText': _fmt_int(len(items)),
            'hasErrors': len(items) > 0,
            'summaryLine': '共 %d 项环境或流程问题' % len(items)}


# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------
def build(report_dir, max_log_lines=2000):
    report_dir = os.path.abspath(report_dir)
    names = sorted(os.listdir(report_dir)) if os.path.isdir(report_dir) else []
    report, report_error, skipped_doc, plan, apply_res = None, None, None, None, None
    plan_path = apply_path = None

    rp = os.path.join(report_dir, 'report.json')
    if os.path.isfile(rp):
        try:
            report = _read_json(rp)
        except Exception as exc:  # noqa: BLE001
            report_error = str(exc)
    sp = os.path.join(report_dir, 'skipped.json')
    if os.path.isfile(sp):
        try:
            skipped_doc = _read_json(sp)
        except Exception:
            skipped_doc = None
    plan_path = _latest(report_dir, 'plan-*.json')
    if plan_path:
        try:
            plan = _read_json(plan_path)
        except Exception:
            plan = None
    apply_path = _latest(report_dir, 'apply-result-*.json')
    if apply_path:
        try:
            apply_res = _read_json(apply_path)
        except Exception:
            apply_res = None

    meta = (report or {}).get('meta') or {}
    html_report = meta.get('htmlReport')
    log_disabled = bool(meta.get('logDisabled')) or not any(n.endswith('.log') for n in names)

    # 路径公共前缀（HC-W6）：只在摘要带出现一次
    all_paths = list(meta.get('roots') or [])
    all_paths += [r.get('path') for r in ((report or {}).get('repositories') or [])]
    all_paths += [s.get('path') for s in ((skipped_doc or {}).get('skipped') or [])]
    prefix = _common_prefix(all_paths)
    roots = [str(x) for x in (meta.get('roots') or [])]
    roots_text = '、'.join([_tail(r, '') if prefix and r.lower().startswith(prefix.lower())
                            else r for r in roots]) or '全盘'
    if prefix:
        roots_text = prefix

    logs = _logs(report_dir, max_log_lines, log_disabled)
    vm = {}
    vm['generatedAt'] = str(meta.get('generatedAt') or time.strftime('%Y-%m-%dT%H:%M:%S'))
    vm['pageTitle'] = 'Git 仓库健康诊断 · %s' % vm['generatedAt']
    vm['scriptVersion'] = str(meta.get('scriptVersion') or '—')
    vm['schemaVersion'] = str(meta.get('schemaVersion') or '—')
    vm['hasReport'] = report is not None
    vm['reportError'] = str(report_error or '')
    vm['hasReportError'] = report_error is not None

    vm['digest'] = _digest(report, plan, apply_res, html_report, prefix, roots_text)
    vm['banner'] = _banner(report, html_report)
    vm['riskDonut'] = _risk_donut(report)
    vm['dimBars'] = _dim_bars(report)
    vm['applyDonut'] = _apply_donut(apply_res)
    vm['logBar'] = _log_bar(logs)
    vm['heatmap'] = _heat(report, prefix)
    vm['repos'] = _repos(report, prefix)
    vm['cleanup'] = _cleanup(plan_path, plan)
    vm['apply'] = _apply(apply_path, apply_res, prefix)
    vm['logs'] = logs
    vm['skipped'] = _skipped(report, skipped_doc, prefix)
    vm['errors'] = _errors(report, html_report)

    # 兼容既有按键（旧测试与旧验收仍读这些）
    vm['kpis'] = vm['digest']['cards']
    vm['risk'] = {'items': vm['riskDonut']['items'], 'totalText': vm['riskDonut']['totalText'],
                  'hasAny': vm['riskDonut']['hasAny'], 'donutStyle': vm['riskDonut']['donutStyle'],
                  'srRows': vm['riskDonut']['srRows'], 'headline': vm['riskDonut']['headline'],
                  'purpose': vm['riskDonut']['purpose']}
    vm['dimensions'] = _dimensions(report)

    summary = (report or {}).get('summary') or {}
    vm['footer'] = {
        'fingerprint': str((html_report or {}).get('templateFingerprint') or '—'),
        'generatedAt': vm['generatedAt'],
        'scriptVersion': vm['scriptVersion'],
        'schemaVersion': vm['schemaVersion'],
        'artefact': 'report.html',
        'fullPathNote': '完整路径、报错原文和全部原始字段都在同目录的 report.json 里',
    }
    vm['totals'] = {
        'total': _fmt_int(summary.get('total')),
        'high': _fmt_int((summary.get('riskCounts') or {}).get('High')),
    }
    return vm
