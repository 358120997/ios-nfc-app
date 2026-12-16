/* NFCDaemon — NFC 引擎常驻进程（第二阶段脚手架）。
 *
 * 职责规划：
 *  1. 底层 NFC 控制器访问（私有 API / IOKit user-client，绕开 CoreNFC 限制）
 *  2. 卡模拟（固定 UID + 内容回放；MIFARE Classic crypto1 微秒级时序）
 *  3. RF 场检测（锁屏刷卡时的在场信号）
 *  4. 与主 App 的 XPC / 本地 socket 通信
 *
 * 当前为占位实现：仅验证 launchd 加载与 rootless 安装路径。
 */
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static volatile sig_atomic_t g_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

int main(void) {
    signal(SIGTERM, handle_signal);
    signal(SIGINT, handle_signal);

    fprintf(stderr, "[nfcd] starting (stub) pid=%d\n", (int)getpid());
    while (g_running) {
        sleep(5);
        fprintf(stderr, "[nfcd] alive (stub)\n");
    }
    fprintf(stderr, "[nfcd] stopping\n");
    return 0;
}