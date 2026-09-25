---
name: gitlab-freebsd-reset
description: ⚠️【已退役 · 仅作档案】服务层 L3 专用技能：在 **FreeBSD** 上通过 pkg 安装的 GitLab CE（非 omnibus）执行「全量清空数据 → 干净重置 → 重建 root 管理员」。**该平台已不存在**（现役是 WSL2 + omnibus 容器），本技能的命令路径（`/usr/local/www/gitlab`、FreeBSD pkg、`VBoxManage`）在现役平台全部无效——照做必然失败。现役平台若要重置 GitLab，正确做法是 `docker compose down` 后清理 `wsl2/data/gitlab` 数据卷（**破坏性，须显式确认**）。保留本技能的唯一价值：查重置流程的**阶段划分与检查项**（DB 重建、Redis 清空、schema 迁移、默认组织与 root 重建、重置后 CI 恢复清单）——思路可移植，命令不可照抄。
agent_created: true
---

# GitLab CE (FreeBSD pkg) 全量清空与干净重置 —— 📜 已退役

> ## 📜 本技能随 FreeBSD 平台退役（2026-09-25 标注）
>
> **不要按本技能操作现役平台**：现役 GitLab 是 WSL2 内的 **omnibus 容器**，
> 没有 `/usr/local/www/gitlab`、没有 FreeBSD `pkg`、没有 `VBoxManage`。
>
> **现役等价做法**：备份确认后 `docker compose down`，清 `wsl2/data/gitlab/*`（含
> `/var/opt/gitlab` 数据卷）再 `docker compose up -d` —— omnibus 会自动重新初始化并重建 root。
> **破坏性极强，执行前必须显式确认**（并先做 §5 的整发行版备份）。
>
> **仍可参考的部分**：重置的**阶段划分与检查项清单**（DB/Redis/仓库/上传/制品目录、
> schema 迁移、默认组织与个人 namespace、重置后 CI 四必做）——这套顺序跨世代成立。

## 适用场景
- 用户要求「清空 gitlab 所有数据 / 重置为全新实例 / 回到干净状态」。
- GitLab DB 损坏、孤儿仓库（orphaned `@hashed`）、迁移后 0 project 但仍需彻底清理。
- 注意：本技能**破坏性极强**，执行前必须显式确认用户接受数据不可恢复（或已备份）。

## 环境与前提（本项目 devops-infra）
- 目标 VM：`gitlab-ce`（FreeBSD 14）。双网卡：出网 `192.168.77.10`（natnetwork）/ 宿主直连 `192.168.56.10`（host-only）。
- SSH 管理通道（**宿主侧必须用 host-only**）：`ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa root@192.168.56.10`
  （等价端口转发 `ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa -p 1922 root@127.0.0.1`）。
  用 `192.168.77.10` 会超时——VirtualBox NAT Network 不在宿主机建网卡（OPS-GUIDE §4.27）。
- 应用目录：`/usr/local/www/gitlab`。**正确 Rails 入口（无 `gitlab-rails` 二进制）**：
  `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner <script>'`
- DB：名 `gitlabhq_production`，owner `git`，口令见 `/usr/local/www/gitlab/config/database.yml`（本环境 `gitlabpass`）。PostgreSQL / Redis 为独立服务。
- 自愈看门狗：`/etc/rc.conf` 中 `gitlab_heal_enable`，服务名 `gitlab-heal`。**清空期间必须先停它**，否则会抢着拉起 GitLab、导致 DROP DB 时连接清不掉。
- 数据目录：`/usr/local/git/repositories`（仓库 `@hashed`/`@snippets`）、`/usr/local/www/gitlab/public/uploads`、`/usr/local/www/gitlab/shared`（制品/LFS/pages 等，`gitlab.yml` 里 `shared/...` 相对 Rails.root）、`/usr/local/www/gitlab/tmp/{cache,sockets,pids,backups}`。

## 已知陷阱（必读，踩过坑）
1. **模型命名空间**：GitLab 组织模型是 `Organizations::Organization`，**不是** `Organization`（后者 `uninitialized constant`）。
2. **默认组织 id=1000**：`Organizations::Organization.create!` 拿到的 id 是 **1000**（序列从 1000 起）；但 `users` / `personal_access_tokens` 模型的 `organization_id` **默认值是 1** → 插入时报 `ForeignKeyViolation: Key (organization_id)=(1) is not present in table "organizations"`。
   → 必须**显式**把真实组织 id 赋给新建 user / PAT 的 `organization_id` 字段，绝不能依赖默认 1。
3. **`valid_password?` 被覆盖**（user.rb → EncryptedUserPassword concern）：除校验 bcrypt，还要求 `password_automatically_set=false` 且 `allow_password_authentication?`（受 `password_expires_at` 影响）。只改 `encrypted_password` 仍登录失败。
   → 用 `update_columns(encrypted_password: hash, password_automatically_set: false, password_expires_at: nil, state:'active', admin:true, locked_at:nil, ...)`。
4. **改 email 走 Devise reconfirmation**：`u.email=` 只写 `unconfirmed_email`（无 SMTP 永不确认）→ 用 `update_columns(email: '...')` 直接落库。
5. **`rc.d/gitlab` 的 start 不跑迁移**：只拉 `bin/web` + `bin/background_jobs`。重建 DB 后必须手动 `bin/rails db:migrate`，否则 schema 缺失。
6. **弱口令策略**：`DIALLOWED_PASSWORDS` 拒绝常见组合（实测「品牌名 + 年份 + 符号」这类构造也会被拒，报 `Password must not contain commonly used combinations`）。★ 2026-09-25 已把原文里的**真实口令示例**换成中性描述 —— 该示例同时也是**现役 n8n owner 的登录口令**，写进技能等于随技能装进 agent 上下文。生成 18 位随机强口令（大小写+数字+符号）。
7. **PAT 同样有 organization_id 默认 1**：生成临时 PAT 验证 API 时也要 `organization_id: u.organization_id`。
8. **重置后必须补「加密签名密钥」否则登录 500**：只跑 `db:migrate` 不跑 `db:seed`，`application_settings` 里多个 `attr_encrypted` 的 RSA 签名密钥为 NULL，登录即 500 `RuntimeError (CI job token signing key is not set)`（来源 `lib/ci/job_token/jwt.rb`，`Gitlab::CurrentSettings.ci_job_token_signing_key` 为空）。这些密钥用 `attr_encrypted` 加密存到 `encrypted_<name>` 列，所以**不能**直接 `update_columns(ci_job_token_signing_key: ...)`（列不存在），必须用模型 setter + `save(validate: false)`（仍触发加密回调）。常见缺失项：`ci_job_token_signing_key`、`ci_jwt_signing_key`、`customers_dot_jwt_signing_key`。
9. **重置后 root 缺「个人 namespace」否则进 dashboard 500/422**：手动 `User.create!` 不会建关联的 `namespaces`（type='User'）行，dashboard 渲染报 `ActionView::Template::Error (Validation failed: Namespace can't be blank)`。需用 `Namespace.new(type:'User', path: username, owner_id: user.id, organization_id: user.organization_id)` + `save(validate:false)` 补上（User 没有 `namespace_id` 列，关联靠 namespace 的 `owner_id` 反查）。同时确认 `Organizations::OrganizationUser` 存在（access_level=50 owner）。

## VM 管理提示（现行平台 = VirtualBox，2026-09-02 起）
平台早已弃 Hyper-V。生产 VM（gitlab-ce / n8n）是「转换后的 VMDK」，**用 VBoxManage 直接管**
（`startvm --type headless` / `controlvm acpipowerbutton`，见 gitlab-service-ops 工具节），
**勿用 `vagrant up` 拉起同名 VM**——会得到全新盒子实例，与生产数据无关。
（历史：Hyper-V 时代 `vagrant up` 会卡 `configure_vm.ps1` 类型转换 bug，该平台已废弃，仅档案。）

## 标准流程

### Phase A — 停用看门狗 + 清空数据 + 迁移
写脚本（如 `/tmp/wipe_gitlab.sh`）并在 guest 内 `sh` 执行，关键步骤：
```sh
# 1. 停看门狗与 gitlab（必须先停 heal）
service gitlab-heal stop || true
sysrc gitlab_heal_enable=NO
service gitlab stop || true
sleep 6
pkill -9 -f 'bin/web'; pkill -9 -f 'sidekiq'; pkill -9 -f 'gitlab'   # 确保无残留连接
# 2. 重建 DB
su -m postgres -c "psql -tAc \"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='gitlabhq_production' AND pid <> pg_backend_pid();\""
su -m postgres -c "psql -c 'DROP DATABASE IF EXISTS gitlabhq_production;'"
su -m postgres -c "psql -c \"CREATE DATABASE gitlabhq_production OWNER git ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;\""
# 3. 清 Redis
redis-cli flushall
# 4. 清数据目录
rm -rf /usr/local/git/repositories/* /usr/local/www/gitlab/public/uploads/* \
       /usr/local/www/gitlab/shared/* /usr/local/www/gitlab/tmp/cache/* \
       /usr/local/www/gitlab/tmp/sockets/* /usr/local/www/gitlab/tmp/pids/* \
       /usr/local/www/gitlab/tmp/backups/*
# 5. 迁移（rc.d 不自动跑！）
su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails db:migrate'
```
落日志到 `/tmp/wipe_a.log` 便于核查；确认 `MIGRATE_EXIT=0` 与 `WIPE_A_DONE`。

### Phase B — 建默认组织 + 重建 root
**先建组织，再建用户**，并把组织 id 显式赋给用户：
```ruby
# seed_org.rb
if Organizations::Organization.exists?(id: 1)
  o = Organizations::Organization.find(1)
  puts "ORG_1_EXISTS id=#{o.id}"
else
  o = Organizations::Organization.new(name: 'Default', path: 'default', visibility_level: 20)
  o.save!(validate: false); o.reload
  puts "CREATED_ORG id=#{o.id}"   # 实际常得到 id=1000
end
```
```ruby
# create_root.rb（核心）
require 'securerandom'; require 'bcrypt'
PASSWORD = <18位强随机口令>
EMAIL    = '用户指定邮箱'
org = Organizations::Organization.first   # 取真实默认组织
u = User.new(username:'root', email:EMAIL, name:'Administrator', admin:true,
             projects_limit:100000, can_create_group:true, state:'active',
             organization_id: org.id)       # 关键：显式组织 id
u.skip_confirmation! if u.respond_to?(:skip_confirmation!)
u.save(validate: false); u.reload
hash = BCrypt::Password.create(PASSWORD, cost: 12)
u.update_columns(encrypted_password: hash.to_s, email: EMAIL, unconfirmed_email: nil,
                 confirmed_at: Time.now, state:'active', admin:true, locked_at:nil,
                 password_automatically_set: false, password_expires_at: nil)
u.reload
# 验证真实登录链路
puts "VALID=#{u.valid_password?(PASSWORD)}"
puts "AUTH_LOGIN=#{Gitlab::Auth.find_with_user_password('root', PASSWORD, activity: :web)&.username}"
```
以 `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner /tmp/create_root.rb'` 运行，确认输出 `VALID=true` / `AUTH_LOGIN=root`。

### Phase B2 — 必补：加密签名密钥 + 个人 namespace（否则登录/dashboard 500）
**这两个漏掉任何一个都会 500**，必须在 Phase B 之后立即执行（见陷阱 8、9）。
```ruby
# fix_post_reset.rb
require 'openssl'
as = ApplicationSetting.current
# 1) 加密 RSA 签名密钥（ci_job_token / ci_jwt / customers_dot_jwt）
%i[ci_job_token_signing_key ci_jwt_signing_key customers_dot_jwt_signing_key].each do |attr|
  next unless as.respond_to?("#{attr}=")
  if as.public_send(attr).blank?
    as.public_send("#{attr}=", OpenSSL::PKey::RSA.new(2048).to_pem)
    as.save(validate: false); as.reload
    puts "#{attr} SET"
  end
end
# 2) root 个人 namespace（User 类型，靠 owner_id 关联；User 无 namespace_id 列）
u = User.find_by(username: 'root')
ns = Namespace.where(owner_id: u.id, type: 'User').first
if ns.nil?
  ns = Namespace.new(type: 'User', path: u.username, name: (u.name.presence || u.username),
                     owner_id: u.id, organization_id: u.organization_id, visibility_level: 20)
  ns.save!(validate: false)
  puts "NAMESPACE CREATED id=#{ns.id}"
end
# 3) 组织成员关系（owner）
ou = Organizations::OrganizationUser.find_or_initialize_by(user_id: u.id, organization_id: u.organization_id)
if ou.new_record? || ou.access_level != 50
  ou.access_level = 50; ou.save!(validate: false); puts "ORG_USER owner"
end
puts "DONE"
```
以 `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner /tmp/fix_post_reset.rb'` 运行，确认输出 `SET` ×3 与 `NAMESPACE CREATED`。

### Phase C — 重新启用看门狗 + 拉起服务 + 验证
```sh
sysrc gitlab_heal_enable=YES
service gitlab start      # 全组件 web/sidekiq/workhorse/gitaly 拉起
service gitlab-heal restart   # 重置看门狗状态（清掉维护期可能留下的 TIMEOUT 假记录）
```
验证（host 侧建议 `--noproxy '*'` 绕过代理）：
- HTTP（**宿主侧**）：`curl -o /dev/null -w '%{http_code}' http://192.168.56.10/` → 302；`/users/sign_in` → 200。
  （或用端口转发 `http://127.0.0.1:8080/`。guest 内部互访才用 `192.168.77.10`）
- 组件：`service gitlab status` 全 running。
- API：用临时 PAT（`PersonalAccessToken.create!(name:'ops-verify', scopes:['api'], expires_at: Date.today+1, organization_id: u.organization_id)`）打 `/api/v4/user` 应返回 root active；`/api/v4/projects` 返回 `[]`（干净态）。**用完即删**该 PAT。
- 仓库目录确认空：`ls -A /usr/local/git/repositories/@hashed` 应为 0。
- **必须做真实 Web 登录 + dashboard 加载验证**（仅 API PAT 走不同路径，发现不了签名密钥/namespace 的 500）：用 curl 抓 `/users/sign_in` 的 `authenticity_token`，`--data-urlencode` POST 登录（密码含 `&?=#` 等字符务必 urlencode 否则 400），确认 `/users/sign_in` 返回 302；再带 cookie 访问 `/o/default/dashboard/projects` 应返回 **200** 且标题含 "Projects · GitLab"、无 "something went wrong"。若此处 500/422 而 API 正常，就是 Phase B2 漏跑。

### Phase D — CI 恢复（重置后 runner/项目/CI 变量全被清空，必做）
> 重置会清空 runner 表、项目、CI 变量。以下 4 项是「重置后流水线能跑起来」的**必做项**，
> 缺一项流水线必挂，且报错与根因不直观（2026-09-01 逐条踩过）。

1. **重装 runner（官方源仅 0.09 MB/s，务必用华为云 pool 直拉 .deb）**
   ```sh
   DEB=gitlab-runner_19.2.3-1_amd64.deb
   curl -s -o $DEB https://mirrors.huaweicloud.com/gitlab-runner/ubuntu/pool/main/g/gitlab-runner/$DEB
   dpkg-deb -x $DEB /tmp/gr_ex && sudo cp /tmp/gr_ex/usr/bin/gitlab-runner /usr/local/bin/
   sudo gitlab-runner register --non-interactive --url "http://192.168.77.10/" --token "<glrt->" \
     --executor docker --docker-image "docker:24.0.0" --description "docker-runner-n8n" \
     --docker-extra-hosts "gitlab.local:192.168.77.10"
   sudo gitlab-runner install --user vagrant && sudo usermod -aG docker vagrant
   sudo systemctl enable --now gitlab-runner
   ```
   - 镜像源选型（2026-09-04 实测）：**TUNA 已全站 403 死亡（勿回切）**；华为云 gitlab-runner 是唯一国内活源——
     gpg key / apt 全结构 / pool 直拉 .deb **均 200**，含本版本 `gitlab-runner_19.2.3-1_amd64.deb`。
   - GitLab 16+ 的 `glrt-` 令牌：**`register` 不接受** `--tag-list/--run-untagged/--locked`，
     须在服务端 `POST /api/v4/user/runners` 创建令牌时带 `run_untagged:true, tag_list:["docker","shared"]`。
   - 注册前先清旧残留（旧实例 runner 配置/派生容器会与新 runner 抢同一个 job）：
     `sudo systemctl stop gitlab-runner; sudo rm -f /etc/gitlab-runner/config.toml; sudo docker rm -f $(sudo docker ps -aq --filter name=runner-) 2>/dev/null || true`
     （runner 本体是 **systemd 服务**，配置 `/etc/gitlab-runner/config.toml`；docker 里的 `runner-*` 只是派生的 job 容器，2026-09-04 实证。）
2. **注册后 `/etc/gitlab-runner/config.toml` 是「默认值」，历史修复全部丢失 —— 必须补回基线**
   基线完整清单与逐字段说明（`concurrent = 1` / `request_concurrency = 4` / `dns` / `pull_policy` /
   `extra_hosts` / `environment` / **`volumes` 挂 zoneinfo 必加**）**以 `gitlab-service-ops` 技能
   E 节为唯一详述处**，此处不再重复。改完**无需 restart**——runner 每 3s 热重载，**正在跑的 job
   不受影响**（已实测）。排查：`sudo journalctl -u gitlab-runner -n 20`（看 `Configuration loaded`）。
3. **子模块 403：新建项目默认开启 inbound job token 限制（最隐蔽的一条）**
   - **症状**：build job 在 `get_sources` 阶段失败
     `remote: Authentication by CI/CD job token not allowed from <父项目> to project #<子模块id>.`
     `fatal: unable to access 'http://gitlab.local/<group>/<submodule>.git/': 403`
   - **根因**：GitLab 19 新建项目默认 `job_token_scope.inbound_enabled = true`。
   - **修复**（方向别反：**给子模块项目加父项目白名单**）：
     ```sh
     curl -X POST -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" \
       -d '{"target_project_id":<父项目id>}' \
       "http://gitlab.local/api/v4/projects/<子模块项目id>/job_token_scope/allowlist"
     ```
     排查：`GET /api/v4/projects/<id>/job_token_scope` 看 `inbound_enabled`。
4. **Gitaly 崩溃**：缺 `/usr/local/www/gitlab/tmp/sockets/private` 时报 `bind: no such file or directory`，
   项目创建/推送全挂。修复并写进看门狗持久化：
   ```sh
   mkdir -p /usr/local/www/gitlab/tmp/sockets/private
   chown git:www /usr/local/www/gitlab/tmp/sockets/private
   chmod 750 /usr/local/www/gitlab/tmp/sockets/private
   ```
   （在 `/usr/local/bin/gitlab-heal-watchdog.sh` 的 `service gitlab start` 之前插入，否则重启后复现。）

- **验证基线**：一次成功的 build job（含子模块）约 6~8 分钟；
  `build_prod_ubuntu_22_04` success 386s 可作为「CI 链路已通」的判据。

## 收尾
- 删除 guest `/tmp` 下含明文口令的脚本与日志（`create_root.out` 等）。
- 本项目历史遗留的 `/tmp/*.rb` 诊断脚本也一并清理。
- 更新记忆：GitLab 版本（`pkg query '%n-%v' gitlab-ce`）、默认组织 id 现实、vagrant 启动坑。
- **顺带清理**：重置会留下 `never_contacted` 的废弃 runner 记录，`DELETE /api/v4/runners/<id>` 删掉，避免混淆。

## 不适用 / 延伸
- 若 GitLab 是官方 omnibus（有 `gitlab-rails`/`gitlab-rake`），流程不同（用 `gitlab-ctl` + `/etc/gitlab/gitlab.rb`），本技能不适用。
- 仅想清元数据保留仓库内容：不要 DROP DB，改用 `Projects::DestroyService` / 直接清 users 表后重建，并保留 `/usr/local/git/repositories`。
