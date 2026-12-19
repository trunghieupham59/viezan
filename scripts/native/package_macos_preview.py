"""Package a macOS Preview for manual installation and native updates."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import tempfile

from build import ROOT, run, sign_mac
from package import create_dmg, write_manifest
from verify_macos_dmg import PREVIEW_CERTIFICATE, verify_dmg


def package_preview(source, output, arch, version):
    output.mkdir(parents=True, exist_ok=True)
    preview = output / f'Viezan-{version}-preview-{arch}.dmg'
    update = output / f'Viezan-{version}-darwin-{arch}.dmg'
    manifest = update.with_suffix('.json')
    for destination in (preview, update, manifest):
        if os.path.lexists(destination):
            raise FileExistsError(destination)
    with tempfile.TemporaryDirectory(dir=output) as temporary:
        stage = Path(temporary)
        disk = stage / 'disk'
        disk.mkdir()
        app = disk / 'Viezan.app'
        run('ditto', source, app)
        sign_mac(app, PREVIEW_CERTIFICATE)
        (disk / 'Applications').symlink_to('/Applications')
        image = stage / update.name
        create_dmg(disk, image, f'Viezan {version} Preview')
        verify_dmg(image, preview_arch=arch, version=version)
        staged_manifest = stage / manifest.name
        write_manifest(staged_manifest, version, 'darwin', arch, [image])
        # Publish the manifest last. If a link collides, remove only this build's links.
        with ExitStack() as rollback:
            for staged, destination in ((image, preview), (image, update), (staged_manifest, manifest)):
                os.link(staged, destination)
                rollback.callback(destination.unlink)
            rollback.pop_all()
    return preview


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--arch', required=True, choices=['arm64', 'x64'])
    args = parser.parse_args()
    source = args.input.resolve(strict=True)
    output = args.output.resolve()
    if source.suffix != '.app' or not (source / 'Contents/MacOS/ViezanNative').is_file():
        parser.error('Input must be a built Viezan.app')
    if output == source or source in output.parents:
        parser.error('Choose an output directory outside the app')
    version = json.loads((ROOT / 'package.json').read_text())['version']
    print(package_preview(source, output, args.arch, version))
