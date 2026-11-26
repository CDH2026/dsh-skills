#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""视图模型层（Presentation Model，见任务书 6.3 / A4）。

纯函数：报告目录内的机器面文件 → 一份为展示准备好的字典。
这里**只**做投影与格式化，不做任何业务判定：
  * 风险评分、维度命中、清理状态机结论全部来自 JSON，本层不重算、不改写；
  * 所有派生显示属性（徽标类名/符号/文字、条宽、热力档、aria 文案、折叠默认值）
    一律在此计算，模板里没有算术、没有条件表达式。

不读 skill 包外路径、不写文件、不调 git（S-1 无回写）。
"""
import glob
import json
import os
import re
import time

# ---------------------------------------------------------------------------
# 状态与徽标字典（三重编码：色 + 符号 + 文字；见任务书 7.3 H-a11y-1 / 8.4）
# ---------------------------------------------------------------------------
RISK = {
    'High':    {'label': '高危', 'cls': 'b-danger',  'sym': '▲', 'icon': '▲', 'tone': 'danger'},
    'Medium':  {'label': '中危', 'cls': 'b-warn',    'sym': '◆', 'icon': '◆', 'tone': 'warn'},
    'Low':     {'label': '低危', 'cls': 'b-ok',      'sym': '●', 'icon': '●', 'tone': 'ok'},
    'Unknown': {'label': '未知', 'cls': 'b-neutral', 'sym': '?', 'icon': '?', 'tone': 'neutral'},
}

SEVERITY = {
    'high':   {'label': '高', 'cls': 'b-danger',  'sym': '▲'},
    'medium': {'label': '中', 'cls': 'b-warn',    'sym': '◆'},
    'low':    {'label': '低', 'cls': 'b-ok',      'sym': '●'},
    'info':   {'label': '信息', 'cls': 'b-info',  'sym': 'ℹ'},
}

# 状态机（任务书 8.4）：浅/深主题下均 ≥4.5，符号来自同一张表
STATES = {
    'pending':              {'label': '待处理',   'cls': 'b-neutral', 'sym': '○'},
    'preparing':            {'label': '准备中',   'cls': 'b-info',    'sym': '◐'},
    'applied':              {'label': '已应用',   'cls': 'b-info',    'sym': '◑'},
    'committed':            {'label': '已提交',   'cls': 'b-ok',      'sym': '●'},
    'failed':               {'label': '失败',     'cls': 'b-danger',  'sym': '✕'},
    'compensating':         {'label': '补偿中',   'cls': 'b-warn',    'sym': '↻'},
    'compensated':          {'label': '已补偿',   'cls': 'b-warn',    'sym': '↺'},
    'retrying':             {'label': '重试中',   'cls': 'b-warn',    'sym': '⟳'},
    'manual_required':      {'label': '需人工',   'cls': 'b-danger',  'sym': '!'},
    'locked':               {'label': '已锁定',   'cls': 'b-neutral', 'sym': '⊘'},
    'skipped':              {'label': '已跳过',   'cls': 'b-neutral', 'sym': '–'},
    # 编排器实际还会产出的扩展态（映射到同一套三重编码，不新增颜色）
    'noop':                 {'label': '无需改动', 'cls': 'b-ok',      'sym': '='},
    'skipped_locked':       {'label': '锁冲突跳过', 'cls': 'b-neutral', 'sym': '⊘'},
    'skipped_capability':   {'label': '能力不足跳过', 'cls': 'b-neutral', 'sym': '–'},
    'skipped_after_failure': {'label': '失败后跳过', 'cls': 'b-neutral', 'sym': '–'},
    'aborted_before_effect': {'label': '未生效中止', 'cls': 'b-neutral', 'sym': '○'},
    'drift':                {'label': '现场漂移', 'cls': 'b-danger',  'sym': '✕'},
    'recovering':           {'label': '恢复中',   'cls': 'b-warn',    'sym': '⟳'},
    'ok':                   {'label': '正常',     'cls': 'b-ok',      'sym': '●'},
}

LOG_LEVELS = {
    'Fatal': {'label': 'Fatal', 'cls': 'lv-fatal', 'icon': '✖', 'rank': 0},
    'Error': {'label': 'Error', 'cls': 'lv-error', 'icon': '✕', 'rank': 1},
    'Warn':  {'label': 'Warn',  'cls': 'lv-warn',  'icon': '◆', 'rank': 2},
    'Info':  {'label': 'Info',  'cls': 'lv-info',  'icon': 'ℹ', 'rank': 3},
    'Debug': {'label': 'Debug', 'cls': 'lv-debug', 'icon': '·', 'rank': 4},
}

TIER = {
    'T1': {'label': 'T1 · 低风险（可直接执行）', 'cls': 'tier-1'},
    'T2': {'label': 'T2 · 中风险（需显式授权）', 'cls': 'tier-2'},
    'T3': {'label': 'T3 · 高风险（需人工口令）', 'cls': 'tier-3'},
}

_LOG_RE = re.compile(
    r'^(?P<time>\d{4}-\d{2}-\d{2}T[0-9:.+\-]+)\s+\[(?P<level>[A-Za-z]+)\]\s+\[(?P<scope>[^\]]+)\]\s?(?P<msg>.*)$')
LOOP_RE = re.compile(r'^\s*(\d+)\s*$')


# ---------------------------------------------------------------------------
# 读取机器面（一律 utf-8-sig，兼容有/无 BOM；见 A18）
# ---------------------------------------------------------------------------
def _read_json(path):
    with open(path, 'r', encoding='utf-8-sig') as fh:
        return json.load(fh)


def _read_text(path):
    with open(path, 'r', encoding='utf-8-sig', errors='replace') as fh:
        return fh.read()


def _latest(report_dir, pattern):
    hits = []
    for p in glob.glob(os.path.join(report_dir, pattern)):
        if os.path.isfile(p):
            hits.append((os.path.getmtime(p), p))
    if not hits:
        return None
    hits.sort(key=lambda x: (x[0], x[1]))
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
    """命中条宽度：同一尺度归一化，0 命中也要留 0（不画假墨水）。"""
    if not whole:
        return 0.0
    return max(minimum, round(100.0 * part / whole, 1))


# ---------------------------------------------------------------------------
# 各区块投影
# ---------------------------------------------------------------------------
def _banner(report, html_report, sk_html):
    meta = (report or {}).get('meta') or {}
    rt = meta.get('runtime') or {}
    git = meta.get('git') or {}
    ps = str(rt.get('psVersion') or '—')
    banner = {
        'runtimeText': ('PowerShell ' + ps) if ps != '—' else '未知宿主',
        'ps51': (ps.startswith('5.1')),
        'gitText': str(git.get('version') or '未知'),
        'gitOld': (_num(git.get('major')) < 2) or (_num(git.get('major')) == 2 and _num(git.get('minor')) < 15),
        'longPathsText': '开' if rt.get('longPaths') else '关',
        'longPathsBad': not bool(rt.get('longPaths')),
        'concurrencyText': str(meta.get('concurrency') or '—'),
        'encodingText': str(rt.get('encoding') or 'utf-8'),
        'remoteText': '开' if (meta.get('network') or {}).get('remoteCheckEnabled') else '关',
        'elapsedText': str(meta.get('elapsedSec') or '—'),
        'rootsText': '、'.join([str(x) for x in (meta.get('roots') or [])]) or '—',
    }
    # 降级项：必须可见（H-a11y / 7.1 ①）
    degs = []
    for d in (meta.get('degradations') or []):
        degs.append({
            'code': str(d.get('code') or 'DEGRADED'),
            'detail': str(d.get('detail') or ''),
            'cls': 'warn',
            'sym': '◆',
        })
    if meta.get('logDegraded'):
        degs.append({'code': 'LOG_DEGRADED', 'detail': '包内日志目录不可写，已降级到 ' + str(meta.get('logDir') or ''), 'cls': 'warn', 'sym': '◆'})
    loc = meta.get('locationDegraded')
    if loc:
        degs.append({'code': 'RUNTIME_DEGRADED', 'detail': 'runtime 目录不可写，已降级到 ' + str(meta.get('runtimeDir') or ''), 'cls': 'warn', 'sym': '◆'})
    banner['degradations'] = degs
    banner['hasDegradations'] = len(degs) > 0
    banner['degradationCount'] = _fmt_int(len(degs))

    # HTML 生成状态横幅（任务书 7.2）
    st = str((html_report or {}).get('status') or 'unknown')
    cls = {'ok': 'ok', 'skipped': 'warn', 'failed': 'danger'}.get(st, 'warn')
    icon = {'ok': '●', 'skipped': '–', 'failed': '✕'}.get(st, '?')
    banner['html'] = {
        'status': st,
        'statusText': {'ok': '已生成', 'skipped': '未生成（已跳过）', 'failed': '生成失败'}.get(st, st),
        'cls': cls,
        'icon': icon,
        'reason': str((html_report or {}).get('reason') or ''),
        'reasonDetail': str((html_report or {}).get('reasonDetail') or ''),
        'interpreter': str((html_report or {}).get('interpreter') or '—'),
        'interpreterVersion': str((html_report or {}).get('interpreterVersion') or ''),
        'engine': str((html_report or {}).get('engine') or '—'),
        'durationMs': (html_report or {}).get('durationMs'),
        'fingerprint': str((html_report or {}).get('templateFingerprint') or '—'),
        'artefact': str((html_report or {}).get('artefact') or 'report.html'),
    }
    banner['html']['warn'] = st != 'ok'
    banner['html']['durationText'] = (
        ('%s ms' % _fmt_int(banner['html']['durationMs'])) if banner['html']['durationMs'] else '—')
    return banner


def _kpis(report, plan, apply_res, html_report):
    summary = (report or {}).get('summary') or {}
    risk = summary.get('riskCounts') or {}
    total = int(summary.get('total') or 0)
    high = int(risk.get('High') or 0)
    skipped = int(summary.get('skipped') or 0)
    l2 = int(summary.get('l2Repos') or 0)
    committed = 0
    compensated = 0
    if apply_res:
        s = apply_res.get('summary') or {}
        committed = int(s.get('committed') or 0) + int(s.get('noop') or 0)
        compensated = int(s.get('compensated') or 0)
    elif plan:
        committed = int((plan.get('totals') or {}).get('actions') or 0)
    html_ok = str((html_report or {}).get('status') or '') == 'ok'

    def card(cid, label, value, unit, hint, tone, icon):
        # dataKpi：人面 KPI 的结构化锚点。验收用例 R-COVER 直接按这个键与 JSON 对账，
        # 不依赖 DOM 结构或顺序（改视觉不影响同源断言）。
        return {'id': cid, 'dataKpi': cid,
                'label': label, 'value': _fmt_int(value) if isinstance(value, int) else str(value),
                'unit': unit, 'hint': hint, 'tone': tone, 'icon': icon}

    cards = [
        card('total', '仓库总数', total, '个', '本次扫描发现并去重后的仓库', 'neutral', '▤'),
        card('high', '高危仓库', high, '个', '风险等级 High；判风险读 JSON，不读退出码', 'danger', '▲'),
        card('medium', '中危仓库', int(risk.get('Medium') or 0), '个', '风险等级 Medium', 'warn', '◆'),
        card('low', '低危仓库', int(risk.get('Low') or 0), '个', '风险等级 Low', 'ok', '●'),
        card('skipped', '跳过', skipped, '个', '无权限/损坏/.git 缺失等；明细见跳过清单', 'neutral', '–'),
        card('l2', 'L2 触发', l2, '个', '跑过深度维度的仓库数', 'info', '◑'),
        card('cleanup', '清理提交数', committed, '个', ('已执行动作（apply-result）' if apply_res else '计划动作数（尚未执行）'), 'ok', '●'),
        card('comp', '补偿数', compensated, '个', '失败后回滚成功的动作数', 'warn' if compensated else 'neutral', '↺'),
    ]
    return cards


def _risk(report):
    summary = (report or {}).get('summary') or {}
    risk = summary.get('riskCounts') or {}
    total = int(summary.get('total') or 0)
    items = []
    for key in ('High', 'Medium', 'Low', 'Unknown'):
        spec = RISK[key]
        cnt = int(risk.get(key) or 0)
        items.append({
            'key': key,
            'label': spec['label'],
            'count': cnt,
            'countText': _fmt_int(cnt),
            'pctText': '%.1f%%' % _pct(cnt, total),
            'widthPct': _width(cnt, total),
            'cls': spec['cls'],
            'sym': spec['sym'],
            'tone': spec['tone'],
            'aria': '风险等级 %s：%d 个仓库，占 %s' % (spec['label'], cnt, '%.1f%%' % _pct(cnt, total)),
        })
    maxCount = max([i['count'] for i in items] or [0])
    stack_aria = '风险等级堆叠条：' + '，'.join(['%s %d 个' % (i['label'], i['count']) for i in items])
    return {
        'stackAria': stack_aria,
        'total': total,
        'totalText': _fmt_int(total),
        'avgScore': summary.get('avgRiskScore'),
        'avgScoreText': str(summary.get('avgRiskScore') if summary.get('avgRiskScore') is not None else '—'),
        'items': items,
        'maxCount': maxCount,
        'hasAny': total > 0,
    }


def _dimension_name(report, dim_id):
    for d in ((report or {}).get('dimensionLegend') or []):
        if str(d.get('id')) == dim_id:
            return str(d.get('name') or '')
    return ''


def _dimensions(report):
    summary = (report or {}).get('summary') or {}
    cov = list(summary.get('dimensionCoverage') or [])
    legend = {str(d.get('id')): d for d in ((report or {}).get('dimensionLegend') or [])}
    items = []
    maxCovered = max([int(c.get('covered') or 0) for c in cov] or [0])
    uncovered = []
    for c in cov:
        did = str(c.get('id') or '')
        name = legend.get(did, {}).get('name') or c.get('name') or ''
        covered = int(c.get('covered') or 0)
        hits = int(c.get('hits') or 0)
        rate = _num(c.get('hitRatePct'))
        if covered == 0:
            uncovered.append({'id': did, 'name': name})
        items.append({
            'id': did,
            'name': name,
            'phase': str(c.get('phase') or ''),
            'hits': hits,
            'hitsText': _fmt_int(hits),
            'covered': covered,
            'coveredText': _fmt_int(covered),
            'rateText': ('%.1f%%' % rate) if covered else '未运行',
            'widthPct': _width(hits, covered),
            'zero': hits == 0,
            'unrun': covered == 0,
            'aria': ('维度 %s %s：命中 %d 个仓库，运行覆盖 %d 个仓库' % (did, name, hits, covered)),
        })
    return {
        'items': items,
        'count': len(items),
        'maxCovered': maxCovered,
        'uncovered': uncovered,
        'hasUncovered': len(uncovered) > 0,
        'uncoveredCount': _fmt_int(len(uncovered)),
        'coveredText': _fmt_int(len([i for i in items if not i['unrun']])),
        'totalText': _fmt_int(len(items)),
    }


def _heat(report):
    repos = list((report or {}).get('repositories') or [])
    legend = [str(d.get('id')) for d in ((report or {}).get('dimensionLegend') or [])]
    if not legend:
        legend = sorted({str(k) for r in repos for k in (r.get('dimensions') or {}).keys()})
    short = [{'id': did, 'short': did} for did in legend]

    considered = [r for r in repos if r.get('status') != 'skipped']
    considered.sort(key=lambda r: (-_num(r.get('riskScore')), str(r.get('name') or '')))
    limit = 40
    shown = considered[:limit]
    rows = []
    for r in shown:
        cells = []
        for did in legend:
            dv = (r.get('dimensions') or {}).get(did) or {}
            issues = dv.get('issues') or []
            n = len(issues)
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
            cells.append({
                'dim': did,
                'dotCls': dot_cls,
                'sym': sym,
                'count': n,
                'ara': '仓库 %s 维度 %s 命中 %d 项' % (str(r.get('name') or ''), did, n) + ('' if dv.get('ran') else '（该维度未运行）'),
            })
        spec = RISK.get(str(r.get('riskLevel') or 'Unknown'), RISK['Unknown'])
        issue_total = sum([c['count'] for c in cells])
        rows.append({
            'issueTotalText': _fmt_int(issue_total),
            'repoId': str(r.get('name') or ''),
            'repoPath': str(r.get('path') or ''),
            'riskCls': spec['cls'],
            'riskSym': spec['sym'],
            'riskLabel': spec['label'],
            'score': str(r.get('riskScore') if r.get('riskScore') is not None else '—'),
            'cells': cells,
        })
    return {
        'open': False,
        'limit': limit,
        'hasRows': len(rows) > 0,
        'rows': rows,
        'dims': short,
        'dimCount': len(short),
        'shownCount': len(rows),
        'totalCount': len(considered),
        'truncated': len(considered) > len(rows),
        'hiddenCount': max(0, len(considered) - len(rows)),
        'legend': [
            {'level': 0, 'cls': 'd0', 'sym': '·', 'label': '0 项命中'},
            {'level': 1, 'cls': 'd1', 'sym': '', 'label': '1 项'},
            {'level': 2, 'cls': 'd2', 'sym': '', 'label': '2 项'},
            {'level': 3, 'cls': 'd3', 'sym': '', 'label': '≥3 项'},
            {'level': 'n', 'cls': 'dn', 'sym': '', 'label': '维度未运行'},
        ],
    }


def _repos(report):
    rows = []
    for r in ((report or {}).get('repositories') or []):
        spec = RISK.get(str(r.get('riskLevel') or 'Unknown'), RISK['Unknown'])
        st = str(r.get('status') or 'ok')
        st_spec = STATES.get('ok' if st == 'ok' else 'skipped' if st == 'skipped' else 'failed', STATES['ok'])
        issues = []
        for it in (r.get('issues') or []):
            sev = SEVERITY.get(str(it.get('severity') or 'info').lower(), SEVERITY['info'])
            issues.append({
                'dimension': str(it.get('dimension') or ''),
                'code': str(it.get('code') or ''),
                'message': str(it.get('message') or ''),
                'severityLabel': sev['label'],
                'severityCls': sev['cls'],
                'severitySym': sev['sym'],
            })
        warns = [str(x) for x in (r.get('warnings') or [])]
        errs = [str(x) for x in (r.get('errors') or [])]
        rows.append({
            'name': str(r.get('name') or ''),
            'path': str(r.get('path') or ''),
            'pathShort': _short(r.get('path'), 72),
            'riskLabel': spec['label'],
            'riskCls': spec['cls'],
            'riskSym': spec['sym'],
            'score': _fmt_int(r.get('riskScore')) if r.get('riskScore') is not None else '—',
            'issueCount': len(issues),
            'issueCountText': _fmt_int(len(issues)),
            'issues': issues,
            'hasIssues': len(issues) > 0,
            'warnings': warns,
            'hasWarnings': len(warns) > 0,
            'errors': errs,
            'hasErrors': len(errs) > 0,
            'statusLabel': {'ok': '正常', 'partial': '部分维度失败', 'skipped': '已跳过'}.get(st, st),
            'statusCls': 'b-ok' if st == 'ok' else ('b-danger' if st == 'partial' else 'b-neutral'),
            'statusSym': '●' if st == 'ok' else ('✕' if st == 'partial' else '–'),
            'fromCache': bool(r.get('fromCache')),
            'cacheText': '缓存复用' if r.get('fromCache') else '本次实扫',
            'dimsRunText': str(r.get('dimensionsRun') or ''),
            'elapsedText': ('%s ms' % _fmt_int(r.get('elapsedMs'))) if r.get('elapsedMs') is not None else '—',
            'skipReason': str(r.get('skipReason') or ''),
        })
    rows.sort(key=lambda x: (-int(x['score'].replace(',', '')) if x['score'].replace(',', '').isdigit() else 0, x['name']))
    return {'open': False, 'rows': rows, 'count': len(rows), 'countText': _fmt_int(len(rows)),
            'hasRows': len(rows) > 0}


def _cleanup(plan_path, plan):
    if not plan:
        return {'hasPlan': False, 'open': True, 'headlineCount': '0 批 / 0 个动作', 'rejectedCount': '0'}
    totals = plan.get('totals') or {}
    policy = plan.get('policy') or {}
    enabled_ids = set([str(x) for x in (policy.get('enabled') or []) if x])
    batches = []
    for b in (plan.get('batches') or []):
        task_id = str(b.get('taskId') or '')
        tier = str(b.get('tier') or 'T1')
        tier_spec = TIER.get(tier, {'label': tier, 'cls': 'tier-1'})
        actions = []
        for a in (b.get('actions') or []):
            cmds = a.get('commands') or []
            cmds_text = ' && '.join([str(c) for c in cmds]) if cmds else '（无命令，组件内部完成）'
            before = a.get('before')
            before_text = json.dumps(before, ensure_ascii=False, sort_keys=True) if before is not None else '—'
            expected = a.get('expected')
            expected_text = json.dumps(expected, ensure_ascii=False, sort_keys=True) if expected is not None else '—'
            actions.append({
                'actionId': str(a.get('actionId') or ''),
                'repoId': str(a.get('repoId') or ''),
                'repo': str(a.get('repo') or ''),
                'commandsText': cmds_text,
                'beforeText': _short(before_text, 400),
                'expectedText': _short(expected_text, 400),
                'undoable': bool(a.get('undoable')),
                'undoableLabel': '可回滚' if a.get('undoable') else '不可回滚',
                'riskText': '%s → %s' % (str(a.get('riskBefore') or 0), str(a.get('riskAfter') or 0)),
                'requiresHuman': bool(a.get('requiresHuman')),
                'note': str(a.get('note') or ''),
            })
        batches.append({
            'taskId': task_id,
            'tier': tier,
            'tierLabel': tier_spec['label'],
            'tierCls': tier_spec['cls'],
            'summary': str(b.get('summary') or ''),
            'actionCount': int(b.get('actionCount') or len(actions)),
            'actionCountText': _fmt_int(b.get('actionCount') or len(actions)),
            'enabled': task_id in enabled_ids,
            'enabledText': '已启用' if task_id in enabled_ids else '未启用',
            'sym': '✔' if task_id in enabled_ids else '✕',
            'actions': actions,
            'hasActions': len(actions) > 0,
        })
    rejected = []
    for rj in (plan.get('rejected') or []):
        if not rj:
            continue
        rejected.append({
            'taskId': str(rj.get('taskId') or ''),
            'reason': str(rj.get('reason') or ''),
        })
    return {
        'open': True,
        'hasPlan': True,
        'headlineCount': '%d 批 / %s 个动作' % (len(batches), _fmt_int(totals.get('actions'))),
        'rejectedCount': _fmt_int(len(rejected)),
        'planFile': os.path.basename(plan_path) if plan_path else '—',
        'generatedAt': str(plan.get('generatedAt') or '—'),
        'dryRun': bool(policy.get('dryRun')),
        'dryRunText': '仅计划（未执行写操作）' if policy.get('dryRun') else '已执行',
        'tierText': '、'.join([str(x) for x in (policy.get('tiers') or [])]) or '—',
        'quarantineDir': str(policy.get('quarantineDir') or '—'),
        'retentionDays': str(policy.get('retentionDays') or '—'),
        'totals': {
            'actions': _fmt_int(totals.get('actions')),
            'undoable': _fmt_int(totals.get('undoable')),
            'manualRequired': _fmt_int(totals.get('manualRequired')),
            'byTier': ', '.join(['%s %s' % (k, _fmt_int(v)) for k, v in (totals.get('byTier') or {}).items()]),
        },
        'batchCount': len(batches),
        'batches': batches,
        'hasBatches': len(batches) > 0,
        'rejected': rejected,
        'hasRejected': len(rejected) > 0,
    }


def _apply_exit_code(res):
    s = res.get('summary') or {}
    if res.get('circuitTripped'):
        return 3, '致命（熔断）'
    if int(_num(s.get('failed'))) > 0 or int(_num(s.get('manualRequired'))) > 0 or int(_num(s.get('compensated'))) > 0:
        return 2, '部分完成'
    return 0, '全部完成'


def _apply(apply_path, res):
    if not res:
        return {'hasApply': False, 'open': True, 'summaryCount': '0 个仓库'}
    s = res.get('summary') or {}
    code, code_text = _apply_exit_code(res)
    chips = [
        {'label': '仓库', 'value': _fmt_int(s.get('repos')), 'tone': 'neutral'},
        {'label': '动作', 'value': _fmt_int(s.get('actions')), 'tone': 'neutral'},
        {'label': '已提交', 'value': _fmt_int(s.get('committed')), 'tone': 'ok'},
        {'label': '无需改动', 'value': _fmt_int(s.get('noop')), 'tone': 'ok'},
        {'label': '已补偿', 'value': _fmt_int(s.get('compensated')), 'tone': 'warn'},
        {'label': '需人工', 'value': _fmt_int(s.get('manualRequired')), 'tone': 'danger'},
        {'label': '失败', 'value': _fmt_int(s.get('failed')), 'tone': 'danger'},
        {'label': '锁冲突', 'value': _fmt_int(s.get('skipped_locked')), 'tone': 'neutral'},
        {'label': '漂移', 'value': _fmt_int(s.get('drift')), 'tone': 'danger'},
    ]
    repos = []
    for r in (res.get('repos') or []):
        state = str(r.get('state') or 'unknown')
        st_spec = STATES.get(state, {'label': state, 'cls': 'b-neutral', 'sym': '?'})
        acts = []
        for a in (r.get('actions') or []):
            astate = str(a.get('state') or 'unknown')
            a_spec = STATES.get(astate, {'label': astate, 'cls': 'b-neutral', 'sym': '?'})
            before = a.get('before')
            after = a.get('after')
            acts.append({
                'actionId': str(a.get('actionId') or ''),
                'taskId': str(a.get('taskId') or ''),
                'state': astate,
                'stateLabel': a_spec['label'],
                'stateCls': a_spec['cls'],
                'stateSym': a_spec['sym'],
                'beforeText': _short(json.dumps(before, ensure_ascii=False, sort_keys=True) if before is not None else '—', 300),
                'afterText': _short(json.dumps(after, ensure_ascii=False, sort_keys=True) if after is not None else '—', 300),
                'errorText': str((a.get('error') or {}).get('msg') or '') if isinstance(a.get('error'), dict) else '',
                'manualStepsText': '；'.join([str(x) for x in (a.get('manualSteps') or [])]),
                'hasManual': len(a.get('manualSteps') or []) > 0,
            })
        err = r.get('error')
        err_text = ''
        if isinstance(err, dict):
            err_text = '%s：%s' % (str(err.get('code') or ''), str(err.get('msg') or ''))
        restored = [str(x) for x in (r.get('restored') or [])]
        repos.append({
            'repo': str(r.get('repo') or ''),
            'repoId': str(r.get('repoId') or ''),
            'state': state,
            'stateLabel': st_spec['label'],
            'stateCls': st_spec['cls'],
            'stateSym': st_spec['sym'],
            'errorText': err_text,
            'hasError': bool(err_text),
            'restored': restored,
            'restoredText': '、'.join(restored) if restored else '无',
            'hasRestored': len(restored) > 0,
            'actions': acts,
            'hasActions': len(acts) > 0,
            'manualActions': [a for a in acts if a['state'] == 'manual_required'],
            'hasManual': any(a['state'] == 'manual_required' for a in acts),
        })
    rollback = res.get('rollback') or {}
    quarantine = res.get('quarantine') or {}
    crash = res.get('crashRecovery') or []
    return {
        'open': True,
        'summaryCount': '%d 个仓库 / %s 个动作' % (len(repos), _fmt_int(s.get('actions'))),
        'hasApply': True,
        'applyFile': os.path.basename(apply_path) if apply_path else '—',
        'runId': str(res.get('runId') or '—'),
        'startedAt': str(res.get('startedAt') or '—'),
        'finishedAt': str(res.get('finishedAt') or '—'),
        'exitCode': code,
        'exitCodeText': code_text,
        'exitCodeCls': 'b-ok' if code == 0 else ('b-danger' if code == 3 else 'b-warn'),
        'circuitTripped': bool(res.get('circuitTripped')),
        'chips': chips,
        'repos': repos,
        'repoCount': len(repos),
        'hasRepos': len(repos) > 0,
        'quarantine': {
            'dir': str(quarantine.get('dir') or '—'),
            'manifest': str(quarantine.get('manifest') or '—'),
            'retentionDays': str(quarantine.get('retentionDays') or '—'),
        },
        'rollback': {
            'script': str(rollback.get('script') or '—'),
            'scriptPath': str(rollback.get('scriptPath') or ''),
            'actionCount': _fmt_int(len(rollback.get('actions') or [])),
        },
        'crash': [str(x) for x in crash],
        'hasCrash': len(crash) > 0,
    }


# ---------------------------------------------------------------------------
# 日志面板：解析 → 级别分组 → 体积裁剪（任务书 7.2）
# ---------------------------------------------------------------------------
def _logs(report_dir, max_lines, log_disabled):
    if log_disabled:
        return {'open': False, 'hasLogs': False, 'notWritten': True, 'files': [], 'groups': [],
                'levelCounts': [], 'totalLines': 0, 'omittedCount': 0, 'shownCount': 0,
                'filesText': '', 'fileCount': 0, 'truncated': False}
    files = []
    for p in sorted(glob.glob(os.path.join(report_dir, '*.log'))):
        files.append(p)
    entries = []
    for p in files:
        base = os.path.basename(p)
        source = '审计'
        if base.startswith('apply') or base.startswith('error'):
            source = '清理'
        elif base.startswith('plan'):
            source = '计划'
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
                if lvl not in LOG_LEVELS:
                    lvl = 'Info'
                entries.append({
                    'time': m.group('time'),
                    'level': lvl,
                    'scope': m.group('scope'),
                    'message': m.group('msg'),
                    'source': source,
                    'file': base,
                })
            else:
                entries.append({'time': '', 'level': 'Info', 'scope': '-', 'message': line,
                                'source': source, 'file': base})
    total = len(entries)
    omitted = 0
    if max_lines and total > max_lines:
        # 任务书 7.2：默认保留首 200 + 末 800；-max-log-lines 小于 1000 时按硬上限收缩，
        # 保证"页面呈现的行数"永不超过调用方给的预算。
        head_n = min(200, max_lines)
        tail_n = min(800, max(0, max_lines - head_n))
        tail = entries[-tail_n:] if tail_n else []
        omitted = total - head_n - len(tail)
        kept = entries[:head_n] + tail
        entries = kept
    # 级别分组 + 组内按时间排序（保持输入顺序 = 时间序）
    groups = []
    counts = []
    for lvl in ('Fatal', 'Error', 'Warn', 'Info', 'Debug'):
        spec = LOG_LEVELS[lvl]
        items = [e for e in entries if e['level'] == lvl]
        counts.append({'level': lvl, 'count': len(items), 'countText': _fmt_int(len(items)),
                       'cls': spec['cls'], 'icon': spec['icon']})
        for e in items:
            e['levelCls'] = spec['cls']
            e['levelIcon'] = spec['icon']
            e['levelLabel'] = lvl
        groups.append({
            'level': lvl,
            'levelLabel': lvl,
            'levelCls': spec['cls'],
            'icon': spec['icon'],
            'count': len(items),
            'countText': _fmt_int(len(items)),
            'defaultOpen': lvl in ('Fatal', 'Error', 'Warn'),
            'hasEntries': len(items) > 0,
            'entries': items,
        })
    names = [os.path.basename(p) for p in files]
    return {
        'open': False,
        'hasLogs': len(entries) > 0,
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
    }


def _skipped(report, skipped_doc):
    items = []
    reasons = {}
    src = (skipped_doc or {}).get('skipped')
    if src is None and report:
        src = report.get('skipped')
    for s in (src or []):
        reason = str(s.get('reason') or '(未说明)')
        reasons[reason] = reasons.get(reason, 0) + 1
        items.append({'path': str(s.get('path') or ''), 'reason': reason, 'kind': str(s.get('kind') or '')})
    summary = (report or {}).get('summary') or {}
    reason_list = [{'reason': str(x.get('reason') or '(未说明)'), 'count': _fmt_int(x.get('count'))}
                   for x in (summary.get('skippedReasons') or [])]
    if not reason_list:
        reason_list = [{'reason': k, 'count': _fmt_int(v)} for k, v in sorted(reasons.items(), key=lambda kv: -kv[1])]
    return {'open': False, 'count': len(items), 'countText': _fmt_int(len(items)), 'items': items,
            'hasItems': len(items) > 0, 'reasons': reason_list, 'hasReasons': len(reason_list) > 0}


def _errors(report, html_report):
    """错误面板必须给「发生了什么 + 建议动作」（任务书 7.2 / A9）。"""
    items = []
    meta = (report or {}).get('meta') or {}
    for d in (meta.get('degradations') or []):
        items.append({
            'title': '环境降级：' + str(d.get('code') or ''),
            'detail': str(d.get('detail') or ''),
            'suggestion': '按上文修好对应能力后重跑；报告本身仍有效。',
            'cls': 'warn',
            'sym': '◆',
        })
    if report:
        for r in (report.get('repositories') or []):
            if str(r.get('status')) == 'partial':
                items.append({
                    'title': '仓库部分维度失败：' + str(r.get('name') or ''),
                    'detail': '；'.join([str(x) for x in (r.get('errors') or [])]) or str(r.get('skipReason') or ''),
                    'suggestion': '检查该仓库的权限与 .git 完整性；必要时单独跑 git fsck / git status 定位。',
                    'cls': 'danger',
                    'sym': '✕',
                })
    st = str((html_report or {}).get('status') or '')
    if st in ('skipped', 'failed'):
        reason = str((html_report or {}).get('reason') or '')
        hint = {
            'no-interpreter': '安装 Python 3（或传 -Python 指定解释器）后重跑即可生成 HTML；纯 JSON 模式是受支持形态。',
            'store-stub': 'Windows 应用商店的 python.exe 是占位存根，不执行代码；请安装真实 Python 3 或传 -Python 指定。',
            'script-missing': 'render_report.py 缺失：检查 skill 包是否完整，重新安装 skill。',
            'template-missing': 'templates/ 缺失：检查 skill 包是否完整，或用 --check 校验模板契约。',
            'render-error': '查看日志中的渲染错误；模板疑似被改坏，先跑 render_report.py --check。',
            'render-timeout': '模板可能死循环：检查 partial 递归，或增大超时后重跑。',
            'user-disabled': '本次显式传了 -NoHtml；需要人面报告时去掉该开关。',
        }.get(reason, '查看日志与 meta.htmlReport.reason；修复后重跑。')
        items.append({
            'title': 'HTML 人面报告未生成（%s）' % (reason or st),
            'detail': str((html_report or {}).get('reasonDetail') or ('status=' + st)),
            'suggestion': hint,
            'cls': 'warn' if st == 'skipped' else 'danger',
            'sym': '✕' if st == 'failed' else '–',
        })
    if (report or {}).get('meta', {}).get('discovery', {}).get('truncated'):
        items.append({
            'title': '发现阶段被截断',
            'detail': '达到 MaxScanDirs 上限，报告不完整。',
            'suggestion': '缩小 -ScanPath 范围或提高 -MaxScanDirs 后重跑。',
            'cls': 'warn', 'sym': '◆',
        })
    return {'open': len(items) > 0, 'items': items, 'count': len(items), 'countText': _fmt_int(len(items)),
            'hasErrors': len(items) > 0}


# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------
def build(report_dir, max_log_lines=2000):
    """报告目录 → 视图模型字典。任何输入缺失都只是该面板显示"未执行"，不致命。"""
    report_dir = os.path.abspath(report_dir)
    names = sorted(os.listdir(report_dir)) if os.path.isdir(report_dir) else []
    report_path = os.path.join(report_dir, 'report.json')
    skipped_path = os.path.join(report_dir, 'skipped.json')
    report = None
    report_error = None
    if os.path.isfile(report_path):
        try:
            report = _read_json(report_path)
        except Exception as exc:  # noqa: BLE001 - 输入损坏也要出报告
            report_error = str(exc)
    skipped_doc = None
    if os.path.isfile(skipped_path):
        try:
            skipped_doc = _read_json(skipped_path)
        except Exception:
            skipped_doc = None
    plan_path = _latest(report_dir, 'plan-*.json')
    plan = None
    if plan_path:
        try:
            plan = _read_json(plan_path)
        except Exception:
            plan = None
    apply_path = _latest(report_dir, 'apply-result-*.json')
    apply_res = None
    if apply_path:
        try:
            apply_res = _read_json(apply_path)
        except Exception:
            apply_res = None

    meta = (report or {}).get('meta') or {}
    html_report = meta.get('htmlReport')
    log_disabled = bool(meta.get('logDisabled')) or not any(n.endswith('.log') for n in names)

    vm = {}
    vm['generatedAt'] = str(meta.get('generatedAt') or time.strftime('%Y-%m-%dT%H:%M:%S'))
    roots = [str(x) for x in (meta.get('roots') or [])]
    vm['pageTitle'] = 'Git 仓库健康诊断 · %s · %s' % ('、'.join(roots) or '全盘', vm['generatedAt'])
    vm['scriptVersion'] = str(meta.get('scriptVersion') or '—')
    vm['schemaVersion'] = str(meta.get('schemaVersion') or '—')
    vm['reportDir'] = str(meta.get('reportDir') or report_dir)
    vm['hasReport'] = report is not None
    vm['reportError'] = str(report_error or '')
    vm['hasReportError'] = report_error is not None
    vm['banner'] = _banner(report, html_report, skipped_doc)
    vm['kpis'] = _kpis(report, plan, apply_res, html_report)
    vm['risk'] = _risk(report)
    vm['dimensions'] = _dimensions(report)
    vm['heatmap'] = _heat(report)
    vm['repos'] = _repos(report)
    vm['cleanup'] = _cleanup(plan_path, plan)
    vm['apply'] = _apply(apply_path, apply_res)
    vm['logs'] = _logs(report_dir, max_log_lines, log_disabled)
    vm['skipped'] = _skipped(report, skipped_doc)
    vm['errors'] = _errors(report, html_report)
    summary = (report or {}).get('summary') or {}
    vm['footer'] = {
        'fingerprint': str((html_report or {}).get('templateFingerprint') or '—'),
        'exitCode': str(meta.get('exitCode') if meta.get('exitCode') is not None else '—'),
        'exitCodeReason': str(meta.get('exitCodeReason') or '—'),
        'generatedAt': vm['generatedAt'],
        'scriptVersion': vm['scriptVersion'],
        'schemaVersion': vm['schemaVersion'],
        'artefact': 'report.html',
        'kpiNote': 'KPI 数字直接取自 %s，与机器面逐项一致（R-COVER）。' % os.path.basename(report_path),
        'legend': [
            {'label': '高危', 'cls': 'b-danger', 'sym': '▲'},
            {'label': '中危', 'cls': 'b-warn', 'sym': '◆'},
            {'label': '低危/通过', 'cls': 'b-ok', 'sym': '●'},
            {'label': '跳过', 'cls': 'b-neutral', 'sym': '–'},
            {'label': '信息', 'cls': 'b-info', 'sym': 'ℹ'},
        ],
    }
    vm['totals'] = {
        'total': _fmt_int(summary.get('total')),
        'high': _fmt_int((summary.get('riskCounts') or {}).get('High')),
    }
    return vm
