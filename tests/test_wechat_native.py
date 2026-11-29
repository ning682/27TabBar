#!/usr/bin/env python3
"""Run production Swift/ObjC integration inside real iOS Simulator UIKit.
Input uses a synthetic UITouch subclass, not hardware/XCUITest injection.
"""
from pathlib import Path
import json, os, platform, plistlib, re, shutil, subprocess, sys, tempfile, time
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from stage import stage

def run(*args, capture=False, timeout=180):
    cmd=list(map(str,args));print('+',' '.join(cmd),flush=True)
    return subprocess.run(cmd,check=True,text=True,stdout=subprocess.PIPE if capture else None,timeout=timeout).stdout

def main():
    if platform.system()!='Darwin':
        raise SystemExit('Requires Xcode and an available iOS Simulator runtime; not executed locally.')
    destination=ROOT/'dist';destination.mkdir(exist_ok=True)
    available=json.loads(run('xcrun','simctl','list','devices','available','-j',capture=True))['devices']
    candidates=[d for runtime,ds in available.items() if '.iOS-' in runtime for d in ds if 'iPhone' in d['name'] and d.get('isAvailable',True)]
    if not candidates:raise RuntimeError('No available iPhone simulator; cannot claim UIKit integration passed.')
    device=next((d for d in candidates if d['state']=='Booted'),candidates[0]);udid=device['udid']
    if device['state']!='Booted':
        run('xcrun','simctl','boot',udid,timeout=180)
        try:run('xcrun','simctl','bootstatus',udid,'-b',timeout=600)
        except subprocess.TimeoutExpired as e:
            raise RuntimeError('Simulator cold boot exceeded 10 minutes: '+str(e))
    bundle='com.ning.27tabbar.native-test'
    with tempfile.TemporaryDirectory(prefix='wechat-native-') as tmp:
        tmp=Path(tmp);staged=tmp/'staged';stage(staged)
        renderer=staged/'TheseusRenderer.swift'
        text=renderer.read_text()
        original='''            drawable.addPresentedHandler { shown in
                guard shown.presentedTime > 0 else { return }
                DispatchQueue.main.async { visiblePresent(ticket) }
            }'''
        substitute='''            commandBuffer.addCompletedHandler { buffer in
                guard buffer.status == .completed else { return }
                DispatchQueue.main.async { visiblePresent(ticket) }
            }'''
        assert text.count(original)==1
        renderer.write_text(text.replace(original,substitute))
        # Intel Simulator lacks drawable presented handlers. Test only this copy;
        # this verifies input/state integration, not physical display presentation.
        app=tmp/'NativeTest.app';app.mkdir()
        sdk=run('xcrun','--sdk','iphonesimulator','--show-sdk-path',capture=True).strip()
        arch=platform.machine();target=f'{arch}-apple-ios16.0-simulator'
        objc=tmp/'WeChatHost.m';src=(ROOT/'Sources/WeChatHost.m').read_text()
        a=src.index('BOOL NGIsWeChatProcess(void) {');b=src.index('static BOOL NGWCIsClass(',a)
        objc.write_text(src[:a]+'BOOL NGIsWeChatProcess(void) { return YES; }\n\n'+src[b:])
        bridge=tmp/'TestHost.h';bridge.write_text('#import "Host.h"\n#import "WeChatNativeFixture.h"\n')
        objects=[]
        for source in [ROOT/'Sources/Host.m',objc,ROOT/'tests/WeChatNativeFixture.m']:
            out=tmp/(source.stem+'.o')
            run('xcrun','--sdk','iphonesimulator','clang','-target',target,'-isysroot',sdk,'-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror','-I',ROOT/'Sources','-I',ROOT/'tests','-c',source,'-o',out)
            objects.append(out)
        frameworks=[arg for name in ['UIKit','Foundation','Metal','MetalKit','QuartzCore','IOSurface','Accelerate','CoreGraphics'] for arg in ['-framework',name]]
        run('xcrun','--sdk','iphonesimulator','swiftc','-target',target,'-sdk',sdk,'-swift-version','5','-parse-as-library','-Onone','-whole-module-optimization','-num-threads','2','-module-name','TheseusSystemTabs','-module-cache-path',tmp/'ModuleCache','-import-objc-header',bridge,'-Xcc','-I'+str(ROOT/'Sources'),'-Xcc','-I'+str(ROOT/'tests'),*sorted(staged.glob('*.swift')),*sorted((ROOT/'Sources').glob('*.swift')),ROOT/'tests/WeChatNativeApp.swift',*objects,*frameworks,'-o',app/'NativeTest',timeout=600)
        res=app/'TheseusSystemTabsResources.bundle';res.mkdir()
        (res/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':bundle+'.resources','CFBundleName':'TheseusSystemTabsResources','CFBundlePackageType':'BNDL'}))
        shader=ROOT/'Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal'
        run('xcrun','--sdk','iphonesimulator','metal','-target','air64-apple-ios16.0-simulator','-isysroot',sdk,'-std=ios-metal2.4','-c',shader,'-o',tmp/'shader.air')
        run('xcrun','--sdk','iphonesimulator','metallib',tmp/'shader.air','-o',res/'default.metallib')
        (app/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':bundle,'CFBundleExecutable':'NativeTest','CFBundleName':'NativeTest','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','MinimumOSVersion':'16.0','LSRequiresIPhoneOS':True,'UIDeviceFamily':[1],'UILaunchScreen':{}}))
        run('codesign','--force','--sign','-','--timestamp=none',app)
        run('xcrun','simctl','install',udid,app)
        run('xcrun','simctl','launch',udid,bundle)
        container=Path(run('xcrun','simctl','get_app_container',udid,bundle,'data',capture=True).strip())
        result_path=container/'Library/Caches/wechat-native-result.json'
        for _ in range(90):
            if result_path.is_file():break
            time.sleep(1)
        if not result_path.is_file():
            raise RuntimeError('UIKit test did not produce result; simulator crash or startup failure.')
        result=json.loads(result_path.read_text())
        (destination/'wechat-native-result.json').write_text(json.dumps(result,indent=2)+'\n')
        trace=container/'Library/Caches/27TabBar-WeChat.log'
        if trace.is_file():shutil.copyfile(trace,destination/'wechat-native-test.log')
        print(json.dumps(result,indent=2),flush=True)
        if result.get('status')!='passed':raise RuntimeError('UIKit integration failed: '+str(result))
        run('xcrun','simctl','uninstall',udid,bundle)

if __name__=='__main__':main()
