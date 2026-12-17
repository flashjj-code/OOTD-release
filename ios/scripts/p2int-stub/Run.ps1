#requires -Version 7.0
<#
.SYNOPSIS
  Windows（无 Xcode）本地验证 V2.3 P2 集成：AICapture + P3 CaptureService stub 驱动、
  双 CutoutQueue 竞态 stub 驱动、A–G 引擎期望模拟、AIScenarioTests/CutoutQueueRaceTests 类型检查、swiftc -parse。

.DESCRIPTION
  在仓库根目录运行（或任意目录直接运行本脚本，脚本会切到仓库根）：
    pwsh -File ios/scripts/p2int-stub/Run.ps1
  只做本地静态/纯逻辑验证；真实 XCTest（UIKit/SwiftData/ImageIO）仍需 macOS 模拟器 CI。
#>
param(
    [switch]$SkipStub,
    [switch]$SkipEngineSim,
    [switch]$SkipTypecheck
)
$ErrorActionPreference = "Stop"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
Push-Location $root
$tmp = Join-Path $root ".p2int-stub-tmp"
try {
    # Windows 上 swiftc 启动时若环境变量里同时存在大小写不同的代理键（http_proxy/HTTP_PROXY），
    # Swift 运行时会以 "Duplicate values for key" 崩溃；统一在本次进程清空。
    foreach ($key in @("http_proxy", "https_proxy", "no_proxy", "all_proxy",
                       "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY")) {
        Set-Item -Path ("Env:" + $key) -Value $null -ErrorAction SilentlyContinue
    }
    $swiftc = Get-Command swiftc -ErrorAction SilentlyContinue
    if (-not $swiftc) { throw "找不到 swiftc；请先安装 Swift for Windows 工具链并加入 PATH。" }

    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    if (-not $SkipStub) {
        Write-Host "== 1/5 AICapture + P3 CaptureService Windows stub 驱动 =="
        Copy-Item "ios/OOTD/Intents/AICapture.swift" (Join-Path $tmp "AICapture.swift") -Force
        # P3 CaptureService.swift 以主线为准（96ba012： CaptureTransaction 整批回滚/CaptureService 新语义）；
        # Windows 无 UIKit，构建副本时仅删去 `import UIKit`（该文件只用到 Foundation）。
        Get-Content "ios/OOTD/Media/CaptureService.swift" |
            Where-Object { $_ -notmatch '^import UIKit$' } |
            Set-Content -Encoding utf8NoBOM -Path (Join-Path $tmp "CaptureService.swift")
        & $swiftc -parse-as-library -suppress-warnings `
            -o (Join-Path $tmp "stub.exe") `
            (Join-Path $tmp "AICapture.swift") `
            (Join-Path $tmp "CaptureService.swift") `
            "ios/OOTD/Media/CaptureTransaction.swift" `
            (Join-Path $PSScriptRoot "Stubs.swift") `
            (Join-Path $PSScriptRoot "Driver.swift")
        if ($LASTEXITCODE -ne 0) { throw "AICapture stub 编译失败" }
        & (Join-Path $tmp "stub.exe")
        if ($LASTEXITCODE -ne 0) { throw "AICapture stub 用例失败" }

        Write-Host "== 2/5 双 CutoutQueue 竞态 stub 驱动（真实 CutoutQueue.swift + 内存桩） =="
        # 构建副本仅去掉 `import Combine`；@Published/ObservableObject 由 CutoutRaceDriver.swift 桩提供。
        Get-Content "ios/OOTD/Media/CutoutQueue.swift" |
            Where-Object { $_ -notmatch '^import Combine$' } |
            Set-Content -Encoding utf8NoBOM -Path (Join-Path $tmp "CutoutQueue.swift")
        & $swiftc -parse-as-library -swift-version 5 -suppress-warnings `
            -o (Join-Path $tmp "cutoutrace.exe") `
            (Join-Path $tmp "CutoutQueue.swift") `
            (Join-Path $PSScriptRoot "Stubs.swift") `
            (Join-Path $PSScriptRoot "CutoutRaceDriver.swift")
        if ($LASTEXITCODE -ne 0) { throw "CutoutQueue 竞态 stub 编译失败" }
        & (Join-Path $tmp "cutoutrace.exe")
        if ($LASTEXITCODE -ne 0) { throw "CutoutQueue 竞态 stub 用例失败" }
    }

    if (-not $SkipEngineSim) {
        Write-Host "== 3/5 A–G 引擎期望模拟（真实引擎文件） =="
        & $swiftc -parse-as-library -suppress-warnings `
            -o (Join-Path $tmp "enginesim.exe") `
            (Join-Path $PSScriptRoot "EngineSim.swift") `
            (Join-Path $PSScriptRoot "SimStubs.swift") `
            "ios/OOTD/Engine/ColorEngine.swift" `
            "ios/OOTD/Engine/EngineTypes.swift" `
            "ios/OOTD/Engine/TripTendency.swift" `
            "ios/OOTD/Engine/MatcherEngine.swift" `
            "ios/OOTD/Engine/PackingEngine.swift" `
            "ios/OOTD/Engine/SimilarityEngine.swift"
        if ($LASTEXITCODE -ne 0) { throw "EngineSim 编译失败" }
        & (Join-Path $tmp "enginesim.exe")
        if ($LASTEXITCODE -ne 0) { throw "EngineSim 运行失败" }
    }

    if (-not $SkipTypecheck) {
        Write-Host "== 4/5 AIScenarioTests + CutoutQueueRaceTests 类型检查（桩模块） =="
        $scenario = Get-Content "ios/OOTDTests/AIScenarioTests.swift"
        $scenario = @("import Foundation") + ($scenario | Where-Object {
            $_ -notmatch '^import (AppIntents|UIKit|XCTest)$' -and $_ -notmatch '^@testable import OOTD$'
        })
        Set-Content -Encoding utf8NoBOM -Path (Join-Path $tmp "ScenarioCopy.swift") -Value $scenario
        $cutoutRace = Get-Content "ios/OOTDTests/CutoutQueueRaceTests.swift"
        $cutoutRace = @("import Foundation") + ($cutoutRace | Where-Object {
            $_ -notmatch '^import (AppIntents|UIKit|XCTest)$' -and $_ -notmatch '^@testable import OOTD$'
        })
        Set-Content -Encoding utf8NoBOM -Path (Join-Path $tmp "CutoutRaceCopy.swift") -Value $cutoutRace
        Get-Content "ios/OOTD/Media/CutoutQueue.swift" |
            Where-Object { $_ -notmatch '^import Combine$' } |
            Set-Content -Encoding utf8NoBOM -Path (Join-Path $tmp "CutoutQueueCopy.swift")
        & $swiftc -typecheck -swift-version 5 `
            (Join-Path $PSScriptRoot "typecheck/Stubs.swift") `
            (Join-Path $PSScriptRoot "typecheck/Extra.swift") `
            (Join-Path $tmp "CutoutQueueCopy.swift") `
            (Join-Path $tmp "ScenarioCopy.swift") `
            (Join-Path $tmp "CutoutRaceCopy.swift")
        if ($LASTEXITCODE -ne 0) { throw "AIScenarioTests/CutoutQueueRaceTests 类型检查失败" }
    }

    Write-Host "== 5/5 swiftc -parse =="
    $parseFiles = @(
        "ios/OOTD/Intents/AIAccess.swift",
        "ios/OOTD/Intents/AICapture.swift",
        "ios/OOTD/Intents/AIContract.swift",
        "ios/OOTD/Intents/AIService.swift",
        "ios/OOTD/Intents/OOTDIntents.swift",
        "ios/OOTD/Media/CaptureService.swift",
        "ios/OOTD/Media/CaptureTransaction.swift",
        "ios/OOTD/Media/CutoutQueue.swift",
        "ios/OOTDTests/AIScenarioTests.swift",
        "ios/OOTDTests/CutoutQueueRaceTests.swift",
        "ios/OOTDTests/IntentsTests.swift",
        "ios/OOTDTests/AISwitchPersistenceTests.swift",
        "ios/OOTD/Storage/AppStore.swift",
        "ios/OOTD/Storage/LocalStore.swift",
        "ios/OOTD/Features/Settings/SettingsView.swift"
    )
    & $swiftc -parse @parseFiles
    if ($LASTEXITCODE -ne 0) { throw "swiftc -parse 失败" }

    Write-Host "ALL P2INT WINDOWS CHECKS PASSED"
}
finally {
    Pop-Location
    # 保留 .p2int-stub-tmp 供排查？默认清理，避免污染工作区。
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
