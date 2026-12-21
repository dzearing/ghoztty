#!/usr/bin/env python3
"""Move line ranges of a win32 owner file into a method-call plane (T1775).

The mechanical half of the T299/T1013 split method, so each plane child of
T1775 moves code the same way instead of by hand:

  python scripts/split-plane.py [--tests] <owner.zig> <plane.zig> <alias> START-END [START-END ...]

- the ranges (1-based, inclusive) are cut out of the owner and written, in
  order, to the plane after a header that re-imports the owner's import block
  and `const Owner = @import("Owner.zig");`;
- every top-level `fn`/`const` moved becomes `pub`; a moved `var` is never
  aliased back (a comptime alias of a runtime var does not compile, T3484):
  it stays private unless the owner still uses it, and then those uses are
  qualified as `<alias>.x` and the var made `pub`;
- every owner top-level name the moved code uses is aliased in the plane
  (`const X = Owner.X;`) and marked `pub` in the owner; owner `var`s are not
  aliased (a comptime alias of a runtime var does not compile) but qualified
  as `Owner.x` at each use instead;
- the owner gets `pub const f = <alias>.f;` for every moved name, inserted
  under a `// Split modules (T1775)` banner (created on first use).

Where the alias block goes (T4460): after the owner's `const log = ...` line
when it has one, otherwise after the last import of the owner's leading
import block (`const x = @import(...)` / `const X = std.a.B;`), so an owner
with no scoped logger (src/remote/connection.zig) can be cut too.

`--tests` (T4460) is for a plane that holds only tests and their helpers. The
owner exports nothing from it, so instead of aliases the owner gets
`_ = @import("<plane>.zig");` in its `test { }` reference block (created at
the end of the file when it has none): without that line the plane is never
analysed and its tests silently stop running. Moved helpers stay private
unless the owner still names them, which is reported as an error.

It does not judge anything: compile, then prove the split with
`split-plane-proof.py` (signature set + code-line multiset).
"""
import re
import sys
from pathlib import Path

DECL = re.compile(r'^(pub )?(fn|const|var|threadlocal var) ([A-Za-z_][A-Za-z0-9_]*)')
IDENT = re.compile(r'(?<![A-Za-z0-9_.@])([A-Za-z_][A-Za-z0-9_]*)\b')
BANNER = '// Split modules (T1775)'


def strip_strings_comments(line: str) -> str:
    line = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
    line = re.sub(r"'(?:\\.|[^'\\])*'", "''", line)
    i = line.find('//')
    return line if i < 0 else line[:i]


MEMBER = re.compile(r'^(\s+)(pub )?(fn|const|var) ([A-Za-z_][A-Za-z0-9_]*)\b')
CONTAINER_OPEN = re.compile(r'\b(struct|enum|union|opaque)\b[^{]*\{\s*$')


def member_decls(src):
    """Container-level member decls nested in a top-level decl (T4460).

    Yields (index, name, is_pub) for a `fn`/`const`/`var` that sits directly in
    a `struct`/`enum`/`union`/`opaque` body, never one in a function body (a
    local `const` cannot take `pub`). Brace depth is tracked per line with
    strings and comments stripped; a line that opens a brace is a container
    when it reads `... struct {` and the like.
    """
    stack = []  # True = container, False = block
    for i, l in src:
        code = strip_strings_comments(l)
        m = MEMBER.match(l)
        if m and stack and stack[-1]:
            yield i, m.group(4), bool(m.group(2))
        opens = code.count('{')
        closes = code.count('}')
        is_container = bool(CONTAINER_OPEN.search(code))
        net = opens - closes
        if net > 0:
            for k in range(net):
                stack.append(is_container and k == net - 1)
        elif net < 0:
            for _ in range(-net):
                if stack:
                    stack.pop()


def dotted_names(lines):
    """Every `x.name` member access in `lines` (strings and comments stripped)."""
    out = set()
    for l in lines:
        for m in re.finditer(r'\.([A-Za-z_][A-Za-z0-9_]*)\b', strip_strings_comments(l)):
            out.add(m.group(1))
    return out


def alias_anchor(out):
    """Index of the line the alias block goes after (T4460)."""
    for i, l in enumerate(out):
        if re.match(r'(pub )?const log = ', l):
            return i
    # No scoped logger: the last line of the leading import block. The block
    # starts at the first top-level @import and runs over blank lines,
    # comments and import-shaped decls; the first other line ends it.
    IMPORTISH = re.compile(r'^(pub )?const [A-Za-z_]\w* = (@import\(.*\)|[A-Za-z_]\w*(\.[A-Za-z_@"][\w"]*)+);\s*$')
    start = next((i for i, l in enumerate(out) if IMPORTISH.match(l) and '@import(' in l), None)
    if start is None:
        raise SystemExit('split-plane: no `const log =` line and no top-level @import to anchor the alias block after')
    last = start
    for i in range(start, len(out)):
        l = out[i].strip()
        if IMPORTISH.match(out[i]):
            last = i
        elif l == '' or (l.startswith('//') and not l.startswith('///')):
            continue
        else:
            break
    return last


def add_test_ref(out, plane_name):
    """Add `_ = @import(plane);` to the owner's top-level `test { }` block."""
    ref = f'    _ = @import("{plane_name}");'
    if ref in out:
        return
    for i, l in enumerate(out):
        if l.rstrip() == 'test {':
            j = i + 1
            while j < len(out) and out[j].rstrip() != '}':
                j += 1
            if j == len(out):
                raise SystemExit('split-plane: unterminated `test {` block in the owner')
            out[j:j] = [ref]
            return
    while out and out[-1] == '':
        out.pop()
    out += ['', 'test {', ref, '}', '']


def main() -> int:
    argv = sys.argv[1:]
    tests_only = '--tests' in argv
    argv = [a for a in argv if a != '--tests']
    owner_path, plane_path, alias = Path(argv[0]), Path(argv[1]), argv[2]
    ranges = []
    for r in argv[3:]:
        a, b = r.split('-')
        ranges.append((int(a), int(b)))
    owner_name = owner_path.stem
    lines = owner_path.read_text(encoding='utf-8').split('\n')
    moved_idx = set()
    for a, b in ranges:
        moved_idx.update(range(a - 1, b))

    moved = [lines[i] for i in sorted(moved_idx)]
    kept = [(i, l) for i, l in enumerate(lines) if i not in moved_idx]

    # Top-level declarations (column 0) on each side.
    def decls(src):
        out = {}
        for i, l in src:
            m = DECL.match(l)
            if m:
                out[m.group(3)] = (i, m.group(2), bool(m.group(1)), l)
        return out

    moved_decls = decls([(i, lines[i]) for i in sorted(moved_idx)])
    owner_decls = decls(kept)
    imports = [l for _, l in kept if DECL.match(l) and '@import(' in l and l.rstrip().endswith(';')]
    import_names = {DECL.match(l).group(3) for l in imports}

    used = set()
    for l in moved:
        for m in IDENT.finditer(strip_strings_comments(l)):
            used.add(m.group(1))
    need = sorted(n for n in used if n in owner_decls and n not in moved_decls
                  and n not in import_names and n != owner_name)
    owner_vars = {n for n in need if 'var' in owner_decls[n][1]}
    need_alias = [n for n in need if n not in owner_vars]

    # Moved vars (T3484): never aliased; qualified in the owner where used.
    moved_vars = {n for n, d in moved_decls.items() if 'var' in d[1]}
    owner_var_uses = set()
    owner_uses_moved = set()
    for _, l in kept:
        code = strip_strings_comments(l)
        if tests_only:
            for n in moved_decls:
                if re.search(r'(?<![A-Za-z0-9_.])' + n + r'\b', code):
                    owner_uses_moved.add(n)
        for v in moved_vars:
            if re.search(r'(?<![A-Za-z0-9_.])' + v + r'\b', code):
                owner_var_uses.add(v)

    # Members (T4460): a private member of a moved container that the owner
    # still reaches as `x.name` must become `pub`, and so must a kept member
    # (or a kept top-level fn) that the moved code reaches. Over-marking a
    # same-named member is harmless; it is listed so a reader can check.
    kept_dotted = dotted_names(l for _, l in kept)
    moved_dotted = dotted_names(moved)
    moved_sorted = sorted(moved_idx)
    plane_member_pub = {i for i, n, pub in member_decls([(i, lines[i]) for i in moved_sorted])
                        if not pub and n in kept_dotted}
    owner_member_pub = {i for i, n, pub in member_decls(kept)
                        if not pub and n in moved_dotted}

    # Plane body: pub-ify moved top-level decls, qualify owner vars.
    body = []
    for idx, l in zip(moved_sorted, moved):
        if idx in plane_member_pub:
            l = re.sub(r'^(\s+)', r'\1pub ', l, count=1)
        m = DECL.match(l)
        if m and not m.group(1) and not tests_only and (m.group(3) not in moved_vars or m.group(3) in owner_var_uses):
            l = 'pub ' + l
        if owner_vars:
            code = l
            for v in owner_vars:
                code = re.sub(r'(?<![A-Za-z0-9_.])' + v + r'\b', f'{owner_name}.{v}', code)
            l = code
        body.append(l)

    header = [
        f'const {owner_name} = @import("{owner_path.name}");',
        '',
    ] + [l for l in imports if f'"{plane_path.name}"' not in l]
    if need_alias:
        header += [''] + [f'const {n} = {owner_name}.{n};' for n in need_alias]
    plane_text = '\n'.join(header + [''] + body).rstrip() + '\n'

    # Owner: pub-ify what the plane needs, drop the moved lines, add aliases.
    out = []
    # Owner methods the moved code calls as `self.f(...)`: method syntax
    # across files needs the decl to be `pub`, but no alias.
    methods = set()
    for l in moved:
        for m in re.finditer(r'\bself\.([A-Za-z_][A-Za-z0-9_]*)\(', strip_strings_comments(l)):
            n = m.group(1)
            if n in owner_decls and owner_decls[n][1] == 'fn' and n not in moved_decls:
                methods.add(n)
    if tests_only:
        # a test calls `conn.f(...)`, not `self.f(...)`
        methods |= {n for n in moved_dotted
                    if n in owner_decls and owner_decls[n][1] == 'fn' and n not in moved_decls}
    pubify = set(need) | methods
    for i, l in kept:
        if i in owner_member_pub:
            l = re.sub(r'^(\s+)', r'\1pub ', l, count=1)
        m = DECL.match(l)
        if m and m.group(3) in pubify and not m.group(1):
            l = 'pub ' + l
        for v in owner_var_uses:
            l = re.sub(r'(?<![A-Za-z0-9_.])' + v + r'\b', f'{alias}.{v}', l)
        out.append(l)
    if tests_only:
        if owner_uses_moved:
            raise SystemExit('split-plane --tests: the owner still uses moved decls: '
                             + ', '.join(sorted(owner_uses_moved))
                             + ' - move their users too, or cut them without --tests')
        add_test_ref(out, plane_path.name)
    alias_lines = [f'pub const {n} = {alias}.{n};' for n in moved_decls if n not in moved_vars]
    import_line = f'const {alias} = @import("{plane_path.name}");'
    END = '// (end of split modules)'
    if tests_only:
        pass
    elif END in out:
        e = out.index(END)
        out[e:e] = [import_line] + alias_lines + ['']
    else:
        # after the `const log = ...` line, or the end of the import block
        li = alias_anchor(out)
        block = [
            '',
            '// -------------------------------------------------------------------------',
            BANNER,
            '// -------------------------------------------------------------------------',
            '//',
            f'// The planes below used to live inline in {owner_path.name}; each is',
            '// imported back as aliases so every call site, `self.f(x)` included,',
            '// reads as it always did. The aliases are the planes\' public surface:',
            '// a name this file uses from a plane is listed here, in one place.',
            '',
            import_line,
        ] + alias_lines + ['', END]
        out[li + 1:li + 1] = block

    owner_path.write_text('\n'.join(out), encoding='utf-8', newline='\n')
    plane_path.write_text(plane_text, encoding='utf-8', newline='\n')
    print(f'moved {len(moved)} lines, {len(moved_decls)} decls -> {plane_path}'
          + (f' (tests plane: referenced from the owner\'s test {{ }} block)' if tests_only else ''))
    print(f'owner names made pub: {", ".join(sorted(pubify)) or "(none)"}')
    def names(idx):
        return ', '.join(sorted({MEMBER.match(lines[i]).group(4) for i in idx})) or '(none)'
    print(f'plane members made pub (the owner reaches them): {names(plane_member_pub)}')
    print(f'owner members made pub (the plane reaches them): {names(owner_member_pub)}')
    print(f'owner vars qualified: {", ".join(sorted(owner_vars)) or "(none)"}')
    print(f'moved vars (not aliased): {", ".join(sorted(moved_vars)) or "(none)"}'
          + (f'; owner uses qualified as {alias}.x: {", ".join(sorted(owner_var_uses))}' if owner_var_uses else ''))
    return 0


if __name__ == '__main__':
    sys.exit(main())
