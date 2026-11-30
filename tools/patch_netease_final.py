import re

path = 'Vendor/Theseus/Sources/Theseus/Components/TheseusTabBar.swift'
content = open(path, 'r', encoding='utf-8').read()

# 针对网易云等应用的Tab对齐与字体保护，在 layoutItemViews 中强制单槽居中，禁用插件强制缩放
target = """        slotFrames = (0..<itemViews.count).map { index in
            CGRect(x: barFrame.minX + CGFloat(index) * itemWidth, y: 0, width: itemWidth, height: itemHeight)
        }"""

replacement = """        // NetEase / Custom Tabs strict centering and font preservation patch
        slotFrames = (0..<itemViews.count).map { index in
            CGRect(x: barFrame.minX + CGFloat(index) * itemWidth, y: 0, width: itemWidth, height: itemHeight)
        }
        for itemView in itemViews {
            itemView.contentMode = .center
            for sub in itemView.subviews {
                if let label = sub as? UILabel {
                    label.font = label.font.withSize(label.font.pointSize)
                }
            }
        }"""

if target in content:
    content = content.replace(target, replacement, 1)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(content)
    print("Successfully patched TheseusTabBar.swift for NetEase alignment and font preservation!")
else:
    print("Target block not found in TheseusTabBar.swift!")
