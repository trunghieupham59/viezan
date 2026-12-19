#!/usr/bin/env python3
"""Package a built native application. No install, publish, dependency download or tests.
Signing identities and notarization credentials remain in platform credential stores.
"""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from runtime_manifest import verify_runtime
from verify_macos_dmg import verify_dmg, VIEZAN_REQUIREMENT

ROOT = Path(__file__).resolve().parents[2]


def run(*args, env=None):
    subprocess.run([str(a) for a in args], check=True, cwd=ROOT, env=env)


def msvc_redist_root():
    if os.environ.get('VCToolsRedistDir'):
        return Path(os.environ['VCToolsRedistDir'])
    vswhere = Path(os.environ['ProgramFiles(x86)']) / 'Microsoft Visual Studio/Installer/vswhere.exe'
    install = subprocess.check_output([vswhere, '-latest', '-products', '*', '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath', '-utf8'],
        encoding='utf-8-sig').strip()
    if not install:
        raise SystemExit('Windows packaging requires the Visual Studio C++ redistributable files')
    vc = Path(install) / 'VC'
    version = (vc / 'Auxiliary/Build/Microsoft.VCRedistVersion.default.txt').read_text(encoding='utf-8-sig').strip()
    return vc / 'Redist/MSVC' / version


def stage_msvc_runtime(root, architecture, stage):
    directories = list((root / architecture).glob('Microsoft.VC*.CRT'))
    if len(directories) != 1:
        raise SystemExit(f'Expected one redistributable CRT directory in {root / architecture}')
    files = sorted(directories[0].glob('*.dll'))
    required = {'msvcp140.dll', 'vcruntime140.dll'}
    if architecture in ('x64', 'arm64'):
        required.add('vcruntime140_1.dll')
    missing = required.difference(path.name.lower() for path in files)
    if missing:
        raise SystemExit(f'Missing Visual C++ runtime in {directories[0]}: {", ".join(sorted(missing))}')
    for dll in files:
        shutil.copy2(dll, stage / dll.name)


def create_dmg(source, destination, volume):
    # DiskImages can briefly report EBUSY on a hosted Mac. Keep each attempt
    # separate because a failed invocation can leave a partial disk image.
    with tempfile.TemporaryDirectory(dir=destination.parent) as staging:
        for attempt in range(3):
            image = Path(staging) / f'attempt-{attempt + 1}.dmg'
            result = subprocess.run(['hdiutil', 'create', '-volname', volume, '-srcfolder', source,
                                     '-format', 'UDZO', image], text=True, stderr=subprocess.PIPE,
                                    env={**os.environ, 'LC_ALL': 'C'})
            if result.returncode == 0:
                os.link(image, destination)
                return
            print(result.stderr, file=sys.stderr, flush=True)
            if 'Resource busy' not in result.stderr or attempt == 2:
                result.check_returncode()
            time.sleep(2 ** (attempt + 1))


def notarize(upload, staple_target, profile, keychain):
    command = ['xcrun', 'notarytool', 'submit', upload, '--keychain-profile', profile,
               '--wait', '--output-format', 'json']
    if keychain:
        command.extend(['--keychain', keychain])
    result = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    submission = json.loads(result.stdout)
    if submission['status'] != 'Accepted':
        raise SystemExit(f"Apple notarization {submission['id']}: {submission['status']}")
    run('xcrun', 'stapler', 'staple', staple_target)


def file_digest(path, algorithm):
    digest = hashlib.new(algorithm)
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest


def legacy_feed(installer, version):
    """electron-updater metadata, so Electron 2.4.x and earlier find this installer."""
    digest = base64.b64encode(file_digest(installer, 'sha512').digest()).decode()
    released = datetime.now(timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z')
    return (f'version: {version}\nfiles:\n  - url: {installer.name}\n    sha512: {digest}\n    size: {installer.stat().st_size}\n'
            f"path: {installer.name}\nsha512: {digest}\nreleaseDate: '{released}'\n")


def write_manifest(path, version, platform_name, architecture, artifacts):
    manifest = {'version': version, 'platform': platform_name, 'architecture': architecture, 'artifacts': []}
    for artifact in artifacts:
        digest = file_digest(artifact, 'sha256').hexdigest()
        manifest['artifacts'].append({'name': artifact.name, 'size': artifact.stat().st_size, 'sha256': digest})
    path.write_text(json.dumps(manifest, indent=2) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path, help='App bundle or built Qt executable')
    parser.add_argument('--output', required=True, type=Path, help='New staging directory')
    parser.add_argument('--qt-bin', type=Path)
    parser.add_argument('--patched-runtime', type=Path, help='Prepared Windows Viezan Ollama runtime directory')
    parser.add_argument('--identity', help='macOS Developer ID Application signing identity')
    parser.add_argument('--notary-profile', help='Existing notarytool Keychain profile')
    parser.add_argument('--notary-keychain', type=Path, help='Keychain containing the notary profile when using a custom keychain')
    parser.add_argument('--certificate-thumbprint', help='Windows code-signing certificate in CurrentUser/My')
    parser.add_argument('--linuxdeploy', type=Path, help='Installed linuxdeploy executable with Qt plugin')
    args = parser.parse_args()
    source = args.input.expanduser().resolve(strict=True)
    output = args.output.expanduser().resolve()
    if output.exists() or source == output or output in source.parents or source in output.parents:
        parser.error('Choose a new staging directory outside the input')
    if sys.platform == 'darwin' and not (args.identity and args.notary_profile):
        parser.error('macOS distribution requires --identity (Developer ID Application) and --notary-profile')
    output.mkdir(parents=True)
    version = json.loads((ROOT / 'package.json').read_text())['version']
    architecture = {'AMD64': 'x64', 'x86_64': 'x64', 'aarch64': 'arm64'}.get(platform.machine(), platform.machine())
    name = f'Viezan-{version}-{sys.platform}-{architecture}'
    if sys.platform == 'darwin':
        if source.suffix != '.app' or not (source / 'Contents/MacOS/ViezanNative').is_file():
            parser.error('Input must be the native Viezan app bundle')
        app = output / 'Viezan.app'
        run('ditto', source, app)
        signing = ['codesign', '--force', '--options', 'runtime', '--timestamp', '--sign', args.identity]
        for binary in sorted((app / 'Contents/Resources/native').iterdir()):
            if binary.is_file() and os.access(binary, os.X_OK):
                run(*signing, '--identifier', 'com.viezan.native.preview.' + binary.name, binary)
        run(*signing, '--identifier', 'com.viezan.native.preview', '--entitlements',
            ROOT / 'apps/packaging/entitlements.mac.plist', app)
        run('codesign', '--verify', '--strict', '--deep', app)
        run('codesign', '--verify', '-R', VIEZAN_REQUIREMENT, app)
        disk = output / 'disk'
        disk.mkdir()
        # Keep the submission ZIP out of the release assets. The public ZIP contains the stapled app.
        submission_zip = disk / 'submit.zip'
        run('ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', app, submission_zip)
        notarize(submission_zip, app, args.notary_profile, args.notary_keychain)
        submission_zip.unlink()
        archive = output / (name + '.zip')
        run('ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', app, archive)
        run('ditto', app, disk / 'Viezan.app')
        (disk / 'Applications').symlink_to('/Applications')
        image = output / (name + '.dmg')
        create_dmg(disk, image, 'Viezan')
        run('codesign', '--timestamp', '--sign', args.identity, image)
        notarize(image, image, args.notary_profile, args.notary_keychain)
        verify_dmg(image, distribution_arch=architecture, version=version)
        artifacts = [archive, image]
    elif sys.platform == 'win32':
        if source.suffix.lower() != '.exe' or not args.qt_bin:
            parser.error('Windows requires a built executable and --qt-bin')
        stage = output / 'Viezan'
        stage.mkdir()
        executable = stage / 'ViezanNativeQt.exe'
        shutil.copy2(source, executable)
        spec = subprocess.check_output([args.qt_bin / 'qmake.exe', '-query', 'QMAKE_XSPEC'], text=True).strip()
        deploy = [args.qt_bin / 'windeployqt.exe', '--release']
        if 'msvc' in spec:
            # The per-user installer and portable ZIP both load the CRT from beside the executable.
            stage_msvc_runtime(msvc_redist_root(), architecture.lower(), stage)
            deploy.append('--no-compiler-runtime')
        run(*deploy, '--qmldir', ROOT / 'apps/desktop-qt/qml', '--dir', stage, executable)
        if args.patched_runtime:
            runtime = args.patched_runtime.resolve(strict=True)
            verify_runtime(runtime)
            shutil.copytree(runtime, stage / 'local-ai/ollama-patched/windows/x64')
        (stage / 'qt.conf').write_text('[Paths]\nPrefix=.\nPlugins=.\nQmlImports=qml\n', encoding='utf-8')
        if args.certificate_thumbprint:
            run('signtool', 'sign', '/sha1', args.certificate_thumbprint, '/fd', 'SHA256', '/tr', 'http://timestamp.digicert.com', '/td', 'SHA256', executable)
            run('signtool', 'verify', '/pa', executable)
        archive = output / (name + '.zip')
        with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as bundle:
            for path in sorted(stage.rglob('*')):
                if path.is_file():
                    bundle.write(path, path.relative_to(output))
        # Generate exact uninstall targets, never recursively remove a user-selected folder.
        def nsis_path(path):
            return str(path).replace('\\', '/').replace('$', '$$').replace('"', '$\\"').replace('/', '\\')
        uninstall = output / 'uninstall-files.nsh'
        lines = ['Delete "$INSTDIR\\' + nsis_path(p.relative_to(stage)) + '"' for p in sorted(stage.rglob('*')) if p.is_file()]
        lines += ['RMDir "$INSTDIR\\' + nsis_path(p.relative_to(stage)) + '"' for p in sorted(stage.rglob('*'), key=lambda p: len(p.parts), reverse=True) if p.is_dir()]
        uninstall.write_text('\n'.join(lines) + '\n', encoding='utf-8')
        # NSIS is an explicitly supplied platform build prerequisite, never installed here.
        run('makensis', f'/DAPPDIR={stage}', f'/DOUTFILE={output / (name + ".exe")}', f'/DVERSION={version}', f'/DUNINSTALL_FILES={uninstall}', ROOT / 'apps/packaging/windows.nsi')
        installer = output / (name + '.exe')
        if args.certificate_thumbprint:
            run('signtool', 'sign', '/sha1', args.certificate_thumbprint, '/fd', 'SHA256', '/tr', 'http://timestamp.digicert.com', '/td', 'SHA256', installer)
            run('signtool', 'verify', '/pa', installer)
        artifacts = [archive, installer]
    else:
        if not args.linuxdeploy:
            parser.error('Linux requires --linuxdeploy and its installed Qt plugin')
        appdir = output / 'Viezan.AppDir'
        icon = output / 'viezan.png'
        shutil.copy2(ROOT / 'apps/macos/Sources/ViezanDomain/Resources/brand.png', icon)
        env = dict(os.environ)
        env['QML_SOURCES_PATHS'] = str(ROOT / 'apps/desktop-qt/qml')
        env['OUTPUT'] = str(output / (name + '.AppImage'))
        if args.qt_bin:
            env['QMAKE'] = str(args.qt_bin / 'qmake')
        run(args.linuxdeploy.resolve(), '--appdir', appdir, '--executable', source, '--desktop-file', ROOT / 'apps/packaging/viezan.desktop', '--icon-file', icon, '--plugin', 'qt', '--output', 'appimage', env=env)
        artifacts = [output / (name + '.AppImage')]
    write_manifest(output / (name + '.json'), version, sys.platform, architecture, artifacts)
    # The Electron app only shipped these two x64 feeds; on macOS it reads the release assets directly.
    feed = {'win32': 'latest.yml', 'linux': 'latest-linux.yml'}.get(sys.platform)
    if feed and architecture == 'x64':
        (output / feed).write_text(legacy_feed(artifacts[-1], version), encoding='utf-8', newline='\n')
    print(output)


if __name__ == '__main__':
    main()
