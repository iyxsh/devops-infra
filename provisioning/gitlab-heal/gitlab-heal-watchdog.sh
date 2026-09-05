#!/bin/sh
# gitlab-heal-watchdog.sh — GitLab VM 开机自愈看门狗（FreeBSD）
# 场景：rc 启动 GitLab 超时/失败（bundle install + puma 预载超过 gitlab_wait）导致
#       puma 未就绪、nginx 卡 "Waiting for GitLab to boot"。
# 机制：轮询 http://127.0.0.1/，若 puma 未运行且无其他 gitlab 启动进程在跑，
#       幂等执行 `service gitlab start`（只补拉起缺失组件），最长守护 15 分钟。
# 日志：/var/log/gitlab-heal.log
LOG=/var/log/gitlab-heal.log
END=$(( $(date +%s) + 900 ))     # 最长 15 分钟
GRACE=90                         # 初始宽限：让 rc 的 gitlab start 先跑，避免并发
next_log=0
attempt_at=0

echo "$(date '+%F %T') watchdog start (pid $$)" >> $LOG
sleep $GRACE

# E40(2026-09-05): ntpd 曾停摆未随 boot 自启 → 5.8h 漂移 23min，打乱 CI 时间线
# (GitLab API started_at 与 runner 日志差 23min 是发现信号)。boot 后守护一次：
# rc.conf 已配 ntpd_enable=YES + ntpd_flags=-g(大步校准)，此处兜底拉起(幂等)。
if ! pgrep -x ntpd >/dev/null 2>&1; then
    echo "$(date '+%F %T') ntpd not running, starting" >> $LOG
    service ntpd start >> $LOG 2>&1
fi

while [ "$(date +%s)" -lt "$END" ]; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1/ 2>/dev/null)
    if [ "$code" = "200" ] || [ "$code" = "302" ]; then
        echo "$(date '+%F %T') OK http=$code, gitlab healthy" >> $LOG
        exit 0
    fi
    now=$(date +%s)
    # 若有 gitlab 启动流程仍在跑（bundle install / rc.d/gitlab / bin/web start），等它完成，避免并发冲突
    if pgrep -f 'rc\.d/gitlab|bundle install|bin/web start' >/dev/null 2>&1; then
        if [ $(( now - next_log )) -ge 60 ]; then
            echo "$(date '+%F %T') gitlab start still in progress, waiting" >> $LOG
            next_log=$now
        fi
        sleep 45
        continue
    fi
    # puma 未就绪且无启动进程 → 幂等补拉（防抖 >=120s）
    if [ $(( now - attempt_at )) -ge 120 ]; then
        echo "$(date '+%F %T') puma down, running: service gitlab start" >> $LOG
        service gitlab start >> $LOG 2>&1
        attempt_at=$(date +%s)
    fi
    sleep 30
done

echo "$(date '+%F %T') TIMEOUT: gitlab still unhealthy after 15min" >> $LOG
exit 1
