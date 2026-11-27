#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""视图模型层与整页渲染的契约测试（任务书 11.3 E-5、11.4 R-NOWORK/H5）。

运行：python -m unittest discover -s render/tests -v
"""
import json
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
RENDER = os.path.dirname(HERE)
sys.path.insert(0, RENDER)

import viewmodel  # noqa: E402
import render_report  # noqa: E402
from template_engine import TemplateEngine  # noqa: E402

DIMS = ['D%s' % i for i in range(1, 25)]


def make_dim(ran=True, issues=0):
    return {
        'id': 'x', 'name': 'x', 'phase': 'L1', 'ran': ran,
        'fields': {}, 'issues': [{'code': 'C', 'severity': 'info', 'dimension': 'D1', 'message': 'm'}] * issues,
    }


def write_fixture(root, with_plan=True, with_apply=True, log_lines=40):
    os.makedirs(root, exist_ok=True)

    repos = []
    for idx, (name, level, score, status) in enumerate([
        ('repo-alpha', 'High', 88, 'ok'),
        ('repo-beta', 'Medium', 44, 'partial'),
        ('repo-<script>alert(1)</script>-中文', 'Low', 9, 'ok'),
        ('repo-skipped', 'Unknown', 0, 'skipped'),
    ]):
        dims = {}
        for i, d in enumerate(DIMS):
            ran = not (i == 5 or i == 20)
            dims[d] = make_dim(ran=ran, issues=(1 if (i % 7 == 0 and ran) else 0))
        repos.append({
            'path': 'C:\\work\\' + name, 'name': name, 'gitDir': 'x', 'repoKind': 'Normal',
            'riskLevel': level, 'riskScore': score, 'dimensionsRun': 'L1+L2',
            'dimensionsRunIds': DIMS, 'status': status, 'skipped': status == 'skipped',
            'skipReason': 'AccessDenied' if status == 'skipped' else None,
            'fromCache': idx == 0, 'elapsedMs': 120 + idx, 'dimTotal': 24, 'dimFailCount': 1 if status == 'partial' else 0,
            'issues': [{'code': 'SECRET', 'severity': 'high', 'dimension': 'D1', 'message': '命中 <script> & "x"'}],
            'warnings': [], 'errors': ['git log 超时'] if status == 'partial' else [],
            'dimensions': dims, 'fields': {},
        })

    coverage = []
    for i, d in enumerate(DIMS):
        cov = 0 if i in (5, 20) else 3
        coverage.append({'id': d, 'name': '维度%s' % d, 'phase': 'L1', 'covered': cov,
                         'hits': 0 if cov == 0 else i % 4,
                         'hitRatePct': 0.0 if cov == 0 else 33.3})
    report = {
        'meta': {
            'schemaVersion': '1.0', 'scriptVersion': '2.0.0', 'generatedAt': '2026-11-27T00:00:00',
            'elapsedSec': 12.3, 'runtime': {'psVersion': '7.7.0', 'isPwsh': True, 'longPaths': True, 'encoding': 'utf8BOM'},
            'git': {'version': 'git version 2.56.0', 'major': 2, 'minor': 56, 'noOptionalLocks': True},
            'network': {'remoteCheckEnabled': False}, 'roots': ['C:\\work'],
            'concurrency': 4, 'dimensionsRun': 'L1+L2', 'logDegraded': False,
            'discovery': {'truncated': False, 'scannedDirs': 10, 'maxScanDirs': 300000},
            'degradations': [{'code': 'REMOTE_CHECK_OFF', 'detail': 'D19 默认关闭'}],
            'outDir': root, 'reportDir': root, 'exitCode': 0, 'exitCodeReason': 'ok',
            'htmlReport': {'status': 'ok', 'reason': None, 'interpreter': 'python',
                           'interpreterVersion': '3.13.13', 'engine': 'builtin-mustache',
                           'durationMs': 220, 'templateFingerprint': 'abc123abc123', 'artefact': 'report.html'},
        },
        'summary': {
            'total': 4, 'diagnosed': 3, 'skipped': 1, 'failedCount': 1,
            'riskCounts': {'High': 1, 'Medium': 1, 'Low': 1, 'Unknown': 1},
            'avgRiskScore': 35.2, 'fromCache': 1, 'l2Repos': 2,
            'skippedReasons': [{'reason': 'AccessDenied', 'count': 1}],
            'dimensionCoverage': coverage,
        },
        'repositories': repos,
        'dimensionLegend': [{'id': d, 'name': '维度%s' % d, 'level': 'L1', 'badWhen': 'x'} for d in DIMS],
        'skipped': [{'path': 'C:\\work\\repo-skipped', 'reason': 'AccessDenied', 'kind': 'Normal'}],
    }
    with open(os.path.join(root, 'report.json'), 'w', encoding='utf-8') as fh:
        json.dump(report, fh, ensure_ascii=False)
    with open(os.path.join(root, 'skipped.json'), 'w', encoding='utf-8') as fh:
        json.dump({'total': 1, 'skipped': report['skipped']}, fh, ensure_ascii=False)

    if with_plan:
        plan = {
            'schemaVersion': '1.0', 'generatedAt': '2026-11-27T00:01:00', 'toolVersion': '2.0.0',
            'sourceResults': 'report.json',
            'policy': {'tiers': ['T1T2'], 'enabled': ['PruneGoneRefs', 'IndexLockRemove'],
                       'excluded': ['GcUnreachable'], 'dryRun': False,
                       'quarantineDir': 'C:\\q', 'retentionDays': 14, 'minIndexLockAgeMin': 60},
            'batches': [{
                'taskId': 'IndexLockRemove', 'tier': 'T2', 'summary': '移除陈旧 index.lock',
                'actionCount': 1,
                'actions': [{'actionId': 'IndexLockRemove-0001', 'repo': 'C:\\work\\repo-beta',
                             'repoId': 'repo-beta', 'taskId': 'IndexLockRemove', 'tier': 'T2',
                             'commands': ['git status'], 'before': {'lock': True}, 'expected': {'lock': False},
                             'undoable': True, 'note': '', 'riskBefore': 50, 'riskAfter': 10,
                             'requiresHuman': False}],
            }],
            'rejected': [{'taskId': 'GcUnreachable', 'reason': 'tier T3 未在本次 -Tier T1T2 策略内'}],
            'totals': {'actions': 1, 'byTier': {'T1': 0, 'T2': 1, 'T3': 0}, 'byRepo': {}, 'undoable': 1, 'manualRequired': 0},
        }
        with open(os.path.join(root, 'plan-20261127-000100.json'), 'w', encoding='utf-8') as fh:
            json.dump(plan, fh, ensure_ascii=False)

    if with_apply:
        apply_res = {
            'schemaVersion': '1.0', 'runId': '20261127-000100', 'toolVersion': '2.0.0',
            'planDigest': 'd', 'startedAt': '2026-11-27T00:01:30', 'finishedAt': '2026-11-27T00:01:40',
            'circuitTripped': False, 'crashRecovery': [],
            'summary': {'repos': 2, 'actions': 3, 'committed': 1, 'noop': 1, 'skipped_locked': 0,
                        'skipped_capability': 0, 'drift': 0, 'compensated': 1, 'manualRequired': 1, 'failed': 0},
            'repos': [{
                'repo': 'C:\\work\\repo-beta', 'repoId': 'repo-beta', 'state': 'compensated',
                'restored': ['IndexLockRemove-0001'], 'error': {'code': 'GIT_FAIL', 'msg': '模拟失败'},
                'actions': [
                    {'actionId': 'IndexLockRemove-0001', 'taskId': 'IndexLockRemove', 'state': 'compensated',
                     'before': {'lock': True}, 'after': {'lock': False}, 'commands': [], 'undoCommands': [],
                     'error': None, 'manualSteps': []},
                    {'actionId': 'QuarantineHooks-0002', 'taskId': 'QuarantineHooks', 'state': 'manual_required',
                     'before': {}, 'after': None, 'commands': [], 'undoCommands': [],
                     'error': {'code': 'EACCES', 'msg': '拒绝访问'}, 'manualSteps': ['手工恢复 hooks/pre-commit']},
                ],
            }],
            'rollback': {'script': 'rollback-20261127-000100.ps1', 'actions': ['IndexLockRemove-0001']},
            'quarantine': {'dir': 'C:\\q\\20261127-000100', 'manifest': 'C:\\q\\manifest.json', 'retentionDays': 14},
        }
        with open(os.path.join(root, 'apply-result-20261127-000100.json'), 'w', encoding='utf-8') as fh:
            json.dump(apply_res, fh, ensure_ascii=False)

    lines = []
    for i in range(log_lines):
        lvl = ['Info', 'Warn', 'Error', 'Debug', 'Fatal'][i % 5]
        lines.append('2026-11-27T00:00:%02d+08:00 [%s] [txn] 第 %d 行 <script> & 中文' % (i % 60, lvl, i))
    with open(os.path.join(root, 'plan-20261127-000100.log'), 'w', encoding='utf-8') as fh:
        fh.write('\n'.join(lines) + '\n')
    with open(os.path.join(root, 'apply-20261127-000100.log'), 'w', encoding='utf-8') as fh:
        fh.write('2026-11-27T00:01:30+08:00 [Info] [txn] RUN_START\n')
    return root


class ViewModelCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix='gh-vm-')
        cls.dir = write_fixture(os.path.join(cls.tmp, 'report'))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_digest_cards_match_json(self):
        vm = viewmodel.build(self.dir)
        by_id = {k['id']: k for k in vm['digest']['cards']}
        self.assertEqual(by_id['total']['value'], '4')
        self.assertEqual(by_id['high']['value'], '1')
        self.assertEqual(by_id['medium']['value'], '1')
        self.assertEqual(by_id['low']['value'], '1')
        self.assertEqual(by_id['skipped']['value'], '1')
        # 需你处理 = 待办条数（含失败与检查不全），必须与待办区自洽
        self.assertEqual(by_id['manual']['value'], str(vm['digest']['todoCount']))
        # 数字卡 ≤6（规范 C-1）
        self.assertLessEqual(len(vm['digest']['cards']), 6)

    def test_verdict_is_sentence(self):
        vm = viewmodel.build(self.dir)
        v = vm['digest']['verdict']
        self.assertTrue(v.endswith('。'))
        self.assertLessEqual(len(v), 60)
        self.assertIn(vm['digest']['verdictTone'], ('ok', 'warn', 'danger'))

    def test_dimension_bars(self):
        vm = viewmodel.build(self.dir)
        bars = vm['dimBars']['bars']
        self.assertGreater(len(bars), 0)
        # 只画命中 > 0 的维度（规范 第 3 部分映射表）
        for b in bars:
            self.assertTrue(b['widthPct'] > 0)
            self.assertIn('命中', b['aria'])
        # 条长 = 命中/检查（真实占比），不能全归一化成满格
        widths = [b['widthPct'] for b in bars]
        self.assertGreater(max(widths), min(widths))
        # 未命中维度折成一行摘要
        self.assertGreaterEqual(vm['dimBars']['zeroCount'], 1)

    def test_dimensions_sr_rows_cover_chart(self):
        vm = viewmodel.build(self.dir)
        bars = vm['dimBars']
        # 无障碍替代表必须覆盖图形里的每一条，并补上未命中/未运行的汇总行
        self.assertEqual(len(bars['srRows']), len(bars['bars']) + 1 + (1 if bars['hasUnrun'] else 0))
        # 每条条形都在替代表里有同名行
        bar_labels = {b['name'] for b in bars['bars']}
        sr_labels = ' '.join(r['label'] for r in bars['srRows'])
        for name in bar_labels:
            self.assertIn(name, sr_labels)

    def test_repo_problem_bars(self):
        vm = viewmodel.build(self.dir)
        hm = vm['heatmap']
        # 规范 HC-A6：热力矩阵与"仓库问题数条形"只取其一，这里是条形
        self.assertTrue(hm['hasBars'])
        for b in hm['bars']:
            self.assertGreater(b['widthPct'], 0)
            self.assertIn('问题', b['aria'])
        # 排序：问题多的在前
        counts = [int(b['label'].split()[0]) for b in hm['bars']]
        self.assertEqual(counts, sorted(counts, reverse=True))
        self.assertTrue(hm['summaryLine'])

    def test_badges_triple_encoded(self):
        vm = viewmodel.build(self.dir)
        for row in vm['repos']['rows']:
            self.assertTrue(row['riskLabel'] and row['riskSym'])
            self.assertTrue(row['statusLabel'] and row['statusSym'])
        for item in vm['apply']['flatActions']:
            self.assertTrue(item['stateLabel'] and item['stateSym'])

    def test_donuts_within_five_sectors(self):
        vm = viewmodel.build(self.dir)
        # 风险构成：4 类风险里只画非零项，且 ≤5 扇区
        self.assertLessEqual(len(vm['riskDonut']['items']), 5)
        self.assertIn('conic-gradient', vm['riskDonut']['donutStyle'])
        # 执行结果：三态
        self.assertLessEqual(len(vm['applyDonut']['items']), 5)
        # 每个图形都有 purpose 与无障碍替代表
        for key in ('riskDonut', 'dimBars', 'applyDonut'):
            item = vm[key]
            if key == 'dimBars':
                self.assertTrue(item['purpose'])
                self.assertTrue(item['srRows'])
            else:
                self.assertTrue(item['purpose'])
                self.assertTrue(item['srRows'])

    def test_cleanup_view(self):
        vm = viewmodel.build(self.dir)
        c = vm['cleanup']
        self.assertTrue(c['hasPlan'])
        self.assertEqual(c['rejectedText'], '1')
        # 单表呈现：所有批次动作汇总
        self.assertEqual(c['actionRows'], len(c['actions']))
        self.assertTrue(c['actions'][0]['actionText'])
        # 人面不出现任务编号与命令原文（HC-W4 / HC-W6）
        self.assertNotIn('IndexLockRemove', c['actions'][0]['actionText'])
        self.assertNotIn('git ', str(c['actions']))
        self.assertEqual(c['actions'][0]['undoableLabel'], '可回滚')

    def test_apply_exit_code_partial(self):
        vm = viewmodel.build(self.dir)
        self.assertTrue(vm['apply']['hasApply'])
        self.assertEqual(vm['apply']['exitCode'], 2)
        labels = [a['stateLabel'] for a in vm['apply']['flatActions']]
        self.assertIn('需人工处理', labels)
        # 人面不出现状态机英文标识（HC-W4）
        for a in vm['apply']['flatActions']:
            self.assertNotIn('_', a['stateLabel'])
        # 需人工项必须在待办里（HC-B2 不折叠）
        self.assertTrue(any('需人工处理' == t['badgeLabel'] for t in vm['digest']['todo']))

    def test_logs_truncation(self):
        vm = viewmodel.build(self.dir, max_log_lines=25)
        logs = vm['logs']
        self.assertTrue(logs['hasLogs'])
        self.assertTrue(logs['truncated'])
        self.assertEqual(logs['shownCount'], 25)
        self.assertGreater(logs['omittedCount'], 0)

    def test_logs_aggregated(self):
        vm = viewmodel.build(self.dir)
        logs = vm['logs']
        # HC-L2：同类异常必须合并（唯一条目数 / 总条目数 ≤ 0.3）
        self.assertLessEqual(logs['uniqueRatio'], 0.3)
        self.assertTrue(logs['hasAggregates'])
        for a in logs['aggregates']:
            self.assertTrue(a['countText'])
            self.assertTrue(a['message'])
            self.assertNotIn('C:\\', a['message'])   # 路径不进人面
        # HC-L1：级别分段条
        self.assertTrue(vm['logBar']['hasBar'])
        self.assertTrue(vm['logBar']['segments'])
        self.assertGreaterEqual(len(vm['logBar']['srRows']), 1)

    def test_logs_no_truncation_when_small(self):
        vm = viewmodel.build(self.dir, max_log_lines=2000)
        self.assertFalse(vm['logs']['truncated'])

    def test_missing_inputs_do_not_crash(self):
        empty = os.path.join(self.tmp, 'empty')
        os.makedirs(empty, exist_ok=True)
        vm = viewmodel.build(empty)
        self.assertFalse(vm['hasReport'])
        self.assertFalse(vm['cleanup']['hasPlan'])
        self.assertFalse(vm['apply']['hasApply'])
        # 空态合并进摘要带，不单独成折叠区（HC-B5）
        self.assertFalse(vm['skipped']['hasItems'])
        self.assertFalse(vm['errors']['hasErrors'])
        self.assertTrue(vm['digest']['verdict'])

    # ---- 整页渲染 ----
    def test_render_full_page(self):
        out = os.path.join(self.tmp, 'out.html')
        render_report.render(self.dir, out, os.path.join(RENDER, 'templates'), 2000)
        with open(out, encoding='utf-8') as fh:
            html = fh.read()
        self.assertTrue(html.lstrip().startswith('<!DOCTYPE html>'))
        self.assertNotIn('{{', html)
        self.assertNotIn('{{{', html)
        # 用户可控内容必须转义（H5）
        self.assertIn('&lt;script&gt;alert(1)&lt;/script&gt;', html)
        self.assertNotIn('<script>alert(1)</script>', html)
        # 结论先行：摘要带在第一个 details 之前
        self.assertLess(html.index('class="digest"'), html.index('<details'))
        # 图形优先：环形 + 条形 + 分段条都在
        for marker in ('class="donut"', 'class="barchart"', 'class="levelbar"'):
            self.assertIn(marker, html)
        # 无障碍替代：每个图形配同源表
        self.assertGreaterEqual(html.count('class="sr-only"'), 3)
        # 零外部请求（R-NOWORK）
        for bad in ('src="http', "src='http", 'href="http', "@import", 'url(http'):
            self.assertNotIn(bad, html)
        # 打印与主题（H-a11y-4 / H-a11y-8）
        self.assertIn('@media print', html)
        self.assertIn('prefers-color-scheme', html)
        self.assertIn('data-theme', html)
        # 无 JS 依赖
        self.assertNotIn('<script', html)

    def test_render_idempotent(self):
        out1 = os.path.join(self.tmp, 'a.html')
        out2 = os.path.join(self.tmp, 'b.html')
        fp1 = render_report.render(self.dir, out1, os.path.join(RENDER, 'templates'), 2000)
        fp2 = render_report.render(self.dir, out2, os.path.join(RENDER, 'templates'), 2000)
        self.assertEqual(fp1, fp2)
        with open(out1, 'rb') as f1, open(out2, 'rb') as f2:
            self.assertEqual(f1.read(), f2.read())

    def test_render_missing_apply_is_ok(self):
        d = write_fixture(os.path.join(self.tmp, 'audit-only'), with_plan=False, with_apply=False)
        out = os.path.join(self.tmp, 'audit-only.html')
        render_report.render(d, out, os.path.join(RENDER, 'templates'), 2000)
        with open(out, encoding='utf-8') as fh:
            html = fh.read()
        # 没有 apply 时显示"本次没有执行清理"，不再出现"该阶段未执行"这种契约话术
        self.assertIn('本次没有执行清理', html)


class TemplateDirCase(unittest.TestCase):
    """模板目录的静态契约（T-NO-RAW-HEX / T-TEMPLATE-ONLY）。"""

    def setUp(self):
        self.tpl = os.path.join(RENDER, 'templates')

    def test_no_raw_hex_outside_token_lines(self):
        import re
        hex_re = re.compile(r'#[0-9a-fA-F]{3,8}\b')
        offenders = []
        for root, _d, files in os.walk(self.tpl):
            for fn in files:
                if not (fn.endswith('.css') or fn.endswith('.tpl')):
                    continue
                path = os.path.join(root, fn)
                with open(path, encoding='utf-8') as fh:
                    for no, line in enumerate(fh, 1):
                        if hex_re.search(line) and not re.match(r'\s*--[A-Za-z0-9-]+\s*:', line):
                            offenders.append('%s:%d %s' % (fn, no, line.strip()))
        self.assertEqual(offenders, [])

    def test_template_only_swap(self):
        """只替换模板目录即可改变结构，业务代码零 diff（S-3）。"""
        tmp = tempfile.mkdtemp(prefix='gh-swap-')
        try:
            alt = os.path.join(tmp, 'templates')
            shutil.copytree(self.tpl, alt)
            with open(os.path.join(alt, 'partials', 'digest.tpl'), 'w', encoding='utf-8') as fh:
                fh.write('<header class="digest"><h1>替换过的模板</h1></header>')
            eng = TemplateEngine(alt).load_all()
            vm = viewmodel.build(write_fixture(os.path.join(tmp, 'r')))
            vm['themeCss'] = render_report._build_css(alt)
            html = eng.render('report', vm)
            self.assertIn('替换过的模板', html)
            # 骨架与其余 partial 未改动，图形区块仍在
            self.assertIn('class="donut"', html)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == '__main__':
    unittest.main()
