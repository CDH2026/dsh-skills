#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Mustache 子集模板引擎（标准库 only，无第三方依赖）。

设计依据（见任务书 6.2 / A2 / A3）：
  * 只实现五个标记：{{name}}、{{{name}}}、{{#sec}}、{{^sec}}、{{> partial}}，
    外加 {{! comment}}（显式允许的唯一非渲染标记）。
  * 刻意 **不** 实现 Handlebars 扩展：{{#if}} / {{#each}} / {{#with}} / helper /
    带参数的 partial / 嵌套路径 —— 命中即 fail-closed 抛 TemplateError，
    绝不静默忽略（E-4）。
  * 模板里没有算术、没有函数调用、没有条件表达式；一切派生值由 viewmodel 提供。

对外 API：
    TemplateEngine(templates_dir).load_all()
    engine.render("report", context) -> str
    engine.render_file("report.tpl", context) -> str
    engine.fingerprint() -> str   # 模板目录路径+内容拼接后的 sha256 前 12 位
"""
import hashlib
import html
import os
import re

# 深度上限：partial 递归 9 层即报错（E-3），不静默截断。
MAX_PARTIAL_DEPTH = 8

# 明确禁止的 Handlebars / 逻辑扩展标记名（fail-closed）。
BANNED_SECTIONS = frozenset({
    'if', 'unless', 'each', 'with', 'else', 'elseif', 'for', 'while',
    'switch', 'case', 'lookup', 'log', 'this', '@index', '@key', '@first', '@last',
})

_NAME_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_\-]*$')


class TemplateError(Exception):
    """模板语法 / 契约错误。渲染器必须把它当作 failed，而不是静默降级。"""


def escape(text):
    """HTML 转义：& < > " ' 全转（E-1）。"""
    return html.escape('' if text is None else str(text), quote=True)


def _tokenize(text):
    """把模板切成 [(kind, value), ...]，kind ∈ text/var/raw/open/close/invert/partial/comment。"""
    out = []
    i = 0
    n = len(text)
    while i < n:
        j = text.find('{{', i)
        if j < 0:
            out.append(('text', text[i:]))
            break
        if j > i:
            out.append(('text', text[i:j]))
        if text.startswith('{{{', j):
            k = text.find('}}}', j + 3)
            if k < 0:
                raise TemplateError('未闭合的三括号变量（偏移 %d）' % j)
            out.append(('raw', text[j + 3:k].strip()))
            i = k + 3
            continue
        k = text.find('}}', j + 2)
        if k < 0:
            raise TemplateError('未闭合的模板标记（偏移 %d）' % j)
        inner = text[j + 2:k].strip()
        i = k + 2
        if not inner:
            raise TemplateError('空模板标记（偏移 %d）' % j)
        if inner.startswith('!'):
            out.append(('comment', inner[1:].strip()))
        elif inner.startswith('#'):
            out.append(('open', inner[1:].strip()))
        elif inner.startswith('^'):
            out.append(('invert', inner[1:].strip()))
        elif inner.startswith('/'):
            out.append(('close', inner[1:].strip()))
        elif inner.startswith('>'):
            out.append(('partial', inner[1:].strip()))
        elif inner.startswith('&'):
            raise TemplateError('不支持 {{& name}} 语法；原样插入请用 {{{ name }}}')
        elif inner.startswith('='):
            raise TemplateError('不支持分隔符切换 {{= =}}（Mustache 子集仅五个标记）')
        else:
            out.append(('var', inner))
    return out


def _check_name(kind, name):
    if not name:
        raise TemplateError('%s 缺少名称' % kind)
    if name == '.':
        return '.'
    if '.' in name:
        raise TemplateError('不支持嵌套路径 %r（模板里不许做路径求值，派生值请放进 viewmodel）' % name)
    if not _NAME_RE.match(name):
        raise TemplateError('非法模板名称 %r' % name)
    return name


class _Node(object):
    __slots__ = ('kind', 'value', 'children', 'inverted')

    def __init__(self, kind, value=None, children=None, inverted=False):
        self.kind = kind
        self.value = value
        self.children = children or []
        self.inverted = inverted


class TemplateEngine(object):
    def __init__(self, templates_dir):
        self.templates_dir = os.path.abspath(templates_dir)
        self.partials_dir = os.path.join(self.templates_dir, 'partials')
        self._trees = {}
        self._raw = {}
        self._loaded = False

    # ---- 加载 ----
    def load_all(self):
        if self._loaded:
            return self
        if not os.path.isdir(self.templates_dir):
            raise TemplateError('模板目录不存在：%s' % self.templates_dir)
        for root, _dirs, files in os.walk(self.templates_dir):
            for fn in files:
                if not fn.endswith('.tpl'):
                    continue
                rel = os.path.relpath(os.path.join(root, fn), self.templates_dir)
                key = rel.replace(os.sep, '/')
                with open(os.path.join(root, fn), 'r', encoding='utf-8-sig') as fh:
                    text = fh.read()
                self._raw[key] = text
                self._trees[key] = self._parse(text, key)
        if 'report.tpl' not in self._trees:
            raise TemplateError('缺少骨架模板 report.tpl')
        self._validate_partials()
        self._loaded = True
        return self

    def _parse(self, text, source):
        root = _Node('root')
        stack = [root]
        seen = set()
        for kind, value in _tokenize(text):
            cur = stack[-1]
            if kind == 'text':
                if value:
                    cur.children.append(_Node('text', value))
            elif kind == 'comment':
                continue
            elif kind == 'var':
                cur.children.append(_Node('var', _check_name('变量', value)))
            elif kind == 'raw':
                cur.children.append(_Node('raw', _check_name('原样变量', value)))
            elif kind in ('open', 'invert'):
                head = value.split()[0].lower() if value.split() else ''
                if head in BANNED_SECTIONS:
                    raise TemplateError(
                        '%s：模板出现被禁止的逻辑扩展标记 {{#%s}}（只允许 {{#name}} 区块；'
                        '条件请放进 viewmodel 的布尔字段）' % (source, value))
                name = _check_name('区块', value)
                if name.lower() in BANNED_SECTIONS:
                    raise TemplateError(
                        '%s：模板出现被禁止的逻辑扩展标记 {{#%s}}（只允许 {{#name}} 区块；'
                        '条件请放进 viewmodel 的布尔字段）' % (source, value))
                if name == '.':
                    raise TemplateError('%s：区块名不能是 "."' % source)
                seen.add(name)
                node = _Node('section', name, inverted=(kind == 'invert'))
                cur.children.append(node)
                stack.append(node)
            elif kind == 'close':
                name = _check_name('区块闭合', value)
                if len(stack) == 1:
                    raise TemplateError('%s：多余的闭合标记 {{/%s}}' % (source, name))
                if stack[-1].value != name:
                    raise TemplateError(
                        '%s：闭合标记不匹配（期望 {{/%s}}，实际 {{/%s}}）'
                        % (source, stack[-1].value, name))
                stack.pop()
            elif kind == 'partial':
                if ' ' in value or '\t' in value:
                    raise TemplateError('%s：partial 不支持参数（{{> %s}}）' % (source, value))
                pname = _check_name('partial', value)
                cur.children.append(_Node('partial', pname))
        if len(stack) != 1:
            raise TemplateError('%s：区块未闭合 {{#%s}}' % (source, stack[-1].value))
        return root

    def _validate_partials(self):
        referenced = set()
        for tree in self._trees.values():
            self._collect_partials(tree, referenced)
        for name in referenced:
            key = 'partials/%s.tpl' % name
            if key not in self._trees:
                raise TemplateError('引用了不存在的 partial：%s（期望 %s）' % (name, key))

    def _collect_partials(self, node, acc):
        if node.kind == 'partial':
            acc.add(node.value)
        for ch in node.children:
            self._collect_partials(ch, acc)

    # ---- 渲染 ----
    def render(self, name, context):
        self.load_all()
        key = name if name.endswith('.tpl') else name + '.tpl'
        if key not in self._trees:
            raise TemplateError('未知模板：%s' % key)
        out = []
        self._render_tree(self._trees[key], [context], out, 0, key)
        return ''.join(out)

    def render_file(self, path, context):
        """模板目录之外的模板（T-TEMPLATE-ONLY 用例）也走同一引擎。"""
        with open(path, 'r', encoding='utf-8-sig') as fh:
            text = fh.read()
        tree = self._parse(text, os.path.basename(path))
        out = []
        self._render_tree(tree, [context], out, 0, os.path.basename(path))
        return ''.join(out)

    def _render_tree(self, node, stack, out, depth, source):
        for ch in node.children:
            if ch.kind == 'text':
                out.append(ch.value)
            elif ch.kind == 'var':
                val = _lookup(stack, ch.value)
                out.append(escape(val))
            elif ch.kind == 'raw':
                val = _lookup(stack, ch.value)
                out.append('' if val is None else str(val))
            elif ch.kind == 'section':
                val = _lookup(stack, ch.value)
                truthy = _is_truthy(val)
                if ch.inverted:
                    if not truthy:
                        self._render_tree(ch, stack, out, depth, source)
                    continue
                if not truthy:
                    continue
                if isinstance(val, (list, tuple)):
                    for item in val:
                        stack.append(item if isinstance(item, dict) else _Frame(item))
                        self._render_tree(ch, stack, out, depth, source)
                        stack.pop()
                elif isinstance(val, dict):
                    stack.append(val)
                    self._render_tree(ch, stack, out, depth, source)
                    stack.pop()
                else:
                    stack.append(_Frame(val))
                    self._render_tree(ch, stack, out, depth, source)
                    stack.pop()
            elif ch.kind == 'partial':
                if depth >= MAX_PARTIAL_DEPTH:
                    raise TemplateError(
                        'partial 递归深度超过上限 %d（在 %s 引用 {{> %s}}）'
                        % (MAX_PARTIAL_DEPTH, source, ch.value))
                key = 'partials/%s.tpl' % ch.value
                self._render_tree(self._trees[key], stack, out, depth + 1, key)

    # ---- 指纹 ----
    def fingerprint(self):
        self.load_all()
        h = hashlib.sha256()
        for key in sorted(self._trees.keys()):
            h.update(key.encode('utf-8'))
            h.update(b'\x00')
            h.update(self._raw[key].encode('utf-8'))
            h.update(b'\x00')
        return h.hexdigest()[:12]


class _Frame(object):
    """标量上下文帧：支持 {{.}}，其余名字解析不到。"""
    __slots__ = ('value',)

    def __init__(self, value):
        self.value = value


def _is_truthy(val):
    if val is None or val is False:
        return False
    if isinstance(val, (list, tuple, dict, str)) and len(val) == 0:
        return False
    return True


def _lookup(stack, name):
    if name == '.':
        if not stack:
            return None
        top = stack[-1]
        return top.value if isinstance(top, _Frame) else top
    for frame in reversed(stack):
        if isinstance(frame, _Frame):
            continue
        if isinstance(frame, dict) and name in frame:
            return frame[name]
    return None
