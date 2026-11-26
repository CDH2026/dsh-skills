#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Git 健康诊断 · 人面渲染器（纯函数，标准库 only）。

契约（任务书 5.3）：
    render_report.py --report-dir=<abs> --out=<abs report.html>
                     [--templates-dir=<abs>]   # 默认取自身同级 templates/
                     [--max-log-lines=<int>]   # 默认 2000
                     [--check]                 # 只做契约校验，不写文件，退出码 0/1

硬约束：
  1. 输入只有 --report-dir 指向的文件；不接受任何业务参数。
  2. 唯一输出是 --out（--check 模式零输出）。
  3. 缺失输入文件 → 该面板显示"该阶段未执行"，整体仍然成功。
  4. 模板插值默认转义；只有渲染器自产片段（CSS、内联图标）走 {{{ }}}。
  5. 崩溃不留半截 HTML：先写 .tmp 再原子改名，失败清理临时文件。
  6. 幂等：同一输入重复渲染，字节级一致。

退出码：0 成功 / 1 渲染失败（调用方据此记 failed，不改审计退出码）。
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import viewmodel  # noqa: E402
from template_engine import TemplateEngine, TemplateError  # noqa: E402


def _read(path):
    with open(path, 'r', encoding='utf-8-sig') as fh:
        return fh.read()


def _build_css(templates_dir):
    """把两份主题 CSS 拼成一段内联样式（零外部请求）。"""
    light = os.path.join(templates_dir, 'theme-light.css')
    dark = os.path.join(templates_dir, 'theme-dark.css')
    for p in (light, dark):
        if not os.path.isfile(p):
            raise TemplateError('主题文件缺失：%s' % p)
    return _read(light).rstrip() + '\n\n' + _read(dark).rstrip() + '\n'


def render(report_dir, out_path, templates_dir, max_log_lines):
    engine = TemplateEngine(templates_dir).load_all()
    vm = viewmodel.build(report_dir, max_log_lines=max_log_lines)
    vm['themeCss'] = _build_css(templates_dir)
    html = engine.render('report', vm)
    if not html.lstrip().lower().startswith('<!doctype'):
        raise TemplateError('渲染结果不是完整 HTML 文档（骨架模板缺少 DOCTYPE）')
    _atomic_write(out_path, html)
    return engine.fingerprint()


def _atomic_write(path, text):
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.isdir(parent):
        os.makedirs(parent, exist_ok=True)
    tmp = path + '.tmp'
    try:
        with open(tmp, 'w', encoding='utf-8', newline='\n') as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass


def check(templates_dir):
    """模板契约校验：能加载、能解析、能渲染空数据，且无被禁扩展。"""
    try:
        engine = TemplateEngine(templates_dir).load_all()
        vm = viewmodel.build(os.path.join(templates_dir, '__no_such_report_dir__'))
        vm['themeCss'] = _build_css(templates_dir)
        html = engine.render('report', vm)
        if '<' not in html:
            raise TemplateError('空数据渲染结果为空')
        names = sorted(engine._trees.keys())  # noqa: SLF001 - 契约校验需要枚举
        print('CHECK ok templates=%d fingerprint=%s' % (len(names), engine.fingerprint()))
        for n in names:
            print('  - ' + n)
        return 0
    except (TemplateError, OSError) as exc:
        print('CHECK failed: %s' % exc, file=sys.stderr)
        return 1


def main(argv=None):
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument('--report-dir')
    parser.add_argument('--out')
    parser.add_argument('--templates-dir', default=os.path.join(HERE, 'templates'))
    parser.add_argument('--max-log-lines', type=int, default=2000)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args(argv)

    templates_dir = os.path.abspath(args.templates_dir)
    if args.check:
        return check(templates_dir)
    if not args.report_dir or not args.out:
        print('usage: render_report.py --report-dir=<abs> --out=<abs> [--templates-dir=<abs>] [--check]',
              file=sys.stderr)
        return 1
    report_dir = os.path.abspath(args.report_dir)
    if not os.path.isdir(report_dir):
        print('REPORT_DIR_NOT_FOUND %s' % report_dir, file=sys.stderr)
        return 1
    try:
        fp = render(report_dir, os.path.abspath(args.out), templates_dir, max(0, args.max_log_lines))
    except TemplateError as exc:
        print('TEMPLATE_ERROR %s' % exc, file=sys.stderr)
        return 1
    except Exception as exc:  # noqa: BLE001 - 任何异常都必须转成渲染器退出码 1
        print('RENDER_ERROR %s: %s' % (type(exc).__name__, exc), file=sys.stderr)
        return 1
    print('RENDER ok fingerprint=%s out=%s' % (fp, os.path.abspath(args.out)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
