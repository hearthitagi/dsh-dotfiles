$ErrorActionPreference = 'Stop'
$ps1 = 'D:\code\dsh-dotfiles\install.ps1'
$cmd = 'D:\code\dsh-dotfiles\install.cmd'
$fail = 0
function Check([string]$name, [bool]$ok) {
    if ($ok) { Write-Host "  PASS  $name" -ForegroundColor Green }
    else { Write-Host "  FAIL  $name" -ForegroundColor Red; $script:fail++ }
}

# 归一化编码：UTF-8 BOM + CRLF
$t = [IO.File]::ReadAllText($ps1, [Text.Encoding]::UTF8) -replace "`r`n", "`n" -replace "`n", "`r`n"
[IO.File]::WriteAllText($ps1, $t, (New-Object System.Text.UTF8Encoding($true)))
$b = [IO.File]::ReadAllBytes($ps1)
Check 'install.ps1 是 UTF-8 BOM + CRLF' ((($b[0..2] -join ',') -eq '239,187,191') -and (([regex]::Matches([Text.Encoding]::UTF8.GetString($b), "`r`n")).Count -gt 100))

# 本机 magpie 托管的条目：内容故意与包内不同，安装后必须原样保留
$fakePatch = @'
# 本机 live 版本（magpie 会重写这一块）
- id: llm-pi-ai # magpie
  name: "@deepseek-ai/dsh-llm-pi-ai"
  config:
    providers:
      magpie:
        displayName: Magpie
        models:
          - id: group/never-stuck
            maxTokens: 111111
- id: my-custom-entry
  name: "user-local"
  config:
    keep: true
'@

function New-FakeHome([bool]$withSettings, [bool]$withPatch = $true) {
    $tmp = Join-Path $env:TEMP ('dsh-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $fake = Join-Path $tmp '.dsh'
    New-Item -ItemType Directory -Path (Join-Path $fake 'profiles\desktop') -Force | Out-Null
    if ($withSettings) { Set-Content (Join-Path $fake 'settings.yaml') "old: true`n" -NoNewline }
    Set-Content (Join-Path $fake 'AGENTS.md') "old rules`n" -NoNewline
    if ($withPatch) { Set-Content (Join-Path $fake 'profiles\desktop\cordis.patch.yml') $fakePatch -NoNewline }
    @'
{
  "name": "dsh-profile-desktop",
  "private": true,
  "dependencies": {
    "dsh-caveman": "github:stevenwang15/dsh-caveman#v0.2.2"
  },
  "dsh": {
    "profile": {
      "bundles": [
        "@deepseek-ai/dsh-base",
        "@deepseek-ai/dsh-web-app",
        "dsh-caveman"
      ]
    }
  }
}
'@ | Set-Content (Join-Path $fake 'profiles\desktop\package.json') -NoNewline
    Set-Content (Join-Path $fake '.env') "MAGPIE_GATEWAY_KEY=secret`n" -NoNewline
    return $fake
}

$fake = New-FakeHome $true
$before = @{
    settings = (Get-FileHash (Join-Path $fake 'settings.yaml')).Hash
    agents   = (Get-FileHash (Join-Path $fake 'AGENTS.md')).Hash
    pkg      = (Get-FileHash (Join-Path $fake 'profiles\desktop\package.json')).Hash
    env      = (Get-FileHash (Join-Path $fake '.env')).Hash
}

Write-Host "`n[1] -DryRun 不写盘" -ForegroundColor Cyan
& $ps1 -DshHome $fake -DryRun *>&1 | Out-Null
Check 'DryRun 退出码 0' ($LASTEXITCODE -eq 0)
Check 'DryRun 没写 settings.yaml' ((Get-FileHash (Join-Path $fake 'settings.yaml')).Hash -eq $before.settings)
Check 'DryRun 没写 cordis.patch.yml' ((Get-Content (Join-Path $fake 'profiles\desktop\cordis.patch.yml') -Raw) -match '111111')
Check 'DryRun 没建 skills' (-not (Test-Path (Join-Path $fake 'skills\dsh-doc')))
Check 'DryRun 没建备份目录' (-not (Test-Path (Join-Path $fake '.install-backup')))

Write-Host "`n[2] 正式安装" -ForegroundColor Cyan
$out2 = & $ps1 -DshHome $fake -Force *>&1
Check '安装退出码 0' ($LASTEXITCODE -eq 0)
$patch = Get-Content (Join-Path $fake 'profiles\desktop\cordis.patch.yml') -Raw
Check 'magpie 条目保留本机版本（111111）' ($patch -match 'maxTokens: 111111')
Check '本机自加条目保留（my-custom-entry）' ($patch -match 'my-custom-entry')
Check '包的调优条目已应用（spill-policy 6000）' ($patch -match 'maxInlineTokens: 6000')
Check '包的调优条目已应用（preset-efficient）' ($patch -match 'preset-efficient')
Check '包的调优条目已应用（默认预设 efficient）' ($patch -match 'default: efficient')
Check '报告保留了哪些 magpie 条目' (($out2 -join "`n") -match '保留本机 magpie 条目.*llm-pi-ai')
Check 'AGENTS.md 已替换' ((Get-FileHash (Join-Path $fake 'AGENTS.md')).Hash -ne $before.agents)
Check 'docs 手册已装' (Test-Path (Join-Path $fake 'docs\DSH省token手册.md'))
Check 'skills 43 个文件' ((Get-ChildItem (Join-Path $fake 'skills\dsh-doc') -Recurse -File).Count -eq 43)
Check 'settings.yaml 按内部配置补齐（补上 llm-pi-ai）' ((Get-Content (Join-Path $fake 'settings.yaml') -Raw) -match 'llm-pi-ai:')
Check '补齐时保留本机已有键（old: true）' ((Get-Content (Join-Path $fake 'settings.yaml') -Raw) -match 'old: true')
Check '补齐后含 baseURL / models' (((Get-Content (Join-Path $fake 'settings.yaml') -Raw) -match 'baseURL:') -and ((Get-Content (Join-Path $fake 'settings.yaml') -Raw) -match 'group/never-stuck'))
Check '.env 未被改动' ((Get-FileHash (Join-Path $fake '.env')).Hash -eq $before.env)
$pkg = Get-Content (Join-Path $fake 'profiles\desktop\package.json') -Raw
Check 'package.json 保留 dsh-caveman 依赖' ($pkg -match 'dsh-caveman')
Check 'package.json 仍是 2 空格 npm 格式' ($pkg -match '  "name": "dsh-profile-desktop"')
Check 'package.json 可解析' ([bool]($pkg | ConvertFrom-Json))

Write-Host "`n[3] 重复安装幂等（含 magpie 条目不再被判为变更）" -ForegroundColor Cyan
$batches1 = @(Get-ChildItem (Join-Path $fake '.install-backup') -Directory).Count
$out3 = & $ps1 -DshHome $fake -Force *>&1
$batches2 = @(Get-ChildItem (Join-Path $fake '.install-backup') -Directory).Count
Check '第二次安装 cordis.patch.yml 显示 [same]' (($out3 -join "`n") -match '\[same\] profiles\\desktop\\cordis\.patch\.yml')
Check '第二次安装不产生新备份批次' ($batches1 -eq $batches2)
Check '第二次安装 settings.yaml 显示 [same]' (($out3 -join "`n") -match '\[same\] settings\.yaml')

Write-Host "`n[4] 全新机器：没有 settings.yaml 时写入一次" -ForegroundColor Cyan
$fresh = New-FakeHome $false
& $ps1 -DshHome $fresh -Force *>&1 | Out-Null
Check 'settings.yaml 已写入' (Test-Path (Join-Path $fresh 'settings.yaml'))
Check 'settings.yaml 与包内一致' ((Get-FileHash (Join-Path $fresh 'settings.yaml')).Hash -eq (Get-FileHash 'D:\code\dsh-dotfiles\settings.yaml').Hash)
$bare = New-FakeHome $false $false
& $ps1 -DshHome $bare -Force *>&1 | Out-Null
Check '全新机器 patch 直接采用包内容' ((Get-FileHash (Join-Path $bare 'profiles\desktop\cordis.patch.yml')).Hash -eq (Get-FileHash 'D:\code\dsh-dotfiles\profiles\desktop\cordis.patch.yml').Hash)

Write-Host "`n[5] 回滚" -ForegroundColor Cyan
& $ps1 -DshHome $fake -Rollback -Force *>&1 | Out-Null
Check '回滚退出码 0' ($LASTEXITCODE -eq 0)
Check 'AGENTS.md 已还原' ((Get-FileHash (Join-Path $fake 'AGENTS.md')).Hash -eq $before.agents)
Check 'package.json 已还原' ((Get-FileHash (Join-Path $fake 'profiles\desktop\package.json')).Hash -eq $before.pkg)
Check 'cordis.patch.yml 已还原为本机原样' ((Get-Content (Join-Path $fake 'profiles\desktop\cordis.patch.yml') -Raw) -match '111111')
Check '新增的 docs 已移除' (-not (Test-Path (Join-Path $fake 'docs\DSH省token手册.md')))
Check '新增的 skills 已移除' (-not (Test-Path (Join-Path $fake 'skills\dsh-doc\SKILL.md')))

Write-Host "`n[6] 回滚 -DryRun 不动文件" -ForegroundColor Cyan
& $ps1 -DshHome $fake -Force *>&1 | Out-Null
& $ps1 -DshHome $fake -Rollback -DryRun *>&1 | Out-Null
Check 'DryRun 回滚后 skills 仍在' ((Get-ChildItem (Join-Path $fake 'skills\dsh-doc') -Recurse -File).Count -eq 43)

Write-Host "`n[7] 前置条件失败要报错" -ForegroundColor Cyan
$bad = Join-Path $env:TEMP ('nope-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$ErrorActionPreference = 'Continue'
$null = powershell -NoProfile -ExecutionPolicy Bypass -File $ps1 -DshHome $bad -Force 2>$null
$rc1 = $LASTEXITCODE
Check '缺少 .dsh 时退出码 1' ($rc1 -eq 1)
$empty = Join-Path $env:TEMP ('noprofile-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $empty -Force | Out-Null
$null = powershell -NoProfile -ExecutionPolicy Bypass -File $ps1 -DshHome $empty -Force 2>$null
$rc2 = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
Check '缺少 profiles\desktop 时退出码 1' ($rc2 -eq 1)

Write-Host "`n[8] 非交互宿主不加 -Force 要立刻退出（不能卡住）" -ForegroundColor Cyan
$j = Start-Job -ScriptBlock { param($p, $h) & $p -DshHome $h *>&1 | Out-String } -ArgumentList $ps1, $fake
$done = Wait-Job $j -Timeout 20
if ($done) {
    $out8 = Receive-Job $j
    Check '非交互宿主 20s 内退出（没卡在 Read-Host）' $true
    Check '提示改用 -Force' ($out8 -match '\-Force')
} else {
    Check '非交互宿主 20s 内退出（没卡在 Read-Host）' $false
}
Stop-Job $j -ErrorAction SilentlyContinue
Remove-Job $j -Force

Write-Host "`n[9] install.cmd 入口（双击路径）" -ForegroundColor Cyan
$env:DSH_NO_PAUSE = '1'
$out = cmd /c "`"$cmd`" -DshHome `"$fresh`" -DryRun" 2>&1
Check 'install.cmd 退出码 0' ($LASTEXITCODE -eq 0)
Check 'install.cmd 有中文输出' (($out -join "`n") -match '\[(plan|same|keep)\]')
$out2 = cmd /c "`"$cmd`" -DshHome `"$fresh`" -Rollback -DryRun" 2>&1
Check 'install.cmd 透传参数' ($LASTEXITCODE -eq 0 -and ($out2 -join "`n") -match '回滚到')

Write-Host ''
if ($fail -eq 0) { Write-Host 'ALL PASS' -ForegroundColor Green }
else { Write-Host "$fail FAILED" -ForegroundColor Red }

# 清理本次在 %TEMP% 造的假 .dsh（$fake 指向 ...\dsh-test-xxx\.dsh，连父目录一起删）
foreach ($d in @((Split-Path $fake -Parent), (Split-Path $fresh -Parent), (Split-Path $bare -Parent), $bad, $empty)) {
    if ($d -and (Test-Path -LiteralPath $d) -and $d.StartsWith($env:TEMP, [StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($fail -eq 0) { exit 0 } else { exit 1 }
