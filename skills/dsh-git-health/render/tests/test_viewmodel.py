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

    def test_kpis_match_json(self):
        vm = viewmodel.build(self.dir)
        by_id = {k['id']: k for k in vm['kpis']}
        self.assertEqual(by_id['total']['value'], '4')
        self.assertEqual(by_id['high']['value'], '1')
        self.assertEqual(by_id['skipped']['value'], '1')
        self.assertEqual(by_id['l2']['value'], '2')
        self.assertEqual(by_id['cleanup']['value'], '2')  # committed + noop

    def test_dimensions_all_twenty_four(self):
        vm = viewmodel.build(self.dir)
        self.assertEqual(len(vm['dimensions']['items']), 24)
        self.assertEqual(vm['dimensions']['uncoveredCount'], '2')
        for it in vm['dimensions']['items']:
            self.assertTrue(it['aria'])

    def test_heatmap_bounds_and_aria(self):
        vm = viewmodel.build(self.dir)
        self.assertLessEqual(vm['heatmap']['shownCount'], 60)
        self.assertEqual(vm['heatmap']['totalCount'], 3)
        for row in vm['heatmap']['rows']:
            self.assertEqual(len(row['cells']), 24)
            for c in row['cells']:
                self.assertIn('命中', c['ara'])

    def test_badges_triple_encoded(self):
        vm = viewmodel.build(self.dir)
        for row in vm['repos']['rows']:
            self.assertTrue(row['riskLabel'] and row['riskSym'])
            self.assertTrue(row['statusLabel'] and row['statusSym'])
        for item in vm['apply']['repos'][0]['actions']:
            self.assertTrue(item['stateLabel'] and item['stateSym'])

    def test_cleanup_view(self):
        vm = viewmodel.build(self.dir)
        self.assertTrue(vm['cleanup']['hasPlan'])
        self.assertEqual(vm['cleanup']['rejectedCount'], '1')
        batch = vm['cleanup']['batches'][0]
        self.assertTrue(batch['enabled'])
        self.assertEqual(batch['actions'][0]['undoableLabel'], '可回滚')

    def test_apply_exit_code_partial(self):
        vm = viewmodel.build(self.dir)
        self.assertTrue(vm['apply']['hasApply'])
        self.assertEqual(vm['apply']['exitCode'], 2)
        acts = [a for r in vm['apply']['repos'] for a in r['actions']]
        self.assertIn('manual_required', [a['state'] for a in acts])

    def test_logs_truncation(self):
        vm = viewmodel.build(self.dir, max_log_lines=25)
        logs = vm['logs']
        self.assertTrue(logs['hasLogs'])
        self.assertTrue(logs['truncated'])
        self.assertEqual(logs['shownCount'], 25)
        self.assertGreater(logs['omittedCount'], 0)
        # 硬上限：呈现行数不超过预算
        self.assertEqual(sum(g['count'] for g in logs['groups']), 25)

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
        self.assertIn('该阶段未执行', html)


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
            with open(os.path.join(alt, 'partials', 'header.tpl'), 'w', encoding='utf-8') as fh:
                fh.write('<header class="banner"><h1>替换过的模板</h1></header>')
            eng = TemplateEngine(alt).load_all()
            vm = viewmodel.build(write_fixture(os.path.join(tmp, 'r')))
            vm['themeCss'] = render_report._build_css(alt)
            html = eng.render('report', vm)
            self.assertIn('替换过的模板', html)
            self.assertNotIn('Git 仓库健康诊断报告', html)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == '__main__':
    unittest.main()
