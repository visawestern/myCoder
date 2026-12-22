"""Remove only empty plist files registered by this runner's Swift fixtures."""
from pathlib import Path
import plistlib
import re
import sys
import time
from xml.parsers.expat import ExpatError

DOMAIN = re.compile(r'com\.mycoder\.tests\.[a-zA-Z0-9_-]+\.[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}')

def finish(folder, preferences, diagnostics=None):
    return clean_markers(folder.glob('com.mycoder.tests.*'), preferences, diagnostics)


def clean_markers(markers, preferences, diagnostics=None):
    """Remove empty domains from registered or owner-confirmed markers only."""
    failed = []
    for marker in markers:
        if not DOMAIN.fullmatch(marker.name):
            continue
        path = preferences / (marker.name + '.plist')
        reason = None
        try:
            if path.is_symlink():
                reason = 'symlink'
            elif path.is_file():
                snapshot = path.read_bytes()
                try:
                    values = plistlib.loads(snapshot)
                except (ExpatError, ValueError, AttributeError):
                    # Malformed XML and malformed dates can escape plistlib's
                    # InvalidFileException. Keep the original for the next pass.
                    reason = 'malformed'
                else:
                    if values == {}:
                        path.unlink(missing_ok=True)
                    else:
                        reason = 'nonempty'
            elif path.exists():
                reason = 'not-regular-file'
        except OSError:
            reason = 'io-error'
        if reason:
            failed.append(marker.name)
            if diagnostics is not None:
                diagnostics[marker.name] = reason
    return failed


def describe_failures(diagnostics):
    """Point to the fixture, never print values, raw domains, or paths."""
    categories = {}
    for domain, reason in diagnostics.items():
        label = domain.removeprefix('com.mycoder.tests.').rsplit('.', 1)[0][:64]
        key = (label, reason)
        categories[key] = categories.get(key, 0) + 1
    return ", ".join(f"{label} ({reason}: {count})"
                     for (label, reason), count in sorted(categories.items())[:8])

if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--empty-only':
        name = sys.argv[2]
        if not DOMAIN.fullmatch(name):
            sys.exit(1)
        sys.exit(int(bool(clean_markers([Path(name)], Path.home() / 'Library/Preferences'))))
    folder = Path(sys.argv[1])
    if sys.platform == 'darwin' and any(folder.glob('com.mycoder.tests.*')):
        # cfprefsd can publish the previous value before the queued removal.
        for delay in (1, 1, 2, 4, 8, 10, 15):
            time.sleep(delay)
            diagnostics = {}
            failures = finish(folder, Path.home() / 'Library/Preferences', diagnostics)
            if not failures:
                break
        if failures:
            sys.exit(f'Test defaults cleanup failed: {len(failures)}; {describe_failures(diagnostics)}')
