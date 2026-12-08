#!/usr/bin/env python3
"""Generate the release resolver path table; --check reports path-set drift."""

import argparse
import ast
from pathlib import Path
import re
import sys
import textwrap


WORKFLOWS = {
    'android': 'android-apk.yml',
    'windows': 'windows.yml',
    'linux': 'linux.yml',
}
BEGIN = '# BEGIN GENERATED platform_path_regexes'
END = '# END GENERATED platform_path_regexes'


def field(lines, key, indent):
    matches = [
        i for i, line in enumerate(lines)
        if re.match(rf'^{" " * indent}{re.escape(key)}:', line)
    ]
    if len(matches) != 1:
        raise ValueError(f'Expected one {key!r} field at indentation {indent}')
    start = matches[0]
    stop = start + 1
    while stop < len(lines):
        line = lines[stop]
        if line.strip() and not line.lstrip().startswith('#'):
            if len(line) - len(line.lstrip(' ')) <= indent:
                break
        stop += 1
    return lines[start].split(':', 1)[1].strip(), lines[start + 1:stop]


def push_paths(path):
    _, events = field(path.read_text(encoding='utf-8').splitlines(), 'on', 0)
    _, push = field(events, 'push', 2)
    header, items = field(push, 'paths', 4)
    reference = re.fullmatch(r'([&*])([\w-]+)\s*(?:#.*)?', header)
    if reference and reference[1] == '*':
        # Windows/Linux define the shared literal list under pull_request.
        anchors = [
            i for i, line in enumerate(events)
            if re.fullmatch(rf'    paths: &{re.escape(reference[2])}\s*(?:#.*)?', line)
        ]
        if len(anchors) != 1:
            raise ValueError(f'{path}: expected one &{reference[2]} paths definition')
        items = []
        for line in events[anchors[0] + 1:]:
            if (line.strip() and not line.lstrip().startswith('#')
                    and len(line) - len(line.lstrip(' ')) <= 4):
                break
            items.append(line)
    elif header and not (reference and reference[1] == '&'):
        raise ValueError(f'{path}: unsupported push.paths syntax: {header}')

    paths = []
    for line in items:
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        item = re.fullmatch(r"      - '((?:[^']|'')*)'\s*(?:#.*)?", line)
        if item is None:
            raise ValueError(f'{path}: expected a single-quoted path item: {line}')
        paths.append(item[1].replace("''", "'"))
    if not paths:
        raise ValueError(f'{path}: push.paths must not be empty')
    return paths


def generated_region(text):
    lines = text.splitlines(keepends=True)
    starts = [i for i, line in enumerate(lines) if line.strip() == BEGIN]
    ends = [i for i, line in enumerate(lines) if line.strip() == END]
    if len(starts) != 1 or len(ends) != 1 or starts[0] >= ends[0]:
        raise ValueError('release.yml must have one ordered BEGIN/END generated region')
    first, last = starts[0], ends[0]
    start = sum(map(len, lines[:first + 1]))
    end = sum(map(len, lines[:last]))
    indent = lines[first][:len(lines[first]) - len(lines[first].lstrip(' '))]
    newline = '\r\n' if lines[first].endswith('\r\n') else '\n'
    return start, end, indent, newline


def table_paths(body):
    tree = ast.parse(textwrap.dedent(body))
    if (len(tree.body) != 1 or not isinstance(tree.body[0], ast.Assign)
            or len(tree.body[0].targets) != 1
            or not isinstance(tree.body[0].targets[0], ast.Name)
            or tree.body[0].targets[0].id != 'platform_path_regexes'
            or not isinstance(tree.body[0].value, ast.Dict)):
        raise ValueError('Generated region must contain only platform_path_regexes')
    table = tree.body[0].value
    paths = {}
    for key, value in zip(table.keys, table.values):
        platform = ast.literal_eval(key)
        if platform in paths:
            raise ValueError(f'Duplicate platform in generated table: {platform}')
        if not isinstance(value, ast.ListComp) or len(value.generators) != 1:
            raise ValueError(f'{platform}: expected a glob_to_regex list comprehension')
        patterns = ast.literal_eval(value.generators[0].iter)
        if not isinstance(patterns, tuple) or not all(isinstance(p, str) for p in patterns):
            raise ValueError(f'{platform}: expected a tuple of literal paths')
        paths[platform] = set(patterns)
    return paths


def render(paths, indent, newline):
    lines = [indent + 'platform_path_regexes = {']
    for platform, patterns in paths.items():
        lines.append(indent + f"    {platform!r}: [glob_to_regex(p) for p in (")
        lines.extend(indent + f'        {pattern!r},' for pattern in patterns)
        lines.append(indent + '    )],')
    lines.append(indent + '}')
    return newline.join(lines) + newline


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='Report drift without writing files')
    args = parser.parse_args()
    directory = Path(__file__).resolve().parents[1] / '.github' / 'workflows'
    release = directory / 'release.yml'
    try:
        paths = {platform: push_paths(directory / name) for platform, name in WORKFLOWS.items()}
        text = release.read_bytes().decode('utf-8')
        start, end, indent, newline = generated_region(text)
        if args.check:
            actual = table_paths(text[start:end])
            drift = False
            for platform in sorted(paths.keys() | actual.keys()):
                expected = set(paths.get(platform, []))
                present = actual.get(platform, set())
                if expected != present or platform not in paths or platform not in actual:
                    drift = True
                    print(f'{platform}: release path drift', file=sys.stderr)
                    print(f'  missing from release: {sorted(expected - present)}', file=sys.stderr)
                    print(f'  extra in release: {sorted(present - expected)}', file=sys.stderr)
            if drift:
                print('Run: python3 scripts/sync_release_paths.py', file=sys.stderr)
                return 1
        else:
            updated = text[:start] + render(paths, indent, newline) + text[end:]
            if updated != text:
                release.write_bytes(updated.encode('utf-8'))
                print('Updated release.yml generated path table')
        counts = ', '.join(f'{platform}={len(patterns)}' for platform, patterns in paths.items())
        print(f'Release paths in sync with push.paths: {counts}')
        return 0
    except (OSError, SyntaxError, ValueError) as error:
        parser.exit(2, f'{error}\n')


if __name__ == '__main__':
    sys.exit(main())
