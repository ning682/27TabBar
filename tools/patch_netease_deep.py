import os

tabbar_swift = '/var/minis/workspace/27TabBar/Vendor/Theseus/Sources/Theseus/Components/TheseusTabBar.swift'
if os.path.exists(tabbar_swift):
    content = open(tabbar_swift, 'r', encoding='utf-8').read()
    print("TheseusTabBar.swift loaded. Length:", len(content))
else:
    print("TheseusTabBar.swift not found!")
