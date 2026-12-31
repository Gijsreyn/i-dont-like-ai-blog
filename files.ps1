<#
.SYNOPSIS
    Makes the files to download of the posts and the pages from their code blocks.

.DESCRIPTION
    A reader can download the code of a post as a file. The post is where that code is written: the file is made
    from it, by this script, so that nobody keeps the two the same by hand.

    A code block becomes a file when the first line of text below it links to a file next to the post:

        ```yaml
        resources:
          - name: The first one
        ```

        [The configuration document](files/main.dsc.yaml)

    In a post that is HTML, as one that was pulled from the site is, the same goes for a <pre><code> block and
    the paragraph right after it:

        <pre><code class="language-yaml">resources: ...</code></pre><p><a href="files/main.dsc.yaml">The
        configuration document</a></p>

    The script writes files/main.dsc.yaml, next to the index.md of that post, with what is in the block. A file
    that is not there is created, and a file that differs from its block is written again. A file that is the
    same is left alone, so running this twice changes nothing. A publish then uploads the file and puts its
    address in the link, see AGENTS.md.

    What it looks at: the Markdown files in the folders of the posts and the pages (PostsPath and PagesPath in
    site.psd1) that git knows or would know. What it leaves alone:

    - A link that is not on the first line of text below a code block. Such a file is one you made yourself, a
      PDF or a ZIP for example, and it is uploaded as it is.
    - A link to a picture, to another Markdown file, to an address, or to a path outside the folder of the post.
    - A file that is not text. It is never written over: that is reported as a problem.

    Two blocks that are to become the same file with a different text are a problem as well, and nothing is
    written for that file.

    ./preview.ps1 and ./publish.ps1 run this before they send the posts. The linter resources runs it with
    -Check, which writes nothing: a file that is missing or behind fails a pull request.

.EXAMPLE
    ./files.ps1

    Writes the files that are missing or behind on their code block, and shows which.

.EXAMPLE
    ./files.ps1 -WhatIf

    Shows which files would be written. Nothing is written.

.EXAMPLE
    ./files.ps1 -Check

    Returns what is missing, behind or wrong, as objects, and writes nothing. The linter resources uses this.
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([pscustomobject])]
param(
    # Only these Markdown files, from the root of the repository. Without it, all of them.
    [string[]] $Path,

    # Write nothing and return what is missing, behind or wrong.
    [switch] $Check
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$settings = Import-PowerShellDataFile -Path (Join-Path -Path $root -ChildPath 'site.psd1')

# What a link to a file next to the post is not: a picture, or another text of the repository.
$notAFile = '.md', '.markdown', '.png', '.jpg', '.jpeg', '.gif', '.webp', '.svg', '.avif', '.ico'

if (-not (Get-Command -Name 'git' -ErrorAction SilentlyContinue)) {
    throw 'This script asks git which files there are, and git is not installed.'
}
$patterns = @(
    foreach ($name in 'PostsPath', 'PagesPath') {
        if ($settings.ContainsKey($name) -and $settings[$name]) {
            '{0}/*.md' -f "$($settings[$name])".Replace('\', '/').Trim('/')
        }
    }
)
Push-Location -LiteralPath $root
try {
    $known = @(& git -c core.quotePath=false ls-files --cached --others --exclude-standard -- @patterns)
    if ($LASTEXITCODE -ne 0) {
        throw 'git could not say which files there are. Is this the repository?'
    }
}
finally {
    Pop-Location
}
$files = @($known | Sort-Object -Unique | Where-Object -FilterScript { Test-Path -LiteralPath (Join-Path -Path $root -ChildPath $_) -PathType Leaf })
if ($PSBoundParameters.ContainsKey('Path')) {
    $named = @($Path | Where-Object -FilterScript { $_ } | ForEach-Object -Process { $_.Replace('\', '/') -replace '^\./' })
    $files = @($files | Where-Object -FilterScript { $_ -in $named })
}

$inline = [regex] '(?<!!)\[(?:[^\[\]]|\[[^\[\]]*\])*\]\(\s*(?:<(?<dest>[^>]*)>|(?<dest>(?:[^()\s]|\((?:[^()\s])*\))+))(?:\s+(?:"[^"]*"|''[^'']*''))?\s*\)'
$byName = [regex] '(?<!!)\[(?<text>(?:[^\[\]]|\[[^\[\]]*\])+)\]\[(?<name>[^\]]*)\]'
$html = [regex] '(?i)<a\b[^>]*?\bhref\s*=\s*(?:"(?<dest>[^"]*)"|''(?<dest>[^'']*)'')'
$definition = [regex] '^ {0,3}\[(?<name>[^\]]+)\]:\s*(?:<(?<dest>[^>]*)>|(?<dest>\S+))'
$fence = [regex] '^(?<indent> {0,3})(?<mark>`{3,}|~{3,})'
$pre = [regex] '(?is)<pre\b[^>]*>\s*<code\b[^>]*>(?<code>.*?)</code>\s*</pre>(?<after>\s*<p\b[^>]*>.*?</p>)?'
$utf8 = [System.Text.UTF8Encoding]::new($false)

# What is to be written, by the full path of the file: the text, and where it comes from.
$wanted = [ordered] @{}
$problems = [System.Collections.Generic.List[object]]::new()

foreach ($file in $files) {
    $path = Join-Path -Path $root -ChildPath $file
    $folder = [System.IO.Path]::GetFullPath((Split-Path -Path $path -Parent))
    $lines = @(Get-Content -LiteralPath $path)
    if (-not $lines.Count) {
        continue
    }

    # Where the text starts, after the front matter.
    $bodyStart = 0
    if ($lines[0].Trim() -eq '---') {
        for ($index = 1; $index -lt $lines.Count; $index++) {
            if ($lines[$index].Trim() -eq '---') {
                $bodyStart = $index + 1
                break
            }
        }
    }

    # The code blocks, with the line each ends on, and the definitions of the references.
    $blocks = [System.Collections.Generic.List[object]]::new()
    $definitions = @{}
    $inBlock = @{}
    $open = $null
    for ($index = $bodyStart; $index -lt $lines.Count; $index++) {
        $line = $lines[$index]
        $mark = $fence.Match($line)
        if ($open) {
            $inBlock[$index] = $true
            if ($mark.Success -and $mark.Groups['mark'].Value[0] -eq $open.Mark[0] -and
                $mark.Groups['mark'].Length -ge $open.Mark.Length -and $line.Trim() -eq $mark.Groups['mark'].Value) {
                $blocks.Add([pscustomobject] @{ Start = $open.Start; End = $index; Text = $open.Text })
                $open = $null
            }
            else {
                # A block that is indented, in a list for example, has that indent taken off its lines.
                $indent = $open.Indent
                while ($indent -gt 0 -and -not $line.StartsWith(' ' * $indent)) {
                    $indent--
                }
                $open.Text.Add($line.Substring($indent))
            }
            continue
        }
        if ($mark.Success) {
            $inBlock[$index] = $true
            $open = @{
                Mark   = $mark.Groups['mark'].Value
                Indent = $mark.Groups['indent'].Length
                Start  = $index + 1
                Text   = [System.Collections.Generic.List[string]]::new()
            }
            continue
        }
        $match = $definition.Match($line)
        if ($match.Success) {
            $definitions[$match.Groups['name'].Value.Trim().ToLowerInvariant()] = $match.Groups['dest'].Value
        }
    }

    # What is to become a file: a code block, with the links on the first line of text below it.
    $claims = [System.Collections.Generic.List[object]]::new()

    foreach ($block in $blocks) {
        # The first line of text below the block.
        $below = $block.End + 1
        while ($below -lt $lines.Count -and -not $lines[$below].Trim()) {
            $below++
        }
        if ($below -ge $lines.Count -or $inBlock.ContainsKey($below)) {
            continue
        }

        # The links on that line, in the order they are in. A code span is taken out first.
        $text = [regex]::Replace($lines[$below], '`[^`]*`', { param($span) ' ' * $span.Length })
        $links = @(
            foreach ($match in $inline.Matches($text)) {
                [pscustomobject] @{ Column = $match.Index + 1; Destination = $match.Groups['dest'].Value }
            }
            foreach ($match in $html.Matches($text)) {
                [pscustomobject] @{ Column = $match.Index + 1; Destination = $match.Groups['dest'].Value }
            }
            foreach ($match in $byName.Matches($text)) {
                # [text][] is a reference by its own text.
                $name = if ($match.Groups['name'].Value.Trim()) { $match.Groups['name'].Value } else { $match.Groups['text'].Value }
                $name = $name.Trim().ToLowerInvariant()
                if ($definitions.ContainsKey($name)) {
                    [pscustomobject] @{ Column = $match.Index + 1; Destination = $definitions[$name] }
                }
            }
        ) | Sort-Object -Property Column

        $claims.Add([pscustomobject] @{
                Links = @($links)
                Line  = $below + 1
                Block = $block.Start
                Text  = $block.Text -join "`n"
            })
    }

    # The code blocks of a text in HTML, <pre><code>, which is what a post has that was pulled from the site. The
    # paragraph right after such a block is its first line of text. The code is in HTML there: &lt; is a <.
    if ($bodyStart -lt $lines.Count) {
        $body = $lines[$bodyStart..($lines.Count - 1)] -join "`n"
        foreach ($match in $pre.Matches($body)) {
            $after = $match.Groups['after']
            $start = $bodyStart + ($body.Substring(0, $match.Index) -split "`n").Count
            if (-not $after.Success -or $inBlock.ContainsKey($start - 1)) {
                continue
            }

            $before = $body.Substring(0, $after.Index)
            $lineStart = $before.LastIndexOf("`n") + 1
            $links = @(
                foreach ($found in $html.Matches($after.Value)) {
                    [pscustomobject] @{
                        Column      = $after.Index + $found.Index - $lineStart + 1
                        Destination = [System.Net.WebUtility]::HtmlDecode($found.Groups['dest'].Value)
                    }
                }
            )
            if ($links.Count -eq 0) {
                continue
            }

            # What a highlighter may have put around the words is taken off before the code is read.
            $code = $match.Groups['code'].Value -replace '</?span\b[^>]*>', ''
            $claims.Add([pscustomobject] @{
                    Links = $links
                    Line  = $bodyStart + ($before -split "`n").Count
                    Block = $start
                    Text  = ([System.Net.WebUtility]::HtmlDecode($code)).Replace("`r", '')
                })
        }
    }

    foreach ($claim in $claims) {
        $block = [pscustomobject] @{ Start = $claim.Block }
        $below = $claim.Line - 1
        foreach ($link in $claim.Links) {
            # Only a path next to the post: not an address, not a path on the site, not a place on the page.
            $destination = "$($link.Destination)" -replace '[?#].*$', ''
            if (-not $destination -or $destination -match '^(?:[a-z][a-z0-9+.-]*:|/|\\|#)') {
                continue
            }
            if ([System.IO.Path]::GetExtension($destination).ToLowerInvariant() -in $notAFile) {
                continue
            }
            $target = [System.IO.Path]::GetFullPath((Join-Path -Path $folder -ChildPath ([uri]::UnescapeDataString($destination))))
            if (-not $target.StartsWith($folder + [System.IO.Path]::DirectorySeparatorChar)) {
                continue
            }

            $content = $claim.Text.TrimEnd() + "`n"
            $from = [pscustomobject] @{ File = $file; Line = $below + 1; Column = $link.Column; Block = $block.Start }
            if ($wanted.Contains($target)) {
                if ($wanted[$target].Content -cne $content) {
                    $first = $wanted[$target].From
                    $wanted[$target].Conflict = $true
                    $problems.Add([pscustomobject] @{
                            Problem = 'Conflict'
                            File    = $file
                            Line    = $from.Line
                            Column  = $from.Column
                            Target  = $destination
                            Message = "The code block from line $($block.Start) and the one from line $($first.Block) of $($first.File) are both to become $destination, and they differ. A file is made from one block: give the second one a name of its own."
                        })
                }
            }
            else {
                $wanted[$target] = @{ Content = $content; From = $from; Destination = $destination; Conflict = $false }
            }

            # One block is one file: the first link of the line names it.
            break
        }
    }
}

$written = 0
foreach ($target in $wanted.Keys) {
    $item = $wanted[$target]
    if ($item.Conflict) {
        continue
    }
    $from = $item.From
    $shown = [System.IO.Path]::GetRelativePath($root, $target).Replace('\', '/')

    $state = 'Missing'
    if (Test-Path -LiteralPath $target -PathType Leaf) {
        $bytes = [System.IO.File]::ReadAllBytes($target)
        if ($bytes -contains [byte] 0) {
            $problems.Add([pscustomobject] @{
                    Problem = 'NotText'
                    File    = $from.File
                    Line    = $from.Line
                    Column  = $from.Column
                    Target  = $item.Destination
                    Message = "$($item.Destination) is not a text file, and the code block from line $($from.Block) is to become it. It is not written over: move the link away from the block, or give the file of the block another name."
                })
            continue
        }
        # The ends of the lines do not count: git may have made them those of this system.
        $current = $utf8.GetString($bytes).TrimStart([char] 0xFEFF) -replace "`r`n", "`n"
        if ($current -ceq $item.Content) {
            continue
        }
        $state = 'Behind'
    }

    if ($Check) {
        $what = if ($state -eq 'Missing') { 'is not there' } else { 'differs from its code block' }
        $problems.Add([pscustomobject] @{
                Problem = $state
                File    = $from.File
                Line    = $from.Line
                Column  = $from.Column
                Target  = $item.Destination
                Message = "$($item.Destination) $what, the block from line $($from.Block). Run ./files.ps1, which writes it, and commit the file."
            })
        continue
    }

    $action = if ($state -eq 'Missing') { 'Create from the code block' } else { 'Write again from the code block' }
    if ($PSCmdlet.ShouldProcess($shown, "$action of $($from.File), line $($from.Block)")) {
        New-Item -Path (Split-Path -Path $target -Parent) -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText($target, $item.Content, $utf8)
        $written++
        Write-Information -MessageData ('{0}  {1}' -f $(if ($state -eq 'Missing') { 'Created' } else { 'Updated' }), $shown) -InformationAction Continue
    }
}

if ($Check) {
    $problems
    return
}

foreach ($problem in $problems) {
    Write-Warning -Message ('{0}:{1}  {2}' -f $problem.File, $problem.Line, $problem.Message)
}
$summary = "Files to download: $($wanted.Count) from a code block in $($files.Count) Markdown files, $written written."
Write-Information -MessageData $summary -InformationAction Continue
if ($problems.Count -gt 0) {
    throw "$($problems.Count) of the files to download could not be made, see the warnings above."
}
