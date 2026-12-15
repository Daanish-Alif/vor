#!/usr/bin/env python3
"""VÖR self-update tool.

Usage:
    vor_update.py --home DIR [--check] [--yes] [--version TAG]

Checks for a newer VÖR release and optionally runs the installer to update.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request


def die(msg: str) -> None:
    """Print error to stderr and exit 1."""
    print(msg, file=sys.stderr)
    sys.exit(1)


def parse_version(tag: str) -> tuple | None:
    """Parse a semver-ish tag into a sortable key. Returns None if unparseable."""
    m = re.match(
        r'^v?(\d+)\.(\d+)\.(\d+)(?:-([a-zA-Z]+)\.(\d+))?$', tag
    )
    if not m:
        return None
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    pre_name = m.group(4)
    pre_num = int(m.group(5)) if m.group(5) else None
    # Sort key: (major, minor, patch, has_release, pre_name_order, pre_num)
    # has_release: 1 for no prerelease (sorts after any prerelease), 0 for prerelease
    if pre_name is None:
        return (major, minor, patch, 1, '', 0)
    name_order = {'alpha': 0, 'beta': 1, 'rc': 2}.get(pre_name.lower(), 3)
    return (major, minor, patch, 0, name_order, pre_num)


def fetch_releases(repo: str) -> list[dict]:
    """Fetch release list from GitHub API (or VOR_RELEASES_URL)."""
    url = os.environ.get('VOR_RELEASES_URL') or f'https://api.github.com/repos/{repo}/releases'
    req = urllib.request.Request(url, headers={'User-Agent': 'vor-update'})
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode())
    # Drop drafts
    return [r for r in data if not r.get('draft', False)]


def pick_release(releases: list[dict], version_tag: str | None) -> dict:
    """Pick the target release: specific tag or newest by semver order."""
    if version_tag:
        for r in releases:
            if r.get('tag_name') == version_tag:
                return r
        die(f'release {version_tag} not found')
    # Sort by parsed version, pick newest
    best = None
    best_key = None
    for r in releases:
        key = parse_version(r.get('tag_name', ''))
        if key is None:
            continue
        if best_key is None or key > best_key:
            best_key = key
            best = r
    if best is None:
        die('no parseable releases found')
    return best


def download_installer(repo: str, tag: str) -> str:
    """Download install script to a temp file, return path."""
    url = os.environ.get('VOR_INSTALLER_URL') or f'https://raw.githubusercontent.com/{repo}/{tag}/install.sh'
    url = url.replace('{tag}', tag)
    req = urllib.request.Request(url, headers={'User-Agent': 'vor-update'})
    with urllib.request.urlopen(req, timeout=20) as resp:
        content = resp.read()
    fd, path = tempfile.mkstemp(suffix='.sh')
    with os.fdopen(fd, 'wb') as f:
        f.write(content)
    return path


def run_installer(path: str, tag: str, home: str, mode: str) -> int:
    """Run the installer script, stream output, return exit code."""
    cmd = ['bash', path, '--version', tag, '--dir', home, '--yes']
    if mode == 'client':
        cmd.append('--client-update')
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    for line in proc.stdout:
        print(line, end='')
    proc.wait()
    return proc.returncode


def check_service(unit: str) -> bool:
    """Check if a user systemd unit is active."""
    try:
        result = subprocess.run(
            ['systemctl', '--user', 'is-active', '--quiet', unit],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
        return result.returncode == 0
    except FileNotFoundError:
        return False


def restart_service(unit: str) -> None:
    """Restart a user systemd unit."""
    try:
        subprocess.run(
            ['systemctl', '--user', 'restart', unit],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
    except FileNotFoundError:
        pass


def main() -> None:
    parser = argparse.ArgumentParser(description='VÖR self-update')
    parser.add_argument('--home', required=True, help='Install directory')
    parser.add_argument('--check', action='store_true', help='Only check for updates')
    parser.add_argument('--yes', action='store_true', help='Skip confirmation prompt')
    parser.add_argument('--version', help='Target specific version tag')
    args = parser.parse_args()

    home = args.home
    installed_path = os.path.join(home, 'installed.json')

    # Load installed.json
    if not os.path.isfile(installed_path):
        die(f'no installed.json in {home}: run the installer once (curl ... | bash) to enable vor update')
    with open(installed_path) as f:
        installed = json.load(f)

    mode = installed['mode']
    current_version = installed['version']
    repo = installed.get('repo') or 'Daanish-Alif/vor'

    # Fetch releases and pick target
    try:
        releases = fetch_releases(repo)
    except (OSError, ValueError) as e:                     # URLError is an OSError; bad JSON a ValueError
        die(f'cannot read the VÖR releases from GitHub: {e}')
    target = pick_release(releases, args.version)
    target_version = target['tag_name']

    # Compare versions
    print(f'installed: {current_version}')
    print(f'newest: {target_version}')

    current_key = parse_version(current_version)
    target_key = parse_version(target_version)

    if not args.version and current_key is not None and target_key is not None and target_key <= current_key:
        print('VÖR is up to date.')
        sys.exit(0)

    # Print release notes
    print(f'What changed in {target_version}:')
    body = target.get('body') or ''
    if not body.strip():
        print('  see CHANGELOG.md')
    else:
        lines = body.splitlines()
        for line in lines[:60]:
            print(f'  {line}')
        if len(lines) > 60:
            print('  ...')

    # --check stops here
    if args.check:
        sys.exit(0)

    # Confirmation
    if not args.yes:
        try:
            with open('/dev/tty', 'r+') as tty:            # the question goes to the terminal, also under a pipe
                tty.write(f'Update to {target_version} now? [Y/n] '); tty.flush()
                answer = tty.readline()
            if answer.strip().lower() in ('n', 'no'):
                print('Aborted.')
                sys.exit(0)
        except (OSError, EOFError):
            die('run with --yes to update without a question')

    # Remember active services
    services = []
    if mode == 'full':
        services.append('vor.service')
    services.append('vor-link.service')

    active = [u for u in services if check_service(u)]

    # Download and run installer
    try:
        tmp_path = download_installer(repo, target_version)
    except OSError as e:
        die(f'cannot download the {target_version} installer: {e}')
    try:
        code = run_installer(tmp_path, target_version, home, mode)
    finally:
        os.unlink(tmp_path)

    if code != 0:
        die(f'the installer stopped (exit {code}); VÖR is still on {current_version}')

    # Restart services that were active
    for unit in active:
        restart_service(unit)
        print(f'restarted {unit}')

    print(f'VÖR updated to {target_version}.')


if __name__ == '__main__':
    main()
