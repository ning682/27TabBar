#!/usr/bin/env python3
"""Run extracted production ObjC metadata/action/hook code with native Foundation stand-ins."""
from pathlib import Path
import os, subprocess, sys, tempfile, hashlib, json, re
ROOT=Path(__file__).resolve().parents[1]

def main():
    native=(ROOT/'Sources/WeChatHost.m').read_text()
    bridge=(ROOT/'Sources/WeChatBridge.swift').read_text()
    header=(ROOT/'Sources/WeChatHost.h').read_text().replace('#import <UIKit/UIKit.h>','')
    source=native[native.index('@implementation NGWeChatTabEntry'):]
    a=source.index('BOOL NGIsWeChatProcess(void) {'); b=source.index('static BOOL NGWCIsClass(',a)
    source=source[:a]+'BOOL NGIsWeChatProcess(void) { return YES; }\n\n'+source[b:]
    template=(ROOT/'tests/WeChatHostStandins.m').read_text()
    data=template.replace('// BODY_INSERTED_HERE',header+'\n'+source)
    assert '// BODY_INSERTED_HERE' not in data
    assert '*original' in source and 'if (*original) return YES;' in source
    assert 'models.count != 4' in source and 'NGWCOwner(bar, modern)' in source
    assert 'modern ? "itemViewAtIndex:" : "tabBarItemViewAtIndex:"' in source
    assert 'modern ? "itemViewAtIndex:" : "tabBarItemViewAtIndex:"' in source
    assert 'NGWCMethod(bar, sel, 3, \'@\')' in source and 'NGWCIsClass(bar, "WCTabBarView")' in source
    assert '((UIControl *)control).tag != index' in source
    assert 'NGSystemTabIsCapturing() && [NGWeChatTabsBridge usesOverlay:bar]' in source
    assert 'window.insertSubview(touchHost, aboveSubview: branch)' in bridge
    assert 'touchHost.addSubview(glass)' in bridge
    assert 'override func hitTest(_ point: CGPoint, with event: UIEvent?)' in bridge
    assert 'target.scriptedTouchBegan(at: point)' in bridge
    assert 'touchHost.removeFromSuperview()' in bridge
    assert 'window.hitTest(probe, with: nil)' in bridge and 'route === touchHost' in bridge
    assert 'target.scriptedTouchBegan(at: point)' in bridge
    assert 'target.scriptedTouchMoved(to: point, velocity: velocity)' in bridge
    assert 'target.scriptedTouchEnded(at: point)' in bridge
    assert 'target.scriptedTouchCancelled()' in bridge
    stage_source=(ROOT/'tools/stage.py').read_text()
    assert 'scriptedTouchCancelled()' in stage_source
    assert 'if isDragging { endDragImmediately() }' in stage_source
    assert 'touchesBegan(_ touches:' in bridge and 'touchesMoved(_ touches:' in bridge
    assert 'hasPresentedController' in bridge
    assert 'mounted-window-host' in bridge and 'touch-routed' in bridge
    assert 'NGWCHit' not in source
    assert '@selector(hitTest:withEvent:)' not in source
    assert 'bar.layer.mask = originalMask' in bridge
    assert 'if !glass.ngHostIsInteracting && !activationPending' in bridge
    assert 'NGWeChatActivateTab(bar, index)' in bridge
    assert 'states.removeObject(forKey: bar)' in bridge
    assert 'updating.contains(bar)' in bridge
    assert 'compatibilityItem, "isEnabled"' in source
    activation=source.split('NSInteger NGWeChatActivateTab(',1)[1]
    modern=activation.split('    } else {',1)[0]
    assert 'NGWeChatCopyTabs' not in modern
    assert 'compatibility ?: nativeItems' not in modern
    assert 'if (!((UIControl *)control).enabled) return -1;' in modern
    assert 'selectionController ? NGWCBool(nativeModel, "isEnabled", YES)' in source
    assert 'handleUserSelectionAtIndex:' in modern and 'NGWCIndex(selectionController, "selectedIndex", -1)' in modern
    assert 'controller-selection-accepted' in source and 'controller-selection-rejected' in source
    assert 'NGWCObject(owner, "tabBarView") != bar' in source
    assert 'indexType[0]' in source and 'viewControllers' in source
    assert 'NGWeChatLastActivationStatus' in source and 'NGWeChatLastActivationStatus()' in bridge
    assert 'ngInputTrace' in stage_source and 'begin-rejected' in stage_source
    assert 'ObjectIdentifier(before.entries' not in bridge
    assert '0.2.41' in (ROOT/'tools/build.py').read_text()
    with tempfile.TemporaryDirectory(prefix='wechat-adapter-') as d:
        p=Path(d)/'main.m';p.write_text(data)
        if '--emit' in sys.argv:
            Path(sys.argv[sys.argv.index('--emit')+1]).write_text(data)
        else:
            out=Path(d)/'wechat-test'
            subprocess.run(['xcrun','clang','-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror',
                '-I',str(ROOT/'tests'),str(p),'-framework','Foundation','-framework','CoreGraphics','-o',str(out)],check=True)
            subprocess.run([str(out)],check=True)
    print(json.dumps({'wechat_adapter_source_checks':True,'actual_production_host_extracted':True}))

if __name__=='__main__':main()
