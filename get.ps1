# Installs File Organizer on Windows, or updates it. No admin rights needed.
#   irm https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.ps1 | iex
# Plain ASCII on purpose: Windows PowerShell 5.1 misreads anything else.

& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'    # the progress bar makes downloads many times slower
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    if ([Environment]::OSVersion.Version.Build -lt 19045) { Write-Host 'File Organizer needs Windows 10 version 22H2 or Windows 11.'; return }
    $drive = [IO.DriveInfo][IO.Path]::GetPathRoot($env:LOCALAPPDATA)
    if ($drive.AvailableFreeSpace -lt 1GB) { Write-Host "There isn't enough room on $($drive.Name) Free up at least 1 GB and try again."; return }

    $name = 'File-Organizer-Windows.zip'
    $list = 'https://api.github.com/repos/GetSakD/muru-organizer/releases?per_page=100'
    if ($env:FILE_ORGANIZER_RELEASES) { $list = $env:FILE_ORGANIZER_RELEASES }    # the tests use their own server
    $work = Join-Path ([IO.Path]::GetTempPath()) ('FileOrganizer-' + [Guid]::NewGuid().ToString('N'))
    try {
        # the repo's "latest" release is the Mac app, so look for the newest Windows one
        $all = Invoke-RestMethod -UseBasicParsing $list
        $release = $all | Where-Object { $_.tag_name -like 'windows-v*' -and -not $_.draft -and -not $_.prerelease } |
            Sort-Object { [version]($_.tag_name -replace '^windows-v', '') } -Descending | Select-Object -First 1
        $asset = $release.assets | Where-Object { $_.name -eq $name } | Select-Object -First 1
        if (-not $asset) { Write-Host 'There is no Windows version to download yet.'; return }

        Write-Host "Downloading File Organizer $($release.tag_name -replace '^windows-v', '')..."
        New-Item -ItemType Directory $work | Out-Null
        $zip = Join-Path $work $name
        Invoke-WebRequest -UseBasicParsing $asset.browser_download_url -OutFile $zip
        $got = 'sha256:' + (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
        if ($got -ne $asset.digest) { throw 'The download was damaged. Try again.' }
        Expand-Archive $zip (Join-Path $work 'app')

        # the app installs itself: it never replaces a different program, and puts the old version back if the new one doesn't open
        $exe = Join-Path $work 'app\FileOrganizer.exe'
        try { & $exe --install | Out-Host }
        catch {
            Write-Host 'Windows blocked File Organizer because it is not signed yet. Nothing was installed.'
            Write-Host 'If Smart App Control is on, it blocks every unsigned app. Leave it on, and wait for the signed version.'
            return
        }
        if ($LASTEXITCODE -ne 0) { return }
        Write-Host 'Done. File Organizer is open, and it is in the Start menu.'
        Write-Host 'It sorts by type right away. To let it read your files, press "Set Up the AI" in the app (4 to 11 GB, one time).'
    }
    catch { Write-Host "File Organizer wasn't installed: $($_.Exception.Message)" }
    finally { if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue } }
}
