#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Mustache 子集引擎的契约测试（任务书 11.3 E-1..E-7）。

运行：python -m unittest discover -s render/tests -v
"""
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

from template_engine import TemplateEngine, TemplateError  # noqa: E402


def write_templates(root, files):
    for rel, body in files.items():
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8') as fh:
            fh.write(body)


class EngineCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix='gh-tpl-')
        self.tpl = os.path.join(self.tmp, 'templates')
        os.makedirs(self.tpl, exist_ok=True)
        write_templates(self.tpl, {
            'report.tpl': '{{> body}}',
            'partials/body.tpl': '',
        })

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def engine(self, files):
        write_templates(self.tpl, files)
        return TemplateEngine(self.tpl).load_all()

    def render(self, files, ctx):
        return self.engine(files).render('report', ctx)

    # ---- E-1 转义 ----
    def test_escape_all_five(self):
        eng = self.engine({'report.tpl': '{{x}}', 'partials/body.tpl': ''})
        out = eng.render('report', {'x': '<script>&"\'</script>'})
        self.assertNotIn('<script>', out)
        for raw, esc in [('&', '&amp;'), ('<', '&lt;'), ('>', '&gt;'), ('"', '&quot;'), ("'", '&#x27;')]:
            self.assertIn(esc, out)

    def test_raw_triple_only_for_renderer_fragments(self):
        eng = self.engine({'report.tpl': '{{{x}}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'x': '<style>a{}</style>'}), '<style>a{}</style>')

    # ---- E-2 区块 ----
    def test_section_list(self):
        eng = self.engine({'report.tpl': '{{#items}}[{{v}}]{{/items}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'items': [{'v': 1}, {'v': 2}]}), '[1][2]')

    def test_section_falsy_skipped(self):
        for val in (None, False, [], ''):
            eng = self.engine({'report.tpl': 'A{{#s}}X{{/s}}B', 'partials/body.tpl': ''})
            self.assertEqual(eng.render('report', {'s': val}), 'AB', repr(val))

    def test_inverted_fallback(self):
        eng = self.engine({'report.tpl': '{{^s}}空{{/s}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'s': []}), '空')
        eng = self.engine({'report.tpl': '{{^s}}空{{/s}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'s': 1}), '')

    def test_scalar_section_dot(self):
        eng = self.engine({'report.tpl': '{{#s}}<{{.}}>{{/s}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'s': 'v'}), '<v>')

    def test_context_stack_parent_visible(self):
        eng = self.engine({'report.tpl': '{{#items}}{{top}}-{{v}};{{/items}}', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {'top': 'T', 'items': [{'v': 1}, {'v': 2}]}), 'T-1;T-2;')

    # ---- E-3 partial 深度 ----
    def test_partial_depth_limit(self):
        files = {'report.tpl': '{{> p1}}'}
        for i in range(1, 12):
            files['partials/p%d.tpl' % i] = ('{{> p%d}}' % (i + 1)) if i < 11 else 'end'
        eng = self.engine(files)
        with self.assertRaises(TemplateError) as ctx:
            eng.render('report', {})
        self.assertIn('递归', str(ctx.exception))

    # ---- E-4 禁扩展 ----
    def test_banned_if(self):
        with self.assertRaises(TemplateError) as ctx:
            self.engine({'report.tpl': '{{#if x}}y{{/if}}'})
        self.assertIn('禁止', str(ctx.exception))

    def test_banned_each(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{#each xs}}{{.}}{{/each}}'})

    def test_unknown_partial(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{> nope}}'})

    def test_mismatched_close(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{#a}}x{{/b}}'})

    def test_dotted_path_rejected(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{a.b}}'})

    def test_partial_args_rejected(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{> p x}}', 'partials/p.tpl': ''})

    def test_unclosed(self):
        with self.assertRaises(TemplateError):
            self.engine({'report.tpl': '{{x'})

    # ---- E-7 幂等 + 指纹 ----
    def test_idempotent_and_fingerprint(self):
        files = {'report.tpl': '{{#items}}{{v}}{{/items}}', 'partials/body.tpl': ''}
        eng = self.engine(files)
        a = eng.render('report', {'items': [{'v': 1}, {'v': 2}]})
        b = eng.render('report', {'items': [{'v': 1}, {'v': 2}]})
        self.assertEqual(a, b)
        fp1 = eng.fingerprint()
        eng2 = self.engine(dict(files))
        self.assertEqual(fp1, eng2.fingerprint())
        eng3 = self.engine(dict(files, **{'report.tpl': '{{#items}}{{v}}!{{/items}}'}))
        self.assertNotEqual(fp1, eng3.fingerprint())

    def test_comment_allowed(self):
        eng = self.engine({'report.tpl': 'A{{! 说明 }}B', 'partials/body.tpl': ''})
        self.assertEqual(eng.render('report', {}), 'AB')


if __name__ == '__main__':
    unittest.main()
