"""Copy one test artifact through the guest agent, without exposing a server."""
from hashlib import sha256
from pathlib import Path
import os
import re
import subprocess as sp
import sys
import tempfile
import time

# Large stdin streams can be truncated by some guest-agent versions. Check
# each bounded stream and the complete payload before replacing a good file.
CHUNK = 8 * 1024 * 1024


def digest(path):
    h = sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(CHUNK), b''):
            h.update(chunk)
    return h.hexdigest()


def copy(vm, src, dest):
    if not re.fullmatch(r'recall-lab(?:-[a-zA-Z0-9-]+)?', vm):
        raise SystemExit('Expected a Recall lab VM.')
    if not re.fullmatch(r'/Users/admin/(?:lab|term|recall-artifacts)/[a-zA-Z0-9_./-]+', dest) or '..' in Path(dest).parts:
        raise SystemExit('Destination must be inside the test workspace.')

    def guest(script, *args, data=None):
        cmd = ['tart', 'exec'] + (['-i'] if data is not None else [])
        return sp.run(cmd + [vm, '/bin/bash', '-euc', script, 'bash', *args],
                      input=data, stdout=sp.PIPE, check=True, timeout=90).stdout.decode().strip()

    expected = digest(src)
    temp = guest('''test -f /Users/admin/.recall-lab-ready; umask 077
        mkdir -p "$(dirname "$1")"
        if [[ -f "$1" && $(shasum -a 256 "$1" | cut -c1-64) == "$2" ]]; then echo cached; exit 0; fi
        mktemp "$1.XXXXXXXX"''', dest, expected)
    if temp == 'cached':
        return
    if not re.fullmatch(re.escape(dest) + r'\.[a-zA-Z0-9]{8}', temp):
        raise SystemExit('Unexpected path returned by the guest.')
    try:
        with src.open('rb') as f:
            for block, chunk in enumerate(iter(lambda: f.read(CHUNK), b'')):
                # The guest transport can disconnect before, during or after
                # writing. Retry the very same offset, never append twice.
                for attempt in range(3):
                    try:
                        guest('''test -f "$1" && test ! -L "$1" || exit 1
                            dd of="$1" bs="$2" seek="$3" conv=notrunc 2>/dev/null
                            test "$(stat -f %z "$1")" = "$4"''',
                              temp, str(CHUNK), str(block), str(f.tell()), data=chunk)
                        break
                    except (sp.CalledProcessError, sp.TimeoutExpired):
                        if attempt == 2:
                            raise
                        time.sleep(0.3 * (attempt + 1))
        guest('''test "$(shasum -a 256 "$1" | cut -c1-64)" == "$2"; mv "$1" "$3"''', temp, expected, dest)
    finally:
        guest('rm -f -- "$1"', temp)


def main():
    vm, source, dest = sys.argv[1:]
    src = Path(source).resolve(strict=True)
    if src.is_file():
        copy(vm, src, dest)
    elif src.is_dir():
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / 'files.tar'
            sp.run(['tar', '-cf', archive, '-C', src, '.'], env=dict(os.environ, COPYFILE_DISABLE='1'), check=True)
            copy(vm, archive, dest)
    else:
        raise SystemExit('Expected file or directory')


if __name__ == '__main__':
    main()
