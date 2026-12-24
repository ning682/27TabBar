#!/usr/bin/env python3
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from build import PKG, VERSION


def check():
    assert PKG == 'com.ning.27tabbar' and VERSION == '0.8.0'
    # Verify legacy Theseus vendor is completely removed
    assert not (ROOT / 'Vendor').exists(), 'Legacy Vendor/Theseus must be completely removed'

    # Verify pure LiquidGlass shader & engine files exist
    for rel in (
        'Sources/LiquidGlass.metal',
        'Sources/LGShaderTypes.h',
        'Sources/LiquidGlassEngine.swift',
        'Sources/LiquidGlassPhysics.swift',
        'Sources/LGMetalContext.swift',
        'Sources/LGGlassSurface.swift',
        'Sources/LGTabBar.swift',
    ):
        assert (ROOT / rel).is_file(), f'Missing {rel}'

    metal = (ROOT / 'Sources/LiquidGlass.metal').read_text()
    assert 'lgGlassFragment' in metal and 'lgBlurPyramidFragment' in metal

    # Verify native Root.plist 6 settings items
    root_plist = plistlib.loads((ROOT / 'Prefs/Resources/Root.plist').read_bytes())
    items = root_plist['items']
    assert [i['cell'] for i in items] == [
        'PSGroupCell', 'PSSwitchCell', 'PSSwitchCell', 'PSSwitchCell',
        'PSGroupCell', 'PSSegmentCell', 'PSSegmentCell', 'PSSwitchCell',
    ]
    assert [(i['key'], i['default']) for i in items if 'key' in i] == [
        ('TabBarEnabled', True),
        ('TabBarStandaloneSearchEnabled', False),
        ('TabBarAdaptiveWidthEnabled', False),
        ('TabBarMaterialMode', 0),
        ('TabBarAppearanceMode', 0),
        ('TabBarFingerGlowEnabled', True),
    ]

    # Run NativeGeometry C regression test
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / 'test_native_geometry'
        subprocess.run(['cc', '-O2', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'tests/test_native_geometry.c'), '-o', str(exe)], check=True)
        subprocess.run([str(exe)], check=True)

    print('check_source_080_ok')


if __name__ == '__main__':
    check()
