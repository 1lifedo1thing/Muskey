"""Reads links and finds the audio of their songs with yt-dlp, inside Muskey's iPhone app.

The app's Swift code calls the functions at the end of this file through its Python bridge, each with a JSON string,
and gets a JSON string back. `_muskey` is a module built into the app: it runs JavaScript in JavaScriptCore, logs
through the app's logger, and carries the progress of a download that yt-dlp makes itself.

The app downloads a song's audio with URLSession from the address that `audio` finds. yt-dlp only downloads the songs
of sites that give no single file, like an HLS stream, through `download`.
"""

import importlib
import json
import os
import re
import sys
import time
import traceback

import _muskey

# M4A first, since AVFoundation plays it and its length is fixed with a passthrough export; then MP3 and other AAC.
# Formats that URLSession downloads in one file come before streams that only yt-dlp can download.
AUDIO_FORMAT = '/'.join([
    "ba[ext=m4a][protocol~='^https?$']",
    "ba[ext=mp3][protocol~='^https?$']",
    "ba[acodec^=mp4a][protocol~='^https?$']",
    "b[ext=mp4][protocol~='^https?$']",
    'ba[ext=m4a]', 'ba[ext=mp3]', 'ba[acodec^=mp4a]', 'b[ext=mp4]',
    "ba[protocol~='^https?$']", 'ba', 'b',
])

# The most songs of a list that are read, as on the Mac.
MAX_ENTRIES = 200

_state = {
    # `auto` reads without solving YouTube's challenges first, and solves them in JavaScriptCore when that fails.
    # `javascriptcore` always solves them, and `none` never does.
    'jsc': 'auto',
    # Whether the call that runs now solves challenges.
    'solving': False,
    'cache': None,
    'source': None,
    'version': None,
    'ejs': None,
}
# The challenge solves of the call that runs now: which provider ran, for how long, and on a cached player or not.
_solves = []


def _log(text):
    try:
        _muskey.log(str(text))
    except Exception:
        pass


class _Logger:
    """yt-dlp's messages go to the app's log, never to a screen."""

    def debug(self, message):
        if message.startswith('[debug] ') or message.startswith('[download]'):
            return
        if 'JS challenge' in message or 'challenge solver' in message:
            _log(message)

    def info(self, message):
        pass

    def warning(self, message):
        _log('warning: ' + message)

    def error(self, message):
        _log('error: ' + message)


# MARK: Loading yt-dlp

def _version_tuple(text):
    return tuple(int(part) for part in re.findall(r'\d+', text or '')[:4])


def _load(update):
    """Imports yt-dlp from a downloaded update when it is newer than the bundled copy (or when `force` is set, which the
    self-test does to start a download of the same version), and from the bundle otherwise. A copy that was imported
    before is forgotten first, so an update takes effect without restarting the app."""
    for path in list(sys.path):
        if os.path.basename(path).startswith('yt-dlp-') and path.endswith('.zip'):
            sys.path.remove(path)
    for name in list(sys.modules):
        if name == 'yt_dlp' or name.startswith(('yt_dlp.', 'yt_dlp_ejs')):
            del sys.modules[name]
    importlib.invalidate_caches()

    bundled = _bundled_version()
    source = 'bundled'
    newer = update and (update.get('force') or _version_tuple(update['version']) > _version_tuple(bundled))
    if newer and os.path.exists(update['path']):
        sys.path.insert(0, update['path'])
        source = 'update'
    import yt_dlp
    import yt_dlp.version

    try:
        import yt_dlp_ejs
        ejs = getattr(yt_dlp_ejs, 'version', None)
    except ImportError:
        ejs = None
    _state.update(source=source, version=yt_dlp.version.__version__, ejs=ejs)
    _register_provider()


def _bundled_version():
    """The version of the yt-dlp in the app, read without importing it."""
    for path in sys.path:
        if path.endswith('app_packages.zip'):
            import zipfile
            try:
                with zipfile.ZipFile(path) as archive:
                    names = set(archive.namelist())
                    if 'yt_dlp/version.pyc' in names:
                        import marshal
                        code = marshal.loads(archive.read('yt_dlp/version.pyc')[16:])
                        scope = {}
                        exec(code, scope)
                        return scope.get('__version__')
            except Exception:
                return None
    return None


def _register_provider():
    """Solves YouTube's JavaScript challenges in JavaScriptCore inside the app, since an iPhone app can't run deno or
    node. The challenge script is yt-dlp's own EJS script, and only the runtime differs."""
    from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
    from yt_dlp.extractor.youtube.jsc.provider import (
        JsChallengeProviderError,
        register_preference,
        register_provider,
    )

    class JavaScriptCoreJCP(EJSBaseJCP):
        PROVIDER_VERSION = '1.0.0'
        JS_RUNTIME_NAME = 'javascriptcore'
        BUG_REPORT_LOCATION = 'https://github.com/FuzzyIdeas/Muskey/issues'
        # The challenge script parses YouTube's whole player for every solve. JavaScriptCore has no JIT inside an app,
        # so the parsed player is kept, and later solves of the same player start from it.
        _ENABLE_PREPROCESSED_PLAYER_CACHE = True

        def is_available(self):
            return _state['solving'] and self._available

        def _run_js_runtime(self, stdin):
            started = time.monotonic()
            answer = json.loads(_muskey.run_js(stdin))
            _solves.append({
                'provider': 'JavaScriptCore',
                'seconds': round(time.monotonic() - started, 3),
                'preprocessed': 'jsc.default({"type": "preprocessed"' in stdin,
                'bytes': len(stdin),
            })
            if answer.get('error'):
                raise JsChallengeProviderError(f'JavaScriptCore: {answer["error"]}')
            return answer.get('output') or ''

    register_provider(JavaScriptCoreJCP)

    @register_preference(JavaScriptCoreJCP)
    def _preference(provider, requests):
        return 900


def _options(**extra):
    options = {
        'quiet': True,
        'no_warnings': True,
        'noprogress': True,
        'logger': _Logger(),
        'cachedir': _state['cache'] or False,
        # No runtimes run in a process of their own on an iPhone.
        'js_runtimes': {},
        'remote_components': [],
        'socket_timeout': 20,
        'format': AUDIO_FORMAT,
        'check_formats': False,
    }
    options.update(extra)
    return options


# MARK: Answers

def _thumbnails(thumbnails):
    return [{'url': t['url'], 'width': t.get('width')} for t in thumbnails or [] if isinstance(t, dict) and t.get('url')]


def _page(info, with_entries=True):
    """The parts of yt-dlp's answer that the app reads, as `yt-dlp --dump-single-json` names them."""
    page = {key: info.get(key) for key in (
        '_type', 'id', 'title', 'track', 'artist', 'album', 'uploader', 'channel', 'duration', 'thumbnail', 'url',
        'webpage_url', 'playlist_count', 'extractor_key', 'ie_key')}
    page['thumbnails'] = _thumbnails(info.get('thumbnails'))
    if with_entries and info.get('entries') is not None:
        page['entries'] = [_page(entry, with_entries=False) for entry in list(info['entries'])[:MAX_ENTRIES] if entry]
    if info.get('format_id') and info.get('url'):
        page['audio'] = _audio(info)
    return page


def _audio(info):
    """The format that the format selector picked: its address and the headers that it needs."""
    options = info.get('downloader_options') or {}
    return {
        'format_id': info.get('format_id'),
        'ext': info.get('ext'),
        'url': info.get('url'),
        'protocol': info.get('protocol'),
        'acodec': info.get('acodec'),
        'headers': info.get('http_headers') or {},
        'filesize': info.get('filesize') or info.get('filesize_approx'),
        'chunk': options.get('http_chunk_size'),
        'duration': info.get('duration'),
        # YouTube sends some formats only once the ad before the video would have ended.
        'available_at': info.get('available_at'),
    }


def _failure(error):
    """Why a call failed, in a few words for the app to tell apart. yt-dlp's own text goes to the log."""
    text = str(error)
    _log(f'{type(error).__name__}: {text}')
    lowered = text.lower()
    if 'unsupported url' in lowered or 'no video formats' in lowered or 'requested format is not available' in lowered:
        kind = 'unsupported'
    elif 'unable to download' in lowered or 'urlopen error' in lowered or 'timed out' in lowered or 'nodename nor servname' in lowered:
        kind = 'network'
    elif 'cancelled' in lowered:
        kind = 'cancelled'
    else:
        kind = 'failed'
    return {'error': re.sub(r'\x1b\[[0-9;]*m', '', text)[:500], 'kind': kind}


def _solving_attempts(request):
    """Whether each attempt of a call solves challenges. Without a solver, yt-dlp reads YouTube through a client that
    needs none, which is faster and gets a file without waiting, but YouTube refuses that client for some videos."""
    mode = _state['jsc']
    if request.get('solve') or mode == 'javascriptcore':
        return [True]
    if mode == 'none':
        return [False]
    return [False, True]


def _youtube(url):
    return re.search(r'^(https?://)?([a-z0-9-]+\.)*(youtube\.com|youtu\.be)/', url or '', re.I) is not None


def _with_solver(request, work):
    """Runs `work` without solving challenges first, and again with JavaScriptCore when a YouTube read fails for a
    reason that isn't the network."""
    attempts = _solving_attempts(request) if _youtube(request.get('url')) else [_state['jsc'] == 'javascriptcore']
    for index, solving in enumerate(attempts):
        _state['solving'] = solving
        try:
            return work()
        except Exception as error:
            kind = _failure(error)['kind']
            if index == len(attempts) - 1 or kind in ('network', 'cancelled'):
                raise
            _log('reading again with JavaScriptCore')
        finally:
            _state['solving'] = False


def _answer(work):
    def run(request):
        _solves.clear()
        started = time.monotonic()
        try:
            answer = work(json.loads(request))
        except BaseException as error:  # noqa: BLE001, anything that escapes would end the app
            if not isinstance(error, Exception):
                traceback.print_exc()
            answer = _failure(error)
        answer['seconds'] = round(time.monotonic() - started, 3)
        answer['solves'] = list(_solves)
        return json.dumps(answer)
    return run


def _mix_link(url):
    """A video in a YouTube Mix (`list=RD…`) reads as the video, since a Mix is an endless list made from that song."""
    return re.search(r'[?&]v=', url) is not None and re.search(r'[?&]list=RD', url) is not None


@_answer
def start(request):
    """Starts yt-dlp: `cache` is yt-dlp's cache folder, `update` a downloaded copy with its version, `jsc` when
    YouTube's challenges are solved (`auto`, `javascriptcore` or `none`, as in `_state`)."""
    _state['cache'] = request.get('cache')
    _state['jsc'] = request.get('jsc') or 'auto'
    started = time.monotonic()
    _load(request.get('update'))
    return {
        'version': _state['version'], 'ejs': _state['ejs'], 'source': _state['source'],
        'python': sys.version.split()[0], 'import_seconds': round(time.monotonic() - started, 3),
    }


@_answer
def read(request):
    """A link's song or list, without downloading. A song comes with its audio, which `audio` would find again."""
    import yt_dlp

    url = request['url']
    # A search reads only its first results, rather than page after page of them.
    limit = min(int(request.get('limit') or MAX_ENTRIES), MAX_ENTRIES)
    options = _options(extract_flat='in_playlist', playlist_items=f'1:{limit}', noplaylist=_mix_link(url))

    def work():
        with yt_dlp.YoutubeDL(options) as ydl:
            info = ydl.extract_info(url, download=False)
            return info and ydl.sanitize_info(info)

    info = _with_solver(request, work)
    if not info:
        return {'error': 'nothing at the link', 'kind': 'unsupported'}
    return {'page': _page(info)}


@_answer
def audio(request):
    """The audio of one song: of a video page, or of the first result of a search link. `solve` solves YouTube's
    challenges from the start, after the address of a client that needs none was refused."""
    import yt_dlp

    url = request['url']
    options = _options(noplaylist=True, playlist_items='1')

    def work():
        with yt_dlp.YoutubeDL(options) as ydl:
            info = ydl.extract_info(url, download=False)
            if info and info.get('_type') in ('playlist', 'multi_video'):
                info = next((entry for entry in info.get('entries') or [] if entry), None)
            if not info or not info.get('url'):
                raise yt_dlp.utils.DownloadError('No video formats found: no audio at the link')
            return ydl.sanitize_info(info)

    return {'page': _page(_with_solver(request, work), with_entries=False)}


@_answer
def download(request):
    """Downloads a song that has no single file, like an HLS stream, into `folder` with yt-dlp itself. `job` names
    the download for its progress, and the app ends it through `_muskey.cancelled`."""
    import yt_dlp

    job = request['job']

    def hook(status):
        if _muskey.cancelled(job):
            raise yt_dlp.utils.DownloadCancelled('cancelled')
        if status.get('status') == 'downloading':
            total = status.get('total_bytes') or status.get('total_bytes_estimate') or 0
            fragments = status.get('fragment_count')
            if fragments and status.get('fragment_index') is not None:
                _muskey.progress(job, float(status['fragment_index']), float(fragments))
            elif total:
                _muskey.progress(job, float(status.get('downloaded_bytes') or 0), float(total))

    options = _options(
        noplaylist=True, playlist_items='1', progress_hooks=[hook],
        outtmpl={'default': os.path.join(request['folder'], '%(id)s.%(ext)s')},
        paths={'home': request['folder'], 'temp': request['folder']},
        overwrites=True, continuedl=False, nopart=False, fixup='never', postprocessors=[],
    )

    def work():
        with yt_dlp.YoutubeDL(options) as ydl:
            info = ydl.extract_info(request['url'], download=True)
            if info and info.get('_type') in ('playlist', 'multi_video'):
                info = next((entry for entry in info.get('entries') or [] if entry), None)
            if not info:
                raise yt_dlp.utils.DownloadError('No video formats found: no audio at the link')
            return ydl.sanitize_info(info)

    info = _with_solver(request, work)
    files = [item.get('filepath') for item in info.get('requested_downloads') or [] if item.get('filepath')]
    if not files or not os.path.exists(files[0]):
        return {'error': 'yt-dlp wrote no file', 'kind': 'failed'}
    return {'page': _page(info, with_entries=False), 'file': files[0]}


@_answer
def version(request):
    return {'version': _state['version'], 'ejs': _state['ejs'], 'source': _state['source']}
