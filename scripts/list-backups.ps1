# list-backups.ps1 — 查看本地 DevOps 平台全部备份（数据级 + 整机级）
#
# 设计（2026-09-03 重新设计，VirtualBox 平台）：
#   备份根目录分四类，本脚本统一扫描并列出：
#     E:\backups\gitlab           GitLab 应用数据（gitlab-backup.ps1 产出：rake tar + config tgz，保留 7 天）
#     E:\backups\n8n             n8n 数据（backup-all.ps1 产出：workflows.json + data 卷打包）
#     E:\backups\vm\snapshots     VM 整机级离线 VMDK 克隆（vm-snapshot.ps1 产出，VM Off，含 sha256 清单，保留近 2 份）
#     E:\backups\vm\exports       历史档案（.ova 导出；含 2026-08-31-baseline / 2026-09-01 旧导出，保留）
#   另：E:\IT\VirtualBoxVMs 为迁移遗留的离线 VMDK 副本（legacy），仅供追溯，不作为日常备份。
#
# 输出：表格（类型 / 名称 / 日期 / 大小 / 有效性）+ 末尾汇总；-Json 可输出 JSON 供脚本消费。
# 注意：本脚本只读，不删除/修改任何备份。清理无用备份请用配套流程（见 OPS-GUIDE §5）。

param(
    [switch]$Json
)

$roots = @(
    @{ Path = 'E:\backups\gitlab';       Kind = 'GitLab 数据' }
    @{ Path = 'E:\backups\n8n';          Kind = 'n8n 数据' }
    @{ Path = 'E:\backups\vm\snapshots'; Kind = 'VM 整机快照' }
    @{ Path = 'E:\backups\vm\exports';   Kind = 'VM 历史档案' }
    @{ Path = 'E:\IT\VirtualBoxVMs';     Kind = 'VM 遗留副本(legacy)' }
)

$rows = @()

foreach ($r in $roots) {
    $p = $r.Path
    if (-not (Test-Path $p)) { continue }
    $files = Get-ChildItem -Path $p -File -Recurse -ErrorAction SilentlyContinue
    foreach ($f in $files) {
        $ext = $f.Extension.ToLower()
        $sizeMB = [math]::Round($f.Length / 1MB, 2)
        $type = '未知'; $valid = ''; $note = ''

        # 校验/元数据文件 & VM 运行时态文件：非可还原备份本体，跳过不列（减少噪音）
        #   .vbox/.vbox-prev = VM 配置文件；.log*/.vmrs/.vmgs/.vmcx = 运行态/快照态/轮转日志；.json/.sha256 = 清单
        if ($f.Name -eq 'manifest.json' -or $ext -eq '.sha256' -or $ext -eq '.json' `
            -or $ext -eq '.vbox' -or $ext -eq '.vbox-prev' -or $ext -eq '.log' -or $f.Name -match '\.log' `
            -or $ext -eq '.vmrs' -or $ext -eq '.vmgs' -or $ext -eq '.vmcx') { continue }

        switch -Regex ($f.Name) {
            # GitLab 全量备份。命名随安装方式而异，必须都覆盖（2026-09-03 修正）：
            #   pkg 版(FreeBSD)：1788441708_2026_09_03_19.2.4_gitlab_backup.tar
            #   omnibus：        1690000000_2026_09_03_16.3.0_gitlab_backup.tar
            #   通用兜底：      *_gitlab_backup.tar
            '_gitlab_backup\.tar$' {
                $type = 'GitLab 全量备份(rake)'
                $valid = '有效'
                # 不依赖 tar（沙箱内 tar.exe 可能不可用）；用「重置日 + 文件大小」启发式判断价值
                $reset = Get-Date '2026-08-31 05:57'
                if ($f.LastWriteTime -lt $reset) {
                    $note = '重置前备份(2026-08-31 实例已清空)，大概率无用'
                    $valid = '⚠️ 疑似无用'
                }
                # 实测：含 DB + 3 仓库的备份约 119MB；重置前的空壳仅 0.9MB
                if ($sizeMB -lt 1.0) {
                    $note += '；文件过小(<1MB)，疑为空壳'
                    $valid = '⚠️ 疑似无用'
                } elseif ($sizeMB -lt 10.0) {
                    $note += '；偏小(<10MB)，建议确认是否含仓库'
                }
            }
            'gitlab-config-\d{8}(-\d{6})?\.tgz$' { $type = 'GitLab 配置备份'; $valid = '有效' }
            'workflows-\d{8}-\d{6}\.json$'   { $type = 'n8n 工作流导出'; $valid = '存在' }
            'n8n-data-\d{8}-\d{6}\.tgz$'     { $type = 'n8n 数据卷打包'; $valid = '存在' }
            '\.vmdk$' {
                if ($p -like '*\vm\snapshots*') {
                    $type = 'VM 磁盘(VMDK 克隆)'; $valid = '整机级克隆'
                    $note = 'sha256 见同目录 manifest.json'
                } else {
                    $type = 'VM 磁盘(VMDK 遗留)'; $valid = 'legacy'
                    $note = '迁移遗留离线副本，非日常备份'
                }
            }
            '\.vhdx$' { $type = 'VM 历史档案(Hyper-V vhdx)'; $valid = '历史'; $note = 'Hyper-V 迁移遗留，仅归档' }
            '\.ova$' { $type = 'VM 导出(.ova)'; $valid = '存在'; $note = '历史档案' }
            '\.vbox$' { $type = 'VM 运行文件'; $valid = '—'; $note = '非备份(VM 配置)' }
            '\.vbox-prev$' { $type = 'VM 运行文件'; $valid = '—'; $note = '非备份(VM 配置备份)' }
            '\.\d+$' { $type = 'VM 运行文件'; $valid = '—'; $note = '非备份(日志轮转)' }
            '\.log$' { $type = '日志'; $valid = '—'; $note = '非备份' }
            default { $type = "其他($ext)"; $valid = '' }
        }

        $rows += [PSCustomObject]@{
            Kind     = $r.Kind
            Type     = $type
            Name     = $f.Name
            Date     = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
            SizeMB   = $sizeMB
            Valid    = $valid
            Note     = $note
            FullPath = $f.FullName
        }
    }
}

if ($Json) {
    $rows | ConvertTo-Json -Depth 3
    return
}

# 表格输出
Write-Output "=== 备份清单（生成于 $(Get-Date -Format 'yyyy-MM-dd HH:mm')）==="
Write-Output ""
$rows | Format-Table -AutoSize Kind, Type, Name, Date, @{L='Size(MB)';E={$_.SizeMB}}, Valid, Note

$total = $rows.Count
$valid = ($rows | Where-Object { $_.Valid -like '有效*' -or $_.Valid -eq '存在' -or $_.Valid -eq '整机级克隆' -or $_.Valid -eq 'legacy' }).Count
$warn  = ($rows | Where-Object { $_.Valid -like '⚠️*' }).Count
Write-Output "汇总：共 $total 项，有效/存在 $valid，疑似无效 $warn"
Write-Output "提示：清理疑似无效备份前请先人工确认（脚本不自动删除）。日常备份入口：scripts\backup-all.ps1"
