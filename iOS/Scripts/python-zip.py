"""Compiles a folder of Python modules into a zip of .pyc files, which the iPhone's Python imports without the sources.

    python3.15 -I python-zip.py stdlib <lib/python3.15> <out.zip>
    python3.15 -I python-zip.py packages <folder> <out.zip>

`stdlib` leaves out the parts of the standard library that yt-dlp never imports: tests, IDLE, Tk, the REPL, pip's
installer, the profilers and the like. The .pyc files hold no timestamps, since an app's files can't be compiled again on
the iPhone, and a module that doesn't compile is kept as its source.
"""

import importlib.util
import marshal
import os
import sys
import zipfile

STDLIB_LEFT_OUT = {
    'test', 'idlelib', 'tkinter', 'turtledemo', 'turtle.py', 'ensurepip', 'pydoc_data', '_pyrepl', 'profiling', 'venv',
    'unittest', 'doctest.py', 'multiprocessing', 'sqlite3', 'curses', 'dbm', 'xmlrpc', 'wsgiref', '__phello__',
    '__hello__.py', 'antigravity.py', 'this.py', 'lib-dynload', 'site-packages', '__pycache__', 'LICENSE.txt',
    '_android_support.py', '_aix_support.py', 'tabnanny.py', 'pdb.py', 'bdb.py', 'trace.py', 'timeit.py', 'cProfile.py',
    'profile.py', 'pstats.py', 'mailbox.py', 'imaplib.py', 'poplib.py', 'smtplib.py', 'ftplib.py', 'pydoc.py',
}


def left_out(kind, relative):
    parts = relative.split(os.sep)
    if '__pycache__' in parts:
        return True
    if kind == 'stdlib':
        if parts[0] in STDLIB_LEFT_OUT or parts[0].startswith('config-') or parts[0].startswith('_sysconfig'):
            return True
        # Tests that some packages keep inside them, like `idlelib/idle_test`.
        if any(part in ('tests', 'idle_test') for part in parts[:-1]):
            return True
    return False


def pyc(source, name):
    code = compile(source, name, 'exec', dont_inherit=True)
    data = bytearray(importlib.util.MAGIC_NUMBER)
    # Flags 0b01: a hash-based .pyc that is never checked against its source, since the source isn't shipped.
    data.extend((0b01).to_bytes(4, 'little'))
    data.extend(importlib.util.source_hash(source))
    data.extend(marshal.dumps(code))
    return bytes(data)


def main():
    kind, folder, out = sys.argv[1:4]
    compiled = kept = 0
    with zipfile.ZipFile(out + '.part', 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for base, folders, files in os.walk(folder):
            folders.sort()
            for file in sorted(files):
                path = os.path.join(base, file)
                relative = os.path.relpath(path, folder)
                if left_out(kind, relative):
                    continue
                if file.endswith('.py'):
                    with open(path, 'rb') as handle:
                        source = handle.read()
                    try:
                        archive.writestr(relative[:-3] + '.pyc', pyc(source, relative))
                        compiled += 1
                        continue
                    except SyntaxError:
                        pass
                elif file.endswith(('.pyc', '.pyi', '.so', '.fwork')):
                    continue
                archive.write(path, relative)
                kept += 1
    os.replace(out + '.part', out)
    print(f'{os.path.basename(out)}: {compiled} modules compiled, {kept} files kept, {os.path.getsize(out) // 1024} KB')


main()
