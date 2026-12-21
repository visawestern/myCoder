"""Remove only empty plist files registered by this runner's Swift fixtures."""
from pathlib import Path
import plistlib
import re
import sys
import time

DOMAIN = re.compile(r'com\.mycoder\.tests\.[a-zA-Z0-9_-]+\.[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}')

def finish(folder, preferences):
    failed = []
    for marker in folder.glob('com.mycoder.tests.*'):
        if not DOMAIN.fullmatch(marker.name):
            continue
        path = preferences / (marker.name + '.plist')
        try:
            if path.is_symlink():
                failed.append(marker.name)
            elif path.is_file():
                if plistlib.loads(path.read_bytes()) == {}:
                    path.unlink(missing_ok=True)
                else:
                    failed.append(marker.name)
        except (OSError, plistlib.InvalidFileException):
            failed.append(marker.name)
    return failed

if __name__ == '__main__':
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
