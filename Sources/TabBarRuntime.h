#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
BOOL NG27TBIsEnabled(void);
BOOL NG27TBStandaloneSearchEnabled(void);
BOOL NG27TBAdaptiveWidthEnabled(void);
NSInteger NG27TBMaterialMode(void);
NSInteger NG27TBAppearanceMode(void);
BOOL NG27TBFingerGlowEnabled(void);
void NG27TBReloadPreferences(void);
void NG27TBDeferUntilCaptureEnds(void);
void NG27TBReconcileAfterCapture(void);
void NG27TBInstallHostHooks(void);
NS_ASSUME_NONNULL_END
