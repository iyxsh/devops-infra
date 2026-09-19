# ============================================================
# 极狐 GitLab omnibus 配置（WSL2 / 宿主 16G / WSL 上限 7G）
# 位置: /home/lifan/devops/data/gitlab/etc/gitlab.rb
# 改完执行: docker compose exec gitlab gitlab-ctl reconfigure
#   ★ PostgreSQL 的 shared_buffers / max_connections 属「需重启」项，
#     reconfigure 只会标记 pending ⇒ 必须再 gitlab-ctl restart postgresql
# 修订: 2026-09-18 重建（去 localhost 陷阱 + 内存调优）
#       2026-09-19 内存调优 v2（实测总逻辑内存 5264MB → 3651MB，-31%）
# ============================================================

# ------------------------------------------------------------
# 一、对外地址：必须用「容器内外都能解析」的主机名，绝不能用 localhost
#     localhost 在容器里 = 容器自己 ⇒ CI 克隆 / registry push / webhook 三条链路必败
#     gitlab.local 的解析：
#       宿主侧  Windows hosts: 127.0.0.1 gitlab.local
#       容器侧  compose 网络 alias: gitlab.local -> gitlab 容器
# ------------------------------------------------------------
external_url 'http://gitlab.local:8080'
gitlab_rails['gitlab_shell_ssh_port'] = 8929

# ------------------------------------------------------------
# 二、puma：关 TCP，走 unix socket（沿用原实现，实测可用）
#     必须用空字符串；nil 会回退默认并仍绑 8080，与 nginx 冲突 EADDRINUSE
# ------------------------------------------------------------
puma['listen'] = ''
puma['port'] = nil

# ------------------------------------------------------------
# 三、内存调优 v2（2026-09-19 实测）
#
# ★ worker_processes = 1（原 2）
#   PSS 实测：2 worker 时 puma 三个进程合计 2546MB；1 worker 时 1668MB ⇒ 省 ~880MB。
#   个人单机零并发压力，1 worker × 4 threads 足够。
#   ★ 注意：omnibus 的 puma.rb.erb 里 `preload_app!` 是硬编码的（无配置键），
#     所以关不掉预加载；master 常驻的那份预加载镜像无法消除。
#     puma['per_worker_max_memory_mb'] 可作内存失控安全阀（当前未启用）。
puma['worker_processes'] = 1
puma['min_threads'] = 1
puma['max_threads'] = 4

# ★ GitLab 17+ 用单个 sidekiq['concurrency']；min/max_concurrency 在 19.3 不再驱动 -c
#   ★★ 实测结论：并发数对内存几乎无影响 —— Rails boot 基线就 ~1.4GB。
#      实测 -c 20 / -c 5 / -c 2 的 RSS 都是 1.3~1.4GB（差异 <50MB）。
#      保留低并发的真实收益是「拉低 PG 连接池规模」，不是省内存。
sidekiq['concurrency'] = 2
sidekiq['metrics_enabled'] = false

# ★ shared_buffers 256MB → 128MB（库总共才 214MB：gitlabhq 160MB + registry 54MB）
postgresql['shared_buffers'] = "128MB"
# ★ max_connections 400 → 100（单机实测稳定在 15 条连接；400 纯浪费 PG 后端槽位）
postgresql['max_connections'] = 100
postgresql['max_worker_processes'] = 4

# ★ Ruby/glibc arena 上限：默认按 CPU 核数×8 开 arena，每个 arena 独立堆且
#   释放的内存不归还 OS ⇒ Ruby 进程 RSS 虚高。设 2 是 GitLab/Rails 通行做法。
#   ★★ 但注意：这条只能保证到达 sidekiq-cluster 包装进程与 gitlab-rails 命令行，
#      真正的 puma/sidekiq 子进程是否继承取决于 runit 的 envdir 行为，
#      可靠性以 docker-compose.yml 的容器级 MALLOC_ARENA_MAX 为准（两条路径都留着）。
gitlab_rails['env'] = { "MALLOC_ARENA_MAX" => "2" }

# ------------------------------------------------------------
# 四、关掉监控全家桶（Prometheus + 4 个 exporter + alertmanager ≈ 省 300-500MB）
#     个人单机平台用不到，健康检查由我们自己的脚本做
# ------------------------------------------------------------
prometheus_monitoring['enable'] = false
alertmanager['enable'] = false
node_exporter['enable'] = false
redis_exporter['enable'] = false
postgres_exporter['enable'] = false
gitlab_exporter['enable'] = false
# 注意: 极狐 19.3.1 已无 grafana['enable'] 键，写上会 FATAL: Reading unsupported config value

# ------------------------------------------------------------
# 五、关掉用不到的功能
# ------------------------------------------------------------
gitlab_kas['enable'] = false            # Kubernetes Agent Server，单机不用
gitlab_rails['usage_ping_enabled'] = false

# ------------------------------------------------------------
# 六、内置 Container Registry
#     地址同样换成 gitlab.local，否则 CI 里 docker push localhost:5050 打到自己
# ------------------------------------------------------------
registry['enable'] = true
registry_external_url 'http://gitlab.local:5050'
registry['registry_http_addr'] = "127.0.0.1:5000"
gitlab_rails['registry_enabled'] = true
gitlab_rails['registry_issuer'] = "gitlab-issuer"
