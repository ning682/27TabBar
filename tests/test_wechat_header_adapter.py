#!/usr/bin/env python3
"""Offline contract checks for the 2026-10-07 WeChat headers and 0.2.31 adapter."""
from pathlib import Path
import hashlib, json
ROOT=Path(__file__).resolve().parents[1]
FIX=ROOT/'tests/fixtures/wechat-2026-10-07'
def main():
    meta=json.loads((FIX/'source.json').read_text())
    for name,digest in meta['headers'].items():
        assert hashlib.sha256((FIX/name).read_bytes()).hexdigest()==digest, name
    controller=(FIX/'WCTabBarController.h').read_text()
    newmain=(FIX/'NewMainTabBarViewController.h').read_text()
    view=(FIX/'WCTabBarView.h').read_text()
    item=(FIX/'WCTabBarItem.h').read_text()
    assert '@interface NewMainTabBarViewController : WCTabBarController' in newmain
    assert '- (void)handleUserSelectionAtIndex:(unsigned long long)a0;' in controller
    assert '- (BOOL)compatibilityShouldSelectViewController:(id)a0 atIndex:(unsigned long long)a1;' in controller
    assert '@property (copy, nonatomic) NSArray *tabItems;' in view
    assert '- (id)itemViewAtIndex:(unsigned long long)a0;' in view
    assert '@property (nonatomic, getter=isEnabled) BOOL enabled;' in item
    src=(ROOT/'Sources/WeChatHost.m').read_text()
    bridge=(ROOT/'Sources/WeChatBridge.swift').read_text()
    host=(ROOT/'Sources/Host.m').read_text()
    assert 'NewMainTabBarViewController' in src and 'WCTabBarController' in src
    assert 'handleUserSelectionAtIndex:' in src
    assert 'NGWCSelectionABI' in src and 'NGWCMethod(owner, "selectedIndex", 2, \'Q\')' in src
    assert 'itemViewAtIndex:' in src
    assert 'compatibilityShouldSelect' not in src
    assert 'UITabBarButton' not in src
    assert 'NGWeChatActivateTab' in src and 'NGWeChatCopyTabs' in src
    assert 'NGWCAttemptInstall' in src
    assert 'NGIsWeChatProcess()' in host and 'NGWeChatInstallHooks();' in host
    assert 'NGWeChatTabsBridge' in bridge and 'scriptedTouchBegan' in bridge
    assert 'ngUseHostPosition=true' in bridge and 'ngExcludedBar=bar' in bridge
    assert 'NGWeChatNote("theseus-"' in bridge
    stage=(ROOT/'tools/stage.py').read_text()
    assert 'scriptedTouchCancelled' in stage and 'begin-rejected-disabled' in stage
    assert 'ngActivateNative?(landingIndex)' in stage
    print(json.dumps({'wechat_header_adapter':'passed','headers':len(meta['headers']),
                      'controller_route':True,'native_buttons_not_used':True}))
if __name__=='__main__':main()