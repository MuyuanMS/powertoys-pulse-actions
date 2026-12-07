param(
    [Parameter(Mandatory)][string]$ExpectedNativeReceiptSha256,
    [Parameter(Mandatory)][string]$ExpectedBuiltManifestSha256
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $IsWindows -or
    $env:ImageOS -ne 'win22' -or $env:ImageVersion -ne '20261129.381.1') {
    throw 'Whole disposable original Windows2022 guest only; never execute on the shared host.'
}
$root = 'C:\PR41656Native'
$nativePath = Join-Path $root 'results\native-validation.actual.private.json'
$builtPath = Join-Path $root 'results\built-native-inputs.private.json'
foreach ($pair in @(@($nativePath,$ExpectedNativeReceiptSha256),@($builtPath,$ExpectedBuiltManifestSha256))) {
    if ((Get-FileHash -LiteralPath $pair[0]).Hash -ne $pair[1]) { throw 'Actual native/binary receipt mismatch' }
}
$native = Get-Content -LiteralPath $nativePath -Raw | ConvertFrom-Json
$built = Get-Content -LiteralPath $builtPath -Raw | ConvertFrom-Json
if ($native.head_sha -ne 'f0d6c56baab7843e38eff6e8c92dbca5e7b70450' -or
    $native.literal_sha256 -ne '6c7d058d933eb3d2cd1de9d914d0c19a31ba135b545950abda517842b52564e0' -or
    $native.native_bounded_validation -ne 'passed_exact_and_literal_original_projects_and_six_headless_tests_each' -or
    $built.native_receipt_sha256 -ne $ExpectedNativeReceiptSha256 -or
    $built.captured_run_id -ne $env:GITHUB_RUN_ID) { throw 'Only same-guest already-built original DLLs are qualified' }
$vstest = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\Extensions\TestPlatform\vstest.console.exe'
if ((Get-FileHash -LiteralPath $vstest).Hash -ne '258aa3774b859cb19e826691128d0a273758e4ae7719b3c808ff76124378c6e1') {
    throw 'Original VSTest provider changed'
}
function Assert-Binaries {
    foreach ($file in $built.files) {
        $path = [IO.Path]::GetFullPath((Join-Path $root $file.path))
        if (-not $path.StartsWith($root + '\',[StringComparison]::OrdinalIgnoreCase) -or
            (Get-Item -LiteralPath $path).Length -ne $file.bytes -or
            (Get-FileHash -LiteralPath $path).Hash -ne $file.sha256) { throw "Actual built bytes changed: $path" }
    }
}
function Assert-Head {
    $pr = Invoke-RestMethod 'https://api.github.com/repos/microsoft/PowerToys/pulls/41656'
    if ($pr.state -ne 'open' -or $pr.draft -or $pr.merged -or
        $pr.head.sha -ne $native.head_sha -or $pr.updated_at -ne '2026-08-31T11:24:48Z') { throw 'Upstream gate changed' }
    $comment = Invoke-RestMethod 'https://api.github.com/repos/microsoft/PowerToys/pulls/comments/3747214666'
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($comment.body)))
    if ($hash -ne '59b7bc5d14374f563da099f077d245a9cdf1f54d72e874a41c7689e37619d0f1') { throw 'Posted literal changed' }
}
Assert-Head
Assert-Binaries
$results = Join-Path $root 'results\original-window-runtime'
if (Test-Path -LiteralPath $results) { throw 'Do not overwrite a prior runtime attempt' }
$null = New-Item -ItemType Directory -Path $results
$receipt = [ordered]@{
    number = 41656; head_sha = $native.head_sha; native_receipt_sha256 = $ExpectedNativeReceiptSha256
    built_manifest_sha256 = $ExpectedBuiltManifestSha256; captured_run_id = $env:GITHUB_RUN_ID
    fresh_source_sha = $built.captured_source_sha
    fresh_run_attempt = $env:GITHUB_RUN_ATTEMPT
    adapter = 'Guest-only user32 desktop/window creation probe plus EnumWindows observation; not a replacement for original test results.'
    profile = 'Same original disposable guest: native entrypoint already rejected preexisting PowerToys data before the original fixtures. No KnownFolder redirect or profile deletion.'
    trees = @(); complete_review_validation = $false
    uncovered = @('Image lookup failure with successful AUMID','Different-AUMID persistence/save-reload','Once-only reposition')
}
try {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public static class OriginalWindowFixture {
    delegate IntPtr WndProc(IntPtr h,uint m,IntPtr w,IntPtr l);
    delegate bool EnumProc(IntPtr h,IntPtr l);
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
    struct WC { public uint size,style; public IntPtr proc; public int cbCls,cbWnd; public IntPtr inst,icon,cursor,brush; public string menu,name; public IntPtr small; }
    [DllImport("user32.dll")] static extern IntPtr GetProcessWindowStation();
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(uint id);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool GetUserObjectInformation(IntPtr h,int n,StringBuilder s,int length,out int need);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string s);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern ushort RegisterClassEx(ref WC w);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern IntPtr CreateWindowEx(uint ex,string cls,string title,uint style,int x,int y,int w,int h,IntPtr parent,IntPtr menu,IntPtr inst,IntPtr param);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h,int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool UnregisterClass(string cls,IntPtr inst);
    [DllImport("user32.dll")] static extern IntPtr DefWindowProc(IntPtr h,uint m,IntPtr w,IntPtr l);
    [DllImport("user32.dll",SetLastError=true)] static extern bool EnumWindows(EnumProc fn,IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder s,int max);
    static string Name(IntPtr h) { int need; var s=new StringBuilder(256); if(h==IntPtr.Zero)throw new InvalidOperationException("Actual windowstation/desktop handle absent"); if(!GetUserObjectInformation(h,2,s,512,out need))throw new Win32Exception(Marshal.GetLastWin32Error(),"Actual windowstation/desktop name query failed"); return s.ToString(); }
    public static string Probe() {
        string station=Name(GetProcessWindowStation()), desktop=Name(GetThreadDesktop(GetCurrentThreadId()));
        string cls="PR41656-"+Guid.NewGuid(); IntPtr inst=GetModuleHandle(null), h=IntPtr.Zero;
        WndProc proc=DefWindowProc;
        var wc=new WC {size=(uint)Marshal.SizeOf<WC>(),proc=Marshal.GetFunctionPointerForDelegate(proc),inst=inst,name=cls};
        if(RegisterClassEx(ref wc)==0)throw new Win32Exception(Marshal.GetLastWin32Error(),"Owned desktop probe RegisterClassEx failed");
        try {
            h=CreateWindowEx(0,cls,"Owned runtime prerequisite",0x00CF0000,0,0,64,64,IntPtr.Zero,IntPtr.Zero,inst,IntPtr.Zero);
            if(h==IntPtr.Zero)throw new Win32Exception(Marshal.GetLastWin32Error(),"Owned desktop probe CreateWindowEx failed");
            ShowWindow(h,4);
            if(!IsWindowVisible(h))throw new InvalidOperationException("Actual created window is not visible");
            return "session="+Process.GetCurrentProcess().SessionId+";station="+station+";desktop="+desktop+";CreateWindowEx/ShowWindow/visible=passed";
        } finally { if(h!=IntPtr.Zero&&!DestroyWindow(h))throw new InvalidOperationException("Owned probe window destruction failed"); if(!UnregisterClass(cls,inst))throw new InvalidOperationException("Owned probe class cleanup failed"); GC.KeepAlive(proc); }
    }
    public static string[] VisibleNativeWindows() {
        var found=new List<string>();
        EnumProc fn=(h,l)=>{
            uint pid; GetWindowThreadProcessId(h,out pid); var name=new StringBuilder(256); GetClassName(h,name,256);
            ulong numeric;
            if(IsWindowVisible(h)&&UInt64.TryParse(name.ToString(),out numeric)) {
                try { var p=Process.GetProcessById((int)pid); if(p.SessionId==Process.GetCurrentProcess().SessionId&&p.ProcessName.StartsWith("testhost",StringComparison.OrdinalIgnoreCase))
                    found.Add(pid+":"+h.ToInt64()+":"+name); } catch(ArgumentException) {}
            }
            return true;
        };
        if(!EnumWindows(fn,IntPtr.Zero))throw new Win32Exception(Marshal.GetLastWin32Error(),"Actual owned desktop EnumWindows observation failed"); GC.KeepAlive(fn); return found.ToArray();
    }
}
'@
    $receipt.desktop_prerequisite = [OriginalWindowFixture]::Probe()
    $methods = @('AppLastDeviceIdTest','AppLastZoneSetIdTest','AppLastZoneRemoveWindow',
                 'AppLastZoneRemoveUnknownWindow','AppLastZoneRemoveUnknownZoneSetId','AppLastZoneRemoveUnknownWindowId')
    foreach ($tree in 'exact','literal') {
        Assert-Head
        $dll = Join-Path $root "$tree\x64\Release\tests\FancyZones.UnitTests\FancyZones.UnitTests.dll"
        $out = Join-Path $results "$tree-window-tests.log"
        $err = Join-Path $results "$tree-window-tests.stderr.log"
        $args = @("`"$dll`"",'/Platform:x64',("/Tests:" + ($methods -join ',')),
                  "/Logger:trx;LogFileName=$tree-window.trx","`"/ResultsDirectory:$results`"")
        $process = Start-Process -FilePath $vstest -ArgumentList $args -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        $observed = [Collections.Generic.HashSet[string]]::new()
        $deadline = [datetimeoffset]::UtcNow.AddMinutes(3)
        while (-not $process.HasExited) {
            foreach ($window in [OriginalWindowFixture]::VisibleNativeWindows()) { $null = $observed.Add($window) }
            if ([datetimeoffset]::UtcNow -gt $deadline) { throw "Owned VSTest PID $($process.Id) exceeded bounded runtime; dispose this whole guest." }
            Start-Sleep -Milliseconds 10
            $process.Refresh()
        }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "Actual $tree VSTest failed: $($process.ExitCode); see $out" }
        [xml]$trx = Get-Content -LiteralPath (Join-Path $results "$tree-window.trx") -Raw
        $records = @($trx.TestRun.Results.UnitTestResult)
        if ($records.Count -ne 6 -or @($records | Where-Object outcome -ne 'Passed').Count -ne 0) { throw 'Original six-window TRX failed/count changed' }
        $counters = $trx.TestRun.ResultSummary.Counters
        if ($counters.executed -ne '6' -or $counters.passed -ne '6' -or $counters.failed -ne '0') {
            throw 'Original six-window TRX counters are not exactly6 executed/passed and0 failed'
        }
        foreach ($method in $methods) {
            if (@($records | Where-Object testName -match "($([regex]::Escape($method)))$").Count -ne 1) { throw "Original method missing/duplicated: $method" }
        }
        if ($observed.Count -ne 6) { throw "Actual original testhost window creation not qualified: observed $($observed.Count), expected6. TRX alone does not prove valid HWNDs." }
        $receipt.trees += [ordered]@{tree=$tree;methods=$methods;executed=6;passed=6;visible_native_windows=@($observed);vstest_pid=$process.Id}
    }
    Assert-Binaries
    Assert-Head
    $receipt.runtime_outcome = 'passed_original_six_window_methods_each_and_actual_owned_window_observation'
} catch {
    $receipt.runtime_outcome = 'failed_or_prerequisite_unqualified'
    $receipt.error = $_.ToString()
    throw
} finally {
    $receipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $results 'window-runtime.actual.private.json') -Encoding utf8
}
