import os

host_m_path = '/var/minis/workspace/27TabBar/Sources/Host.m'
if os.path.exists(host_m_path):
    code = open(host_m_path, 'r', encoding='utf-8').read()
    print("Host.m loaded successfully. Length:", len(code))
else:
    print("Host.m not found!")
