# Runs the built app on throwaway folders and checks where everything ends up.
#   pwsh windows/tests/test.ps1 -App dist/app
#   pwsh windows/tests/test.ps1 -App dist/app -Releases dist/releases
# With -Releases it installs, updates and uninstalls the app instead, so only use that on a PC without File Organizer.
param([Parameter(Mandatory)] [string]$App, [string]$Releases)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$Bin = Join-Path (Resolve-Path $App) 'FileOrganizer.exe'
$T = Join-Path $HOME "file organizer tëst $PID"           # a space and an accent, like some user names
$D = Join-Path $T 'd'
$env:FILE_ORGANIZER_DATA = Join-Path $T 'data'
$Here = $PSScriptRoot
New-Item -ItemType Directory $T | Out-Null
$python = @("`"$Here/fake_ollama.py`"")
if ($Releases) { $python += "`"$(Resolve-Path $Releases)`"" }
$Fake = Start-Process python $python -PassThru -NoNewWindow
Start-Sleep 2

function List { @(Get-ChildItem $D -Recurse -File | ForEach-Object { [IO.Path]::GetRelativePath($D, $_.FullName) } | Sort-Object) }
function Stop-Test($why) { Write-Host "FAILED: $why" -ForegroundColor Red; List | Out-Host; Get-Content "$env:FILE_ORGANIZER_DATA\Data\scan-log.txt" -ErrorAction Ignore | Out-Host; throw $why }
function Has($p) { if ((List) -cnotcontains $p) { Stop-Test "missing: $p" }; Write-Host "ok: $p" }
function Hasnt($p) { if (Test-Path -LiteralPath (Join-Path $D $p)) { Stop-Test "should not be there: $p" }; Write-Host "ok, not there: $p" }
function Same($a, $b, $why) { if (($a -join "`n") -cne ($b -join "`n")) { Write-Host "expected:"; $b | Out-Host; Stop-Test $why }; Write-Host "ok: $why" }
function Says($text, $what) { if ($text -notlike "*$what*") { Stop-Test "it said '$text', not '$what'" }; Write-Host "ok, it says: $what" }
function Run { $out = & $Bin @args 2>&1 | Out-String; $script:Code = $LASTEXITCODE; Write-Host $out.TrimEnd(); $out }
function Clean { Run --clean $D --ollama fake @args }
function Undo { Run --undo }
function Fresh { if (Test-Path $D) { Get-ChildItem $D -Recurse -Force | ForEach-Object { $_.Attributes = 'Normal' }; Remove-Item $D -Recurse -Force }; New-Item -ItemType Directory $D | Out-Null }
function Put($p, $text) { $f = Join-Path $D $p; New-Item -ItemType Directory (Split-Path $f) -Force | Out-Null; [IO.File]::WriteAllText($f, $text) }
function Age { $then = [datetime]'2026-12-01 09:00'; Get-ChildItem $D -Recurse -File -Force | ForEach-Object { $_.CreationTime = $then; $_.LastWriteTime = $then } }

try {
    New-Item -ItemType Directory $env:FILE_ORGANIZER_DATA | Out-Null
    '{"Courses":"MATH 207 Differential Equations"}' | Set-Content "$env:FILE_ORGANIZER_DATA\settings.json"

    if ($Releases) {
        Fresh; Put 'scan001.txt' 'Chase statement'; Age; $null = Clean
        $env:FILE_ORGANIZER_RELEASES = 'http://127.0.0.1:11434/releases'
        $programs = "$env:LOCALAPPDATA\Programs"
        $all = Resolve-Path $Releases
        $version = { (Get-Item "$programs\$name\FileOrganizer.exe" -ErrorAction Ignore).VersionInfo.ProductVersion }
        $stop = { Get-Process FileOrganizer -ErrorAction Ignore | Where-Object Path -Like "$programs\*" | ForEach-Object { $_.Kill(); $_.WaitForExit() } }
        $until = { param($what, $test) for ($i = 0; $i -lt 90; $i++) { if (& $test) { Write-Host "ok: $what"; return }; Start-Sleep 1 }; Stop-Test $what }
        # start with only the first version on the server
        Get-ChildItem $all -Directory | Where-Object Name -ne '1.0.0' | ForEach-Object { Rename-Item "$_\File-Organizer-Windows.zip" 'later.zip' }
        $publish = { param($v) Rename-Item "$all\$v\later.zip" 'File-Organizer-Windows.zip' }

        Write-Host "`n== install next to a different program with the same name, with Windows PowerShell 5.1"
        New-Item -ItemType Directory "$programs\File Organizer" -Force | Out-Null; Set-Content "$programs\File Organizer\FileOrganizer.exe" 'something else'
        $name = 'File Organizer (muru-organizer)'
        powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-Content '$Here\..\..\get.ps1' -Raw | iex" | Out-Host
        Same (& $version) '1.0.0' 'version 1.0.0 is installed'
        Same (Get-Content "$programs\File Organizer\FileOrganizer.exe") 'something else' 'the other program is untouched'
        & $until 'the app is open' { Get-Process FileOrganizer -ErrorAction Ignore | Where-Object Path -Like "$programs\*" }
        & $stop
        $null = & "$programs\$name\FileOrganizer.exe" --uninstall --quiet | Out-String
        & $until 'it is gone again' { -not (Test-Path "$programs\$name") }
        Remove-Item "$programs\File Organizer" -Recurse

        Write-Host "`n== install"
        $name = 'File Organizer'
        powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-Content '$Here\..\..\get.ps1' -Raw | iex" | Out-Host
        Same (& $version) '1.0.0' 'version 1.0.0 is installed'
        if (-not (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\File Organizer.lnk")) { Stop-Test 'no Start menu shortcut' }
        $entry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\File Organizer'
        Same (Get-ItemProperty $entry).DisplayVersion '1.0.0' 'it is in Installed apps'
        & $stop
        $installed = "$programs\$name\FileOrganizer.exe"

        Write-Host "`n== a damaged download changes nothing"
        New-Item "$all\1.0.1\damaged" | Out-Null; & $publish '1.0.1'
        Says (& $installed --update 2>&1 | Out-String) 'damaged'
        Same (& $version) '1.0.0' 'still on 1.0.0'
        Remove-Item "$all\1.0.1\damaged"

        Write-Host "`n== update"
        & $installed --update 2>&1 | Out-Host
        & $until 'version 1.0.1 is installed and open' { (& $version) -eq '1.0.1' -and (Get-Process FileOrganizer -ErrorAction Ignore | Where-Object Path -eq $installed) -and -not (Test-Path "$programs\$name.old") }
        Same (Get-ItemProperty $entry).DisplayVersion '1.0.1' 'Installed apps has the new version'
        & $stop

        Write-Host "`n== a new version that doesn't open is taken back"
        & $publish '1.0.2'
        & $installed --update 2>&1 | Out-Host
        # the old version opens with a message that explains what happened
        & $until 'version 1.0.1 is back and open, and says why' { (& $version) -eq '1.0.1' -and (Get-CimInstance Win32_Process -Filter "Name='FileOrganizer.exe'" | Where-Object { $_.ExecutablePath -eq $installed -and $_.CommandLine -like '*--message*' }) }
        & $stop

        Write-Host "`n== uninstall keeps the undo history and the organized files"
        $files = List; $runs = @(Get-ChildItem "$env:FILE_ORGANIZER_DATA\History").Count
        $null = & $installed --uninstall --quiet | Out-String
        & $until 'the app is gone' { -not (Test-Path "$programs\$name") }
        if ((Test-Path $entry) -or (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\File Organizer.lnk")) { Stop-Test 'something was left behind' }
        Same (List) $files 'the organized files are untouched'
        Same @(Get-ChildItem "$env:FILE_ORGANIZER_DATA\History").Count $runs 'the undo history is still there'
    }
    else {
        Write-Host "`n== types, branches, classes, whole projects"
        Fresh
        Put 'scan001.txt' 'Chase statement'; Put 'ws.md' 'Laplace transform'; Put 'untitled.txt' 'mystery'; Put 'trip.txt' 'invented'
        Put 'Blender 4.exe' 'x'; Put 'song.zip' 'x'; Put 'site\package.json' '{}'; Put 'site\src\a.js' 'hi'; Put 'My Notes\image2.txt' 'Chase statement two'
        Put 'Tool\tool.exe' 'x'; Put 'Tool\tool.dll' 'x'
        Age; $before = List
        $null = Run --preview $D --ollama fake
        Same (List) $before 'a preview moves nothing'
        $null = Clean
        Has 'Documents\Money\Chase Bank Statement 2026-12-01.txt'
        Has 'Documents\Money\Chase Bank Statement 2026-12-01 2.txt'
        Has 'Code\Personal\site\package.json'
        Has 'Code\Personal\site\src\a.js'
        Has 'Apps\Personal\Tool\tool.dll'
        Has 'Zips\Song 2026-12-01.zip'
        Has 'Apps\Blender 4 2026-12-01.exe'
        Hasnt 'Banana'; Hasnt 'My Notes'; Hasnt '..\Banana'
        if (-not (List | Where-Object { $_ -like 'Documents\MATH 207 Differential Equations\*' })) { Stop-Test 'class branch missing' }
        if (-not (Test-Path "$D\Documents\.file-organizer")) { Stop-Test 'the folder has no marker' }
        if ((Get-Item "$D\Documents\.file-organizer" -Force).Attributes -notmatch 'Hidden') { Stop-Test 'the marker is not hidden' }
        $ico = [regex]::Match((Get-Content "$D\Documents\desktop.ini" -Raw), 'IconResource=(.+),0').Groups[1].Value
        if ((Get-Item $ico).Length -lt 2000) { Stop-Test 'the folder has no icon' }

        Write-Host "`n== a second cleanup changes nothing"
        $after = List; Says (Clean) 'already tidy'; Same (List) $after 'nothing changed'

        Write-Host "`n== undo puts everything back"
        $null = Undo; Same (List) $before 'everything is back'
        if (Get-ChildItem $D -Directory | Where-Object Name -in 'Documents', 'Code', 'Apps', 'Zips') { Stop-Test 'undo left folders behind' }
        Says (Undo) 'Nothing to undo'

        Write-Host "`n== rules"
        Fresh; Put 'scan1.txt' 'Chase statement'; Put 'holiday.zip' 'x'; Age
        $null = Clean --rule 'put bank statements in a folder called Taxes' --rule 'leave zip files alone'
        Has 'Taxes\Chase Bank Statement 2026-12-01.txt'; Has 'holiday.zip'

        Write-Host "`n== downloads with the same empty name are read one by one"
        Fresh; 1..4 | ForEach-Object { Put "download ($_).txt" "nothing special $_" }; Put 'download (3).txt' 'Chase statement'; Age
        $null = Clean
        Has 'Documents\Money\Chase Bank Statement 2026-12-01.txt'
        if (@(List | Where-Object { $_ -like '*Chase*' }).Count -ne 1) { Stop-Test 'more than one Chase' }

        Write-Host "`n== someone's own Photos folder is safe"
        Fresh; 1..13 | ForEach-Object { Put "Photos\IMG_$_.jpg" 'x' }; Age; $before = List
        $null = Clean; Same (List) $before 'the photo folder is untouched'

        Write-Host "`n== undoing in someone's own folder leaves it as it was"
        Fresh; Put 'Documents\Old\keep.txt' 'Chase statement'; Put 'scan1.txt' 'Chase statement'; Age; $before = List
        $null = Clean; $null = Undo; Same (List) $before 'everything is back'
        if (Get-ChildItem "$D\Documents" -Force -File) { Stop-Test 'our hidden files are still in the Documents folder' }

        Write-Host "`n== screenshots"
        Fresh; Put 'Screenshot 2026-12-14 151500.png' 'x'; Put 'Screenshot (12).png' 'x'; Put 'Halo Infinite 2026-12-14 15-15-00.mp4' 'x'; Put 'Screen Recording 2026-12-14 151500.mp4' 'x'; Put 'IMG_1.png' 'x'; Age
        $null = Clean
        if (@(List | Where-Object { $_ -like 'Screenshots\*' }).Count -ne 4) { Stop-Test 'not every screenshot was recognized' }
        if (@(List | Where-Object { $_ -like 'Photos\*' }).Count -ne 1) { Stop-Test 'the photo went somewhere else' }

        Write-Host "`n== things that must be left alone"
        Fresh
        foreach ($f in 'hidden.txt', 'system.txt', 'offline.txt', 'desktop.ini', 'thumbs.db', 'NTUSER.DAT', 'app.lnk', 'site.url', 'big.zip.crdownload', 'x.part', '~$letter.docx', '.config', 'My Games\save.txt') { Put $f 'Chase statement' }
        Put 'empty.txt' ''; Put 'normal.txt' 'Chase statement'; Put 'outside\real.txt' 'Chase statement'
        Age
        Put 'new.txt' 'Chase statement'
        Put 'copied.txt' 'Chase statement'; (Get-Item "$D\copied.txt").LastWriteTime = '2026-12-01'     # an old file that was copied here just now
        Move-Item "$D\outside" "$T\outside"
        New-Item -ItemType Junction "$D\junction" -Target "$T\outside" | Out-Null
        [IO.File]::SetAttributes("$D\hidden.txt", 'Hidden'); [IO.File]::SetAttributes("$D\system.txt", 'System'); [IO.File]::SetAttributes("$D\offline.txt", 'Offline')
        $names = { @(Get-ChildItem $D -Force | Where-Object { $_.Name -notin 'normal.txt', 'Documents' } | ForEach-Object Name | Sort-Object) }
        $before = & $names
        $null = Clean
        Same (& $names) $before 'they are all still there'
        Has 'Documents\Money\Normal 2026-12-01.txt'
        if (-not (Test-Path "$T\outside\real.txt")) { Stop-Test 'followed a junction out of the folder' }
        [IO.Directory]::Delete("$D\junction")

        Write-Host "`n== folders that can't be cleaned"
        foreach ($f in 'C:\', $HOME, (Split-Path $HOME), $env:windir, "$env:windir\Temp", $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:APPDATA, $env:LOCALAPPDATA) {
            $null = Run --clean $f --ollama fake
            if ($Code -ne 1) { Stop-Test "$f was not refused" }
        }

        Write-Host "`n== a file that is open in another program"
        Fresh; Put 'scan1.txt' 'Chase statement'; Put 'report.docx' 'x'; Put 'other.txt' 'hello'; Age
        $open = [IO.File]::Open("$D\report.docx", 'Open', 'ReadWrite', 'Read')
        try { Says (Clean) "report.docx: it's open in another program" } finally { $open.Dispose() }
        Has 'report.docx'; Has 'Documents\Money\Chase Bank Statement 2026-12-01.txt'
        $open = [IO.File]::Open("$D\Documents\Money\Chase Bank Statement 2026-12-01.txt", 'Open', 'Read', 'Read')
        try { Says (Undo) 'undo again' } finally { $open.Dispose() }
        $null = Undo; Same (List) @('other.txt', 'report.docx', 'scan1.txt') 'a second undo gets the open file too'

        Write-Host "`n== nothing is replaced"
        Fresh; Put 'scan1.txt' 'Chase statement one'; Put 'Documents\Money\Chase Bank Statement 2026-12-01.txt' 'the first one'; Put 'Documents\Money\chase bank statement 2026-12-01 2.txt' 'the second one'; Age
        [IO.File]::WriteAllText("$D\Documents\.file-organizer", '')
        $null = Clean; Has 'Documents\Money\Chase Bank Statement 2026-12-01 3.txt'
        if ((Get-Content "$D\Documents\Money\Chase Bank Statement 2026-12-01.txt") -ne 'the first one') { Stop-Test 'a file was replaced' }

        Write-Host "`n== names that Windows doesn't allow, other languages, emoji, long paths"
        Fresh; Put 'aa1.txt' 'badname'; Put 'bb1.txt' 'device'; Put 'Счёт за газ.txt' 'hello'; Put '報告書.txt' 'hello'; Put 'Año nuevo 🎉 fiesta.txt' 'hello'; Put 'cc1.txt' 'novel'; Age
        $null = Clean --rule 'put devices in a folder called Con'
        Has 'Documents\Personal\Счёт За Газ 2026-12-01.txt'; Has 'Documents\Personal\報告書 2026-12-01.txt'; Has 'Documents\Personal\Año Nuevo Fiesta 2026-12-01.txt'
        if (-not (List | Where-Object { $_ -match '\\A b c d e f g h 2026-12-01\.txt$' })) { Stop-Test 'the bad name was not cleaned' }
        $long = Join-Path $T ('deep folder ' * 11).Trim(); New-Item -ItemType Directory $long | Out-Null
        [IO.File]::WriteAllText("$long\cc1.txt", 'novel'); Get-Item "$long\cc1.txt" | ForEach-Object { $_.CreationTime = $_.LastWriteTime = '2026-12-01' }
        $null = Run --clean $long --ollama fake
        $made = (Get-ChildItem $long -Recurse -File).FullName
        if ($made.Length -gt 240 -or $made -notlike '*Long Long*2026-12-01.txt') { Stop-Test "bad long path ($($made.Length)): $made" }

        Write-Host "`n== companion files, look-alike photos, where a download came from"
        Fresh
        python -c "import sys,struct,zlib
def png(p,seed):
    w=h=64; raw=b''.join(b'\0'+bytes(v for x in range(w) for v in ((x*4+seed)%256,(y*4)%256,90)) for y in range(h))
    c=lambda t,d: struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d))
    open(p,'wb').write(b'\x89PNG\r\n\x1a\n'+c(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+c(b'IDAT',zlib.compress(raw))+c(b'IEND',b''))
for i in range(3): png(sys.argv[1]+f'/IMG_000{i}.png',i)" $D
        Put 'IMG_0001.xmp' 'x'; Put 'unknown.txt' 'hello'; Age
        Set-Content "$D\unknown.txt" -Stream Zone.Identifier "[ZoneTransfer]`r`nZoneId=3`r`nHostUrl=https://bank.example/statement"; (Get-Item "$D\unknown.txt").LastWriteTime = '2026-12-01'
        $null = Clean
        1..3 | ForEach-Object { Has "Photos\Personal\Clear Title 0$_ 2026-12-01.png" }
        Has 'Photos\Personal\Clear Title 02 2026-12-01.xmp'; Has 'Documents\Money\Chase Bank Statement 2026-12-01.txt'

        Write-Host "`n== reading Word files, PDFs, scans, iPhone pictures and text in pictures"
        Fresh
        New-Item -ItemType Directory "$T\w\word" | Out-Null; Set-Content "$T\w\word\document.xml" '<w:document><w:p><w:t>Chase state</w:t><w:t>ment</w:t></w:p></w:document>'
        [IO.Compression.ZipFile]::CreateFromDirectory("$T\w", "$D\doc1.docx")
        Copy-Item "$Here\statement.heic" "$D\IMG_7001.HEIC"; Copy-Item "$Here\scanned-statement.pdf" "$D\scan0001.pdf"; Age
        $null = Clean
        Has 'Documents\Money\Chase Bank Statement 2026-12-01.docx'
        Has 'PDFs\Money\Chase Bank Statement 2026-12-01.pdf'
        Has 'Photos\Money\Chase Bank Statement 2026-12-01.heic'

        Write-Host "`n== an AI that answers nonsense, fails, or isn't there"
        foreach ($model in 'fake-garbage', 'fake-error') {
            Fresh; Put 'Tax letter.txt' 'hello'; Put 'scan1.pdf' 'broken'; Age
            Says (Run --clean $D --ollama $model) 'not sure'
            Has 'Documents\Tax Letter 2026-12-01.txt'; Has 'PDFs\File 2026-12-01.pdf'
        }

        Write-Host "`n== a cleanup that was cut off can still be undone"
        Fresh; Put 'PDFs\New.pdf' 'x'; Put 'two.pdf' 'y'
        $h = "$env:FILE_ORGANIZER_DATA\History"
        $step = { param($a, $b) @{ File = '9999999999.json'; Date = '2099-01-01T10:00:00'; Folder = $D; CreatedFolders = @("$D\PDFs"); Moves = @(@{ From = "$D\$a"; To = "$D\$b" }) } | ConvertTo-Json -Compress -Depth 5 }
        # the first move happened, the second was only written down, the third line was cut off
        [IO.File]::WriteAllText("$h\9999999999.json.moving", (& $step 'one.pdf' 'PDFs\New.pdf') + "`n" + (& $step 'two.pdf' 'PDFs\Two.pdf') + "`n" + (& $step 'three.pdf' 'PDFs\Three.pdf').Substring(0, 40))
        $null = Undo; Same (List) @('one.pdf', 'two.pdf') 'everything is back'
        Remove-Item "$h\9999999999.json"

        Write-Host "`n== killed in the middle of moving 1500 files"
        Fresh; 1..1500 | ForEach-Object { Put "Letter number $_.zip" 'x' }; Age; $before = List
        $p = Start-Process $Bin "--clean `"$D`" --ollama fake" -PassThru -WindowStyle Hidden
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (-not $p.HasExited -and @(Get-ChildItem "$D\Zips" -ErrorAction Ignore).Count -lt 100) { if ($wait.Elapsed.TotalSeconds -gt 120) { Stop-Test 'it never started moving' } }
        if ($p.HasExited) { Stop-Test 'it finished before it could be killed' }
        $p.Kill(); $p.WaitForExit()
        $moved = @(Get-ChildItem "$D\Zips").Count
        if ($moved -ge 1500) { Stop-Test 'it was already done' }
        Write-Host "killed after $moved moves"
        $null = Undo; Same (List) $before 'everything is back'

        Write-Host "`n== two copies at once"
        Fresh; 1..300 | ForEach-Object { Put "Letter number $_.zip" 'x' }; Age
        $p = Start-Process $Bin "--clean `"$D`" --ollama fake" -PassThru -WindowStyle Hidden
        Start-Sleep -Milliseconds 700
        if (-not $p.HasExited) { Says (Undo) 'is open' }
        $p.WaitForExit()

        Write-Host "`n== Ollama is off"
        $Fake.Kill(); $Fake.WaitForExit()
        Fresh; Put 'Tax letter.txt' 'hello'; Age
        Says (Clean) 'not sure'; Has 'Documents\Tax Letter 2026-12-01.txt'
    }

    Write-Host "`nALL PASSED" -ForegroundColor Green
}
finally {
    if (-not $Fake.HasExited) { $Fake.Kill() }
    Remove-Item $T -Recurse -Force -ErrorAction Ignore
}
