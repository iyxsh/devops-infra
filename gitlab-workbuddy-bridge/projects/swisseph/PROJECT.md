# 项目对接卡：iyxsh/swisseph

> 本文件由 WorkBuddy（gitlab-project-agent）在 GitLab 新项目接入时生成，是该项目的
> 「GitLab ↔ WorkBuddy 任务」对接事实源。改它即可更新对接状态。

## 基本信息
- GitLab 路径：`iyxsh/swisseph`
- GitLab 项目 ID：`10`
- Web 地址：http://gitlab.local/o/default/iyxsh/swisseph
- 可见性：private
- 简介：Swiss Ephemeris 星历库镜像 / 封装。

## 对接状态
- WorkBuddy 任务键（task_key）：`swisseph`
- 工作空间（workspace）：`E:\data\gitCode\AIO\devops-infra`
- 注册时间：`2026-09-11T17:28:00+08:00`
- 标签约定：`wb::plan`（主计划）、`wb::managed`（本桥接处理过的对象）
- 桥接状态：active（出站已建；入站经 n8n WF2 中继）

## 已建规划脚手架
- [x] Label：`wb::managed`（已建；`wb::plan` 等可按需补）
- [x] Milestone：`bridge v1 enable`
- [x] Wiki：`Bridge Design swisseph`（设计/计划/结果三栏）
- [x] 主计划 Issue：`#1`（标签 `wb::managed`，含激活清单）
- [~] 项目 Webhook：**未接线** —— 原指向 `192.168.77.11:5678`（PVE/WSL 换代前地址，已失效）。
      现役目标应为 `http://n8n.local:5678/webhook/gitlab-event-relay`；且实例侧需先开
      `allow_local_requests_from_web_hooks_and_services`（当前为 false）⇒ 属 **P1 编排内移** 范围。
      在此之前本项目的页面事件由 `bridge_cli.py sync` **轮询**消费，不依赖 webhook。

## 怎么延续这个项目
在 WorkBuddy 里对该项目说：「**继续 swisseph 的处理**」（或「继续 iyxsh/swisseph 的处理」）
即可回到本项目的专属任务上下文（注册表会把它定位到 task_key=`swisseph`）。

## 备注（技术约束）
本环境的 GitLab MCP 传输层无法承载多字节 UTF-8（中文）参数，故写入 GitLab 的
标签/里程碑/Wiki/Issue 正文均为 ASCII（反向定位写作 `continue swisseph`）。完整中文说明
见本卡片与自动化报告；中文内容不丢失，仅托管于本地与对话侧。

## 近期处理记录
- 2026-09-11 / onboarding / 轮询发现新项目 → 建标签+里程碑+Wiki+主计划Issue#1+Webhook；写入注册表 → http://gitlab.local/iyxsh/swisseph/-/work_items/1
