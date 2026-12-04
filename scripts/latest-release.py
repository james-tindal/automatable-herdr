import json
import re
import sys

pattern = re.compile(r'^herdr-app-(\d+(?:\.\d+)*)-gpui-agent-(\d+(?:\.\d+)*)(?:-v(\d+(?:\.\d+)*))?(?:-build-(\d+(?:\.\d+)*))?$')


def version(value):
    if value is None:
        return (0, ())
    parts = tuple(map(int, value.split('.')))
    while parts and parts[-1] == 0:
        parts = parts[:-1]
    return (1, parts)


def key(value):
    match = pattern.fullmatch(value)
    return tuple(version(part) for part in match.groups()) if match else None


tag = sys.argv[1]
current = key(tag)
if current is None:
    raise ValueError(f'Invalid Herdr release tag: {tag}')
releases = json.load(sys.stdin)
others = [key(release['tagName']) for release in releases if not release['isDraft'] and not release['isPrerelease']]
print('false' if any(other is not None and other > current for other in others) else 'true')
