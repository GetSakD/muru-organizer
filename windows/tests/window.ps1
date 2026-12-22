# Clicks through the whole window like a person would and takes a picture of every page, light and dark.
# Fills and cleans the real Desktop, so it only runs on GitHub's throwaway PCs. Needs Windows PowerShell 5.1.
param([Parameter(Mandatory)] [string]$App, [Parameter(Mandatory)] [string]$Pictures)
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { throw 'This test uses the real Desktop. It only runs on GitHub.' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Runtime.InteropServices;
public static class Shot {
    [StructLayout(LayoutKind.Sequential)] struct R { public int L, T, Rt, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint how);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    public static bool InFront(IntPtr h) { return GetForegroundWindow() == h; }
    public static void Take(IntPtr h, string file) {
        R r; GetWindowRect(h, out r);
        using (var b = new Bitmap(r.Rt - r.L, r.B - r.T)) {
            using (var g = Graphics.FromImage(b)) { var dc = g.GetHdc(); PrintWindow(h, dc, 2); g.ReleaseHdc(dc); }
            b.Save(file);
        }
    }
}
'@
$Bin = Join-Path (Resolve-Path $App) 'FileOrganizer.exe'
New-Item -ItemType Directory $Pictures -Force | Out-Null
$Pictures = Resolve-Path $Pictures
$env:FILE_ORGANIZER_DATA = Join-Path $env:RUNNER_TEMP 'window-data'
$env:FILE_ORGANIZER_RELEASES = 'http://127.0.0.1:11434/nothing'
$Desktop = [Environment]::GetFolderPath('Desktop')
$Fake = Start-Process python "`"$PSScriptRoot/fake_ollama.py`"" -PassThru -NoNewWindow
Start-Sleep 2

$A = [Windows.Automation.AutomationElement]
function Find($name, $seconds = 30, $kind) {
    $c = [Windows.Automation.PropertyCondition]::new($A::NameProperty, $name)
    if ($kind) { $c = [Windows.Automation.AndCondition]::new($c, [Windows.Automation.PropertyCondition]::new($A::ControlTypeProperty, $kind)) }
    for ($i = 0; $i -lt $seconds * 4; $i++) {
        foreach ($e in $Window.FindAll('Descendants', $c)) { if (-not $e.Current.IsOffscreen) { return $e } }
        Start-Sleep -Milliseconds 250
    }
    Picture 'failed'; throw "'$name' is not in the window"
}
function Press($name) {
    $e = Find $name
    if ($e.Current.ControlType -eq [Windows.Automation.ControlType]::Text) { $e = [Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($e) }   # the words inside a button or a row
    Write-Host "press: $name"
    foreach ($p in $e.GetSupportedPatterns()) {
        $found = $e.GetCurrentPattern($p)
        if ($found -is [Windows.Automation.InvokePattern]) { $found.Invoke(); Start-Sleep -Milliseconds 700; return }
        if ($found -is [Windows.Automation.TogglePattern]) { $found.Toggle(); Start-Sleep -Milliseconds 300; return }
        if ($found -is [Windows.Automation.SelectionItemPattern]) { $found.Select(); Start-Sleep -Milliseconds 700; return }
    }
    throw "'$name' can't be pressed"
}
function Fill($name, $text) { (Find $name 30 ([Windows.Automation.ControlType]::Edit)).GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($text); Start-Sleep -Milliseconds 300 }
function Picture($page) { Start-Sleep -Milliseconds 600; [Shot]::Take([IntPtr]$Window.Current.NativeWindowHandle, "$Pictures\$Look-$page.png"); Write-Host "picture: $Look-$page" }
function Files { @(Get-ChildItem $Desktop -Recurse -File | ForEach-Object FullName | Sort-Object) }

$Branch = [Windows.Automation.ControlType]::TreeItem

try {
    foreach ($Look in 'light', 'dark') {
        Set-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize AppsUseLightTheme ([int]($Look -eq 'light')) -Type DWord
        Remove-Item $env:FILE_ORGANIZER_DATA -Recurse -ErrorAction Ignore
        Get-ChildItem $Desktop | Remove-Item -Recurse -Force
        @{ 'scan001.txt' = "Chase statement`nBalance: 1,204.11"; 'worksheet 4.md' = 'Laplace transform'; 'untitled.txt' = 'mystery'; 'Blender 4.2.exe' = 'x'; 'holiday pics.zip' = 'x'
           'Beach song.mp3' = 'x'; 'packing list.docx' = 'x'; 'robot arm.stl' = 'x'; 'portfolio\package.json' = '{}'; 'portfolio\src\app.js' = 'hi' }.GetEnumerator() | ForEach-Object {
            $f = "$Desktop\$($_.Key)"; New-Item -ItemType Directory (Split-Path $f) -Force | Out-Null; [IO.File]::WriteAllText($f, $_.Value) }
        Copy-Item "$PSScriptRoot\scanned-statement.pdf" "$Desktop\scan0002.pdf"; Copy-Item "$PSScriptRoot\statement.heic" "$Desktop\IMG_7001.heic"
        Get-ChildItem $Desktop -Recurse -File | ForEach-Object { $_.CreationTime = $_.LastWriteTime = '2026-12-01 09:00' }
        $before = Files

        $Running = Start-Process $Bin -PassThru
        for ($i = 0; $i -lt 60 -and $Running.MainWindowHandle -eq [IntPtr]::Zero; $i++) { Start-Sleep 1; $Running.Refresh() }
        $Window = $A::FromHandle($Running.MainWindowHandle)
        Fill 'Tell it how you want things sorted' 'put receipts in a folder called Receipts'
        Press 'Add'
        Picture '1-clean-up'
        Press 'Settings'; Fill 'Your classes, one per line' 'MATH 207 Differential Equations'; Picture '2-settings'
        Press 'History'; Picture '3-history-empty'
        Press 'Browse'; Picture '4-browse-empty'
        Press 'Clean Up'; Press 'Organize Desktop'
        $null = Find 'None'
        Picture '5-review'
        if (Compare-Object $before (Files)) { throw 'something moved before Apply' }
        Press 'None'; Press 'All'
        $apply = "Apply $($before.Count - 1) Changes"        # the two files of the project are one item
        Press $apply
        $null = Find 'Browse the New Folders'
        Picture '6-done'
        Press 'Browse the New Folders'
        $documents = Find 'PDFs' 30 $Branch
        $documents.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand(); Start-Sleep 1
        $money = Find 'Money' 30 $Branch
        $money.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand(); Start-Sleep 1
        Press 'Chase Bank Statement 2026-12-01.pdf'; Start-Sleep 2
        Picture '7-browse'
        Press 'History'; Picture '8-history'
        # Enter opens a cleanup. Real key presses only arrive when nothing covers the window, and the ARM machine sometimes has something there.
        $runs = Find 'Cleanups'
        $row = $runs.FindFirst('Children', [Windows.Automation.Condition]::TrueCondition)
        $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        try { $Window.SetFocus(); $row.SetFocus() } catch { Write-Host "no focus: $_" }
        if ([Shot]::InFront([IntPtr]$Window.Current.NativeWindowHandle)) { (New-Object -ComObject WScript.Shell).SendKeys('{ENTER}'); $null = Find 'Undo All'; Write-Host 'ok: Enter opens a cleanup'; Press 'All Cleanups' }
        else { Write-Host '::warning::Another window was in front, so the Enter key was not tested' }
        Press 'Clean Up'; Press 'See Exactly What Changed'
        $null = Find 'Undo All'
        Picture '9-history-details'
        Press 'Undo All'; Start-Sleep 3
        Picture '10-undone'
        if (Compare-Object $before (Files)) { throw 'undo did not put everything back' }
        Press 'Hide the sidebar'; Picture '11-no-sidebar'
        $Running.CloseMainWindow() | Out-Null
        if (-not $Running.WaitForExit(10000)) { throw 'the window did not close' }
        Write-Host "ok: $Look"
    }
}
catch { Write-Host "$_`n$($_.ScriptStackTrace)"; throw }
finally {
    Get-Content "$env:FILE_ORGANIZER_DATA\errors.txt" -ErrorAction Ignore
    if ($Running -and -not $Running.HasExited) { $Running.Kill() }
    if (-not $Fake.HasExited) { $Fake.Kill() }
}
