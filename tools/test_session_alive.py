# -*- coding: utf-8 -*-
"""设备在环回归测试：CoreNFC 会话是否存活（非 code=2 秒死）。

复现的 bug（2026-12-16）：TrollStore+RootHide 链路下 entitlement blob 运行时不可见，
NFCError code=2 (SecurityViolation) 使所有 reader session 在 beginSession 后 ~50ms 作废，
表现为"打开扫描后立即停止扫描"。

用法：python tools/test_session_alive.py [host]
退出码 0 = PASS，1 = FAIL。
"""
import sys
import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else '192.168.0.184'
USER = 'mobile'
PWD = '123456'
LOG = ('/var/mobile/Containers/Data/Application/'
       'EC8CE3AC-D138-467D-85E5-E980040AB2F0/Documents/nfc_session_log.txt')


def main():
    cli = paramiko.SSHClient()
    cli.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    cli.connect(HOST, username=USER, password=PWD, timeout=8,
                allow_agent=False, look_for_keys=False)
    _, out, err = cli.exec_command('cat %s' % LOG, timeout=20)
    log = out.read().decode('utf-8', 'replace')
    cli.close()
    lines = [l for l in log.splitlines() if l.strip()]
    if not lines:
        print('FAIL: 无会话日志（App 未扫过？）')
        return 1
    alive = died = 0
    for i, line in enumerate(lines):
        if 'beginSession' in line:
            nxt = lines[i + 1] if i + 1 < len(lines) else ''
            if 'didInvalidate' in nxt and 'code=2' in nxt:
                died += 1
            else:
                alive += 1
    print('会话存活 =', alive, ' 会话秒死(code=2) =', died)
    detect = [l for l in lines if 'detectTag' in l]
    for l in detect[-5:]:
        print('  ', l)
    if alive > 0 and died == 0:
        print('TEST session_alive: PASS')
        return 0
    print('TEST session_alive: FAIL（entitlement 运行时缺失或日志为空）')
    return 1


if __name__ == '__main__':
    sys.exit(main())
