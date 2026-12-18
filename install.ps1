#Requires -Version 5.1
<#
.SYNOPSIS
    把 dsh-dotfiles 安装到 %USERPROFILE%\.dsh，覆盖前自动备份，装完逐个校验。

.DESCRIPTION
    - 只覆盖本包管理的文件；.env / .credentials.yaml / sessions 等一律不碰
    - profiles\desktop\package.json 做合并（保留本机已装插件），不整体覆盖
    - 每个被覆盖的文件先备份到 <DshHome>\.install-backup\<时间戳>\，并写 manifest.json
    - 装完用 SHA256 逐个比对，任何不一致以退出码 1 结束
    - 退出码：0 成功 / 1 失败 / 2 用户取消

.PARAMETER DshHome
    目标目录，默认 %USERPROFILE%\.dsh

.PARAMETER Force
    跳过确认提示，用于无人值守

.PARAMETER DryRun
    只打印计划，不写任何文件（别名 -WhatIf）

.PARAMETER Rollback
    回滚到备份批次：-Rollback 回滚最近一次，-Rollback -Stamp 20250101-120000 指定批次

.PARAMETER Stamp
    配合 -Rollback 指定批次号

.PARAMETER KeepBackups
    保留最近几个备份批次，默认 5，更早的自动清理

.EXAMPLE
    .\install.ps1 -DryRun          # 只显示计划，不写盘
    .\install.ps1                  # 正常安装（会要求确认一次）
    .\install.ps1 -Force           # 无人值守安装
    .\install.ps1 -Rollback        # 回滚最近一次
#>
[CmdletBinding()]
param(
    [string]$DshHome = (Join-Path $env:USERPROFILE '.dsh'),
    [switch]$Force,
    [Alias('WhatIf')][switch]$DryRun,
    [switch]$Rollback,
    [string]$Stamp = '',
    [int]$KeepBackups = 5
)

$ErrorActionPreference = 'Stop'

$src = $PSScriptRoot
if (-not $src) { $src = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $DshHome) { $DshHome = Join-Path $env:USERPROFILE '.dsh' }
$dshHome = [IO.Path]::GetFullPath($DshHome)
$backupRoot = Join-Path $dshHome '.install-backup'

# 本包管理的文件（相对路径，源和目标一致）
$copyList = @(
    'AGENTS.md'
    'docs\DSH省token手册.md'
)
# 按顶层条目合并：带 # magpie 标记的条目以本机为准（magpie 会持续重写它们）
$patchList = @('profiles\desktop\cordis.patch.yml')
# 按 JSON 合并：保留本机已装插件
$mergeList = @('profiles\desktop\package.json')
# 按内部配置补齐（缺键才写，已有值不动）
$yamlList = @('settings.yaml')
$skillTree = 'skills\dsh-doc'

$manifest = New-Object System.Collections.ArrayList

function Write-Head([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Write-Ok([string]$t)   { Write-Host "  [ok]   $t" -ForegroundColor Green }
function Write-Same([string]$t) { Write-Host "  [same] $t" -ForegroundColor DarkGray }
function Write-Note([string]$t) { Write-Host "  [note] $t" -ForegroundColor Yellow }
function Write-Bad([string]$t)  { Write-Host "  [fail] $t" -ForegroundColor Red }
function Write-Plan([string]$t) { Write-Host "  [plan] $t" -ForegroundColor Yellow }
function Write-Keep([string]$t) { Write-Host "  [keep] $t" -ForegroundColor DarkCyan }

# 后台作业 / 无控制台的宿主里 Read-Host 会卡死，先判断能不能问
function Test-CanPrompt {
    if ($Host.Name -eq 'ServerRemoteHost') { return $false }
    try { $null = $Host.UI.RawUI.WindowTitle } catch { return $false }
    return $true
}

function Get-Hash([string]$p) {
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
}

# 备份单个目标文件；返回是否原本存在
function Backup-Target([string]$rel) {
    $to = Join-Path $dshHome $rel
    $existed = Test-Path -LiteralPath $to -PathType Leaf
    $hashBefore = $null
    $bakRel = $null
    if ($existed) {
        $hashBefore = Get-Hash $to
        $bakRel = Join-Path $Stamp $rel
        $bakFull = Join-Path $backupRoot $bakRel
        $parent = Split-Path $bakFull -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Copy-Item -LiteralPath $to -Destination $bakFull -Force
    }
    [void]$manifest.Add([ordered]@{
        rel           = $rel
        existedBefore = $existed
        backup        = $bakRel
        hashBefore    = $hashBefore
    })
    return $existed
}

# 安装一个文件：同内容跳过，否则备份 + 覆盖 + 校验
function Install-One([string]$rel) {
    $from = Join-Path $src $rel
    $to   = Join-Path $dshHome $rel
    $hashSrc = Get-Hash $from
    $hashDst = Get-Hash $to
    if ($hashSrc -and $hashSrc -eq $hashDst) { Write-Same $rel; return $true }

    if ($DryRun) {
        if ($null -eq $hashDst) { Write-Plan "$rel（新建）" } else { Write-Plan "$rel（覆盖，先备份）" }
        return $true
    }

    Backup-Target $rel | Out-Null
    $parent = Split-Path $to -Parent
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Copy-Item -LiteralPath $from -Destination $to -Force

    if ((Get-Hash $to) -ne $hashSrc) { Write-Bad "$rel 校验失败"; return $false }
    Write-Ok $rel
    return $true
}

function Read-TextUtf8([string]$p) { [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) }

# 把 patch 文件切成「前置注释 + 顶层条目」；顶层条目以列 0 的 "- " 开头（- id: / - insert:）
function Split-PatchItems([string[]]$lines) {
    $pre = New-Object System.Collections.ArrayList
    $items = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($l in $lines) {
        if ($l -match '^- ') {
            if ($cur) { [void]$items.Add($cur) }
            $cur = @{ Key = ''; Lines = (New-Object System.Collections.ArrayList); Magpie = $false }
            [void]$cur.Lines.Add($l)
        } elseif ($cur) {
            [void]$cur.Lines.Add($l)
        } else {
            [void]$pre.Add($l)
        }
    }
    if ($cur) { [void]$items.Add($cur) }

    $insertIndex = 0
    for ($i = 0; $i -lt $items.Count; $i++) {
        $it = $items[$i]
        $first = $it.Lines[0]
        if ($first -match '^- id:\s*(\S+)') { $it.Key = 'id:' + $Matches[1] }
        elseif ($first -match '^- insert:') { $it.Key = 'insert:' + $insertIndex; $insertIndex++ }
        else { $it.Key = 'raw:' + $i }
        $head = (@($it.Lines) | Select-Object -First 3) -join "`n"
        if ($head -match '#\s*magpie\b') { $it.Magpie = $true }
    }
    return @{ Pre = $pre; Items = $items }
}

# cordis.patch.yml 合并：magpie 托管的条目用本机的，其余用本包的；本机多出来的条目原样保留
function Merge-Patch([string]$srcPath, [string]$dstPath) {
    $repo = Split-PatchItems ([IO.File]::ReadAllLines($srcPath, [Text.Encoding]::UTF8))
    $live = Split-PatchItems ([IO.File]::ReadAllLines($dstPath, [Text.Encoding]::UTF8))

    $liveMap = @{}
    foreach ($it in $live.Items) { $liveMap[$it.Key] = $it }

    $out = New-Object System.Collections.ArrayList
    $kept = New-Object System.Collections.ArrayList
    foreach ($l in $repo.Pre) { [void]$out.Add($l) }

    foreach ($it in $repo.Items) {
        if ($it.Magpie -and $liveMap.ContainsKey($it.Key)) {
            $use = $liveMap[$it.Key].Lines
            if ((($use -join "`n") -ne ($it.Lines -join "`n"))) { [void]$kept.Add($it.Key) }
        } else {
            $use = $it.Lines
        }
        foreach ($l in $use) { [void]$out.Add($l) }
    }

    $repoKeys = @($repo.Items | ForEach-Object { $_.Key })
    foreach ($it in $live.Items) {
        if ($repoKeys -notcontains $it.Key) { foreach ($l in $it.Lines) { [void]$out.Add($l) } }
    }

    return @{ Text = (($out -join "`n") + "`n"); Kept = $kept }
}

function Install-MergedPatch([string]$rel) {
    $from = Join-Path $src $rel
    $to = Join-Path $dshHome $rel
    if (-not (Test-Path -LiteralPath $to -PathType Leaf)) { return (Install-One $rel) }

    $m = Merge-Patch $from $to
    $current = Read-TextUtf8 $to
    if ($current.TrimEnd([char[]]"`r`n") -eq $m.Text.TrimEnd([char[]]"`r`n")) { Write-Same $rel; return $true }
    if ($m.Kept.Count -gt 0) { Write-Note "$rel 保留本机 magpie 条目：$($m.Kept -join ', ')" }

    if ($DryRun) { Write-Plan "$rel（合并：magpie 条目用本机，其余覆盖）"; return $true }

    Backup-Target $rel | Out-Null
    [IO.File]::WriteAllText($to, $m.Text, (New-Object System.Text.UTF8Encoding($false)))
    if ((Read-TextUtf8 $to) -ne $m.Text) { Write-Bad "$rel 校验失败"; return $false }
    Write-Ok $rel
    return $true
}

function Read-LinesUtf8([string]$p) { [IO.File]::ReadAllLines($p, [Text.Encoding]::UTF8) }

# 去掉尾部空行后按 LF 拼回文本，末尾补一个换行
function Join-Lines($lines) {
    $i = $lines.Count - 1
    while ($i -ge 0 -and $lines[$i].Trim() -eq '') { $i-- }
    $keep = New-Object System.Collections.ArrayList
    for ($k = 0; $k -le $i; $k++) { [void]$keep.Add($lines[$k]) }
    return (($keep -join "`n") + "`n")
}

# 块状 YAML 的键路径索引：path -> @{ Line; Indent; IsList }；列表整体当叶子，不进列表内部
function Get-YamlIndex([string[]]$lines) {
    $map = @{}
    $stack = New-Object System.Collections.ArrayList   # @{ Indent; Path }
    $listIndent = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $raw = $lines[$i]
        $trim = $raw.Trim()
        if ($trim -eq '' -or $trim.StartsWith('#')) { continue }
        $indent = $raw.Length - $raw.TrimStart(' ').Length
        if ($listIndent -ge 0 -and $indent -gt $listIndent) { continue }
        $listIndent = -1
        while ($stack.Count -gt 0 -and $stack[$stack.Count - 1].Indent -ge $indent) { $stack.RemoveAt($stack.Count - 1) }

        if ($trim.StartsWith('- ')) {
            if ($stack.Count -gt 0) {
                $p = $stack[$stack.Count - 1].Path
                $map[$p] = @{ Line = $i; Indent = $stack[$stack.Count - 1].Indent; IsList = $true }
                $listIndent = $indent
            }
            continue
        }
        if ($trim -match '^([^:#]+):(\s|$)') {
            $key = $Matches[1].Trim()
            $path = if ($stack.Count -gt 0) { $stack[$stack.Count - 1].Path + '.' + $key } else { $key }
            if (-not $map.ContainsKey($path)) { $map[$path] = @{ Line = $i; Indent = $indent; IsList = $false } }
            [void]$stack.Add(@{ Indent = $indent; Path = $path })
        }
    }
    return $map
}

# 某行所属块的结束行：往下找，遇到缩进 <= indent 的非空行就停
function Get-BlockEnd([string[]]$lines, [int]$start, [int]$indent) {
    $end = $start
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq '') { continue }
        $ind = $lines[$i].Length - $lines[$i].TrimStart(' ').Length
        if ($ind -le $indent) { break }
        $end = $i
    }
    return $end
}

function Shift-Indent([string]$line, [int]$delta) {
    if ($delta -eq 0 -or $line.Trim() -eq '') { return $line }
    if ($delta -gt 0) { return (' ' * $delta) + $line }
    $lead = $line.Length - $line.TrimStart(' ').Length
    return $line.Substring([Math]::Min(-$delta, $lead))
}

# 用包内容补齐本机缺失的键：已有的键一律保留本机的值（magpie 写的值不动），只补缺的块
function Add-MissingYaml([string[]]$pkgLines, [string[]]$baseLines) {
    $pkg = Get-YamlIndex $pkgLines
    $base = Get-YamlIndex $baseLines

    $out = New-Object System.Collections.ArrayList
    foreach ($l in $baseLines) { [void]$out.Add($l) }

    $missing = @()
    foreach ($path in @($pkg.Keys | Sort-Object { $pkg[$_].Line })) {
        if (-not $base.ContainsKey($path)) { $missing += $path }
    }
    if ($missing.Count -eq 0) { return @{ Lines = $out; Added = @() } }

    $lastLine = $baseLines.Count - 1
    while ($lastLine -gt 0 -and $baseLines[$lastLine].Trim() -eq '') { $lastLine-- }

    $plan = @()
    foreach ($path in $missing) {
        $parts = $path.Split('.')
        # 只有「直接父节点已存在」的键才单独插入；父节点整块缺失时由父块一起带进来
        if ($parts.Count -gt 1) {
            $parentPath = ($parts[0..($parts.Count - 2)] -join '.')
            if (-not $base.ContainsKey($parentPath)) { continue }
            $a = $base[$parentPath]
            $anchor = Get-BlockEnd $baseLines $a.Line $a.Indent
            $delta = ($a.Indent + 2) - $pkg[$path].Indent
        } else {
            $anchor = $lastLine
            $delta = -$pkg[$path].Indent
        }
        $p = $pkg[$path]
        $plan += [pscustomobject]@{
            Path     = $path
            Anchor   = $anchor
            PkgStart = $p.Line
            PkgEnd   = (Get-BlockEnd $pkgLines $p.Line $p.Indent)
            Delta    = $delta
        }
    }

    $added = @()
    $extra = @{}
    foreach ($item in ($plan | Sort-Object -Property Anchor -Descending)) {
        $pos = $item.Anchor + $(if ($extra.ContainsKey($item.Anchor)) { $extra[$item.Anchor] } else { 0 })
        $n = 0
        for ($i = $item.PkgStart; $i -le $item.PkgEnd; $i++) {
            $out.Insert($pos + 1 + $n, (Shift-Indent $pkgLines[$i] $item.Delta))
            $n++
        }
        if (-not $extra.ContainsKey($item.Anchor)) { $extra[$item.Anchor] = 0 }
        $extra[$item.Anchor] += $n
        $added += $item.Path
    }
    return @{ Lines = $out; Added = $added }
}

# settings.yaml：按内部配置判断，缺什么补什么，不覆盖本机已有的值
function Install-FillYaml([string]$rel) {
    $from = Join-Path $src $rel
    $to = Join-Path $dshHome $rel
    if (-not (Test-Path -LiteralPath $to -PathType Leaf)) { return (Install-One $rel) }

    $pkgLines = Read-LinesUtf8 $from
    $liveLines = Read-LinesUtf8 $to
    $r = Add-MissingYaml $pkgLines $liveLines

    if ($r.Added.Count -eq 0) { Write-Same "$rel（内部配置齐全）"; return $true }
    if ($DryRun) { Write-Plan "$rel（补齐：$($r.Added -join ', ')）"; return $true }

    Backup-Target $rel | Out-Null
    [IO.File]::WriteAllText($to, (Join-Lines $r.Lines), (New-Object System.Text.UTF8Encoding($false)))

    $again = Add-MissingYaml $pkgLines (Read-LinesUtf8 $to)
    if ($again.Added.Count -gt 0) { Write-Bad "$rel 补齐后仍缺：$($again.Added -join ', ')"; return $false }
    Write-Ok "$rel（补齐：$($r.Added -join ', ')）"
    return $true
}

# 固定 2 空格缩进输出，避免 ConvertTo-Json 把 npm 格式改成难读的样子
function Format-PackageJson($pkg) {
    $q = { param($v) ConvertTo-Json -InputObject ([string]$v) -Compress }
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('{')
    [void]$lines.Add('  "name": ' + (& $q $pkg.name) + ',')
    [void]$lines.Add('  "private": true,')

    $depKeys = @($pkg.dependencies.Keys)
    if ($depKeys.Count -eq 0) {
        [void]$lines.Add('  "dependencies": {},')
    } else {
        [void]$lines.Add('  "dependencies": {')
        for ($i = 0; $i -lt $depKeys.Count; $i++) {
            $sep = if ($i -lt $depKeys.Count - 1) { ',' } else { '' }
            [void]$lines.Add('    ' + (& $q $depKeys[$i]) + ': ' + (& $q $pkg.dependencies[$depKeys[$i]]) + $sep)
        }
        [void]$lines.Add('  },')
    }

    $bundles = @($pkg.dsh.profile.bundles)
    [void]$lines.Add('  "dsh": {')
    [void]$lines.Add('    "profile": {')
    if ($bundles.Count -eq 0) {
        [void]$lines.Add('      "bundles": []')
    } else {
        [void]$lines.Add('      "bundles": [')
        for ($i = 0; $i -lt $bundles.Count; $i++) {
            $sep = if ($i -lt $bundles.Count - 1) { ',' } else { '' }
            [void]$lines.Add('        ' + (& $q $bundles[$i]) + $sep)
        }
        [void]$lines.Add('      ]')
    }
    [void]$lines.Add('    }')
    [void]$lines.Add('  }')
    [void]$lines.Add('}')
    return ($lines -join "`n") + "`n"
}

# package.json 合并：以本包为基线，保留本机已有的 dependencies 和 bundles
function Install-PackageJson([string]$rel) {
    $from = Join-Path $src $rel
    $to   = Join-Path $dshHome $rel
    $new = Get-Content -LiteralPath $from -Raw -Encoding UTF8 | ConvertFrom-Json
    $old = $null
    if (Test-Path -LiteralPath $to) {
        $old = Get-Content -LiteralPath $to -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    $deps = [ordered]@{}
    if ($old -and $old.dependencies) {
        foreach ($p in $old.dependencies.PSObject.Properties) { $deps[$p.Name] = $p.Value }
    }
    if ($new.dependencies) {
        foreach ($p in $new.dependencies.PSObject.Properties) { $deps[$p.Name] = $p.Value }
    }

    $bundles = New-Object System.Collections.ArrayList
    foreach ($b in @($new.dsh.profile.bundles)) { if ($b -and -not $bundles.Contains($b)) { [void]$bundles.Add($b) } }
    $extra = New-Object System.Collections.ArrayList
    if ($old -and $old.dsh -and $old.dsh.profile) {
        foreach ($b in @($old.dsh.profile.bundles)) {
            if ($b -and -not $bundles.Contains($b)) { [void]$bundles.Add($b); [void]$extra.Add($b) }
        }
    }

    $merged = [ordered]@{
        name         = $new.name
        private      = $true
        dependencies = $deps
        dsh          = [ordered]@{ profile = [ordered]@{ bundles = @($bundles) } }
    }
    $text = Format-PackageJson $merged

    $current = $null
    if (Test-Path -LiteralPath $to) { $current = [IO.File]::ReadAllText($to) }
    if ($current -and $current.Trim() -eq $text.Trim()) { Write-Same $rel; return $true }

    if ($extra.Count -gt 0) { Write-Note "$rel 合并保留本机插件：$($extra -join ', ')" }

    if ($DryRun) {
        if ($current) { Write-Plan "$rel（合并后覆盖，先备份）" } else { Write-Plan "$rel（新建）" }
        return $true
    }

    Backup-Target $rel | Out-Null
    $parent = Split-Path $to -Parent
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [IO.File]::WriteAllText($to, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Ok $rel
    return $true
}

# 技能目录逐文件安装；本机多出来的文件只提示，不删除
function Install-SkillTree([string]$rel) {
    $fromRoot = Join-Path $src $rel
    if (-not (Test-Path -LiteralPath $fromRoot)) { Write-Note "$rel 不存在，跳过"; return $true }
    $ok = $true
    foreach ($f in Get-ChildItem -LiteralPath $fromRoot -Recurse -File) {
        $r = $rel + $f.FullName.Substring($fromRoot.Length)
        if (-not (Install-One $r)) { $ok = $false }
    }
    $toRoot = Join-Path $dshHome $rel
    if (Test-Path -LiteralPath $toRoot) {
        $extras = Get-ChildItem -LiteralPath $toRoot -Recurse -File | Where-Object {
            $r = $rel + $_.FullName.Substring($toRoot.Length)
            -not (Test-Path -LiteralPath (Join-Path $src $r))
        }
        foreach ($e in $extras) { Write-Note "本机多出（未删除）：$($e.FullName)" }
    }
    return $ok
}

function Invoke-Rollback([string]$which) {
    if (-not (Test-Path -LiteralPath $backupRoot)) { throw "没有备份目录 $backupRoot，无可回滚内容。" }
    $sets = @(Get-ChildItem -LiteralPath $backupRoot -Directory |
        Where-Object { $_.Name -match '^\d{8}-\d{6}$' } | Sort-Object Name -Descending)
    if ($sets.Count -eq 0) { throw "没有可用备份批次。" }
    $set = if ($which) { $sets | Where-Object { $_.Name -eq $which } } else { $sets[0] }
    if (-not $set) { throw "找不到备份批次 '$which'。可用：$($sets.Name -join ', ')" }

    $mf = Join-Path $set.FullName 'manifest.json'
    if (-not (Test-Path -LiteralPath $mf)) { throw "备份不完整：缺少 $mf" }
    $entries = Get-Content -LiteralPath $mf -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($entries -isnot [array]) { $entries = @($entries) }

    Write-Head "回滚到 $($set.Name)"
    foreach ($e in $entries) {
        $to = Join-Path $dshHome $e.rel
        if ($DryRun) { Write-Plan $e.rel; continue }
        if ($e.existedBefore) {
            $bak = Join-Path $backupRoot $e.backup
            if (-not (Test-Path -LiteralPath $bak)) { Write-Bad "$($e.rel) 备份缺失：$bak"; continue }
            $parent = Split-Path $to -Parent
            if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item -LiteralPath $bak -Destination $to -Force
            Write-Ok "还原 $($e.rel)"
        } elseif (Test-Path -LiteralPath $to) {
            Remove-Item -LiteralPath $to -Force
            Write-Ok "移除 $($e.rel)（安装前不存在）"
        }
    }
}

# ---------------------------------------------------------------- 主流程

Write-Host "dsh-dotfiles 安装器" -ForegroundColor Cyan
Write-Host "  来源: $src"
Write-Host "  目标: $dshHome"

if ($Rollback) {
    if ($Stamp) { $Stamp = $Stamp.Trim() }
    Invoke-Rollback $Stamp
    if ($DryRun) { Write-Host ''; Write-Host '以上为 -DryRun 计划，未改动任何文件。' -ForegroundColor Yellow }
    exit 0
}

# 预检
if (-not (Test-Path -LiteralPath $dshHome -PathType Container)) {
    throw "找不到 $dshHome。请先安装并启动一次 DeepSeek Harness，再运行本脚本。"
}
if (-not (Test-Path -LiteralPath (Join-Path $dshHome 'profiles\desktop') -PathType Container)) {
    throw "$dshHome\profiles\desktop 不存在。请先启动一次 DeepSeek Harness 生成配置，再运行本脚本。"
}
$missing = @()
foreach ($rel in ($copyList + $patchList + $mergeList + $yamlList)) {
    if (-not (Test-Path -LiteralPath (Join-Path $src $rel) -PathType Leaf)) { $missing += $rel }
}
if ($missing.Count -gt 0) {
    throw "源文件缺失（本包不完整，请重新获取 dsh-dotfiles）：`n  " + ($missing -join "`n  ")
}

$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

$running = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    Write-Note "检测到 DSH 正在运行（$($running.Count) 个进程）：装完请重启，配置才会生效。"
}

if (-not $Force -and -not $DryRun) {
    if (-not (Test-CanPrompt)) {
        Write-Host '当前宿主无法交互确认，请加 -Force 重跑（或先 -DryRun 看计划）。' -ForegroundColor Red
        exit 2
    }
    Write-Host ''
    $ans = Read-Host "确认写入 $dshHome ？覆盖前自动备份到 .install-backup\$Stamp（y 继续 / 其他取消）"
    if ($ans -notmatch '^(y|yes)$') {
        Write-Host '已取消，未改动任何文件。' -ForegroundColor Yellow
        exit 2
    }
}

$allOk = $true

Write-Head '配置文件'
foreach ($rel in $copyList) { if (-not (Install-One $rel)) { $allOk = $false } }
foreach ($rel in $patchList) { if (-not (Install-MergedPatch $rel)) { $allOk = $false } }
foreach ($rel in $mergeList) { if (-not (Install-PackageJson $rel)) { $allOk = $false } }
foreach ($rel in $yamlList) { if (-not (Install-FillYaml $rel)) { $allOk = $false } }

Write-Head '技能目录'
if (-not (Install-SkillTree $skillTree)) { $allOk = $false }

if ($DryRun) {
    Write-Host ''
    Write-Host '以上为 -DryRun 计划，未改动任何文件。' -ForegroundColor Yellow
    exit 0
}

if ($manifest.Count -gt 0) {
    $mfDir = Join-Path $backupRoot $Stamp
    if (-not (Test-Path -LiteralPath $mfDir)) { New-Item -ItemType Directory -Path $mfDir -Force | Out-Null }
    $mf = Join-Path $mfDir 'manifest.json'
    $json = ConvertTo-Json -InputObject $manifest.ToArray() -Depth 5
    [IO.File]::WriteAllText($mf, $json, (New-Object System.Text.UTF8Encoding($true)))
    Write-Host ''
    Write-Host "备份: $mfDir" -ForegroundColor DarkGray
    Write-Host "回滚: .\install.cmd -Rollback" -ForegroundColor DarkGray
}

# 只清理本脚本自己生成的批次目录
if ($KeepBackups -gt 0 -and (Test-Path -LiteralPath $backupRoot)) {
    $old = @(Get-ChildItem -LiteralPath $backupRoot -Directory |
        Where-Object { $_.Name -match '^\d{8}-\d{6}$' } | Sort-Object Name -Descending | Select-Object -Skip $KeepBackups)
    foreach ($d in $old) {
        if ($d.FullName.StartsWith($backupRoot, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $d.FullName -Recurse -Force
        }
    }
}

Write-Host ''
if ($allOk) {
    Write-Host '文件已就位并校验通过。还差两件事：' -ForegroundColor Green
    Write-Host '  1) 密钥：在 %USERPROFILE%\.dsh\.env 写 MAGPIE_GATEWAY_KEY=... ，或让 magpie 重新接入。'
    Write-Host '  2) 重启 DeepSeek Harness，新建会话验证（设置 → 通用 → 智能体预设 应显示「高效编码」）。'
    exit 0
} else {
    Write-Host '有文件未通过校验，见上面 [fail]。可用 -Rollback 回到安装前。' -ForegroundColor Red
    exit 1
}
