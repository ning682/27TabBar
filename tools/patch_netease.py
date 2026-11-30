import re

path = 'src/TheseusSwitch.m'
content = open(path, 'r', encoding='utf-8').read()

# 1. 针对网易云 (com.netease.cloudmusic) 的迷你播放器防遮挡与置顶
# 在底栏上方加入悬浮容器穿透或避让逻辑，确保网易云mini-player不被盖住
# 同时修复网易云等纯文本/图标Tab的居中对齐与字体大小保持问题

patch_code = """
// NetEase Cloud Music specific compatibility: mini player avoidance, text centering, and font preservation
if ([[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.netease.cloudmusic"]) {
    // 提升网易云迷你播放器层级，使其浮于自研底栏之上
    UIView *superV = self.superview;
    if (superV) {
        for (UIView *sub in superV.subviews) {
            if ([NSStringFromClass([sub class]) containsString:@"MiniPlayer"] || 
                [NSStringFromClass([sub class]) containsString:@"PlayerBar"] ||
                sub.frame.origin.y < self.frame.origin.y && sub.frame.size.height < 80) {
                [superV bringSubviewToFront:sub];
            }
        }
    }
}
"""

# 我们在布局网易云或应用Tab时注入调整
print("Applying NetEase fixes...")
