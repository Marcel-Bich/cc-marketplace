<#
.SYNOPSIS
  Read-only listing of NTFS creation times for credo-cleanup.py own-rm (#257).

.DESCRIPTION
  WSL reports no birth time on a Windows drive (drvfs), so a directory tree a Bash command
  created there cannot be proven as the session's own from the WSL side. credo-cleanup.py
  starts this script once per own-rm of such a tree (bounded by a timeout) and compares the
  creation times itself. The delete always happens on the WSL side through drvfs.

  Windows PowerShell 5.1 and .NET Framework only; nothing to install, no admin rights. It only
  reads attributes and creation times: it never changes, moves or deletes anything, and it
  never enters a reparse point (symlink, junction, mount point): such an entry is listed with
  its own attributes and not followed.

  Output (UTF-8, one record per line, fields separated by a tab):
    NOW     <current time, FILETIME UTC>
    ANCHOR  <creation time, FILETIME UTC> <attributes>          the created directory (-Anchor)
    E       <creation time, FILETIME UTC> <attributes> <path below -Path, \ separated; empty for -Path>
    END     <number of E lines>
  Exit codes: 0 complete listing, 2 more than -Max entries, 3 an error (an ERR line follows).
#>
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Anchor,
    [int]$Max = 200000
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
$sb = New-Object System.Text.StringBuilder
$tab = [char]9
$dirFlag = [int][System.IO.FileAttributes]::Directory
$reparseFlag = [int][System.IO.FileAttributes]::ReparsePoint

function Get-Record([string]$full) {
    $attr = [int][System.IO.File]::GetAttributes($full)
    $ct = [System.IO.File]::GetCreationTimeUtc($full).ToFileTimeUtc()
    return @($ct, $attr)
}

try {
    [void]$sb.Append('NOW').Append($tab).Append([DateTime]::UtcNow.ToFileTimeUtc()).Append("`n")
    $a = Get-Record $Anchor
    [void]$sb.Append('ANCHOR').Append($tab).Append($a[0]).Append($tab).Append($a[1]).Append("`n")
    $root = $Path.TrimEnd('\')
    $stack = New-Object System.Collections.Stack
    $stack.Push('')
    $n = 0
    while ($stack.Count -gt 0) {
        $rel = [string]$stack.Pop()
        if ($rel -eq '') { $full = $Path } else { $full = $root + '\' + $rel }
        $r = Get-Record $full
        [void]$sb.Append('E').Append($tab).Append($r[0]).Append($tab).Append($r[1]).Append($tab).Append($rel).Append("`n")
        $n++
        if ($n -gt $Max) { exit 2 }
        if (($r[1] -band $dirFlag) -and -not ($r[1] -band $reparseFlag)) {
            foreach ($child in [System.IO.Directory]::EnumerateFileSystemEntries($full)) {
                $name = [System.IO.Path]::GetFileName($child)
                if ($rel -eq '') { $stack.Push($name) } else { $stack.Push($rel + '\' + $name) }
            }
        }
    }
    [void]$sb.Append('END').Append($tab).Append($n).Append("`n")
    [Console]::Out.Write($sb.ToString())
    exit 0
} catch {
    $msg = ($_.Exception.Message -replace '[\r\n\t]+', ' ')
    [Console]::Out.Write('ERR' + $tab + $msg + "`n")
    exit 3
}
