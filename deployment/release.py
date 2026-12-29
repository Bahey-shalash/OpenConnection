#!/usr/bin/env python3
"""Make the files of a release: a signed, notarised app in a disk image, a zip for the updater and, once a feed is set up, its signed feed.

    release.py --team TEAM --identity 'Developer ID Application: …' --app-profile NAME --filter-profile NAME \\
               --notary-profile NAME --derived-data DIR --output DIR
               [--update-key FILE --download-base https://… --release-notes https://…] [--channel stable|beta]

It uploads the app to Apple for notarisation, and nothing anywhere else: putting the finished files on a server stays with you. With
`--rehearse` it signs nothing new and uploads nothing: it packs an app that is already built (`--app`), to try the packing.

`--notary-profile` names credentials you stored once with `xcrun notarytool store-credentials`; this script never sees a password. The update
key is the file `make-appcast keygen` made. The feed is checked against the key the app has built in (UpdateEndpoint.builtIn in
app/Sources/OpenConnectionKit/Models/Updates.swift), because an app that pins another key would refuse it.

Standard library only, because the build machine has a stock python3.
"""
import argparse
import json
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPOSITORY = ROOT.parent
UPDATES_SOURCE = REPOSITORY / 'app/Sources/OpenConnectionKit/Models/Updates.swift'
APP_NAME = 'OpenConnection.app'


class ReleaseError(Exception):
    """The release cannot be made. The message says why."""


def run(*command, **options):
    """Run one command, shown first, and stop the release when it fails."""
    print('+ ' + ' '.join(str(part) for part in command), file=sys.stderr, flush=True)
    return subprocess.run([str(part) for part in command], check=True, **options)


def parse_arguments(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    for name in ('team', 'identity', 'app-profile', 'filter-profile', 'notary-profile', 'download-base', 'release-notes'):
        parser.add_argument('--' + name)
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--update-key', type=Path)
    parser.add_argument('--channel', choices=['stable', 'beta'], default='stable')
    parser.add_argument('--rehearse', action='store_true')
    parser.add_argument('--app', type=Path)
    options = parser.parse_args(arguments)
    if options.rehearse:
        if not options.app:
            parser.error('--rehearse needs --app, an app that is already built')
    else:
        needed = ('team', 'identity', 'app_profile', 'filter_profile', 'notary_profile', 'derived_data')
        missing = ['--' + name.replace('_', '-') for name in needed if not getattr(options, name)]
        if missing or options.app:
            parser.error('--app is only for --rehearse' if options.app else 'missing ' + ' '.join(missing))
    feed = [options.update_key, options.download_base, options.release_notes]
    if any(feed) and not all(feed):
        parser.error('a feed needs --update-key, --download-base and --release-notes together')
    for address in (options.download_base, options.release_notes):
        if address and not address.startswith('https://'):
            parser.error('the updater accepts https addresses only: ' + address)
    return options


def pinned_update_key(source):
    """The public key in UpdateEndpoint.builtIn, or an empty string while none is built in."""
    found = re.search(r'static let builtIn = UpdateEndpoint\(\s*feedURL: "[^"]*",\s*publicKeyBase64: "([^"]*)"', source)
    if not found:
        raise ReleaseError('UpdateEndpoint.builtIn was not found in ' + str(UPDATES_SOURCE))
    return found.group(1)


def build(options):
    """A Release build with Developer ID signatures, checked by verify.py (build.py runs it). The app is where Xcode put it."""
    run(sys.executable, ROOT / 'build.py', '--signed', '--configuration', 'Release', '--no-endpoint-security', '--team', options.team,
        '--identity', options.identity, '--app-profile', options.app_profile, '--filter-profile', options.filter_profile,
        '--derived-data', options.derived_data)
    return options.derived_data / 'Build/Products/Release' / APP_NAME


def zip_app(app, archive):
    """The form the updater unpacks (`ditto -x -k`): one app at the top."""
    archive.unlink(missing_ok=True)
    run('ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', app, archive)


def notarise(file, profile):
    """Send `file` to Apple and wait. notarytool ends with status 0 for a refused file too, so the answer is read."""
    answer = json.loads(run('xcrun', 'notarytool', 'submit', file, '--keychain-profile', profile, '--wait', '--output-format', 'json',
                            capture_output=True, text=True).stdout)
    if answer.get('status') != 'Accepted':
        raise ReleaseError(f"Apple did not accept {file.name}: {answer.get('status')}. "
                           f"Read why with: xcrun notarytool log {answer.get('id')} --keychain-profile {profile}")


def disk_image(app, image, scratch):
    """The app next to a link to /Applications, because the filter only starts from there."""
    folder = scratch / 'image'
    folder.mkdir()
    run('ditto', app, folder / APP_NAME)
    (folder / 'Applications').symlink_to('/Applications')
    image.unlink(missing_ok=True)
    run('hdiutil', 'create', '-volname', 'OpenConnection', '-srcfolder', folder, '-format', 'UDZO', '-ov', image, stdout=subprocess.DEVNULL)


def feed_item(info, archive, options):
    """The entry of this version in items.json, as FeedBuilder.Input reads it."""
    return {
        'version': info['CFBundleShortVersionString'], 'build': int(info['CFBundleVersion']), 'channel': options.channel,
        'minimumOS': info['LSMinimumSystemVersion'], 'releaseNotesURL': options.release_notes,
        'downloadURL': options.download_base.rstrip('/') + '/' + archive.name, 'archive': str(archive.resolve()),
    }


def make_feed(info, archive, options, scratch):
    """Sign the feed, then read it back with the key the app has built in."""
    pinned = pinned_update_key(UPDATES_SOURCE.read_text())
    if not pinned:
        raise ReleaseError('no update key is built into the app yet: put the feed address and the public key into UpdateEndpoint.builtIn first')
    items = scratch / 'items.json'
    items.write_text(json.dumps([feed_item(info, archive, options)]))
    tool = ['swift', 'run', '--package-path', REPOSITORY / 'app-updater', '--scratch-path', scratch / 'make-appcast', 'make-appcast']
    feed = options.output / 'appcast.json'
    run(*tool, 'sign', '--private-key', options.update_key.resolve(), '--items', items, '--output', feed.resolve())
    run(*tool, 'verify', '--public-key', pinned, '--feed', feed.resolve())
    return feed


def release(options):
    options.output.mkdir(parents=True, exist_ok=True)
    app = options.app if options.rehearse else build(options)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    name = f"OpenConnection-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}"
    archive, image = options.output / (name + '.zip'), options.output / (name + '.dmg')
    with tempfile.TemporaryDirectory(prefix='oc-release-') as folder:
        scratch = Path(folder)
        if not options.rehearse:
            # The file is not in git and the build leaves it out without a word when it is missing (geo-lookup/README.md makes it).
            if not (app / 'Contents/Library/LaunchServices/geoip.ocgeo').is_file():
                raise ReleaseError('the app has no location database: geo-lookup/Data/geoip.ocgeo is missing')
            zip_app(app, scratch / 'submission.zip')
            notarise(scratch / 'submission.zip', options.notary_profile)
            # The ticket goes into the app itself, so a Mac without a network accepts it too.
            run('xcrun', 'stapler', 'staple', app)
            run('spctl', '--assess', '--type', 'execute', '--verbose=2', app)
        zip_app(app, archive)
        disk_image(app, image, scratch)
        if not options.rehearse:
            run('codesign', '--sign', options.identity, '--timestamp', image)
            notarise(image, options.notary_profile)
            run('xcrun', 'stapler', 'staple', image)
        made = [archive, image]
        if options.update_key:
            made.append(make_feed(info, archive, options, scratch))
    return made


def main():
    options = parse_arguments()
    try:
        made = release(options)
    except ReleaseError as error:
        print('release.py: ' + str(error), file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        print(f"release.py: {error.cmd[0]} ended with status {error.returncode}. {error.stderr or ''}", file=sys.stderr)
        return 1
    print('\n'.join(str(file) for file in made))
    return 0


if __name__ == '__main__':
    sys.exit(main())
