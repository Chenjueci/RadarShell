#!/usr/bin/env python3
"""用 tree-sitter 对 Swift 源码做语法级检查（本机无 Xcode，仅能验证语法树）。

用法: PYTHONPATH=/user/workspace/.pylibs python3 tools/swift_syntax_check.py Sources/*.swift
"""
import sys
import tree_sitter_swift
from tree_sitter import Parser, Language

lang = Language(tree_sitter_swift.language())
try:
    parser = Parser(lang)
except TypeError:  # 旧版 tree_sitter
    parser = Parser()
    parser.set_language(lang)

def check(path):
    src = open(path, "rb").read()
    tree = parser.parse(src)
    errors = []
    def walk(node):
        if node.type == "ERROR" or node.is_missing:
            line = src[:node.start_byte].count(b"\n") + 1
            snippet = src[node.start_byte:node.end_byte][:60].decode("utf-8", "replace")
            errors.append((line, node.type, snippet))
        for child in node.children:
            walk(child)
    walk(tree.root_node)
    return errors

bad = 0
for p in sys.argv[1:]:
    errs = check(p)
    if errs:
        bad += 1
        print(f"[FAIL] {p}: {len(errs)} 处语法错误")
        for line, kind, snip in errs[:10]:
            print(f"        L{line} {kind} -> {snip!r}")
    else:
        print(f"[OK]   {p}: 语法树无 ERROR/MISSING 节点")
sys.exit(1 if bad else 0)
