# 项目对接卡：{{GITLAB_PATH}}

> 本文件由 WorkBuddy（gitlab-project-agent）在 GitLab 新项目接入时生成，是该项目的
> 「GitLab ↔ WorkBuddy 任务」对接事实源。改它即可更新对接状态。

## 基本信息
- GitLab 路径：`{{GITLAB_PATH}}`
- GitLab 项目 ID：`{{GITLAB_PROJECT_ID}}`
- Web 地址：http://gitlab.local/o/default/root/bridge-e2e-test
- 可见性：{{VISIBILITY}}

## 对接状态
- WorkBuddy 任务键（task_key）：`bridge-e2e-test`
- 工作空间（workspace）：`{{WORKSPACE}}`
- 注册时间：`{{CREATED_AT}}`
- 标签约定：`wb::plan`（主计划）、`wb::managed`（本桥接处理过的对象）

## 已建规划脚手架
- [ ] Label：`wb::plan` `wb::managed` `kind::*` `priority::*` `status::*`
- [ ] Milestone：`<key> v0 规划`
- [ ] Wiki：`首页/Home`
- [ ] 主计划 Issue（标签 `wb::plan`）
- [ ] 项目 Webhook（指向 n8n 事件中继，事件：issue/note/MR/wiki/push/work_item）

## 怎么延续这个项目
在 WorkBuddy 里对该项目说：「**继续 {{GITLAB_PATH}} 的处理**」即可回到本项目的专属
任务上下文（注册表会把它定位到上面的 task_key）。

## 近期处理记录
（由 gitlab-project-agent 在处理事件后追加，格式：日期 / 事件 / 动作 / GitLab 链接）
