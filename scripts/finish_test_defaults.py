"""Remove only empty plist files registered by this runner's Swift fixtures."""
from pathlib import Path
import plistlib
import re
import sys
import time
from xml.parsers.expat import ExpatError

DOMAIN = re.compile(r'com\.mycoder\.tests\.[a-zA-Z0-9_-]+\.[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}')

def finish(folder, preferences):
    return clean_markers(folder.glob('com.mycoder.tests.*'), preferences)


def clean_markers(markers, preferences):
    """Remove empty domains from registered or owner-confirmed markers only."""
    failed = []
    for marker in markers:
        if not DOMAIN.fullmatch(marker.name):
            continue
        path = preferences / (marker.name + '.plist')
        try:
            if path.is_symlink():
                failed.append(marker.name)
            elif path.is_file():
                snapshot = path.read_bytes()
                try:
                    values = plistlib.loads(snapshot)
                except (ExpatError, ValueError, AttributeError):
                    # Malformed XML and malformed dates can escape plistlib's
                    # InvalidFileException. Keep the original for the next pass.
                    failed.append(marker.name)
                    continue
                if values == {}:
                    path.unlink(missing_ok=True)
                else:
                    failed.append(marker.name)
        except OSError:
            failed.append(marker.name)
    return failed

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
            failures = finish(folder, Path.home() / 'Library/Preferences')
            if not failures:
                break
        if failures:
            sys.exit(f'Test defaults still contain data: {len(failures)}')
