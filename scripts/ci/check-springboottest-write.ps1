#!/usr/bin/env pwsh
<#
.SYNOPSIS
    I214 第 3 期 CI 守门 · 脚本 3：列出「@SpringBootTest 且含写库语句但无 @Transactional」的测试类。

.DESCRIPTION
    扫描 backend/src/test/java/**/*.java，找出同时满足以下条件的类：
      1. 类上有 @SpringBootTest 注解
      2. 类体内出现 INSERT / UPDATE / DELETE 关键字（字符串字面量内）
      3. 类级别没有 @Transactional 注解

    语义（重要）：
      本脚本是 **WARN 级**，不是 ERROR 级。
      I214 第 2 期已把 20+ 个测试类迁到隔离测试库 meiyetec_test（3309），
      它们写库是「预期行为」，不是缺陷。
      本脚本的作用是 **防止未来新增又写业务库的测试类**，
      而不是「消灭所有写库类」。

    输出：<类名>  <文件路径>
    退出码：恒为 0（WARN 不阻断 CI）。

.NOTES
    PowerShell 7 语法（pwsh）。
    失败处理：无（不阻断）；CI 中以 WARN 形式呈现输出，供人工复核。
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = ""
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---------- 路径解析 ----------
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $ProjectRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
}
$ProjectRoot = (Resolve-Path $ProjectRoot).Path

$testJavaRoot = Join-Path $ProjectRoot 'backend/src/test/java'

if (-not (Test-Path $testJavaRoot)) {
    Write-Host "[FAIL] check-springboottest-write: 找不到目录 $testJavaRoot" -ForegroundColor Red
    exit 1
}

# ---------- 扫描 ----------
$springBootRe = [regex]::new('@SpringBootTest')
$writeRe      = [regex]::new('(?i)\b(INSERT\s+INTO|UPDATE\s+\w|DELETE\s+FROM)\b')
$transactionRe = [regex]::new('(?m)^\s*@Transactional\b')

$found = New-Object System.Collections.Generic.List[string]
$totalClasses = 0

foreach ($file in Get-ChildItem -Path $testJavaRoot -Recurse -Filter '*.java' -File) {
    $content = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue
    if ([string]::IsNullOrEmpty($content)) { continue }
    $totalClasses++

    if (-not $springBootRe.IsMatch($content)) { continue }     # 非 @SpringBootTest
    if (-not $writeRe.IsMatch($content)) { continue }          # 无写库语句
    if ($transactionRe.IsMatch($content)) { continue }         # 类级 @Transactional 已隔离

    # 取类名：public class X / class X / public final class X
    $nameMatch = [regex]::Match($content, '(?m)^\s*(?:public\s+|final\s+|abstract\s+)*class\s+(?<cls>\w+)')
    $clsName = if ($nameMatch.Success) { $nameMatch.Groups['cls'].Value } else { '<unknown>' }

    $rel = $file.FullName.Replace($ProjectRoot, '').TrimStart('/', '\')
    $found.Add($clsName + "  " + $rel)
}

# ---------- 输出 ----------
if ($found.Count -gt 0) {
    Write-Host "[WARN] check-springboottest-write: $($found.Count) 个 @SpringBootTest 类含写库语句且无类级 @Transactional" -ForegroundColor Yellow
    Write-Host "说明：I214 第 2 期已迁至隔离测试库 meiyetec_test(3309)，这些为预期行为；本 WARN 用于人工复核新增类。" -ForegroundColor DarkGray
    Write-Host "扫描类数: $totalClasses" -ForegroundColor DarkGray
    foreach ($f in $found) { Write-Host $f }
    exit 0
}

Write-Host "[OK] check-springboottest-write: 未发现可疑类（扫描 $totalClasses 个类）" -ForegroundColor Green
exit 0
