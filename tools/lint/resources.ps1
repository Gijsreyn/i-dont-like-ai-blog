<#
.SYNOPSIS
    Files to download that are missing or behind: a file that ./files.ps1 makes from a code block and did not.

.DESCRIPTION
    A reader can download the code of a post as a file. The post is where that code is written, and ./files.ps1
    makes the file from the code block that the link is below, see its help. ./preview.ps1 and ./publish.ps1 run
    it, so the file is there after a look at the post on this machine. This linter is for when that did not
    happen, or the file was not committed: it runs ./files.ps1 -Check, which writes nothing, and returns what
    that found as the findings of ./lint.ps1. All of them are errors:

    - A file that is not there, or that differs from its code block. Run ./files.ps1 and commit the file.
    - Two code blocks that are to become the same file and differ.
    - A code block that is to become a file that is not text, such as a PDF.

    Nothing here reaches a site or the internet, so there is no -Offline. With -Path only those Markdown files
    are looked at: ./lint.ps1 -Changed names the files that a pull request adds or changes. A pull request that
    changes a file to download by hand and not its post is not seen that way: ./lint.ps1 resources without
    -Changed looks at everything.

.EXAMPLE
    ./lint.ps1 resources

    The way to run this: ./lint.ps1 shows the findings.

.EXAMPLE
    ./lint.ps1 resources -Changed

    Only the Markdown files that differ from the branch main.
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param(
    # Only these files, from the root of the repository. A file that is not the Markdown of a post or a page is
    # left out. Without it, every post and page of the repository.
    [string[]] $Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$check = @{ Check = $true }
if ($PSBoundParameters.ContainsKey('Path')) {
    $check['Path'] = $Path
}

$problems = @(& (Join-Path -Path $root -ChildPath 'files.ps1') @check)
foreach ($problem in $problems) {
    [pscustomobject] @{
        Severity = 'error'
        File     = $problem.File
        Line     = $problem.Line
        Column   = $problem.Column
        Message  = $problem.Message
    }
}

Write-Information -MessageData "Looked at the files to download that are made from a code block: $($problems.Count) to fix."
